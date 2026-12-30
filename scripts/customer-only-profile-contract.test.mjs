import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const migration = readFileSync('supabase/migrations/20261230170000_customer_only_profile_crud.sql', 'utf8')
const page = readFileSync('src/app/customers/page.tsx', 'utf8')

test('Customer-only RPCs derive tenant and require the customers permission', () => {
  for (const fn of ['rpc_create_customer_profile_v1', 'rpc_update_customer_profile_v1']) {
    assert.ok(migration.includes('FUNCTION public.' + fn))
  }
  assert.match(migration, /auth\.uid\(\) IS NULL/i)
  assert.match(migration, /current_company_id\(\)/)
  assert.match(migration, /fn_assert_manual_permission\(ARRAY\['customers'\]/)
  assert.match(migration, /SECURITY DEFINER/i)
  assert.match(migration, /SET search_path = pg_catalog, extensions, public, pg_temp/i)
  assert.doesNotMatch(migration, /p_company_id\s+uuid/i)
})

test('Profile update only changes allowlisted basic fields', () => {
  const updateBody = migration.split('CREATE OR REPLACE FUNCTION public.rpc_update_customer_profile_v1')[1]
  const updateSet = updateBody.match(/UPDATE public\.contacts\s+SET([\s\S]*?)\s+WHERE/i)?.[1] ?? ''
  assert.match(updateSet, /contact_name=v_name,[\s\S]*phone=[\s\S]*address=[\s\S]*internal_remarks=/i)
  assert.doesNotMatch(updateSet, /(credit_limit|credit_days|current_balance|is_blacklisted|contact_type|company_id|is_deleted)\s*=/i)
  assert.match(migration, /credit_limit,credit_days,current_balance,is_blacklisted,is_deleted/)
  assert.match(migration, /0,0,0,false,false/)
  assert.doesNotMatch(migration, /to_jsonb\\(v_contact\\)/i)
  assert.match(migration, /'internal_remarks',v_contact\.internal_remarks/)
})

test('Creation is tenant-scoped and idempotency-bound', () => {
  assert.match(migration, /contact_creation_requests/)
  assert.match(migration, /customer-profile:/)
  assert.match(migration, /pg_advisory_xact_lock/)
  assert.match(migration, /request_hash/)
  assert.match(migration, /idempotent_replay/)
  assert.match(migration, /length\(p_idempotency_key\) > 110/)
})

test('Customer UI uses profile-only RPCs without AR and gates finance actions', () => {
  assert.ok(page.includes("rpc('rpc_create_customer_profile_v1'"))
  assert.ok(page.includes("rpc('rpc_update_customer_profile_v1'"))
  assert.ok(page.includes('arAccessRef.current.canActNow()'))
  assert.ok(page.includes('arAccess.allowed && <button onClick={() => toggleBlacklist(c)}'))
  assert.ok(page.includes('arAccess.allowed && <button onClick={() => handleDelete(c.id)}'))
  assert.match(page, /disabled=\{saving \|\| !arAccess\.ready\}/)
})

test('Customer directory RPC redacts AR and blacklist response fields without AR', () => {
  const readMigration = readFileSync('supabase/migrations/20261230180000_customer_directory_financial_redaction.sql', 'utf8')
  assert.match(readMigration, /SECURITY INVOKER/i)
  assert.match(readMigration, /fn_has_manual_permission\(ARRAY\['ar'\]/)
  for (const field of ['current_balance', 'credit_limit', 'credit_days', 'is_blacklisted']) {
    assert.ok(readMigration.includes('CASE WHEN v_can_read_finance THEN c.' + field + ' ELSE NULL END'))
  }
  assert.match(readMigration, /'total_balance',CASE WHEN v_can_read_finance THEN[\s\S]*ELSE NULL END/)
  assert.match(readMigration, /'total_with_debt',CASE WHEN v_can_read_finance THEN[\s\S]*ELSE NULL END/)
  assert.match(readMigration, /p_blacklist_only[\s\S]*NOT v_can_read_finance/)
  assert.match(page, /arAccess\.allowed && <button onClick=\{\(\) => setShowBlacklist/)
  assert.match(page, /arAccess\.allowed && c\.is_blacklisted/)
})

test('POS Cart creates new customers through the customer-only profile RPC', () => {
  const cart = readFileSync('src/components/pos/Cart.tsx', 'utf8')
  assert.ok(cart.includes("rpc('rpc_create_customer_profile_v1'"))
  assert.ok(cart.includes('p_idempotency_key: requestKey'))
  assert.ok(cart.includes('p_contact_name: newName.trim()'))
  assert.ok(cart.includes('p_phone: newPhone.trim() || null'))
  assert.doesNotMatch(cart, /rpc\('rpc_create_contact_v1'/)
  assert.doesNotMatch(cart, /p_credit_limit:|p_credit_days:/)
})

test('POS client never reads Customer finance or blacklist attributes', () => {
  const cart = readFileSync('src/components/pos/Cart.tsx', 'utf8')
  const payment = readFileSync('src/components/pos/PaymentModal.tsx', 'utf8')
  for (const source of [cart, payment]) {
    assert.doesNotMatch(source, /\.from\(['"]contacts['"]\)\s*\.select\(['"`][^'"`]*(credit_limit|current_balance|is_blacklisted)[^'"`]*['"`]\)/)
  }
  assert.match(cart, /selectCustomer = \(c: Contact\)/)
  assert.match(payment, /Credit\/blacklist\/limit enforcement is server-authoritative/)
})
