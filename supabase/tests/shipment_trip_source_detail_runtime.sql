\set ON_ERROR_STOP on
\i supabase/migrations/20261220233000_shipment_trip_source_detail.sql

DO $trip_source_detail$
DECLARE
  v_company uuid;
  v_trip uuid;
  v_cost uuid;
  v_user uuid;
  v_other_company uuid := '99999999-9999-4999-8999-999999999998';
  v_other_user uuid := '99999999-9999-4999-8999-999999999997';
  v_distinct_profile uuid := '99999999-9999-4999-8999-999999999996';
  v_distinct_auth uuid := '99999999-9999-4999-8999-999999999995';
  v_inactive_profile uuid := '99999999-9999-4999-8999-999999999994';
  v_inactive_auth uuid := '99999999-9999-4999-8999-999999999993';
  v_deleted_profile uuid := '99999999-9999-4999-8999-999999999992';
  v_deleted_auth uuid := '99999999-9999-4999-8999-999999999991';
  v_result jsonb;
  v_failed boolean := false;
BEGIN
  SELECT l.company_id,l.trip_id,l.id,f.user_id
    INTO v_company,v_trip,v_cost,v_user
  FROM public.shipment_cost_ap_concurrency_fixture f
  JOIN public.shipment_cost_lines l
    ON l.company_id=f.company_id AND l.id=f.cost_line_id
  LIMIT 1;
  IF v_company IS NULL OR v_trip IS NULL OR v_user IS NULL THEN
    RAISE EXCEPTION 'Shipment Trip source-detail fixture is incomplete';
  END IF;

  INSERT INTO public.companies(id,accounting_timezone)
  VALUES(v_other_company,'Asia/Yangon');
  INSERT INTO public.profiles(id,company_id,auth_user_id,role)
  VALUES(v_other_user,v_other_company,v_other_user::text,'owner');

  -- Profile UUID and Auth UID are deliberately different: identity must bind via auth_user_id.
  INSERT INTO public.profiles(id,company_id,auth_user_id,role,is_active,is_deleted)
  VALUES
    (v_distinct_profile,v_company,v_distinct_auth::text,'finance',true,false),
    (v_inactive_profile,v_company,v_inactive_auth::text,'finance',false,false),
    (v_deleted_profile,v_company,v_deleted_auth::text,'finance',true,true);

  PERFORM set_config('test.company_id',v_company::text,false);
  PERFORM set_config('test.user_id',v_user::text,false);
  PERFORM set_config('test.permissions','shipments,ap,finance',false);
  v_result:=public.rpc_transport_trip_source_detail_v1(v_trip);
  IF v_result->'trip'->>'id'<>v_trip::text
     OR jsonb_typeof(v_result->'cargo')<>'array'
     OR jsonb_typeof(v_result->'stages')<>'array'
     OR jsonb_typeof(v_result->'trip_events')<>'array'
     OR jsonb_typeof(v_result->'cost_lines')<>'array'
     OR NOT EXISTS (
       SELECT 1 FROM jsonb_array_elements(v_result->'cost_lines') x
       WHERE x->>'id'=v_cost::text
     ) THEN
    RAISE EXCEPTION 'Trip source detail did not return expected tenant-scoped lineage';
  END IF;

  -- A valid profile whose UUID differs from auth.uid() must still authenticate correctly.
  PERFORM set_config('test.user_id',v_distinct_auth::text,false);
  v_result:=public.rpc_transport_trip_source_detail_v1(v_trip);
  IF v_result->'trip'->>'id'<>v_trip::text THEN
    RAISE EXCEPTION 'Distinct Auth UID/Profile UUID mapping was rejected';
  END IF;

  -- Inactive and deleted profiles must not use the RPC.
  PERFORM set_config('test.user_id',v_inactive_auth::text,false);
  v_failed:=false;
  BEGIN
    PERFORM public.rpc_transport_trip_source_detail_v1(v_trip);
  EXCEPTION WHEN insufficient_privilege THEN v_failed:=true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'Inactive profile accessed Trip source detail'; END IF;

  PERFORM set_config('test.user_id',v_deleted_auth::text,false);
  v_failed:=false;
  BEGIN
    PERFORM public.rpc_transport_trip_source_detail_v1(v_trip);
  EXCEPTION WHEN insufficient_privilege THEN v_failed:=true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'Deleted profile accessed Trip source detail'; END IF;

  PERFORM set_config('test.user_id',v_distinct_auth::text,false);

  -- AP-only users must not gain operational Trip/Cargo/Stage access through this RPC.
  PERFORM set_config('test.permissions','ap,finance',false);
  v_failed:=false;
  BEGIN
    PERFORM public.rpc_transport_trip_source_detail_v1(v_trip);
  EXCEPTION WHEN insufficient_privilege THEN
    v_failed:=true;
  END;
  IF NOT v_failed THEN
    RAISE EXCEPTION 'AP-only permission bypassed Shipment operational permission';
  END IF;

  -- Shipment-only users must not receive AP payable or settlement financial details.
  PERFORM set_config('test.permissions','shipments',false);
  v_failed:=false;
  BEGIN
    PERFORM public.rpc_transport_trip_source_detail_v1(v_trip);
  EXCEPTION WHEN insufficient_privilege THEN
    v_failed:=true;
  END;
  IF NOT v_failed THEN
    RAISE EXCEPTION 'Shipment-only permission bypassed AP financial permission';
  END IF;

  -- A valid user in another tenant must not read this Trip by guessing its UUID.
  PERFORM set_config('test.company_id',v_other_company::text,false);
  PERFORM set_config('test.user_id',v_other_user::text,false);
  PERFORM set_config('test.permissions','shipments,ap,finance',false);
  v_failed:=false;
  BEGIN
    PERFORM public.rpc_transport_trip_source_detail_v1(v_trip);
  EXCEPTION WHEN insufficient_privilege THEN
    v_failed:=true;
  END;
  IF NOT v_failed THEN
    RAISE EXCEPTION 'Cross-tenant Trip source detail was exposed';
  END IF;

  IF has_function_privilege('anon',
    'public.rpc_transport_trip_source_detail_v1(uuid)','EXECUTE') THEN
    RAISE EXCEPTION 'anon unexpectedly has Trip source detail RPC EXECUTE';
  END IF;
END
$trip_source_detail$;
