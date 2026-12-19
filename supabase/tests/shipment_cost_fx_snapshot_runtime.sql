\set ON_ERROR_STOP on
\i supabase/tests/shipment_cost_fx_snapshot_fixture.sql
\i supabase/migrations/20261219180000_shipment_cost_payable_foundation.sql
\i supabase/migrations/20261219210000_multi_currency_fx_foundation.sql
\i supabase/migrations/20261219230000_fx_conversion_snapshot_engine.sql
\i supabase/migrations/20261219240000_shipment_cost_fx_snapshot_integration.sql
DO $test$
DECLARE
 c1 uuid:='10000000-0000-4000-8000-000000000001'; c2 uuid:='10000000-0000-4000-8000-000000000002';
 owner1 uuid:='20000000-0000-4000-8000-000000000001'; fin1 uuid:='20000000-0000-4000-8000-000000000002';
 fin2 uuid:='20000000-0000-4000-8000-000000000003'; owner2 uuid:='20000000-0000-4000-8000-000000000004';
 trip1 uuid:='30000000-0000-4000-8000-000000000001'; trip2 uuid:='30000000-0000-4000-8000-000000000002';
 stage1 uuid:='40000000-0000-4000-8000-000000000001'; supplier1 uuid:='50000000-0000-4000-8000-000000000001';
 rate_id uuid; result jsonb; cost_id uuid; snapshot_id uuid; n integer; bad boolean;
BEGIN
 INSERT INTO public.companies(id,accounting_timezone) VALUES(c1,'Asia/Yangon'),(c2,'Asia/Yangon');
 INSERT INTO public.profiles(id,company_id,auth_user_id,role) VALUES
 (owner1,c1,owner1::text,'owner'),(fin1,c1,fin1::text,'finance'),(fin2,c1,fin2::text,'finance'),(owner2,c2,owner2::text,'owner');
 INSERT INTO public.contacts(id,company_id,contact_type,is_deleted) VALUES(supplier1,c1,'supplier',false);
 INSERT INTO public.transport_trips(id,company_id,trip_reference,created_by) VALUES(trip1,c1,'TRIP-1',owner1),(trip2,c2,'TRIP-2',owner2);
 INSERT INTO public.transport_stages(id,company_id,trip_id,stage_no,origin,destination,carrier_name_snapshot,created_by)
 VALUES(stage1,c1,trip1,1,'Origin','Destination','Carrier',owner1);
 PERFORM set_config('test.company_id',c1::text,false);
 PERFORM set_config('test.user_id',owner1::text,false);
 PERFORM set_config('test.permissions','finance,shipments',false);
 PERFORM public.rpc_owner_set_functional_currency('MMK');
 PERFORM set_config('test.user_id',fin1::text,false);
 result:=public.rpc_submit_fx_rate('USD',current_date,2100,'PG17 shipment test','USD-MMK','ship-fx-rate-01');
 rate_id:=(result->>'fx_rate_id')::uuid;
 PERFORM set_config('test.user_id',fin2::text,false);
 PERFORM public.rpc_review_fx_rate(rate_id,true,'Independent reviewer approval');
 PERFORM set_config('test.user_id',fin1::text,false);
 result:=public.rpc_create_shipment_cost_line_with_fx_v1(trip1,stage1,'freight','Ocean freight',10,'USD',supplier1,now(),'pending_policy',rate_id,'shipment-cost-req-0001');
 IF (result->>'idempotent_replay')::boolean IS NOT FALSE OR (result->>'functional_amount')::numeric<>21000 THEN RAISE EXCEPTION 'FX-bound Shipment Cost creation failed: %',result; END IF;
 cost_id:=(result->>'cost_line_id')::uuid; snapshot_id:=(result->>'snapshot_id')::uuid;
 IF NOT EXISTS(SELECT 1 FROM public.shipment_cost_lines l JOIN public.fx_conversion_snapshots s ON s.company_id=l.company_id AND s.id=l.fx_conversion_snapshot_id
  WHERE l.id=cost_id AND s.source_type='shipment_cost_line' AND s.source_id=l.id::text AND s.source_amount=l.amount
  AND s.source_currency_code=l.currency_code AND s.fx_rate_id=rate_id AND l.fx_rate_id=rate_id
  AND l.functional_amount=21000 AND s.id=snapshot_id)
 THEN RAISE EXCEPTION 'Shipment Cost row does not match immutable FX snapshot'; END IF;
 result:=public.rpc_create_shipment_cost_line_with_fx_v1(trip1,stage1,'freight','Ocean freight',10,'USD',supplier1,
  (SELECT incurred_at FROM public.shipment_cost_lines WHERE id=cost_id),'pending_policy',rate_id,'shipment-cost-req-0001');
 IF (result->>'cost_line_id')::uuid<>cost_id OR (result->>'snapshot_id')::uuid<>snapshot_id OR (result->>'idempotent_replay')::boolean IS NOT TRUE
 THEN RAISE EXCEPTION 'Idempotent retry did not replay original cost and snapshot'; END IF;
 SELECT count(*) INTO n FROM public.shipment_cost_lines WHERE company_id=c1;
 IF n<>1 THEN RAISE EXCEPTION 'Idempotent retry created duplicate cost line'; END IF;
 bad:=false;
 BEGIN PERFORM public.rpc_create_shipment_cost_line_with_fx_v1(trip1,stage1,'freight','Changed',11,'USD',supplier1,
  (SELECT incurred_at FROM public.shipment_cost_lines WHERE id=cost_id),'pending_policy',rate_id,'shipment-cost-req-0001');
 EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
 IF NOT bad THEN RAISE EXCEPTION 'Changed payload reused idempotency key'; END IF;
 result:=public.rpc_create_shipment_cost_line_with_fx_v1(trip1,NULL,'handling','Local handling',12.34,'MMK',supplier1,now(),'operating_expense',NULL,'shipment-cost-req-0002');
 IF (result->>'functional_amount')::numeric<>12.34 THEN RAISE EXCEPTION 'Same-currency identity snapshot failed'; END IF;
 bad:=false;
 BEGIN PERFORM public.rpc_create_shipment_cost_line_with_fx_v1(trip2,NULL,'freight','Foreign trip',1,'USD',supplier1,now(),'pending_policy',rate_id,'shipment-cost-req-0003');
 EXCEPTION WHEN insufficient_privilege THEN bad:=true; END;
 IF NOT bad THEN RAISE EXCEPTION 'Cross-tenant Trip was accepted'; END IF;
 bad:=false;
 BEGIN PERFORM public.rpc_create_shipment_cost_line_with_fx_v1(trip1,NULL,'freight','No rate',1,'USD',supplier1,now(),'pending_policy',NULL,'shipment-cost-req-0004');
 EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
 IF NOT bad THEN RAISE EXCEPTION 'Foreign currency cost accepted without exact FX rate'; END IF;
 SELECT count(*) INTO n FROM public.shipment_cost_lines WHERE company_id=c1;
 IF n<>2 THEN RAISE EXCEPTION 'Failed FX request left partial source row'; END IF;
 PERFORM set_config('test.permissions','shipments',false);
 bad:=false;
 BEGIN PERFORM public.rpc_create_shipment_cost_line_with_fx_v1(trip1,NULL,'freight','No finance permission',1,'MMK',supplier1,now(),'pending_policy',NULL,'shipment-cost-req-0005');
 EXCEPTION WHEN insufficient_privilege THEN bad:=true; END;
 IF NOT bad THEN RAISE EXCEPTION 'Creation succeeded without Finance permission'; END IF;
 PERFORM set_config('test.permissions','finance,shipments',false);
 bad:=false;
 BEGIN UPDATE public.shipment_cost_lines SET fx_conversion_snapshot_id=NULL WHERE id=cost_id;
 EXCEPTION WHEN SQLSTATE '55000' THEN bad:=true; END;
 IF NOT bad THEN RAISE EXCEPTION 'FX snapshot link was mutable'; END IF;
 IF has_function_privilege('anon','public.rpc_create_shipment_cost_line_with_fx_v1(uuid,uuid,text,text,numeric,text,uuid,timestamptz,text,uuid,text)','EXECUTE')
 OR has_function_privilege('service_role','public.rpc_create_shipment_cost_line_with_fx_v1(uuid,uuid,text,text,numeric,text,uuid,timestamptz,text,uuid,text)','EXECUTE')
 OR NOT has_function_privilege('authenticated','public.rpc_create_shipment_cost_line_with_fx_v1(uuid,uuid,text,text,numeric,text,uuid,timestamptz,text,uuid,text)','EXECUTE')
 OR has_table_privilege('authenticated','public.shipment_cost_lines','INSERT')
 OR has_table_privilege('authenticated','public.shipment_cost_lines','UPDATE')
 THEN RAISE EXCEPTION 'Shipment Cost FX RPC/direct table ACL unsafe'; END IF;
END $test$;
SET ROLE authenticated;
SELECT set_config('test.company_id','10000000-0000-4000-8000-000000000001',false);
SELECT set_config('test.user_id','20000000-0000-4000-8000-000000000002',false);
SELECT set_config('test.permissions','finance,shipments',false);
DO $tenant$
DECLARE n integer;
BEGIN
 SELECT count(*) INTO n FROM public.shipment_cost_lines;
 IF n<>2 THEN RAISE EXCEPTION 'Tenant shipment cost visibility expected 2, got %',n; END IF;
 SELECT count(*) INTO n FROM public.fx_conversion_snapshots;
 IF n<>2 THEN RAISE EXCEPTION 'Tenant FX snapshot visibility expected 2, got %',n; END IF;
END $tenant$;
RESET ROLE;
SELECT 'Shipment Cost FX Snapshot Integration PostgreSQL 17 runtime: PASS' AS result;
