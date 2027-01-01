import { readFileSync } from 'node:fs'
import test from 'node:test'
import assert from 'node:assert/strict'

const migration = readFileSync('supabase/migrations/20270101180000_supplier_return_damage_lock_order.sql', 'utf8').toLowerCase()
const runtime = readFileSync('supabase/tests/damaged_supplier_return_lifecycle_runtime.sql', 'utf8').toLowerCase()

test('physical supplier return receipt locks damaged stock before the case', () => {
  const lookup = migration.indexOf('select r.disposition_id,d.damaged_stock_id')
  const damageLock = migration.indexOf('from public.damaged_stock ds', lookup)
  const caseLock = migration.indexOf('from public.damaged_stock_supplier_returns r', damageLock)
  const revalidation = migration.indexOf('revalidate the unlocked lookup', caseLock)
  const physicalBranch = migration.indexOf("elsif v_action='physical_return_received' then", revalidation)
  assert.ok(lookup >= 0 && damageLock > lookup && caseLock > damageLock)
  assert.ok(revalidation > caseLock && physicalBranch > revalidation)
  assert.ok(!migration.includes('for update of ds'))
})

test('migration preserves the trusted RPC security boundary', () => {
  assert.match(migration, /security definer/)
  assert.match(migration, /set search_path = pg_catalog, extensions, public, pg_temp/)
  assert.match(migration, /revoke all on function public\.rpc_update_damaged_supplier_return_v2/)
  assert.match(migration, /from public,anon/)
  assert.match(migration, /grant execute on function public\.rpc_update_damaged_supplier_return_v2/)
  assert.match(migration, /to authenticated/)
})

test('PostgreSQL runtime loads the lock-order migration and verifies its lock contract', () => {
  assert.ok(runtime.includes('20270101180000_supplier_return_damage_lock_order.sql'))
  assert.ok(runtime.includes('do $lock_order_contract$'))
  assert.ok(runtime.includes('physical receipt must lock damaged stock before supplier return case'))
})

test('PostgreSQL concurrency workflow covers physical receipt overrun and idempotent replay', () => {
  const workflow = readFileSync('.github/workflows/erp2-ci.yml', 'utf8').toLowerCase()
  assert.ok(workflow.includes('concurrent physical receipts exceeded rejected quantity'))
  assert.ok(workflow.includes('concurrent-physical-a-0001'))
  assert.ok(workflow.includes('concurrent-physical-b-0001'))
  assert.ok(workflow.includes('physical receipt quantity exceeds supplier-rejected quantity not yet received'))
  assert.ok(workflow.includes('concurrent physical receipt caused over-receipt, duplicate event, or stock quantity drift'))
})
