SELECT set_config('test.jwt_role','service_role',false);
SELECT set_config('app.current_company_id','10000000-0000-4000-8000-000000000001',false);
BEGIN;
SELECT public.rpc_post_pos_sale_from_draft(
  '40000000-0000-4000-8000-000000000005',
  'pos-concurrency-key-0005',
  '{"totals":{"grand_total":20,"amount_paid":20},"lines":[{"product_id":"30000000-0000-4000-8000-000000000004","qty":1,"unit_price":20}]}'
);
SELECT pg_sleep(3);
COMMIT;
