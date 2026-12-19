\set ON_ERROR_STOP on

-- Runs after shipment_cost_ap_payable_lifecycle_runtime.sql and its two-session
-- idempotency check have populated the isolated PostgreSQL 17 database.
\i supabase/migrations/20261220210000_shipment_cost_ap_reconciliation_read_model.sql

DO $ap_shipment_read_model$
DECLARE
  v_company uuid;
  v_user uuid;
  v_data jsonb;
  v_row jsonb;
  v_failed boolean := false;
BEGIN
  SELECT company_id,user_id INTO v_company,v_user
  FROM public.shipment_cost_ap_concurrency_fixture
  LIMIT 1;
  IF v_company IS NULL OR v_user IS NULL THEN
    RAISE EXCEPTION 'AP shipment read model fixture is missing';
  END IF;

  PERFORM set_config('test.company_id',v_company::text,false);
  PERFORM set_config('test.user_id',v_user::text,false);
  PERFORM set_config('test.permissions','finance,ap',false);

  v_data:=public.rpc_ap_shipment_cost_payables_v1(1,0);
  IF jsonb_array_length(v_data->'payables')<>1
     OR (v_data->>'has_more')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 'Shipment AP read model pagination first page failed';
  END IF;

  v_data:=public.rpc_ap_shipment_cost_payables_v1(1000,0);
  IF jsonb_array_length(v_data->'payables')<>2
     OR (v_data->>'has_more')::boolean IS NOT FALSE THEN
    RAISE EXCEPTION 'Shipment AP read model must return the two recognized obligations';
  END IF;

  SELECT value INTO v_row
  FROM jsonb_array_elements(v_data->'payables') value
  WHERE (value->>'recognized_amount')::numeric=100;
  IF v_row IS NULL
     OR v_row->>'source_status'<>'verified'
     OR (v_row->>'paid_to_date')::numeric<>100
     OR (v_row->>'outstanding_amount')::numeric<>0
     OR (v_row->>'settlement_count')::integer<>2
     OR (v_row->>'payment_enabled')::boolean IS NOT FALSE
     OR jsonb_array_length(v_row->'settlements')<>2 THEN
    RAISE EXCEPTION 'Fully settled Shipment Cost payable did not reconcile to verified settlement journals';
  END IF;

  SELECT value INTO v_row
  FROM jsonb_array_elements(v_data->'payables') value
  WHERE (value->>'recognized_amount')::numeric=55;
  IF v_row IS NULL
     OR v_row->>'source_status'<>'verified'
     OR (v_row->>'paid_to_date')::numeric<>0
     OR (v_row->>'outstanding_amount')::numeric<>55
     OR (v_row->>'trip_reference')<>'AP-LIFECYCLE-TRIP'
     OR (v_row->>'payee_name')<>'Carrier One'
     OR (v_row->>'payment_enabled')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 'Open Shipment Cost payable source lineage or outstanding balance is incorrect';
  END IF;

  -- A different company must receive an empty result, never another tenant's rows.
  PERFORM set_config('test.company_id','10000000-0000-4000-8000-000000000002',false);
  v_data:=public.rpc_ap_shipment_cost_payables_v1();
  IF jsonb_array_length(v_data->'payables')<>0 THEN
    RAISE EXCEPTION 'Cross-tenant Shipment Cost AP read model leaked rows';
  END IF;

  -- AP permission is mandatory; Finance-only access must not read the AP worklist.
  PERFORM set_config('test.company_id',v_company::text,false);
  PERFORM set_config('test.permissions','finance',false);
  BEGIN
    PERFORM public.rpc_ap_shipment_cost_payables_v1();
  EXCEPTION WHEN insufficient_privilege THEN
    v_failed:=true;
  END;
  IF NOT v_failed THEN
    RAISE EXCEPTION 'Finance-only user bypassed AP permission on Shipment Cost AP read model';
  END IF;

  IF has_function_privilege('anon',to_regprocedure('public.rpc_ap_shipment_cost_payables_v1(integer,integer)'),'EXECUTE')
     OR has_function_privilege('service_role',to_regprocedure('public.rpc_ap_shipment_cost_payables_v1(integer,integer)'),'EXECUTE')
     OR NOT has_function_privilege('authenticated',to_regprocedure('public.rpc_ap_shipment_cost_payables_v1(integer,integer)'),'EXECUTE') THEN
    RAISE EXCEPTION 'Shipment Cost AP read model RPC grants are unsafe';
  END IF;
END
$ap_shipment_read_model$;

SELECT 'Shipment Cost AP Reconciliation Read Model PostgreSQL 17 Runtime: PASS' AS result;
