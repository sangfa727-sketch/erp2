\set ON_ERROR_STOP on
SELECT set_config('test.user_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false);
SELECT set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false);
SELECT set_config('test.permission','yes',false);
SELECT set_config('test.jwt_role','service_role',false);
DO $acl$
BEGIN
 IF has_function_privilege('authenticated','public.rpc_create_product(uuid,text,text,text,numeric,numeric,numeric,numeric)','EXECUTE')
    OR NOT has_function_privilege('service_role','public.rpc_create_product(uuid,text,text,text,numeric,numeric,numeric,numeric)','EXECUTE') THEN
   RAISE EXCEPTION 'Legacy product creation RPC must remain service-role-only';
 END IF;
END
$acl$;

DO $test$
DECLARE
 v_product jsonb;
 v_post jsonb;
 v_product_id uuid;
 v_opening_id uuid;
 v_lock_id uuid;
 v_request uuid := '22222222-2222-4222-8222-222222222222';
BEGIN
 INSERT INTO public.categories(company_id,name)
 VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Synthetic Category');
 v_product := public.rpc_create_product_manual(
   'Opening test product','pcs','OPEN-001',20,15,2,
   (SELECT id FROM public.categories WHERE name='Synthetic Category')
 );
 v_product_id := (v_product->>'product_id')::uuid;
 IF NOT has_function_privilege('authenticated','public.rpc_create_product_manual(text,text,text,numeric,numeric,numeric,integer)','EXECUTE')
    OR has_function_privilege('anon','public.rpc_create_product_manual(text,text,text,numeric,numeric,numeric,integer)','EXECUTE') THEN
   RAISE EXCEPTION 'Manual product creation RPC must be authenticated-only';
 END IF;
 IF has_column_privilege('authenticated','public.products','landing_cost','UPDATE') THEN
   RAISE EXCEPTION 'Authenticated clients must not directly update landed inventory cost';
 END IF;
 IF (SELECT stock_qty FROM public.products WHERE id=v_product_id) <> 0
    OR (SELECT landing_cost FROM public.products WHERE id=v_product_id) IS NOT NULL THEN
   RAISE EXCEPTION 'New product must start with zero stock and unknown landed cost';
 END IF;

 BEGIN
   PERFORM public.rpc_create_product(
     'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Invalid stock product','pcs','OPEN-BAD',20,15,5,2
   );
   RAISE EXCEPTION 'Product creation unexpectedly accepted non-zero stock';
 EXCEPTION WHEN check_violation THEN NULL;
 END;

 v_post := public.rpc_post_opening_stock(
   v_request,'opening-idempotency-0001',v_product_id,10,12.345,'2026-12-01 12:00:00+00','Verified opening count'
 );
 IF v_post->>'status' <> 'POSTED' OR (v_post->>'total_cost')::numeric <> 123.45 THEN
   RAISE EXCEPTION 'Opening stock posting returned unexpected result: %',v_post;
 END IF;
 v_opening_id := (v_post->>'opening_stock_id')::uuid;
 IF (SELECT stock_qty FROM public.products WHERE id=v_product_id) <> 10
    OR (SELECT landing_cost FROM public.products WHERE id=v_product_id) <> 12.345 THEN
   RAISE EXCEPTION 'Opening stock did not update product quantity and landed cost';
 END IF;
 IF (SELECT count(*) FROM public.opening_stock_entries WHERE product_id=v_product_id) <> 1
    OR (SELECT count(*) FROM public.ledger WHERE ref_id=v_opening_id) <> 2
    OR (SELECT sum(debit) FROM public.ledger WHERE ref_id=v_opening_id) <> 123.45
    OR (SELECT sum(credit) FROM public.ledger WHERE ref_id=v_opening_id) <> 123.45
    OR NOT EXISTS(SELECT 1 FROM public.ledger WHERE ref_id=v_opening_id AND account_code='1200' AND debit=123.45)
    OR NOT EXISTS(SELECT 1 FROM public.ledger WHERE ref_id=v_opening_id AND account_code='3000' AND credit=123.45) THEN
   RAISE EXCEPTION 'Opening stock journal is missing, unbalanced, or uses incorrect accounts';
 END IF;
 IF (SELECT count(*) FROM public.audit_events WHERE event_name='opening_stock_posted' AND request_id=v_request) <> 1 THEN
   RAISE EXCEPTION 'Opening stock audit event missing or duplicated';
 END IF;

 v_post := public.rpc_post_opening_stock(
   v_request,'opening-idempotency-0001',v_product_id,10,12.345,'2026-12-01 12:00:00+00','Verified opening count'
 );
 IF v_post->>'status' <> 'DUPLICATE'
    OR (SELECT count(*) FROM public.ledger WHERE ref_id=v_opening_id) <> 2 THEN
   RAISE EXCEPTION 'Idempotent replay created duplicate journal rows';
 END IF;
 BEGIN
   PERFORM public.rpc_post_opening_stock(
     v_request,'opening-idempotency-0001',v_product_id,11,12.345,'2026-12-01 12:00:00+00','Verified opening count'
   );
   RAISE EXCEPTION 'Idempotency key unexpectedly accepted a changed payload';
 EXCEPTION WHEN unique_violation THEN NULL;
 END;
 BEGIN
   PERFORM public.rpc_post_opening_stock(
     '23232323-2323-4232-8232-232323232323','opening-idempotency-0001',v_product_id,10,12.345,'2026-12-01 12:00:00+00','Verified opening count'
   );
   RAISE EXCEPTION 'Idempotency key unexpectedly accepted a different request id';
 EXCEPTION WHEN unique_violation THEN NULL;
 END;

 BEGIN
   PERFORM public.rpc_post_opening_stock(
     '33333333-3333-4333-8333-333333333333','opening-idempotency-0002',v_product_id,10,12,'2026-12-01 12:00:00+00',NULL
   );
   RAISE EXCEPTION 'Second opening stock posting unexpectedly succeeded';
 EXCEPTION WHEN unique_violation OR check_violation THEN NULL;
 END;

 BEGIN
   PERFORM public.rpc_post_opening_stock(
     '44444444-4444-4444-8444-444444444444','opening-idempotency-0003',v_product_id,0,12,'2026-12-01 12:00:00+00',NULL
   );
   RAISE EXCEPTION 'Zero opening quantity unexpectedly succeeded';
 EXCEPTION WHEN invalid_parameter_value THEN NULL;
 END;

 -- A product with a prior sale must not be reclassified as an opening balance
 -- merely because its current stock has returned to zero.
 v_product := public.rpc_create_product_manual('Previously active product','pcs','HISTORY-001',20,15,2,NULL);
 INSERT INTO public.transaction_items(product_id) VALUES ((v_product->>'product_id')::uuid);
 BEGIN
   PERFORM public.rpc_post_opening_stock(
     '45454545-4545-4545-8545-454545454545','opening-history-0001',
     (v_product->>'product_id')::uuid,3,10,'2026-12-01 12:00:00+00',NULL
   );
   RAISE EXCEPTION 'Opening stock unexpectedly accepted a product with prior sales history';
 EXCEPTION WHEN check_violation THEN NULL;
 END;

 INSERT INTO public.products(id,company_id,sku,name,stock_qty,landing_cost)
 VALUES ('55555555-5555-4555-8555-555555555555','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','TENANT-B','Tenant B Product',0,NULL);
 BEGIN
   PERFORM public.rpc_post_opening_stock(
     '66666666-6666-4666-8666-666666666666','opening-idempotency-tenant-b', 
     '55555555-5555-4555-8555-555555555555',1,10,'2026-12-01 12:00:00+00',NULL
   );
   RAISE EXCEPTION 'Cross-tenant product opening stock unexpectedly succeeded';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;

 v_lock_id := (public.rpc_lock_accounting_period('2026-12-01','2026-12-31','Year-end close review')->>'lock_id')::uuid;
 v_post := public.rpc_post_opening_stock(
   v_request,'opening-idempotency-0001',v_product_id,10,12.345,'2026-12-01 12:00:00+00','Verified opening count'
 );
 IF v_post->>'status' <> 'DUPLICATE' THEN
   RAISE EXCEPTION 'Idempotent replay should remain safe after the accounting period is locked';
 END IF;
 BEGIN
   PERFORM public.rpc_post_opening_stock(
     '77777777-7777-4777-8777-777777777777','opening-period-locked-0001',
     '88888888-8888-4888-8888-888888888888',1,10,'2026-12-15 12:00:00+00',NULL
   );
   RAISE EXCEPTION 'Posting into a locked period unexpectedly succeeded';
 EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
 END;
 BEGIN
   PERFORM public.rpc_lock_accounting_period('2026-12-15','2027-01-15','Overlapping lock');
   RAISE EXCEPTION 'Overlapping accounting period lock unexpectedly succeeded';
 EXCEPTION WHEN exclusion_violation THEN NULL;
 END;
 PERFORM public.rpc_unlock_accounting_period(v_lock_id,'Approved correction window');
 IF EXISTS(SELECT 1 FROM public.company_accounting_period_locks WHERE id=v_lock_id AND is_locked) THEN
   RAISE EXCEPTION 'Accounting period unlock did not persist';
 END IF;
 v_lock_id := (public.rpc_lock_accounting_period('2026-12-01','2026-12-31','Relock regression')->>'lock_id')::uuid;
 PERFORM public.rpc_unlock_accounting_period(v_lock_id,'Relock regression cleanup');
 IF (SELECT count(*) FROM public.company_accounting_period_locks
     WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
       AND period_start='2026-12-01' AND period_end='2026-12-31') <> 2 THEN
   RAISE EXCEPTION 'Accounting period must preserve lock history and allow relocking after unlock';
 END IF;

 -- Atomic rollback: missing COA mapping must roll back stock, source and audit.
 INSERT INTO public.products(id,company_id,sku,name,stock_qty,landing_cost)
 VALUES ('99999999-9999-4999-8999-999999999999','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','ROLLBACK-1','Rollback Product',0,NULL);
 DELETE FROM public.company_chart_of_accounts WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa' AND code='3000';
 BEGIN
   PERFORM public.rpc_post_opening_stock(
     'aaaaaaaa-0000-4000-8000-000000000001','opening-rollback-0001',
     '99999999-9999-4999-8999-999999999999',2,5,'2026-11-01 12:00:00+00',NULL
   );
   RAISE EXCEPTION 'Opening stock unexpectedly succeeded without equity mapping';
 EXCEPTION WHEN foreign_key_violation OR raise_exception THEN
   IF SQLERRM = 'Opening stock unexpectedly succeeded without equity mapping' THEN RAISE; END IF;
 END;
 IF (SELECT stock_qty FROM public.products WHERE id='99999999-9999-4999-8999-999999999999') <> 0
    OR EXISTS(SELECT 1 FROM public.opening_stock_entries WHERE product_id='99999999-9999-4999-8999-999999999999')
    OR EXISTS(SELECT 1 FROM public.audit_events WHERE request_id='aaaaaaaa-0000-4000-8000-000000000001') THEN
   RAISE EXCEPTION 'Failed posting left partial stock, source or audit changes';
 END IF;
END
$test$;
