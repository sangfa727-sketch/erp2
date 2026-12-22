\set ON_ERROR_STOP on
\i supabase/tests/shipment_cost_foundation_fixture.sql
CREATE SCHEMA IF NOT EXISTS auth;
ALTER TABLE public.products ADD COLUMN IF NOT EXISTS name text NOT NULL DEFAULT 'Product';
CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE
AS $fn$ SELECT nullif(current_setting('test.user_id',true),'')::uuid $fn$;
\i supabase/migrations/20261219180000_shipment_cost_payable_foundation.sql
\i supabase/migrations/20261219200000_shipment_operational_rpc_lifecycle.sql

-- Test-only privileged helper to construct a legacy-invalid state that normal
-- authenticated callers cannot create. It is isolated to this disposable DB
-- fixture and exposes only a fixed status update by stage ID.
CREATE OR REPLACE FUNCTION public.test_force_transport_stage_status(p_stage_id uuid,p_status text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,public
AS $test$
BEGIN
  IF p_status NOT IN ('planned','cancelled') THEN
    RAISE EXCEPTION 'Unsupported test stage status';
  END IF;
  UPDATE public.transport_stages
  SET status=p_status
  WHERE id=p_stage_id
    AND company_id='11000000-0000-4000-8000-000000000001';
  IF NOT FOUND THEN RAISE EXCEPTION 'Test Stage not found'; END IF;
END
$test$;
REVOKE ALL ON FUNCTION public.test_force_transport_stage_status(uuid,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.test_force_transport_stage_status(uuid,text) TO authenticated;

DO $seed$
DECLARE
  c1 uuid:='11000000-0000-4000-8000-000000000001';
  c2 uuid:='11000000-0000-4000-8000-000000000002';
  u1 uuid:='22000000-0000-4000-8000-000000000001';
  u2 uuid:='22000000-0000-4000-8000-000000000002';
  s1 uuid:='33000000-0000-4000-8000-000000000001';
  s2 uuid:='33000000-0000-4000-8000-000000000002';
  p1 uuid:='44000000-0000-4000-8000-000000000001';
  p2 uuid:='44000000-0000-4000-8000-000000000002';
  pr1 uuid:='55000000-0000-4000-8000-000000000001';
  pr2 uuid:='55000000-0000-4000-8000-000000000002';
  li1 uuid:='66000000-0000-4000-8000-000000000001';
  li2 uuid:='66000000-0000-4000-8000-000000000002';
BEGIN
  INSERT INTO public.companies VALUES(c1),(c2);
  INSERT INTO public.profiles VALUES(u1,c1),(u2,c2);
  INSERT INTO public.contacts(id,company_id,contact_type,is_deleted,contact_name) VALUES
    (s1,c1,'supplier',false,'Supplier One'),(s2,c2,'supplier',false,'Supplier Two');
  INSERT INTO public.purchases(id,company_id,supplier_id,po_no) VALUES
    (p1,c1,s1,'PO-OPS-001'),(p2,c2,s2,'PO-OPS-002');
  INSERT INTO public.products VALUES(pr1,c1,'box',false),(pr2,c2,'box',false);
  INSERT INTO public.purchase_items VALUES(li1,p1,pr1,20),(li2,p2,pr2,20);
END
$seed$;

SET ROLE authenticated;
SELECT set_config('test.company_id','11000000-0000-4000-8000-000000000001',false);
SELECT set_config('test.user_id','22000000-0000-4000-8000-000000000001',false);
SELECT set_config('test.permissions','shipments',false);

DO $lifecycle$
DECLARE
  trip_id uuid;
  cargo_id uuid;
  precision_trip_id uuid;
  precision_cargo_id uuid;
  precision_stage_id uuid;
  stage1_id uuid;
  stage2_id uuid;
  stage_cargo1_id uuid;
  stage_cargo2_id uuid;
  r jsonb;
  replay jsonb;
  failed boolean;
  n integer;
BEGIN
  r:=public.rpc_create_transport_trip_v1('TRIP-RPC-001',NULL, 'two-stage test','trip-create-0001');
  trip_id:=(r->>'trip_id')::uuid;
  PERFORM set_config('test.created_trip_id',trip_id::text,false);
  replay:=public.rpc_create_transport_trip_v1('TRIP-RPC-001',NULL, 'two-stage test','trip-create-0001');
  IF (replay->>'trip_id')::uuid<>trip_id OR (replay->>'idempotent_replay')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 'Trip create retry did not return the original result';
  END IF;

  failed:=false;
  BEGIN
    PERFORM public.rpc_create_transport_trip_v1('DIFFERENT-REF',now(),'two-stage test','trip-create-0001');
  EXCEPTION WHEN SQLSTATE '22023' THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Reused idempotency key with a different payload was accepted'; END IF;

  failed:=false;
  BEGIN
    PERFORM public.rpc_add_trip_cargo_v1(trip_id,
      '44000000-0000-4000-8000-000000000001',
      '66000000-0000-4000-8000-000000000001',1.0000001,'cargo-add-too-precise');
  EXCEPTION WHEN SQLSTATE '22023' THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Trip Cargo accepted precision beyond six decimal places'; END IF;

  r:=public.rpc_add_trip_cargo_v1(trip_id,
    '44000000-0000-4000-8000-000000000001',
    '66000000-0000-4000-8000-000000000001',10,'cargo-add-0001');
  cargo_id:=(r->>'trip_cargo_id')::uuid;

  -- Six fractional digits are supported and must not be rounded or rejected
  -- by either planned-quantity RPC.
  r:=public.rpc_create_transport_trip_v1('TRIP-RPC-PRECISION',NULL,NULL,'trip-precision-create');
  precision_trip_id:=(r->>'trip_id')::uuid;
  replay:=public.rpc_add_trip_cargo_v1(precision_trip_id,
    '44000000-0000-4000-8000-000000000001',
    '66000000-0000-4000-8000-000000000001',1,'cargo-precision-valid');
  precision_cargo_id:=(replay->>'trip_cargo_id')::uuid;
  IF (replay->>'planned_qty')::numeric<>1 THEN
    RAISE EXCEPTION 'Trip Cargo quantity was not preserved exactly';
  END IF;
  -- Independently prove the Trip Cargo RPC accepts exactly six decimal places.
  r:=public.rpc_create_transport_trip_v1('TRIP-RPC-PRECISION-6DP',NULL,NULL,'trip-precision-6dp-create');
  DECLARE
    exact_trip_id uuid;
    exact_cargo jsonb;
  BEGIN
    exact_trip_id:=(r->>'trip_id')::uuid;
    exact_cargo:=public.rpc_add_trip_cargo_v1(exact_trip_id,
      '44000000-0000-4000-8000-000000000001',
      '66000000-0000-4000-8000-000000000001',0.123456,'cargo-precision-6dp-valid');
    IF (exact_cargo->>'planned_qty')::numeric<>0.123456 THEN
      RAISE EXCEPTION 'Six-decimal Trip Cargo quantity was not preserved exactly';
    END IF;
  END;
  r:=public.rpc_add_transport_stage_v1(precision_trip_id,1,'Precision Origin','Precision Destination',
    'Precision Carrier',NULL,NULL,NULL,NULL,'stage-precision-add');
  precision_stage_id:=(r->>'stage_id')::uuid;
  failed:=false;
  BEGIN
    PERFORM public.rpc_add_stage_cargo_v1(precision_stage_id,precision_cargo_id,0.1234567,'stage-cargo-precision-invalid');
  EXCEPTION WHEN SQLSTATE '22023' THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Stage Cargo accepted precision beyond six decimal places'; END IF;
  r:=public.rpc_add_stage_cargo_v1(precision_stage_id,precision_cargo_id,0.123456,'stage-cargo-precision-valid');
  IF (r->>'planned_qty')::numeric<>0.123456 THEN
    RAISE EXCEPTION 'Six-decimal Stage Cargo quantity was not preserved exactly';
  END IF;

  r:=public.rpc_add_transport_stage_v1(trip_id,1,'Warehouse A','Hub B','Carrier One',
    NULL,NULL,NULL,now(),'stage-add-0001');
  stage1_id:=(r->>'stage_id')::uuid;
  r:=public.rpc_add_transport_stage_v1(trip_id,2,'Hub B','Warehouse C','Carrier Two',
    NULL,NULL,NULL,now(),'stage-add-0002');
  stage2_id:=(r->>'stage_id')::uuid;

  r:=public.rpc_add_stage_cargo_v1(stage1_id,cargo_id,10,'stage-cargo-0001');
  stage_cargo1_id:=(r->>'stage_cargo_id')::uuid;

  r:=public.rpc_transition_transport_trip_v1(trip_id,'planned',NULL,'trip-plan-0001');
  IF r->>'status'<>'planned' THEN RAISE EXCEPTION 'Trip did not enter Planned'; END IF;

  failed:=false;
  BEGIN
    PERFORM public.rpc_add_stage_cargo_v1(stage2_id,cargo_id,10,'stage2-before-handoff');
  EXCEPTION WHEN SQLSTATE '22023' THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Later Stage Cargo was accepted before prior-stage unloading'; END IF;

  failed:=false;
  BEGIN
    PERFORM public.rpc_record_stage_cargo_movement_v1(stage_cargo1_id,'dispatched',0.0000001,'move-too-precise');
  EXCEPTION WHEN SQLSTATE '22023' THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Movement accepted precision beyond six decimal places'; END IF;

  r:=public.rpc_record_stage_cargo_movement_v1(stage_cargo1_id,'dispatched',10,'move-dispatch-01');
  IF (r->>'dispatched_qty')::numeric<>10 THEN RAISE EXCEPTION 'Dispatch quantity not recorded'; END IF;

  -- In-transit future-leg cancellation would strand this Trip: replacement
  -- Stages can only be appended to Draft Trips and the Trip cannot be cancelled
  -- after movement. The RPC must reject that transition.
  failed:=false;
  BEGIN
    PERFORM public.rpc_transition_transport_stage_v1(stage2_id,'cancelled',
      'attempted cancellation during transit','stage-cancel-in-transit');
  EXCEPTION WHEN SQLSTATE '22023' THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'In-transit future Stage cancellation was accepted'; END IF;
  replay:=public.rpc_record_stage_cargo_movement_v1(stage_cargo1_id,'dispatched',10,'move-dispatch-01');
  IF (replay->>'dispatched_qty')::numeric<>10 OR (replay->>'idempotent_replay')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 'Duplicate dispatch request changed quantity';
  END IF;

  failed:=false;
  BEGIN
    PERFORM public.rpc_record_stage_cargo_movement_v1(stage_cargo1_id,'received',11,'move-receive-over');
  EXCEPTION WHEN SQLSTATE '22023' THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Receiving more than dispatched was accepted'; END IF;

  PERFORM public.rpc_record_stage_cargo_movement_v1(stage_cargo1_id,'received',10,'move-receive-01');
  PERFORM public.rpc_record_stage_cargo_movement_v1(stage_cargo1_id,'unloaded',6,'move-unload-01');

  -- Finish the partial unloading on Stage 1 before handing the full cargo
  -- quantity to Stage 2. This also proves movement is cumulative and bounded.
  PERFORM public.rpc_record_stage_cargo_movement_v1(stage_cargo1_id,'unloaded',4,'move-unload-02');

  -- Simulate the legacy-invalid state where the final planned Stage was
  -- cancelled after Stage 1 delivery. Completion must still fail because the
  -- final Trip Stage (not merely the last Stage Cargo row) was not reached.
  PERFORM public.test_force_transport_stage_status(stage2_id,'cancelled');
  failed:=false;
  BEGIN
    PERFORM public.rpc_transition_transport_trip_v1(trip_id,'completed',NULL,'trip-complete-cancelled-final');
  EXCEPTION WHEN SQLSTATE '22023' THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Trip completed although its final Stage was cancelled and unreached'; END IF;
  PERFORM public.test_force_transport_stage_status(stage2_id,'planned');

  -- A later Stage may only receive the full quantity verified as unloaded
  -- from the immediately preceding Stage, and can be populated while the
  -- overall Trip is already in transit.
  failed:=false;
  BEGIN
    PERFORM public.rpc_add_stage_cargo_v1(stage2_id,cargo_id,11,'stage2-over-carry');
  EXCEPTION WHEN SQLSTATE '22023' THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Later Stage Cargo exceeded verified prior-stage unload quantity'; END IF;
  r:=public.rpc_add_stage_cargo_v1(stage2_id,cargo_id,10,'stage-cargo-0002');
  stage_cargo2_id:=(r->>'stage_cargo_id')::uuid;
  PERFORM public.rpc_record_stage_cargo_movement_v1(stage_cargo2_id,'dispatched',10,'move-dispatch-02');
  PERFORM public.rpc_record_stage_cargo_movement_v1(stage_cargo2_id,'received',10,'move-receive-02');
  PERFORM public.rpc_record_stage_cargo_movement_v1(stage_cargo2_id,'unloaded',10,'move-unload-03');

  SELECT count(*) INTO n FROM public.transport_trip_events e
  WHERE e.trip_id=(SELECT t.id FROM public.transport_trips t WHERE t.trip_reference='TRIP-RPC-001')
    AND e.company_id='11000000-0000-4000-8000-000000000001';
  IF n<10 THEN RAISE EXCEPTION 'Expected append-only operational audit events, found %',n; END IF;

  r:=public.rpc_transition_transport_trip_v1(trip_id,'completed',NULL,'trip-complete-01');
  IF r->>'status'<>'completed' THEN RAISE EXCEPTION 'Trip did not complete after all stages were delivered'; END IF;

  failed:=false;
  BEGIN
    PERFORM public.rpc_record_stage_cargo_movement_v1(stage_cargo1_id,'unloaded',1,'move-after-complete');
  EXCEPTION WHEN SQLSTATE '22023' THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Movement after Trip completion was accepted'; END IF;

  -- Cancellation is reasoned and audited. A cancelled Stage cannot be planned,
  -- and a Trip can be cancelled only before physical movement begins.
  r:=public.rpc_create_transport_trip_v1('TRIP-RPC-CANCEL',NULL,NULL,'trip-cancel-create');
  trip_id:=(r->>'trip_id')::uuid;
  r:=public.rpc_add_trip_cargo_v1(trip_id,
    '44000000-0000-4000-8000-000000000001',
    '66000000-0000-4000-8000-000000000001',5,'cargo-cancel-add');
  cargo_id:=(r->>'trip_cargo_id')::uuid;
  r:=public.rpc_add_transport_stage_v1(trip_id,1,'Warehouse A','Hub B','Carrier One',
    NULL,NULL,NULL,NULL,'stage-cancel-add');
  stage1_id:=(r->>'stage_id')::uuid;
  PERFORM public.rpc_add_stage_cargo_v1(stage1_id,cargo_id,5,'stage-cargo-cancel-add');
  PERFORM public.rpc_transition_transport_stage_v1(stage1_id,'cancelled',
    'route cancelled before dispatch','stage-cancel-0001');
  failed:=false;
  BEGIN
    PERFORM public.rpc_transition_transport_trip_v1(trip_id,'planned',NULL,'trip-plan-cancelled-stage');
  EXCEPTION WHEN SQLSTATE '22023' THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Trip with a cancelled Stage was allowed to enter Planned'; END IF;
  r:=public.rpc_transition_transport_trip_v1(trip_id,'cancelled',
    'trip cancelled before movement','trip-cancel-final');
  IF r->>'status'<>'cancelled' THEN RAISE EXCEPTION 'Trip cancellation did not complete'; END IF;
END
$lifecycle$;

-- Tenant boundary: the same RPC cannot address another company's Trip.
SELECT set_config('test.company_id','11000000-0000-4000-8000-000000000002',false);
SELECT set_config('test.user_id','22000000-0000-4000-8000-000000000002',false);
DO $tenant$
DECLARE failed boolean:=false;
BEGIN
  BEGIN
    PERFORM public.rpc_transition_transport_trip_v1(
      nullif(current_setting('test.created_trip_id',true),'')::uuid,
      'cancelled','wrong tenant','tenant-trip-0001'
    );
  EXCEPTION WHEN insufficient_privilege THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Cross-tenant Trip access was not rejected'; END IF;
END
$tenant$;

-- Permission boundary.
SELECT set_config('test.permissions','ap',false);
DO $permission$
DECLARE failed boolean:=false;
BEGIN
  BEGIN
    PERFORM public.rpc_create_transport_trip_v1('NO-PERMISSION',NULL,NULL,'no-permission-01');
  EXCEPTION WHEN insufficient_privilege THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'AP-only user invoked Shipment operational RPC'; END IF;
END
$permission$;

RESET ROLE;
DO $privileges$
BEGIN
  IF has_table_privilege('authenticated','public.transport_trips','INSERT')
     OR has_table_privilege('authenticated','public.trip_cargo','UPDATE')
     OR has_table_privilege('authenticated','public.transport_stages','DELETE')
     OR has_table_privilege('authenticated','public.transport_trip_events','INSERT')
     OR has_table_privilege('authenticated','public.transport_trip_requests','SELECT')
     OR has_table_privilege('authenticated','public.transport_trip_requests','INSERT')
     OR has_table_privilege('authenticated','public.transport_trip_requests','UPDATE')
     OR has_table_privilege('authenticated','public.transport_trip_requests','DELETE') THEN
    RAISE EXCEPTION 'Authenticated direct access to idempotency request table unexpectedly granted';
  END IF;
  IF has_function_privilege('anon','public.rpc_create_transport_trip_v1(text,timestamp with time zone,text,text)','EXECUTE')
     OR has_function_privilege('service_role','public.rpc_create_transport_trip_v1(text,timestamp with time zone,text,text)','EXECUTE') THEN
    RAISE EXCEPTION 'Unauthenticated or service role can execute the operational Trip RPC';
  END IF;
END
$privileges$;

SELECT 'shipment operational RPC lifecycle runtime: PASS' AS result;
