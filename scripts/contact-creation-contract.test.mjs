import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const read = path => readFileSync(path, 'utf8')
const migration = read('supabase/migrations/20261223100000_secure_contact_creation.sql')
const customers = read('src/app/customers/page.tsx')
const suppliers = read('src/app/suppliers/page.tsx')
const cart = read('src/components/pos/Cart.tsx')

test('contact creation is an authenticated, tenant-derived, permission-checked RPC', () => {
  assert.match(migration, /rpc_create_contact_v1/)
  assert.match(migration, /security definer/i)
  assert.match(migration, /set search_path = pg_catalog, extensions, public, pg_temp/i)
  assert.match(migration, /current_company_id\(\)/)
  assert.match(migration, /fn_assert_manual_permission/)
  assert.match(migration, /auth\.uid\(\) is null/i)
  assert.doesNotMatch(migration, /p_company_id\s+uuid/i)
})

test('contact creation rejects unsupported types and preserves accounting invariants', () => {
  assert.match(migration, /not in \('customer','supplier'\)/i)
  assert.match(migration, /current_balance, is_blacklisted, is_deleted/)
  assert.match(migration, /0, false, false/)
  assert.match(migration, /v_credit_limit < 0/)
  assert.match(migration, /v_credit_days < 0/)
})

test('contact creation retries are company-scoped and payload-bound', () => {
  assert.match(migration, /contact_creation_requests/)
  assert.match(migration, /pg_advisory_xact_lock/)
  assert.match(migration, /request_hash/)
  assert.match(migration, /idempotent_replay/)
  assert.match(migration, /different contact payload/)
})

test('direct INSERT stays revoked and only authenticated can execute the RPC', () => {
  assert.match(migration, /revoke insert on table public\.contacts from public, anon, authenticated/i)
  assert.match(migration, /revoke all on function public\.rpc_create_contact_v1[\s\S]*?from public, anon, service_role/i)
  assert.match(migration, /grant execute on function public\.rpc_create_contact_v1[\s\S]*?to authenticated/i)
})

test('Customer and Supplier forms use permission-checked RPCs for create and finance edits', () => {
  assert.match(customers, /rpc\('rpc_create_contact_v1'/, 'Customers create RPC missing')
  assert.match(customers, /rpc\('rpc_update_customer_v1'/, 'Customer finance update RPC missing')
  assert.match(suppliers, /rpc\('rpc_create_contact_v1'/, 'Suppliers create RPC missing')
  assert.match(suppliers, /rpc\('rpc_update_supplier_v1'/, 'Supplier profile/finance update RPC missing')
  for (const [name, source] of [['Customers', customers], ['Suppliers', suppliers]]) {
    assert.doesNotMatch(source, /from\('contacts'\)\.insert\(/, name + ' direct INSERT remains')
    assert.match(source, /createRequestKeyRef/, name + ' idempotency key persistence missing')
  }
})

test('POS quick customer creation uses the customer-only profile RPC', () => {
  assert.match(cart, /rpc\('rpc_create_customer_profile_v1'/)
  assert.doesNotMatch(cart, /rpc\('rpc_create_contact_v1'/)
  assert.doesNotMatch(cart, /from\('contacts'\)\.insert\(/)
  assert.match(cart, /createRequestKeyRef/)
})
