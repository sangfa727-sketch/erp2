\set ON_ERROR_STOP on

DO $pos_total_mismatch_contract$
DECLARE
  v_definition text := pg_get_functiondef(
    'public.rpc_post_pos_sale_from_draft(uuid,text,jsonb)'::regprocedure
  );
  v_result jsonb;
  v_rejected boolean := false;
BEGIN
  IF position('POS_SALE_TOTAL_MISMATCH' IN v_definition) > 0 THEN
    RAISE EXCEPTION 'POS MIGRATION: audit-only mismatch block remains';
  END IF;
  IF position('POS sale item total' IN v_definition) = 0 THEN
    RAISE EXCEPTION 'POS MIGRATION: canonical RPC does not reject mismatched item totals';
  END IF;

  IF has_function_privilege('public',
       'public.rpc_post_pos_sale_from_draft(uuid,text,jsonb)', 'EXECUTE')
     OR has_function_privilege('anon',
       'public.rpc_post_pos_sale_from_draft(uuid,text,jsonb)', 'EXECUTE')
     OR has_function_privilege('authenticated',
       'public.rpc_post_pos_sale_from_draft(uuid,text,jsonb)', 'EXECUTE')
     OR NOT has_function_privilege('service_role',
       'public.rpc_post_pos_sale_from_draft(uuid,text,jsonb)', 'EXECUTE') THEN
    RAISE EXCEPTION 'POS MIGRATION: canonical RPC execute privileges are not service-role-only';
  END IF;

  -- The configured 0.05 rounding tolerance remains accepted.
  v_result := public.rpc_post_pos_sale_from_draft(
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
    'pos-total-match-0001',
    '{"items_total":100,"grand_total":100.05}'::jsonb
  );
  IF v_result->>'status' <> 'POSTED' THEN
    RAISE EXCEPTION 'POS MIGRATION: valid tolerance-boundary sale was rejected';
  END IF;

  -- A mismatch above tolerance must fail before an audit or posted result.
  BEGIN
    PERFORM public.rpc_post_pos_sale_from_draft(
      'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
      'pos-total-mismatch-0001',
      '{"items_total":100,"grand_total":100.06,"external_ref":"SYNTHETIC-REF"}'::jsonb
    );
    RAISE EXCEPTION 'POS MIGRATION: mismatched sale unexpectedly posted';
  EXCEPTION WHEN SQLSTATE '22000' THEN
    v_rejected := true;
  END;

  IF NOT v_rejected THEN
    RAISE EXCEPTION 'POS MIGRATION: mismatch was not rejected with SQLSTATE 22000';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.audit_events
    WHERE request_id='cccccccc-cccc-4ccc-8ccc-cccccccccccc'
  ) THEN
    RAISE EXCEPTION 'POS MIGRATION: rejected mismatch left an audit-only posting event';
  END IF;
END;
$pos_total_mismatch_contract$;

\echo 'POS total mismatch forward-migration assertions passed.'
