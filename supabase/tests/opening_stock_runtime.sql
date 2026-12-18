\set ON_ERROR_STOP on
SELECT set_config('test.user_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false);
SELECT set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false);
SELECT set_config('test.permissions','products,inventory,grn,settings',false);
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
 v_product2_id uuid;
 v_opening2_id uuid;
 v_reversal_group_id uuid;
 v_reversal jsonb;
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

 -- A posting can be reversed and corrected only before downstream stock movement.
 v_product := public.rpc_create_product_manual('Reversible opening product','pcs','REV-001',20,15,2,NULL);
 v_product2_id := (v_product->>'product_id')::uuid;
 v_post := public.rpc_post_opening_stock(
   '12121212-1212-4212-8212-121212121212','opening-reversal-post-0001',
   v_product2_id,5,20,'2026-09-01 12:00:00+00','Initial count to correct'
 );
 v_opening2_id := (v_post->>'opening_stock_id')::uuid;
 v_reversal := public.rpc_reverse_opening_stock(
   '13131313-1313-4313-8313-131313131313','opening-reversal-request-0001',
   v_opening2_id,'Count verified lower than first entry','2026-09-02 12:00:00+00'
 );
 IF v_reversal->>'status' <> 'REVERSED'
    OR (SELECT stock_qty FROM public.products WHERE id=v_product2_id) <> 0
    OR (SELECT landing_cost FROM public.products WHERE id=v_product2_id) IS NOT NULL
    OR (SELECT count(*) FROM public.ledger WHERE ref_id=v_opening2_id) <> 4
    OR NOT EXISTS (
      SELECT 1 FROM public.ledger
      WHERE ref_id=v_opening2_id AND reversal_of_entry_group_id=
        (SELECT journal_entry_group_id FROM public.opening_stock_entries WHERE id=v_opening2_id)
        AND account_code='3000' AND debit=100
    )
    OR NOT EXISTS (
      SELECT 1 FROM public.ledger
      WHERE ref_id=v_opening2_id AND reversal_of_entry_group_id=
        (SELECT journal_entry_group_id FROM public.opening_stock_entries WHERE id=v_opening2_id)
        AND account_code='1200' AND credit=100
    ) THEN
   RAISE EXCEPTION 'Opening stock reversal did not restore product and create exact reversing journal';
 END IF;
 v_reversal_group_id := (v_reversal->>'reversal_entry_group_id')::uuid;
 IF NOT EXISTS (
   SELECT 1 FROM public.ledger_reversal_claims
   WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
     AND original_entry_group_id=(SELECT journal_entry_group_id FROM public.opening_stock_entries WHERE id=v_opening2_id)
     AND reversal_entry_group_id=v_reversal_group_id
 ) OR NOT EXISTS (
   SELECT 1 FROM public.audit_events
   WHERE event_name='opening_stock_reversed' AND request_id='13131313-1313-4313-8313-131313131313'
 ) THEN
   RAISE EXCEPTION 'Opening stock reversal claim or audit event missing';
 END IF;
 PERFORM set_config('test.permissions','products,inventory,grn',false);
 BEGIN
   PERFORM public.rpc_reverse_opening_stock(
     '13131313-1313-4313-8313-131313131314','opening-reversal-no-settings-0001',
     v_opening2_id,'Unauthorized reversal attempt','2026-09-02 12:00:00+00'
   );
   RAISE EXCEPTION 'Opening reversal unexpectedly succeeded without Settings permission';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;
 PERFORM set_config('test.permissions','products,inventory,grn,settings',false);
 v_reversal := public.rpc_reverse_opening_stock(
   '13131313-1313-4313-8313-131313131313','opening-reversal-request-0001',
   v_opening2_id,'Count verified lower than first entry','2026-09-02 12:00:00+00'
 );
 IF v_reversal->>'status' <> 'DUPLICATE' THEN
   RAISE EXCEPTION 'Exact reversal retry was not idempotent';
 END IF;
 BEGIN
   PERFORM public.rpc_reverse_opening_stock(
     '14141414-1414-4414-8414-141414141414','opening-reversal-request-0001',
     v_opening2_id,'Different reason','2026-09-02 12:00:00+00'
   );
   RAISE EXCEPTION 'Reversal idempotency key accepted a different request payload';
 EXCEPTION WHEN unique_violation THEN NULL;
 END;
 v_post := public.rpc_post_opening_stock(
   '15151515-1515-4515-8515-151515151515','opening-corrected-post-0001',
   v_product2_id,4,21,'2026-09-03 12:00:00+00','Corrected opening count'
 );
 IF v_post->>'status' <> 'POSTED'
    OR (SELECT stock_qty FROM public.products WHERE id=v_product2_id) <> 4
    OR (SELECT count(*) FROM public.opening_stock_entries
        WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
          AND product_id=v_product2_id AND reversed_at IS NULL) <> 1 THEN
   RAISE EXCEPTION 'Corrected opening stock could not be posted after valid reversal';
 END IF;

 v_product := public.rpc_create_product_manual('Opening reversal blocked product','pcs','REV-BLOCK-1',20,15,2,NULL);
 v_product2_id := (v_product->>'product_id')::uuid;
 v_post := public.rpc_post_opening_stock(
   '16161616-1616-4616-8616-161616161616','opening-reversal-block-post-0001',
   v_product2_id,3,15,'2026-09-01 12:00:00+00','Opening before downstream movement'
 );
 v_opening2_id := (v_post->>'opening_stock_id')::uuid;
 INSERT INTO public.transaction_items(product_id) VALUES(v_product2_id);
 BEGIN
   PERFORM public.rpc_reverse_opening_stock(
     '17171717-1717-4717-8717-171717171717','opening-reversal-block-0001',
     v_opening2_id,'Attempt after downstream sale','2026-09-02 12:00:00+00'
   );
   RAISE EXCEPTION 'Opening stock reversal unexpectedly allowed after downstream movement';
 EXCEPTION WHEN check_violation THEN NULL;
 END;
 IF (SELECT stock_qty FROM public.products WHERE id=v_product2_id) <> 3
    OR (SELECT reversed_at FROM public.opening_stock_entries WHERE id=v_opening2_id) IS NOT NULL THEN
   RAISE EXCEPTION 'Blocked opening stock reversal changed product or source state';
 END IF;

 -- Zero or sub-cent landed cost must fail closed without creating stock or journal rows.
 v_product := public.rpc_create_product_manual('Missing cost product','pcs','COST-MISSING-1',20,15,2,NULL);
 v_product2_id := (v_product->>'product_id')::uuid;
 BEGIN
   PERFORM public.rpc_post_opening_stock(
     '18181818-1818-4818-8818-181818181818','opening-missing-cost-0001',
     v_product2_id,2,0,'2026-09-01 12:00:00+00',NULL
   );
   RAISE EXCEPTION 'Opening stock unexpectedly accepted zero landed cost';
 EXCEPTION WHEN invalid_parameter_value THEN NULL;
 END;
 BEGIN
   PERFORM public.rpc_post_opening_stock(
     '19191919-1919-4919-8919-191919191919','opening-subcent-cost-0001',
     v_product2_id,0.0001,0.0001,'2026-09-01 12:00:00+00',NULL
   );
   RAISE EXCEPTION 'Opening stock unexpectedly accepted a total cost rounded to zero';
 EXCEPTION WHEN invalid_parameter_value THEN NULL;
 END;
 IF (SELECT stock_qty FROM public.products WHERE id=v_product2_id) <> 0
    OR EXISTS(SELECT 1 FROM public.opening_stock_entries WHERE product_id=v_product2_id)
    OR EXISTS(SELECT 1 FROM public.ledger WHERE ref_id IN
      (SELECT id FROM public.opening_stock_entries WHERE product_id=v_product2_id)) THEN
   RAISE EXCEPTION 'Rejected missing-cost opening stock left partial state';
 END IF;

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
 UPDATE public.company_chart_of_accounts SET is_active=false
 WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa' AND code='3000';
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
 UPDATE public.company_chart_of_accounts SET is_active=true
 WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa' AND code='3000';
END
$test$;


-- Inventory Adjustment: stock, valuation, journal, period, tenant and reversal invariants.
DO $inventory_adjustment$
DECLARE
 v_result jsonb;
 v_adjustment_id uuid;
 v_group_id uuid;
 v_reversal_group_id uuid;
 v_lock_id uuid;
 v_product_id uuid;
 v_before_ledger integer;
BEGIN
 IF NOT has_function_privilege('authenticated',
      'public.rpc_post_inventory_adjustment(uuid,text,uuid,numeric,timestamp with time zone,text)','EXECUTE')
    OR NOT has_function_privilege('authenticated',
      'public.rpc_reverse_inventory_adjustment(uuid,text,uuid,timestamp with time zone,text)','EXECUTE')
    OR has_function_privilege('anon',
      'public.rpc_post_inventory_adjustment(uuid,text,uuid,numeric,timestamp with time zone,text)','EXECUTE')
    OR has_function_privilege('service_role',
      'public.rpc_post_inventory_adjustment(uuid,text,uuid,numeric,timestamp with time zone,text)','EXECUTE') THEN
   RAISE EXCEPTION 'Inventory adjustment RPC grants are not authenticated-only';
 END IF;
 IF NOT has_table_privilege('authenticated','public.inventory_adjustment_entries','SELECT')
    OR has_table_privilege('authenticated','public.inventory_adjustment_entries','INSERT')
    OR has_table_privilege('authenticated','public.inventory_adjustment_entries','UPDATE')
    OR has_table_privilege('authenticated','public.inventory_adjustment_entries','DELETE')
    OR has_table_privilege('service_role','public.inventory_adjustment_entries','SELECT') THEN
   RAISE EXCEPTION 'Inventory adjustment source table grants are too broad or missing';
 END IF;

 INSERT INTO public.products(id,company_id,sku,name,stock_qty,landing_cost)
 VALUES ('a1000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
         'ADJ-POS-01','Positive adjustment test',5,10);
 v_product_id:='a1000000-0000-4000-8000-000000000001';
 v_result:=public.rpc_post_inventory_adjustment(
   'a1000000-0000-4000-8000-000000000001','inventory-adjustment-positive-0001',
   v_product_id,2,'2026-11-01 12:00:00+00','Physical count found two extra units'
 );
 IF v_result->>'status'<>'POSTED' OR (v_result->>'adjustment_value')::numeric<>20
    OR (SELECT stock_qty FROM public.products WHERE id=v_product_id)<>7
    OR (SELECT count(*) FROM public.inventory_adjustment_entries WHERE product_id=v_product_id)<>1
    OR NOT EXISTS(SELECT 1 FROM public.ledger WHERE ref_id=(v_result->>'adjustment_id')::uuid
      AND account_code='1200' AND debit=20)
    OR NOT EXISTS(SELECT 1 FROM public.ledger WHERE ref_id=(v_result->>'adjustment_id')::uuid
      AND account_code='4100' AND credit=20)
    OR (SELECT sum(debit-credit) FROM public.ledger WHERE ref_id=(v_result->>'adjustment_id')::uuid)<>0
    OR NOT EXISTS(SELECT 1 FROM public.audit_events WHERE event_name='inventory_adjustment_posted'
      AND request_id='a1000000-0000-4000-8000-000000000001'
      AND (payload_json->>'previous_quantity')::numeric=5
      AND (payload_json->>'new_quantity')::numeric=7
      AND (payload_json->>'landed_unit_cost')::numeric=10
      AND (payload_json->>'adjustment_value')::numeric=20) THEN
   RAISE EXCEPTION 'Positive adjustment did not atomically update stock, journal and before/after audit';
 END IF;
 v_adjustment_id:=(v_result->>'adjustment_id')::uuid;
 v_group_id:=(v_result->>'journal_entry_group_id')::uuid;
 v_result:=public.rpc_post_inventory_adjustment(
   'a1000000-0000-4000-8000-000000000001','inventory-adjustment-positive-0001',
   v_product_id,2,'2026-11-01 12:00:00+00','Physical count found two extra units'
 );
 IF v_result->>'status'<>'DUPLICATE'
    OR (SELECT count(*) FROM public.ledger WHERE entry_group_id=v_group_id)<>2 THEN
   RAISE EXCEPTION 'Positive adjustment idempotent replay duplicated ledger rows';
 END IF;
 BEGIN
   PERFORM public.rpc_post_inventory_adjustment(
     'a1000000-0000-4000-8000-000000000001','inventory-adjustment-positive-0001',
     v_product_id,3,'2026-11-01 12:00:00+00','Physical count found two extra units'
   );
   RAISE EXCEPTION 'Adjustment idempotency key accepted a changed payload';
 EXCEPTION WHEN unique_violation THEN NULL;
 END;

 INSERT INTO public.products(id,company_id,sku,name,stock_qty,landing_cost)
 VALUES ('a1000000-0000-4000-8000-000000000002','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
         'ADJ-NEG-01','Negative adjustment test',5,10);
 v_result:=public.rpc_post_inventory_adjustment(
   'a1000000-0000-4000-8000-000000000002','inventory-adjustment-negative-0001',
   'a1000000-0000-4000-8000-000000000002',-2,'2026-11-02 12:00:00+00','Physical count found two missing units'
 );
 IF v_result->>'status'<>'POSTED'
    OR (SELECT stock_qty FROM public.products WHERE id='a1000000-0000-4000-8000-000000000002')<>3
    OR NOT EXISTS(SELECT 1 FROM public.ledger WHERE ref_id=(v_result->>'adjustment_id')::uuid
      AND account_code='5110' AND debit=20)
    OR NOT EXISTS(SELECT 1 FROM public.ledger WHERE ref_id=(v_result->>'adjustment_id')::uuid
      AND account_code='1200' AND credit=20)
    OR (SELECT sum(debit-credit) FROM public.ledger WHERE ref_id=(v_result->>'adjustment_id')::uuid)<>0 THEN
   RAISE EXCEPTION 'Negative adjustment did not post shrinkage loss and inventory credit correctly';
 END IF;

 v_before_ledger:=(SELECT count(*) FROM public.ledger);
 BEGIN
   PERFORM public.rpc_post_inventory_adjustment(
     'a1000000-0000-4000-8000-000000000003','inventory-adjustment-overdraw-0001',
     'a1000000-0000-4000-8000-000000000002',-4,'2026-11-03 12:00:00+00','Invalid overdraw'
   );
   RAISE EXCEPTION 'Inventory adjustment unexpectedly allowed negative stock';
 EXCEPTION WHEN invalid_parameter_value THEN NULL;
 END;
 IF (SELECT count(*) FROM public.ledger)<>v_before_ledger
    OR (SELECT stock_qty FROM public.products WHERE id='a1000000-0000-4000-8000-000000000002')<>3 THEN
   RAISE EXCEPTION 'Rejected overdraw left partial stock or ledger state';
 END IF;

 INSERT INTO public.products(id,company_id,sku,name,stock_qty,landing_cost)
 VALUES ('a1000000-0000-4000-8000-000000000004','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
         'ADJ-COST-01','Missing cost adjustment test',4,NULL);
 v_before_ledger:=(SELECT count(*) FROM public.ledger);
 BEGIN
   PERFORM public.rpc_post_inventory_adjustment(
     'a1000000-0000-4000-8000-000000000004','inventory-adjustment-cost-missing-0001',
     'a1000000-0000-4000-8000-000000000004',1,'2026-11-04 12:00:00+00','Missing cost test'
   );
   RAISE EXCEPTION 'Inventory adjustment unexpectedly accepted missing landed cost';
 EXCEPTION WHEN check_violation THEN NULL;
 END;
 IF (SELECT count(*) FROM public.ledger)<>v_before_ledger
    OR (SELECT stock_qty FROM public.products WHERE id='a1000000-0000-4000-8000-000000000004')<>4
    OR EXISTS(SELECT 1 FROM public.inventory_adjustment_entries WHERE product_id='a1000000-0000-4000-8000-000000000004') THEN
   RAISE EXCEPTION 'Missing-cost rejection left partial stock, source or journal state';
 END IF;

 -- An inactive COA mapping must roll back the entire adjustment atomically.
 INSERT INTO public.products(id,company_id,sku,name,stock_qty,landing_cost)
 VALUES ('a1000000-0000-4000-8000-000000000011','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
         'ADJ-COA-ROLLBACK','Inactive COA rollback test',5,10);
 UPDATE public.company_chart_of_accounts SET is_active=false
 WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa' AND code='4100';
 v_before_ledger:=(SELECT count(*) FROM public.ledger);
 BEGIN
   PERFORM public.rpc_post_inventory_adjustment(
     'a1000000-0000-4000-8000-000000000011','inventory-adjustment-inactive-coa-0001',
     'a1000000-0000-4000-8000-000000000011',1,'2026-11-04 12:00:00+00','Inactive COA test'
   );
   RAISE EXCEPTION 'Expected inactive COA mapping to reject inventory adjustment';
 EXCEPTION WHEN OTHERS THEN
   IF SQLERRM <> 'Inactive or unmapped ledger account'
      AND SQLERRM <> 'Expected inactive COA mapping to reject inventory adjustment' THEN
     RAISE;
   END IF;
   IF SQLERRM = 'Expected inactive COA mapping to reject inventory adjustment' THEN
     RAISE;
   END IF;
 END;
 IF (SELECT stock_qty FROM public.products WHERE id='a1000000-0000-4000-8000-000000000011')<>5
    OR EXISTS(SELECT 1 FROM public.inventory_adjustment_entries WHERE product_id='a1000000-0000-4000-8000-000000000011')
    OR EXISTS(SELECT 1 FROM public.ledger WHERE ref_id IN
      (SELECT id FROM public.inventory_adjustment_entries WHERE product_id='a1000000-0000-4000-8000-000000000011'))
    OR (SELECT count(*) FROM public.ledger)<>v_before_ledger THEN
   RAISE EXCEPTION 'Inactive COA adjustment failure left partial stock, source or ledger state';
 END IF;
 UPDATE public.company_chart_of_accounts SET is_active=true
 WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa' AND code='4100';

 -- A reversal cannot be backdated before its original adjustment.
 BEGIN
   PERFORM public.rpc_reverse_inventory_adjustment(
     'a1000000-0000-4000-8000-000000000012','inventory-adjustment-reverse-before-date-0001',
     v_adjustment_id,'2026-10-31 12:00:00+00','Invalid backdated reversal'
   );
   RAISE EXCEPTION 'Inventory adjustment reversal unexpectedly accepted a date before the original entry';
 EXCEPTION WHEN invalid_parameter_value THEN NULL;
 END;
 IF (SELECT reversed_at FROM public.inventory_adjustment_entries WHERE id=v_adjustment_id) IS NOT NULL
    OR (SELECT count(*) FROM public.ledger WHERE entry_group_id=v_group_id)<>2 THEN
   RAISE EXCEPTION 'Rejected backdated reversal left partial source or journal state';
 END IF;

 -- Reverse only the latest adjustment when there is no later stock activity.
 v_result:=public.rpc_reverse_inventory_adjustment(
   'a1000000-0000-4000-8000-000000000005','inventory-adjustment-reverse-0001',
   v_adjustment_id,'2026-11-05 12:00:00+00','Original physical count was entered incorrectly'
 );
 IF v_result->>'status'<>'REVERSED'
    OR (SELECT stock_qty FROM public.products WHERE id=v_product_id)<>5 THEN
   RAISE EXCEPTION 'Inventory adjustment reversal did not restore the prior stock quantity';
 END IF;
 v_reversal_group_id:=(v_result->>'reversal_entry_group_id')::uuid;
 IF (SELECT count(*) FROM public.ledger WHERE entry_group_id=v_reversal_group_id)<>2
    OR EXISTS(SELECT 1 FROM public.ledger WHERE entry_group_id=v_reversal_group_id
      AND reversal_of_entry_group_id IS DISTINCT FROM v_group_id)
    OR NOT EXISTS(SELECT 1 FROM public.ledger_reversal_claims
      WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
        AND original_entry_group_id=v_group_id AND reversal_entry_group_id=v_reversal_group_id)
    OR NOT EXISTS(SELECT 1 FROM public.audit_events WHERE event_name='inventory_adjustment_reversed'
      AND request_id='a1000000-0000-4000-8000-000000000005') THEN
   RAISE EXCEPTION 'Inventory adjustment reversal journal, claim or audit is incomplete';
 END IF;
 v_result:=public.rpc_reverse_inventory_adjustment(
   'a1000000-0000-4000-8000-000000000005','inventory-adjustment-reverse-0001',
   v_adjustment_id,'2026-11-05 12:00:00+00','Original physical count was entered incorrectly'
 );
 IF v_result->>'status'<>'DUPLICATE' THEN
   RAISE EXCEPTION 'Inventory adjustment reversal retry was not idempotent';
 END IF;

 -- Any downstream source activity blocks reversal even if current quantity happens to match.
 INSERT INTO public.products(id,company_id,sku,name,stock_qty,landing_cost)
 VALUES ('a1000000-0000-4000-8000-000000000006','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
         'ADJ-LATER-01','Downstream activity reversal test',5,10);
 v_result:=public.rpc_post_inventory_adjustment(
   'a1000000-0000-4000-8000-000000000006','inventory-adjustment-later-0001',
   'a1000000-0000-4000-8000-000000000006',1,'2026-11-06 12:00:00+00','Count correction'
 );
 v_adjustment_id:=(v_result->>'adjustment_id')::uuid;
 INSERT INTO public.transactions(id,company_id) VALUES
   ('a1000000-0000-4000-8000-000000000007','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa');
 -- now() is fixed at the enclosing DO transaction start; model a later committed source timestamp.
 UPDATE public.transactions SET created_at=clock_timestamp()+interval '1 second'
 WHERE id='a1000000-0000-4000-8000-000000000007';
 INSERT INTO public.transaction_items(transaction_id,product_id)
 VALUES ('a1000000-0000-4000-8000-000000000007','a1000000-0000-4000-8000-000000000006');
 IF NOT EXISTS (
   SELECT 1 FROM public.transaction_items ti JOIN public.transactions tr ON tr.id=ti.transaction_id
   JOIN public.inventory_adjustment_entries e ON e.id=v_adjustment_id
   WHERE ti.product_id='a1000000-0000-4000-8000-000000000006'
     AND tr.company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
     AND tr.created_at>e.created_at
 ) THEN
   RAISE EXCEPTION 'Downstream transaction fixture timestamp is not later than adjustment source';
 END IF;
 INSERT INTO public.audit_events(company_id,event_name,payload_json,created_at)
 VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','manual_stock_adjustment',
   jsonb_build_object('product_id','a1000000-0000-4000-8000-000000000006'),
   clock_timestamp()+interval '2 seconds');
 BEGIN
   PERFORM public.rpc_reverse_inventory_adjustment(
     'a1000000-0000-4000-8000-000000000008','inventory-adjustment-later-reverse-0001',
     v_adjustment_id,'2026-11-07 12:00:00+00','Must not reverse after sale'
   );
   RAISE EXCEPTION 'Inventory adjustment reversal unexpectedly passed downstream activity';
 EXCEPTION WHEN check_violation THEN NULL;
 END;
 IF (SELECT stock_qty FROM public.products WHERE id='a1000000-0000-4000-8000-000000000006')<>6
    OR (SELECT reversed_at FROM public.inventory_adjustment_entries WHERE id=v_adjustment_id) IS NOT NULL THEN
   RAISE EXCEPTION 'Blocked reversal modified stock or adjustment history';
 END IF;

 -- Period lock blocks new postings for the locked effective date.
 v_lock_id:=(public.rpc_lock_accounting_period('2026-11-08','2026-11-30','Inventory adjustment lock test')->>'lock_id')::uuid;
 BEGIN
   PERFORM public.rpc_post_inventory_adjustment(
     'a1000000-0000-4000-8000-000000000009','inventory-adjustment-locked-period-0001',
     v_product_id,1,'2026-11-10 12:00:00+00','Locked period attempt'
   );
   RAISE EXCEPTION 'Inventory adjustment unexpectedly posted in a locked accounting period';
 EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
 END;
 PERFORM public.rpc_unlock_accounting_period(v_lock_id,'Synthetic test cleanup');

 -- Cross-tenant products cannot be adjusted from the active company.
 INSERT INTO public.products(id,company_id,sku,name,stock_qty,landing_cost)
 VALUES ('b1000000-0000-4000-8000-000000000001','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
         'ADJ-TENANT-B','Tenant B adjustment test',5,10);
 BEGIN
   PERFORM public.rpc_post_inventory_adjustment(
     'a1000000-0000-4000-8000-000000000010','inventory-adjustment-tenant-b-0001',
     'b1000000-0000-4000-8000-000000000001',1,'2026-11-11 12:00:00+00','Cross tenant attempt'
   );
   RAISE EXCEPTION 'Cross-tenant inventory adjustment unexpectedly succeeded';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;
END
$inventory_adjustment$;


-- Adjustment history is visible only to same-company users with an inventory-related permission.
BEGIN;
SET LOCAL ROLE authenticated;
DO $inventory_adjustment_rls_allowed$
DECLARE v_visible integer;
BEGIN
 SELECT count(*) INTO v_visible FROM public.inventory_adjustment_entries;
 IF v_visible=0 THEN
   RAISE EXCEPTION 'Inventory permission holder cannot read same-company adjustment history';
 END IF;
END
$inventory_adjustment_rls_allowed$;
RESET ROLE;
COMMIT;

SELECT set_config('test.permissions','settings',false);
BEGIN;
SET LOCAL ROLE authenticated;
DO $inventory_adjustment_rls_denied$
DECLARE v_visible integer;
BEGIN
 SELECT count(*) INTO v_visible FROM public.inventory_adjustment_entries;
 IF v_visible<>0 THEN
   RAISE EXCEPTION 'User without inventory-related permission can read adjustment history';
 END IF;
END
$inventory_adjustment_rls_denied$;
RESET ROLE;
COMMIT;
SELECT set_config('test.permissions','products,inventory,grn,settings',false);
