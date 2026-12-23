\set ON_ERROR_STOP on
\i supabase/tests/shipment_cost_fx_snapshot_fixture.sql
\i supabase/migrations/20261219180000_shipment_cost_payable_foundation.sql
\i supabase/migrations/20261219210000_multi_currency_fx_foundation.sql
\i supabase/migrations/20261219230000_fx_conversion_snapshot_engine.sql
\i supabase/migrations/20261219240000_shipment_cost_fx_snapshot_integration.sql
\i supabase/migrations/20261219250000_shipment_cost_approval_lifecycle.sql

DO $seed$
DECLARE
 c uuid:='10000000-0000-4000-8000-000000000001';
 owner_id uuid:='20000000-0000-4000-8000-000000000001';
 creator_id uuid:='20000000-0000-4000-8000-000000000002';
 reviewer_id uuid:='20000000-0000-4000-8000-000000000003';
 supplier_id uuid:='50000000-0000-4000-8000-000000000001';
 trip_id uuid:='30000000-0000-4000-8000-000000000001';
BEGIN
 INSERT INTO public.companies(id,accounting_timezone) VALUES(c,'Asia/Yangon');
 INSERT INTO public.profiles(id,company_id,auth_user_id,role) VALUES
  (owner_id,c,owner_id::text,'owner'),(creator_id,c,creator_id::text,'finance'),
  (reviewer_id,c,reviewer_id::text,'finance');
 INSERT INTO public.contacts(id,company_id,contact_type,is_deleted)
 VALUES(supplier_id,c,'supplier',false);
 INSERT INTO public.transport_trips(id,company_id,trip_reference,created_by)
 VALUES(trip_id,c,'APPROVAL-TRIP',owner_id);
 PERFORM set_config('test.company_id',c::text,false);
 PERFORM set_config('test.user_id',owner_id::text,false);
 PERFORM set_config('test.permissions','finance,shipments',false);
 PERFORM public.rpc_owner_set_functional_currency('MMK');
END
$seed$;

-- Exercise the real Supabase identity mapping: auth.uid() differs from profiles.id.
UPDATE public.profiles SET auth_user_id=CASE id
 WHEN '20000000-0000-4000-8000-000000000001'::uuid THEN '21000000-0000-4000-8000-000000000001'
 WHEN '20000000-0000-4000-8000-000000000002'::uuid THEN '21000000-0000-4000-8000-000000000002'
 WHEN '20000000-0000-4000-8000-000000000003'::uuid THEN '21000000-0000-4000-8000-000000000003'
 ELSE auth_user_id END;

DO $lifecycle$
DECLARE
 creator_id uuid:='20000000-0000-4000-8000-000000000002';
 reviewer_id uuid:='20000000-0000-4000-8000-000000000003';
 supplier_id uuid:='50000000-0000-4000-8000-000000000001';
 trip_id uuid:='30000000-0000-4000-8000-000000000001';
 cost_approve uuid; cost_reject uuid; r jsonb; replay jsonb; failed boolean; n integer;
BEGIN
 PERFORM set_config('test.company_id','10000000-0000-4000-8000-000000000001',false);
 PERFORM set_config('test.user_id','21000000-0000-4000-8000-000000000002',false);
 PERFORM set_config('test.permissions','finance,shipments',false);

 r:=public.rpc_create_shipment_cost_line_with_fx_v1(
  trip_id,NULL,'freight','Approval lifecycle test',100,'MMK',supplier_id,now(),
  'capitalizable',NULL,'approval-cost-create-001');
 cost_approve:=(r->>'cost_line_id')::uuid;
 IF NOT EXISTS (
  SELECT 1 FROM public.shipment_cost_lines l
  JOIN public.fx_conversion_snapshots s
    ON s.company_id=l.company_id AND s.id=l.fx_conversion_snapshot_id
  WHERE l.id=cost_approve AND l.fx_rate_id IS NULL
    AND s.source_type='shipment_cost_line' AND s.source_id=l.id::text
    AND s.source_currency_code='MMK' AND s.functional_currency_code='MMK'
    AND s.fx_rate=1 AND s.fx_rate_id IS NULL
    AND s.source_amount=l.amount AND s.functional_amount=l.functional_amount
 ) THEN
  RAISE EXCEPTION 'Same-currency cost must have a valid immutable 1:1 snapshot without an FX rate row';
 END IF;
 r:=public.rpc_submit_shipment_cost_line_v1(cost_approve,'approval-submit-0001');
 IF r->>'approval_status'<>'submitted' THEN RAISE EXCEPTION 'Cost was not submitted'; END IF;
 replay:=public.rpc_submit_shipment_cost_line_v1(cost_approve,'approval-submit-0001');
 IF (replay->>'idempotent_replay')::boolean IS NOT TRUE THEN
  RAISE EXCEPTION 'Submit retry did not replay original response';
 END IF;

 failed:=false;
 BEGIN
  PERFORM public.rpc_review_shipment_cost_line_v1(cost_approve,'approved',NULL,'approval-self-review-01');
 EXCEPTION WHEN insufficient_privilege THEN failed:=true;
 END;
 IF NOT failed THEN RAISE EXCEPTION 'Creator was allowed to review own Shipment Cost'; END IF;

 PERFORM set_config('test.user_id','21000000-0000-4000-8000-000000000003',false);
 r:=public.rpc_review_shipment_cost_line_v1(cost_approve,'approved',NULL,'approval-review-0001');
 IF r->>'approval_status'<>'approved' THEN RAISE EXCEPTION 'Independent approval failed'; END IF;
 replay:=public.rpc_review_shipment_cost_line_v1(cost_approve,'approved',NULL,'approval-review-0001');
 IF (replay->>'idempotent_replay')::boolean IS NOT TRUE THEN
  RAISE EXCEPTION 'Review retry did not replay original response';
 END IF;

 PERFORM set_config('test.user_id','21000000-0000-4000-8000-000000000002',false);
 r:=public.rpc_create_shipment_cost_line_with_fx_v1(
  trip_id,NULL,'handling','Rejection lifecycle test',25,'MMK',supplier_id,now(),
  'operating_expense',NULL,'approval-cost-create-002');
 cost_reject:=(r->>'cost_line_id')::uuid;
 PERFORM public.rpc_submit_shipment_cost_line_v1(cost_reject,'approval-submit-0002');
 PERFORM set_config('test.user_id','21000000-0000-4000-8000-000000000003',false);
 r:=public.rpc_review_shipment_cost_line_v1(cost_reject,'rejected','Supplier invoice evidence is incomplete','approval-review-0002');
 IF r->>'approval_status'<>'rejected' THEN RAISE EXCEPTION 'Rejection transition failed'; END IF;

 SELECT count(*) INTO n FROM public.shipment_cost_events
 WHERE company_id='10000000-0000-4000-8000-000000000001'
   AND cost_line_id IN(cost_approve,cost_reject)
   AND event_type IN('submitted','approved','rejected');
 IF n<>4 THEN RAISE EXCEPTION 'Expected four immutable review events; found %',n; END IF;

 IF NOT EXISTS(SELECT 1 FROM public.shipment_cost_lines
   WHERE id=cost_approve AND approval_status='approved'
     AND submitted_by=creator_id AND reviewed_by=reviewer_id
     AND fx_conversion_snapshot_id IS NOT NULL)
 OR NOT EXISTS(SELECT 1 FROM public.shipment_cost_lines
   WHERE id=cost_reject AND approval_status='rejected'
     AND rejection_reason='Supplier invoice evidence is incomplete'
     AND reviewed_by=reviewer_id) THEN
  RAISE EXCEPTION 'Review metadata or terminal status was not persisted';
 END IF;

 failed:=false;
 BEGIN
  PERFORM public.rpc_review_shipment_cost_line_v1(cost_approve,'rejected','Changed after approval','approval-review-0001');
 EXCEPTION WHEN SQLSTATE '22023' THEN failed:=true;
 END;
 IF NOT failed THEN RAISE EXCEPTION 'Idempotency key accepted a changed review payload'; END IF;
END
$lifecycle$;

SET ROLE authenticated;
SELECT set_config('test.company_id','10000000-0000-4000-8000-000000000001',false);
SELECT set_config('test.user_id','21000000-0000-4000-8000-000000000003',false);
SELECT set_config('test.permissions','finance',false);
DO $finance_read$
DECLARE cost_count integer; event_count integer;
BEGIN
 SELECT count(*) INTO cost_count FROM public.shipment_cost_lines;
 SELECT count(*) INTO event_count FROM public.shipment_cost_events
 WHERE event_type IN('submitted','approved','rejected');
 IF cost_count<>2 OR event_count<>4 THEN
  RAISE EXCEPTION 'Finance-only reviewer must read same-company cost sources and review events';
 END IF;
END
$finance_read$;
-- Finance permission denial must fail before any review state is read or changed.
SELECT set_config('test.permissions','shipments',false);
DO $finance_denial$
DECLARE failed boolean:=false;
BEGIN
 BEGIN
  PERFORM public.rpc_review_shipment_cost_line_v1(
   '00000000-0000-4000-8000-000000000001','approved',NULL,'finance-denial-0001');
 EXCEPTION WHEN insufficient_privilege THEN failed:=true;
 END;
 IF NOT failed THEN RAISE EXCEPTION 'Non-Finance Shipment user reached the approval RPC'; END IF;
END
$finance_denial$;

-- A Finance user mapped only to Company A cannot act in Company B.
SELECT set_config('test.company_id','10000000-0000-4000-8000-000000000099',false);
SELECT set_config('test.permissions','finance,shipments',false);
DO $tenant_denial$
DECLARE failed boolean:=false;
BEGIN
 BEGIN
  PERFORM public.rpc_review_shipment_cost_line_v1(
   '00000000-0000-4000-8000-000000000001','approved',NULL,'tenant-denial-0001');
 EXCEPTION WHEN insufficient_privilege THEN failed:=true;
 END;
 IF NOT failed THEN RAISE EXCEPTION 'Company A profile crossed into Company B approval scope'; END IF;
END
$tenant_denial$;

SELECT set_config('test.company_id','10000000-0000-4000-8000-000000000001',false);
SELECT set_config('test.permissions','finance,shipments',false);
DO $acl$
DECLARE failed boolean:=false;
BEGIN
 IF has_table_privilege('authenticated','public.shipment_cost_lines','UPDATE')
    OR has_table_privilege('authenticated','public.shipment_cost_lines','DELETE')
    OR has_function_privilege('anon',to_regprocedure('public.rpc_submit_shipment_cost_line_v1(uuid,text)'),'EXECUTE')
    OR has_function_privilege('service_role',to_regprocedure('public.rpc_review_shipment_cost_line_v1(uuid,text,text,text)'),'EXECUTE')
    OR NOT has_function_privilege('authenticated',to_regprocedure('public.rpc_submit_shipment_cost_line_v1(uuid,text)'),'EXECUTE')
    OR NOT has_function_privilege('authenticated',to_regprocedure('public.rpc_review_shipment_cost_line_v1(uuid,text,text,text)'),'EXECUTE') THEN
  RAISE EXCEPTION 'Shipment Cost approval ACL is unsafe';
 END IF;
 BEGIN
  UPDATE public.shipment_cost_lines SET approval_status='draft'
  WHERE id=(SELECT id FROM public.shipment_cost_lines WHERE approval_status='approved' LIMIT 1);
 EXCEPTION WHEN insufficient_privilege THEN failed:=true;
 END;
 IF NOT failed THEN RAISE EXCEPTION 'Authenticated direct Shipment Cost update was allowed'; END IF;
END
$acl$;
RESET ROLE;

SELECT 'Shipment Cost Approval Lifecycle PostgreSQL 17 Runtime: PASS' AS result;
