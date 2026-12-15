-- Reject POS postings when source item totals differ from the transaction total.
-- The existing canonical RPC is service_role-only; this hardens trusted server callers
-- in addition to the authenticated v2 wrapper. No historical data is modified.
DO $migration$
DECLARE
  v_definition text;
  v_old text := $old$
  IF abs(v_items_total - v_grand_total) > 0.05 THEN
    INSERT INTO public.audit_events(company_id, user_id, request_id, event_name, payload_json)
    VALUES (
      v_company_id,
      (SELECT id FROM public.profiles WHERE auth_user_id = auth.uid()::text LIMIT 1),
      p_request_id,
      'POS_SALE_TOTAL_MISMATCH',
      jsonb_build_object('items_total', v_items_total, 'grand_total', v_grand_total, 'external_ref', v_external_ref)
    );
  END IF;
$old$;
  v_new text := $new$
  -- A posted sale must reconcile exactly to its source item lines.
  IF abs(v_items_total - v_grand_total) > 0.05 THEN
    RAISE EXCEPTION 'POS sale item total (%) does not match grand total (%)',
      v_items_total, v_grand_total
      USING ERRCODE = '22000';
  END IF;
$new$;
BEGIN
  v_definition := replace(
    pg_get_functiondef('public.rpc_post_pos_sale_from_draft(uuid,text,jsonb)'::regprocedure),
    E'\r\n', E'\n'
  );
  IF length(v_definition) - length(replace(v_definition, v_old, '')) <> length(v_old) THEN
    RAISE EXCEPTION 'Expected exactly one POS total-mismatch audit block in canonical RPC; refusing unsafe migration';
  END IF;
  v_definition := replace(v_definition, v_old, v_new);
  EXECUTE v_definition;
END;
$migration$;

REVOKE ALL ON FUNCTION public.rpc_post_pos_sale_from_draft(uuid, text, jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_post_pos_sale_from_draft(uuid, text, jsonb) TO service_role;
