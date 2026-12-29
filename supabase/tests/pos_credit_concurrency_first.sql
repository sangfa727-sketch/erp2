\set ON_ERROR_STOP on
SELECT set_config('test.jwt_role', 'authenticated', false);
SELECT set_config('test.user_id', '20000000-0000-4000-8000-000000000002', false);
SELECT set_config('app.current_company_id', '', false);
UPDATE public.contacts
SET is_blacklisted=false, credit_limit=50, current_balance=0
WHERE id='50000000-0000-4000-8000-000000000001';
-- Previous runtime assertions use this shared product; isolate concurrency stock.
UPDATE public.products SET stock_qty=100, selling_price=50, is_deleted=false
WHERE id='30000000-0000-4000-8000-000000000001';
BEGIN;
SELECT public.rpc_post_pos_sale_from_draft_v2(
  '72000000-0000-4000-8000-000000000001',
  'pos-credit-concurrent-first-001',
  '{
    "parties":{"customer_id":"50000000-0000-4000-8000-000000000001","staff_profile_id":""},
    "totals":{"grand_total":50,"amount_paid":0},
    "payment":{"payment_type":"credit","bank_account_id":""},
    "lines":[{"product_id":"30000000-0000-4000-8000-000000000001","qty":1,"unit_price":50}]
  }'::jsonb
);
SELECT pg_sleep(4);
COMMIT;
