\set ON_ERROR_STOP on
SELECT set_config('test.jwt_role', 'authenticated', false);
SELECT set_config('test.user_id', '20000000-0000-4000-8000-000000000002', false);
SELECT set_config('app.current_company_id', '', false);
BEGIN;
SELECT public.rpc_post_pos_sale_from_draft_v2(
  '70000000-0000-4000-8000-000000000010',
  'pos-v2-concurrent-retry-0010',
  '{
    "parties":{"customer_id":"","staff_profile_id":""},
    "totals":{"grand_total":50,"amount_paid":50},
    "payment":{"payment_type":"cash","bank_account_id":""},
    "lines":[{"product_id":"30000000-0000-4000-8000-000000000001","qty":1,"unit_price":50}]
  }'::jsonb
);
SELECT pg_sleep(4);
COMMIT;
