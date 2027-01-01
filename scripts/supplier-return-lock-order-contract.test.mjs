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

test('resale and supplier dispatch acquire Damaged Stock before downstream rows', () => {
  const base = readFileSync('supabase/migrations/20261203024154_link_purchase_orders_to_partial_grn.sql', 'utf8').toLowerCase()
  const resaleStart = base.indexOf('create or replace function public.rpc_resell_damaged_stock_v2')
  const resaleEnd = base.indexOf('$function$;', resaleStart)
  const resale = base.slice(resaleStart, resaleEnd)
  const damageLock = resale.indexOf('from public.damaged_stock')
  const productLock = resale.indexOf('from public.products')
  assert.ok(resaleStart >= 0 && damageLock >= 0 && productLock > damageLock)
  assert.ok(resale.slice(damageLock, productLock).includes('for update'))
  const dispatchStart = base.indexOf('create or replace function public.rpc_return_damaged_stock_to_supplier')
  const dispatchEnd = base.indexOf('$function$;', dispatchStart)
  const dispatch = base.slice(dispatchStart, dispatchEnd)
  const dispatchDamageLock = dispatch.indexOf('from public.damaged_stock')
  const supplierLock = dispatch.indexOf('from public.contacts')
  assert.ok(dispatchStart >= 0 && dispatchDamageLock >= 0 && supplierLock > dispatchDamageLock)
  assert.ok(dispatch.slice(dispatchDamageLock, supplierLock).includes('for update'))
})


test('discounted resale validates and locks Damaged Stock before Product and canonical POS posting', () => {
  const base = readFileSync('supabase/migrations/20261203024154_link_purchase_orders_to_partial_grn.sql', 'utf8').toLowerCase()
  const start = base.indexOf('create or replace function public.rpc_resell_damaged_stock_v2')
  const end = base.indexOf('$function$;', start)
  const resale = base.slice(start, end)
  const damageLock = resale.indexOf('from public.damaged_stock')
  const quantityGuard = resale.indexOf('if p_quantity > v_damage.qty_remaining')
  const productLock = resale.indexOf('from public.products')
  const posPosting = resale.indexOf('public.rpc_post_pos_sale_from_draft_v2')
  assert.ok(start >= 0 && damageLock >= 0 && quantityGuard > damageLock)
  assert.ok(resale.slice(damageLock, quantityGuard).includes('for update'))
  assert.ok(productLock > quantityGuard && posPosting > productLock)
  assert.ok(resale.slice(productLock, posPosting).includes('for update'))
})

test('PostgreSQL concurrency workflow covers physical receipt versus dispatch', () => {
  const workflow = readFileSync('.github/workflows/erp2-ci.yml', 'utf8').toLowerCase()
  assert.ok(workflow.includes('physical receipt vs supplier dispatch on the same damaged stock row'))
  assert.ok(workflow.includes('concurrent-physical-dispatch-race-0001'))
  assert.ok(workflow.includes('concurrent-dispatch-race-b-0001'))
  assert.ok(workflow.includes('physical receipt/dispatch race lost or duplicated the returned stock unit'))
})
