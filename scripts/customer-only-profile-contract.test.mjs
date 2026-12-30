import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const migration = readFileSync('supabase/migrations/20261230170000_customer_only_profile_crud.sql', 'utf8')
const page = readFileSync('src/app/customers/page.tsx', 'utf8')

test('Customer-only RPCs derive tenant and require the customers permission', () => {
  for (const fn of ['rpc_create_customer_profile_v1','rpc_update_customer_profile_v1']) {
    assert.match(migration, new RegExp('CREATE OR REPLACE FUNCTION public\\.' + fn))
    assert.match(migration, /auth\\.uid\\(\\) IS NULL/i)
    assert.match(migration, /current_company_id\\(\\)/)
    assert.match(migration, /fn_assert_manual_permission\\(ARRAY\\['customers'\\]/)
    assert.match(migration, /SECURITY DEFINER/i)
    assert.match(migration, /SET search_path = pg_catalog, extensions, public, pg_temp/i)
  }
  assert.doesNotMatch(migration, /p_company_id\\s+uuid/i)
})

test('Profile RPCs cannot write financial, blacklist, type, tenant or deletion fields', () => {
  const updateBody = migration.split('CREATE OR REPLACE FUNCTION public.rpc_update_customer_profile_v1')[1]
  assert.match(updateBody, /SET contact_name=v_name,[\\s\\S]*phone=[\\s\\S]*address=[\\s\\S]*internal_remarks=/i)
  assert.doesNotMatch(updateBody, /SET[\\s\\S]{0,300}(credit_limit|credit_days|current_balance|is_blacklisted|contact_type|company_id|is_deleted)\\s*=/i)
  assert.match(migration, /credit_limit,credit_days,current_balance,is_blacklisted,is_deleted/)
  assert.match(migration, /0,0,0,false,false/)
})

test('Creation is company-scoped and payload-bound for idempotent retries', () => {
  assert.match(migration, /contact_creation_requests/)
  assert.match(migration, /customer-profile:/)
  assert.match(migration, /pg_advisory_xact_lock/)
  assert.match(migration, /request_hash/)
  assert.match(migration, /idempotent_replay/)
})

test('Customer UI routes non-AR Staff through profile-only RPCs and hides AR actions', () => {
  assert.match(page, /rpc\\('rpc_create_customer_profile_v1'/)
  assert.match(page, /rpc\\('rpc_update_customer_profile_v1'/)
  assert.match(page, /arAccessRef/)
  assert.match(page, /arAccess\\.allowed/)
  assert.match(page, /toggleBlacklist/)
  assert.match(page, /handleDelete/)
})
