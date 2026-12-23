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
  v_payable_id uuid;
  v_cost_line_id uuid;
  v_bank_id uuid := '60000000-0000-4000-8000-000000000001';
  v_settlement jsonb;
  v_failed boolean := false;
BEGIN
  SELECT company_id,user_id,cost_line_id INTO v_company,v_user,v_cost_line_id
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
  IF jsonb_array_length(v_data->'payables')<>3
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

  SELECT value INTO v_row
  FROM jsonb_array_elements(v_data->'payables') value
  WHERE value->>'currency_code'='USD';
  IF v_row IS NULL
     OR v_row->>'source_status'<>'verified'
     OR (v_row->>'recognized_amount')::numeric<>1
     OR (v_row->>'functional_amount')::numeric<>2100
     OR v_row->>'functional_currency_code'<>'MMK'
     OR (v_row->>'outstanding_amount')::numeric<>1
     OR (v_row->>'payment_enabled')::boolean IS NOT FALSE THEN
    RAISE EXCEPTION 'Foreign-currency AP read model did not preserve source/functional currency or settlement gate';
  END IF;

  SELECT id INTO v_payable_id
  FROM public.shipment_cost_payables
  WHERE company_id=v_company AND cost_line_id=v_cost_line_id;
  IF v_payable_id IS NULL THEN
    RAISE EXCEPTION 'Concurrent Shipment Cost payable was not created';
  END IF;
  v_settlement:=public.rpc_settle_shipment_cost_payable_v1(
    v_payable_id,20,'bank',v_bank_id,current_date,'ap-read-model-partial-01'
  );
  IF (v_settlement->>'outstanding_amount')::numeric<>35 THEN
    RAISE EXCEPTION 'Partial Shipment Cost settlement RPC returned incorrect outstanding balance';
  END IF;
  v_data:=public.rpc_ap_shipment_cost_payables_v1(1000,0);
  SELECT value INTO v_row
  FROM jsonb_array_elements(v_data->'payables') value
  WHERE value->>'payable_id'=v_payable_id::text;
  IF v_row->>'source_status'<>'verified'
     OR (v_row->>'paid_to_date')::numeric<>20
     OR (v_row->>'outstanding_amount')::numeric<>35
     OR (v_row->>'settlement_count')::integer<>1 THEN
    RAISE EXCEPTION 'Partial Shipment Cost AP balance did not derive from its verified settlement journal';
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
