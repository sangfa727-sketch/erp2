\set ON_ERROR_STOP on
-- Disposable PostgreSQL concurrency fixture. Never run against Production.
\ir damaged_supplier_return_lifecycle_fixture.sql
\ir ../migrations/20261216162849_damaged_supplier_return_lifecycle.sql
\ir ../migrations/20261216162910_damaged_supplier_return_accounting_policy_v2.sql
\ir ../migrations/20270101180000_supplier_return_damage_lock_order.sql

INSERT INTO public.damaged_stock(
  id,company_id,supplier_id,source_grn_id,source_grn_item_id,qty,qty_remaining,
  unit_cost,landed_unit_cost,status,disposition
) VALUES (
  '33333333-3333-4333-8333-333333333333',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  'dddddddd-dddd-4ddd-8ddd-dddddddddddd',
  '33333333-3333-4333-8333-333333333334',
  '33333333-3333-4333-8333-333333333335',
  5,5,10,12,'pending','quarantine'
);

SELECT set_config('test.user_id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',false);
SELECT public.rpc_return_damaged_stock_to_supplier(
  'concurrent-dispatch-0001',
  '33333333-3333-4333-8333-333333333333',
  5,
  'concurrency fixture dispatch'
);
