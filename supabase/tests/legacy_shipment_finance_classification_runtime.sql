\set ON_ERROR_STOP on
\i supabase/tests/shipment_cost_fx_snapshot_fixture.sql
\i supabase/migrations/20261219180000_shipment_cost_payable_foundation.sql
\i supabase/migrations/20261219210000_multi_currency_fx_foundation.sql
\i supabase/migrations/20261219230000_fx_conversion_snapshot_engine.sql
\i supabase/migrations/20261219240000_shipment_cost_fx_snapshot_integration.sql
\i supabase/migrations/20261219250000_shipment_cost_approval_lifecycle.sql
\i supabase/migrations/20261221120000_shipment_cost_legacy_source_foundation.sql
\i supabase/migrations/20261221200000_legacy_shipment_finance_classification.sql
\i supabase/migrations/20261221210000_legacy_shipment_finance_queue_read_model.sql

DO $test$
DECLARE
 c1 uuid:='10000000-0000-4000-8000-000000000001';
 c2 uuid:='10000000-0000-4000-8000-000000000002';
 owner1 uuid:='20000000-0000-4000-8000-000000000001';
 fin1 uuid:='20000000-0000-4000-8000-000000000002';
 fin2 uuid:='20000000-0000-4000-8000-000000000003';
 owner2 uuid:='20000000-0000-4000-8000-000000000004';
 supplier1 uuid:='50000000-0000-4000-8000-000000000001';
 supplier2 uuid:='50000000-0000-4000-8000-000000000002';
 purchase1 uuid:='60000000-0000-4000-8000-000000000001';
 shipment1 uuid:='70000000-0000-4000-8000-000000000001';
 shipment2 uuid:='70000000-0000-4000-8000-000000000002';
 shipment3 uuid:='70000000-0000-4000-8000-000000000003';
 cost1 uuid:='80000000-0000-4000-8000-000000000001';
 cost2 uuid:='80000000-0000-4000-8000-000000000002';
 cost3 uuid:='80000000-0000-4000-8000-000000000003';
 rate_id uuid;
 result jsonb;
 replay jsonb;
 snapshot_id uuid;
 n integer;
 bad boolean;
BEGIN
 INSERT INTO public.companies(id,accounting_timezone) VALUES(c1,'Asia/Yangon'),(c2,'Asia/Yangon');
 INSERT INTO public.profiles(id,company_id,auth_user_id,role) VALUES
  (owner1,c1,owner1::text,'owner'),(fin1,c1,fin1::text,'finance'),
  (fin2,c1,fin2::text,'finance'),(owner2,c2,owner2::text,'owner');
 INSERT INTO public.contacts(id,company_id,contact_type,is_deleted,contact_name) VALUES
  (supplier1,c1,'supplier',false,'Supplier One'),
  (supplier2,c2,'supplier',false,'Supplier Two');
 INSERT INTO public.purchases(id,company_id,supplier_id,po_no) VALUES(purchase1,c1,supplier1,'PO-LEGACY-001');
 INSERT INTO public.shipments(id,company_id,ref_type,ref_id,status,total_charge,currency_code) VALUES
  (shipment1,c1,'purchase',purchase1,'delivered',100,'USD'),
  (shipment2,c1,'standalone',NULL,'delivered',50,'MMK'),
  (shipment3,c2,'standalone',NULL,'delivered',10,'MMK');
 INSERT INTO public.company_currency_settings(company_id,functional_currency_code,configured_by)
 VALUES(c1,'MMK',owner1),(c2,'MMK',owner2);

 INSERT INTO public.shipment_cost_lines(
  id,company_id,source_kind,legacy_shipment_id,trip_id,stage_id,cost_code,description,
  amount,currency_code,payee_contact_id,incurred_at,capitalization_class,approval_status,
  posting_status,created_by
 ) VALUES
  (cost1,c1,'legacy_shipment',shipment1,NULL,NULL,'freight','Legacy purchase freight',100,'USD',NULL,now(),'pending_policy','draft','unposted',owner1),
  (cost2,c1,'legacy_shipment',shipment2,NULL,NULL,'freight','Standalone delivery expense',50,'MMK',NULL,now(),'pending_policy','draft','unposted',owner1),
  (cost3,c2,'legacy_shipment',shipment3,NULL,NULL,'freight','Other tenant cost',10,'MMK',NULL,now(),'pending_policy','draft','unposted',owner2);

 INSERT INTO public.shipment_cost_events(company_id,cost_line_id,event_type,actor_profile_id,after_snapshot)
 VALUES
  (c1,cost1,'legacy_shipment_cost_captured',owner1,jsonb_build_object('shipment_id',shipment1)),
  (c1,cost2,'legacy_shipment_cost_captured',owner1,jsonb_build_object('shipment_id',shipment2)),
  (c2,cost3,'legacy_shipment_cost_captured',owner2,jsonb_build_object('shipment_id',shipment3));

 PERFORM set_config('test.company_id',c1::text,false);
 PERFORM set_config('test.permissions','finance,shipments',false);
 -- Functional currency settings are seeded above with their immutable owner actor.
 PERFORM set_config('test.user_id',fin1::text,false);
 result:=public.rpc_submit_fx_rate('USD',current_date,2100,'PG17 legacy shipment test','USD-MMK','legacy-fx-rate-01');
 rate_id:=(result->>'fx_rate_id')::uuid;
 PERFORM set_config('test.user_id',fin2::text,false);
 PERFORM public.rpc_review_fx_rate(rate_id,true,'Independent reviewer approval');

 PERFORM set_config('test.user_id',fin1::text,false);
 result:=public.rpc_configure_legacy_shipment_cost_v1(
  cost1,'capitalizable',supplier1,rate_id,'legacy-config-req-0001');
 IF (result->>'success')::boolean IS NOT TRUE
    OR (result->>'functional_amount')::numeric<>210000
    OR (result->>'capitalization_class')<>'capitalizable' THEN
  RAISE EXCEPTION 'Foreign-currency capitalizable configuration failed: %',result;
 END IF;
 snapshot_id:=(result->>'snapshot_id')::uuid;
 IF NOT EXISTS(
  SELECT 1 FROM public.shipment_cost_lines l
  JOIN public.fx_conversion_snapshots s ON s.company_id=l.company_id AND s.id=l.fx_conversion_snapshot_id
  WHERE l.id=cost1 AND l.payee_contact_id=supplier1
    AND l.capitalization_class='capitalizable'
    AND s.source_type='shipment_cost_line' AND s.source_id=l.id::text
    AND s.source_amount=l.amount AND s.source_currency_code='USD'
    AND s.functional_amount=210000 AND s.fx_rate_id=rate_id
    AND s.id=snapshot_id
 ) THEN RAISE EXCEPTION 'Legacy Shipment cost row is not bound to the exact FX snapshot'; END IF;

 replay:=public.rpc_configure_legacy_shipment_cost_v1(
  cost1,'capitalizable',supplier1,rate_id,'legacy-config-req-0001');
 IF (replay->>'idempotent_replay')::boolean IS NOT TRUE
    OR (replay->>'snapshot_id')::uuid IS DISTINCT FROM snapshot_id THEN
  RAISE EXCEPTION 'Idempotent configuration did not replay original result: %',replay;
 END IF;

 -- Configuration is not approval: require a separate submit and independent Finance review.
 -- It must remain unposted until a dedicated recognition RPC is invoked.
 PERFORM public.rpc_submit_shipment_cost_line_v1(cost1,'legacy-submit-capitalizable-0001');
 PERFORM set_config('test.user_id',fin2::text,false);
 PERFORM public.rpc_review_shipment_cost_line_v1(
  cost1,'approved',NULL,'legacy-review-capitalizable-0001');
 IF NOT EXISTS (
  SELECT 1 FROM public.shipment_cost_lines l
  WHERE l.id=cost1 AND l.capitalization_class='capitalizable'
    AND l.approval_status='approved' AND l.posting_status='unposted'
    AND l.submitted_by=fin1 AND l.reviewed_by=fin2
    AND l.submitted_by IS DISTINCT FROM l.reviewed_by
 ) THEN
  RAISE EXCEPTION 'Legacy capitalizable cost did not complete independent submit/review while remaining unposted';
 END IF;
 PERFORM set_config('test.user_id',fin1::text,false);
 bad:=false;
 BEGIN
  PERFORM public.rpc_configure_legacy_shipment_cost_v1(
   cost1,'operating_expense',supplier1,rate_id,'legacy-config-req-0001');
 EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true;
 END;
 IF NOT bad THEN RAISE EXCEPTION 'Changed payload reused Finance config idempotency key'; END IF;

 result:=public.rpc_configure_legacy_shipment_cost_v1(
  cost2,'operating_expense',supplier1,NULL,'legacy-config-req-0002');
 IF (result->>'functional_amount')::numeric<>50
    OR (result->>'functional_currency_code')<>'MMK' THEN
  RAISE EXCEPTION 'Same-currency identity snapshot configuration failed: %',result;
 END IF;

 bad:=false;
 BEGIN
  PERFORM public.rpc_configure_legacy_shipment_cost_v1(
   cost3,'operating_expense',supplier1,NULL,'legacy-config-req-0003');
 EXCEPTION WHEN SQLSTATE '55000' THEN bad:=true;
 END;
 IF NOT bad THEN RAISE EXCEPTION 'Cross-company Legacy Shipment/payee was accepted'; END IF;

 bad:=false;
 BEGIN
  PERFORM public.rpc_configure_legacy_shipment_cost_v1(
   cost1,'operating_expense',supplier1,rate_id,'legacy-config-req-0004');
 EXCEPTION WHEN SQLSTATE '55000' THEN bad:=true;
 END;
 IF NOT bad THEN RAISE EXCEPTION 'Configured source was allowed to be reclassified without reversal'; END IF;

 SELECT count(*) INTO n FROM public.shipment_cost_events
 WHERE company_id=c1 AND cost_line_id IN(cost1,cost2)
   AND event_type='legacy_shipment_finance_configured';
 IF n<>2 THEN RAISE EXCEPTION 'Expected exactly one immutable Finance configuration event per cost'; END IF;
 SELECT count(*) INTO n FROM public.legacy_shipment_finance_config_requests WHERE company_id=c1;
 IF n<>2 THEN RAISE EXCEPTION 'Finance configuration idempotency ledger count mismatch'; END IF;

 IF has_function_privilege('anon','public.rpc_configure_legacy_shipment_cost_v1(uuid,text,uuid,uuid,text)','EXECUTE')
    OR has_function_privilege('service_role','public.rpc_configure_legacy_shipment_cost_v1(uuid,text,uuid,uuid,text)','EXECUTE')
    OR NOT has_function_privilege('authenticated','public.rpc_configure_legacy_shipment_cost_v1(uuid,text,uuid,uuid,text)','EXECUTE')
    OR has_table_privilege('authenticated','public.legacy_shipment_finance_config_requests','SELECT')
    OR has_table_privilege('authenticated','public.shipment_cost_lines','UPDATE') THEN
  RAISE EXCEPTION 'Legacy Finance configuration RPC or table ACL is unsafe';
 END IF;
END
$test$;


-- Queue read model must expose only active-company Legacy Shipment sources and
-- must validate the immutable FX snapshot before presenting a configured state.
DO $queue$
DECLARE
 result jsonb;
 lookup_result jsonb;
 first_lookup jsonb;
 first_fx_last_id uuid;
 plan_line text;
 plan_text text;
 n integer;
 bad boolean;
BEGIN
 PERFORM set_config('test.company_id','10000000-0000-4000-8000-000000000001',false);
 PERFORM set_config('test.user_id','20000000-0000-4000-8000-000000000002',false);
 PERFORM set_config('test.permissions','finance',false);
 result:=public.rpc_legacy_shipment_finance_queue_v1(100,NULL,NULL);
 IF jsonb_array_length(result->'items')<>2
    OR result->>'functional_currency_code'<>'MMK'
    OR jsonb_array_length(result->'suppliers')<>0
    OR jsonb_array_length(result->'fx_rates')<>0 THEN
   RAISE EXCEPTION 'Finance Queue response did not keep page payload separate from supplier/FX metadata: %',result;
 END IF;
 lookup_result:=public.rpc_legacy_shipment_finance_suppliers_v1(NULL,50,NULL,NULL);
 IF jsonb_array_length(lookup_result->'items')<>1
    OR lookup_result->'items'->0->>'id'<>'50000000-0000-4000-8000-000000000001'
    OR (lookup_result->>'has_more')::boolean IS NOT FALSE THEN
   RAISE EXCEPTION 'Tenant-scoped bounded supplier lookup failed: %',lookup_result;
 END IF;
 lookup_result:=public.rpc_legacy_shipment_finance_fx_rates_v1('USD',(now() AT TIME ZONE 'Asia/Yangon')::date,50,NULL,NULL);
 IF jsonb_array_length(lookup_result->'items')<>1
    OR lookup_result->'items'->0->>'id' IS NULL
    OR lookup_result->'items'->0->>'source_currency_code'<>'USD'
    OR lookup_result->'items'->0->>'functional_currency_code'<>'MMK'
    OR (lookup_result->>'has_more')::boolean IS NOT FALSE THEN
   RAISE EXCEPTION 'Currency/date-specific approved FX lookup failed: %',lookup_result;
 END IF;
 -- Synthetic metadata scale fixtures: supplier and FX choices must be page-bounded.
 INSERT INTO public.contacts(id,company_id,contact_type,is_deleted,contact_name)
 SELECT gen_random_uuid(),'10000000-0000-4000-8000-000000000001','supplier',false,
   'Scale Supplier '||lpad(g::text,3,'0')
 FROM generate_series(1,1001) g;
 ANALYZE public.contacts;
 CREATE TEMP TABLE queue_supplier_explain(plan text) ON COMMIT DROP;
 FOR plan_line IN EXECUTE $explain$
   EXPLAIN (ANALYZE,BUFFERS)
   SELECT c.id,c.contact_name FROM public.contacts c
   WHERE c.company_id='10000000-0000-4000-8000-000000000001'
     AND lower(c.contact_type)='supplier' AND NOT coalesce(c.is_deleted,false)
     AND lower(c.contact_name) LIKE 'scale%'
   ORDER BY lower(c.contact_name),c.id LIMIT 51
 $explain$ LOOP
   INSERT INTO queue_supplier_explain(plan) VALUES(plan_line);
 END LOOP;
 SELECT string_agg(plan,E'\n') INTO plan_text FROM queue_supplier_explain;
 RAISE NOTICE 'Synthetic supplier lookup EXPLAIN (ANALYZE, BUFFERS): %',plan_text;
 IF plan_text NOT LIKE '%contacts_active_supplier_name_lookup_idx%' THEN
   RAISE EXCEPTION 'Supplier lookup did not use the measured active-supplier index: %',plan_text;
 END IF;
 lookup_result:=public.rpc_legacy_shipment_finance_suppliers_v1('Scale',50,NULL,NULL);
 first_lookup:=lookup_result;
 IF jsonb_array_length(lookup_result->'items')<>50
    OR (lookup_result->>'has_more')::boolean IS NOT TRUE
    OR lookup_result->'next_cursor' IS NULL THEN
   RAISE EXCEPTION 'Supplier lookup did not bound the first 50 synthetic options: %',lookup_result;
 END IF;
 lookup_result:=public.rpc_legacy_shipment_finance_suppliers_v1(
   'Scale',50,lookup_result->'next_cursor'->>'name',
   (lookup_result->'next_cursor'->>'id')::uuid
 );
 IF jsonb_array_length(lookup_result->'items')<>50
    OR (lookup_result->>'has_more')::boolean IS NOT TRUE
    OR lookup_result->'items'->0->>'id'=first_lookup->'items'->49->>'id' THEN
   RAISE EXCEPTION 'Supplier keyset continuation skipped or duplicated synthetic options: %',lookup_result;
 END IF;
 INSERT INTO public.fx_rates(
   company_id,source_currency_code,functional_currency_code,effective_date,rate,rate_source,
   status,submitted_by,reviewed_by,reviewed_at,review_reason,idempotency_key,request_hash
 )
 SELECT '10000000-0000-4000-8000-000000000001','USD','MMK',current_date-g,
   2100+g,'Synthetic scale fixture','approved',
   '20000000-0000-4000-8000-000000000002',
   '20000000-0000-4000-8000-000000000003',now(),'Synthetic pagination test',
   'scale-fx-rate-'||g,repeat('b',64)
 FROM generate_series(1,1001) g;
 ANALYZE public.fx_rates;
 TRUNCATE queue_supplier_explain;
 FOR plan_line IN EXECUTE $fx_explain$
   EXPLAIN (ANALYZE,BUFFERS)
   SELECT r.id,r.effective_date,r.rate FROM public.fx_rates r
   WHERE r.company_id='10000000-0000-4000-8000-000000000001'
     AND r.status='approved' AND r.source_currency_code='USD'
     AND r.functional_currency_code='MMK'
     AND r.effective_date<=(now() AT TIME ZONE 'Asia/Yangon')::date
   ORDER BY r.effective_date DESC,r.id DESC LIMIT 51
 $fx_explain$ LOOP
   INSERT INTO queue_supplier_explain(plan) VALUES(plan_line);
 END LOOP;
 SELECT string_agg(plan,E'\\n') INTO plan_text FROM queue_supplier_explain;
 RAISE NOTICE 'Synthetic FX lookup EXPLAIN (ANALYZE, BUFFERS): %',plan_text;
 IF plan_text NOT LIKE '%fx_rates_lookup_idx%' THEN
   RAISE EXCEPTION 'Approved FX lookup did not use the measured FX lookup index: %',plan_text;
 END IF;
 lookup_result:=public.rpc_legacy_shipment_finance_fx_rates_v1(
   'USD',(now() AT TIME ZONE 'Asia/Yangon')::date,50,NULL,NULL
 );
 IF jsonb_array_length(lookup_result->'items')<>50
    OR (lookup_result->>'has_more')::boolean IS NOT TRUE
    OR lookup_result->'next_cursor' IS NULL THEN
   RAISE EXCEPTION 'FX lookup did not bound the first 50 synthetic rates: %',lookup_result;
 END IF;
 first_fx_last_id:=(lookup_result->'items'->49->>'id')::uuid;
 lookup_result:=public.rpc_legacy_shipment_finance_fx_rates_v1(
   'USD',(now() AT TIME ZONE 'Asia/Yangon')::date,50,
   (lookup_result->'next_cursor'->>'effective_date')::date,
   (lookup_result->'next_cursor'->>'id')::uuid
 );
 IF jsonb_array_length(lookup_result->'items')<>50
    OR (lookup_result->>'has_more')::boolean IS NOT TRUE
    OR lookup_result->'items'->0->>'id' IS NULL
    OR (lookup_result->'items'->0->>'id')::uuid=first_fx_last_id THEN
   RAISE EXCEPTION 'FX keyset continuation skipped or duplicated synthetic rates: %',lookup_result;
 END IF;
 IF NOT EXISTS (
   SELECT 1 FROM jsonb_array_elements(result->'items') x
   WHERE x->>'cost_line_id'='80000000-0000-4000-8000-000000000001'
     AND x->>'integrity_status'='configured'
     AND x->>'transaction_date'=(now() AT TIME ZONE 'Asia/Yangon')::date::text
 ) THEN
   RAISE EXCEPTION 'Configured Legacy Shipment with matching immutable FX snapshot was not verified: %',result;
 END IF;
 IF NOT EXISTS (
   SELECT 1 FROM jsonb_array_elements(result->'items') x
   WHERE x->>'cost_line_id'='80000000-0000-4000-8000-000000000002'
     AND x->>'integrity_status'='configured'
 ) THEN
   RAISE EXCEPTION 'Same-currency identity snapshot was not verified by Finance Queue';
 END IF;
 result:=public.rpc_legacy_shipment_finance_queue_v1(1,NULL,NULL);
 IF jsonb_array_length(result->'items')<>1
    OR result->'items'->0->>'cost_line_id'<>'80000000-0000-4000-8000-000000000002'
    OR (result->>'has_more')::boolean IS NOT TRUE
    OR result->'next_cursor' IS NULL THEN
   RAISE EXCEPTION 'Finance Queue keyset first-page contract failed: %',result;
 END IF;
 PERFORM set_config('test.permissions','finance',false);
 -- Simulate a concurrent insert with a newer key after page one was read.
 -- It must not shift the existing cursor window; refresh page one to see it.
 INSERT INTO public.shipments(id,company_id,ref_type,ref_id,status,total_charge,currency_code)
 VALUES('70000000-0000-4000-8000-000000000004','10000000-0000-4000-8000-000000000001','standalone',NULL,'delivered',25,'MMK');
 INSERT INTO public.shipment_cost_lines(
  id,company_id,source_kind,legacy_shipment_id,trip_id,stage_id,cost_code,description,
  amount,currency_code,payee_contact_id,incurred_at,capitalization_class,approval_status,
  posting_status,created_by
 ) VALUES (
  '80000000-0000-4000-8000-000000000004','10000000-0000-4000-8000-000000000001',
  'legacy_shipment','70000000-0000-4000-8000-000000000004',NULL,NULL,'freight',
  'Concurrent insert after first page',25,'MMK',NULL,now(),'pending_policy','draft','unposted',
  '20000000-0000-4000-8000-000000000001'
 );
 INSERT INTO public.shipment_cost_events(company_id,cost_line_id,event_type,actor_profile_id,after_snapshot)
 VALUES('10000000-0000-4000-8000-000000000001','80000000-0000-4000-8000-000000000004',
   'legacy_shipment_cost_captured','20000000-0000-4000-8000-000000000001',
   jsonb_build_object('shipment_id','70000000-0000-4000-8000-000000000004'));
 result:=public.rpc_legacy_shipment_finance_queue_v1(
   1,(result->'next_cursor'->>'incurred_at')::timestamptz,
   (result->'next_cursor'->>'cost_line_id')::uuid
 );
 IF jsonb_array_length(result->'items')<>1
    OR result->'items'->0->>'cost_line_id'<>'80000000-0000-4000-8000-000000000001'
    OR (result->>'has_more')::boolean IS NOT FALSE
    OR jsonb_array_length(result->'suppliers')<>0
    OR jsonb_array_length(result->'fx_rates')<>0 THEN
   RAISE EXCEPTION 'Finance Queue keyset continuation / metadata suppression failed: %',result;
 END IF;
 result:=public.rpc_legacy_shipment_finance_queue_v1(1,NULL,NULL);
 IF result->'items'->0->>'cost_line_id'<>'80000000-0000-4000-8000-000000000004'
    OR (result->>'has_more')::boolean IS NOT TRUE THEN
   RAISE EXCEPTION 'Finance Queue first-page refresh did not expose the concurrent insert: %',result;
 END IF;
 -- Large synthetic source set to measure the keyset read path on PostgreSQL 17.
 INSERT INTO public.shipments(id,company_id,ref_type,ref_id,status,total_charge,currency_code)
 SELECT md5('legacy-queue-scale-shipment-'||g)::uuid,
   '10000000-0000-4000-8000-000000000001','standalone',NULL,'delivered',1,'MMK'
 FROM generate_series(1,5001) g;
 INSERT INTO public.shipment_cost_lines(
   id,company_id,source_kind,legacy_shipment_id,trip_id,stage_id,cost_code,
   description,amount,currency_code,incurred_at,capitalization_class,
   approval_status,posting_status,created_by
 )
 SELECT md5('legacy-queue-scale-cost-'||g)::uuid,
   '10000000-0000-4000-8000-000000000001','legacy_shipment',
   md5('legacy-queue-scale-shipment-'||g)::uuid,NULL,NULL,'freight',
   'Synthetic queue scale row '||g,1,'MMK',now()-g*interval '1 second',
   'pending_policy','draft','unposted','20000000-0000-4000-8000-000000000001'
 FROM generate_series(1,5001) g;
 INSERT INTO public.shipment_cost_events(
   company_id,cost_line_id,event_type,actor_profile_id,after_snapshot
 )
 SELECT '10000000-0000-4000-8000-000000000001',
   md5('legacy-queue-scale-cost-'||g)::uuid,
   'legacy_shipment_cost_captured',
   '20000000-0000-4000-8000-000000000001',
   jsonb_build_object('synthetic_scale_fixture',true)
 FROM generate_series(1,5001) g;
 ANALYZE public.shipment_cost_lines;
 ANALYZE public.shipment_cost_events;
 TRUNCATE queue_supplier_explain;
 FOR plan_line IN EXECUTE $queue_explain$
   EXPLAIN (ANALYZE,BUFFERS)
   SELECT l.id,l.incurred_at FROM public.shipment_cost_lines l
   WHERE l.company_id='10000000-0000-4000-8000-000000000001'
     AND l.source_kind='legacy_shipment' AND l.trip_id IS NULL AND l.stage_id IS NULL
     AND (l.incurred_at,l.id)<('infinity'::timestamptz,'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid)
   ORDER BY l.incurred_at DESC,l.id DESC LIMIT 251
 $queue_explain$ LOOP
   INSERT INTO queue_supplier_explain(plan) VALUES(plan_line);
 END LOOP;
 SELECT string_agg(plan,E'\\n') INTO plan_text FROM queue_supplier_explain;
 RAISE NOTICE 'Synthetic queue keyset EXPLAIN (ANALYZE, BUFFERS): %',plan_text;
 IF plan_text NOT LIKE '%shipment_cost_lines_legacy_finance_queue_idx%' THEN
   RAISE EXCEPTION 'Legacy Shipment keyset read did not use the measured queue index: %',plan_text;
 END IF;
 TRUNCATE queue_supplier_explain;
 FOR plan_line IN EXECUTE $event_explain$
   EXPLAIN (ANALYZE,BUFFERS)
   SELECT count(*)::integer,max(e.created_at),
     (array_agg(e.event_type ORDER BY e.created_at DESC,e.id DESC))[1],
     bool_or(e.event_type='legacy_shipment_finance_configured')
   FROM public.shipment_cost_events e
   WHERE e.company_id='10000000-0000-4000-8000-000000000001'
     AND e.cost_line_id=md5('legacy-queue-scale-cost-2500')::uuid
 $event_explain$ LOOP
   INSERT INTO queue_supplier_explain(plan) VALUES(plan_line);
 END LOOP;
 SELECT string_agg(plan,E'\\n') INTO plan_text FROM queue_supplier_explain;
 RAISE NOTICE 'Synthetic queue event aggregation EXPLAIN (ANALYZE, BUFFERS): %',plan_text;
 IF plan_text NOT LIKE '%shipment_cost_events_queue_lookup_idx%' THEN
   RAISE EXCEPTION 'Queue event aggregation did not use the measured event lookup index: %',plan_text;
 END IF;

 PERFORM set_config('test.company_id','10000000-0000-4000-8000-000000000002',false);
 PERFORM set_config('test.user_id','20000000-0000-4000-8000-000000000004',false);
 PERFORM set_config('test.permissions','finance',false);
 result:=public.rpc_legacy_shipment_finance_queue_v1(100,NULL,NULL);
 IF jsonb_array_length(result->'items')<>1
    OR result->'items'->0->>'cost_line_id'<>'80000000-0000-4000-8000-000000000003'
    OR result->'items'->0->>'integrity_status'<>'pending_configuration' THEN
   RAISE EXCEPTION 'Company B Finance Queue exposed wrong-company source: %',result;
 END IF;
 lookup_result:=public.rpc_legacy_shipment_finance_suppliers_v1(NULL,50,NULL,NULL);
 IF jsonb_array_length(lookup_result->'items')<>1
    OR lookup_result->'items'->0->>'id'<>'50000000-0000-4000-8000-000000000002' THEN
   RAISE EXCEPTION 'Company B supplier lookup leaked or missed tenant data: %',lookup_result;
 END IF;
 lookup_result:=public.rpc_legacy_shipment_finance_fx_rates_v1(
   'USD',(now() AT TIME ZONE 'Asia/Yangon')::date,50,NULL,NULL
 );
 IF jsonb_array_length(lookup_result->'items')<>0 THEN
   RAISE EXCEPTION 'Company B FX lookup leaked Company A approved rates: %',lookup_result;
 END IF;

 PERFORM set_config('test.company_id','10000000-0000-4000-8000-000000000001',false);
 PERFORM set_config('test.user_id','20000000-0000-4000-8000-000000000002',false);
 PERFORM set_config('test.permissions','shipments',false);
 bad:=false;
 BEGIN
   PERFORM public.rpc_legacy_shipment_finance_queue_v1(100,NULL,NULL);
 EXCEPTION WHEN SQLSTATE '42501' THEN bad:=true;
 END;
 IF NOT bad THEN RAISE EXCEPTION 'Non-Finance user was allowed to read Legacy Shipment Finance Queue'; END IF;
 bad:=false;
 BEGIN
   PERFORM public.rpc_legacy_shipment_finance_suppliers_v1(NULL,50,NULL,NULL);
 EXCEPTION WHEN SQLSTATE '42501' THEN bad:=true;
 END;
 IF NOT bad THEN RAISE EXCEPTION 'Non-Finance user was allowed to search suppliers for Finance Queue'; END IF;
 bad:=false;
 BEGIN
   PERFORM public.rpc_legacy_shipment_finance_fx_rates_v1(
     'USD',(now() AT TIME ZONE 'Asia/Yangon')::date,50,NULL,NULL
   );
 EXCEPTION WHEN SQLSTATE '42501' THEN bad:=true;
 END;
 IF NOT bad THEN RAISE EXCEPTION 'Non-Finance user was allowed to search approved FX rates for Finance Queue'; END IF;

 IF to_regclass('public.shipment_cost_lines_legacy_finance_queue_idx') IS NULL
    OR to_regclass('public.shipment_cost_events_queue_lookup_idx') IS NULL
    OR to_regclass('public.contacts_active_supplier_name_lookup_idx') IS NULL THEN
   RAISE EXCEPTION 'Legacy Finance Queue cursor/event/supplier lookup indexes are missing';
 END IF;

 IF has_function_privilege('anon','public.rpc_legacy_shipment_finance_queue_v1(integer,timestamptz,uuid)','EXECUTE')
    OR has_function_privilege('service_role','public.rpc_legacy_shipment_finance_queue_v1(integer,timestamptz,uuid)','EXECUTE')
    OR NOT has_function_privilege('authenticated','public.rpc_legacy_shipment_finance_queue_v1(integer,timestamptz,uuid)','EXECUTE') THEN
   RAISE EXCEPTION 'Legacy Shipment Finance Queue RPC ACL is unsafe';
 END IF;
 IF has_function_privilege('anon','public.rpc_legacy_shipment_finance_suppliers_v1(text,integer,text,uuid)','EXECUTE')
    OR has_function_privilege('service_role','public.rpc_legacy_shipment_finance_suppliers_v1(text,integer,text,uuid)','EXECUTE')
    OR NOT has_function_privilege('authenticated','public.rpc_legacy_shipment_finance_suppliers_v1(text,integer,text,uuid)','EXECUTE')
    OR has_function_privilege('anon','public.rpc_legacy_shipment_finance_fx_rates_v1(text,date,integer,date,uuid)','EXECUTE')
    OR has_function_privilege('service_role','public.rpc_legacy_shipment_finance_fx_rates_v1(text,date,integer,date,uuid)','EXECUTE')
    OR NOT has_function_privilege('authenticated','public.rpc_legacy_shipment_finance_fx_rates_v1(text,date,integer,date,uuid)','EXECUTE') THEN
   RAISE EXCEPTION 'Supplier / FX lookup RPC ACL is unsafe';
 END IF;
 -- The isolated finance fixture intentionally does not install the full GL/AP
 -- schema. Assert no payable side effect only when that table exists.
 IF to_regclass('public.shipment_cost_payables') IS NOT NULL THEN
   EXECUTE 'SELECT EXISTS(SELECT 1 FROM public.shipment_cost_payables)' INTO bad;
   IF bad THEN
     RAISE EXCEPTION 'Finance Queue configuration unexpectedly created an AP payable';
   END IF;
 END IF;
END
$queue$;

SET ROLE authenticated;
SELECT set_config('test.company_id','10000000-0000-4000-8000-000000000001',false);
SELECT set_config('test.user_id','20000000-0000-4000-8000-000000000002',false);
SELECT set_config('test.permissions','finance,shipments',false);
DO $tenant$
DECLARE n integer;
BEGIN
 SELECT count(*) INTO n FROM public.shipment_cost_lines WHERE source_kind='legacy_shipment';
 IF n<>5004 THEN RAISE EXCEPTION 'Finance tenant visibility expected 5004 Legacy Shipment costs including synthetic scale fixtures, got %',n; END IF;
 SELECT count(*) INTO n FROM public.fx_conversion_snapshots;
 IF n<>2 THEN RAISE EXCEPTION 'Finance tenant visibility expected 2 FX snapshots, got %',n; END IF;
END
$tenant$;
RESET ROLE;

SELECT 'Legacy Shipment Finance Classification PostgreSQL 17 runtime: PASS' AS result;
