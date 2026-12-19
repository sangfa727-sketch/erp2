-- Shipment Cost submit / independent review lifecycle.
-- Controlled status transitions only; no ledger, AP, settlement, inventory or GRN side effects.
BEGIN;

DO $preflight$
BEGIN
  IF to_regclass('public.shipment_cost_lines') IS NULL
     OR to_regclass('public.shipment_cost_events') IS NULL
     OR to_regclass('public.transport_trip_requests') IS NULL
     OR to_regprocedure('public.current_company_id()') IS NULL
     OR to_regprocedure('public.fn_has_manual_permission(text[])') IS NULL
     OR to_regprocedure('public.auth.uid()') IS NOT NULL THEN
    NULL;
  END IF;
  IF to_regclass('public.shipment_cost_lines') IS NULL
     OR to_regclass('public.shipment_cost_events') IS NULL
     OR to_regclass('public.transport_trip_requests') IS NULL
     OR to_regprocedure('public.current_company_id()') IS NULL
     OR to_regprocedure('public.fn_has_manual_permission(text[])') IS NULL
     OR to_regprocedure('auth.uid()') IS NULL THEN
    RAISE EXCEPTION 'Shipment Cost approval lifecycle prerequisites are missing';
  END IF;
END;
$preflight$;

ALTER TABLE public.shipment_cost_lines
  ADD COLUMN IF NOT EXISTS submitted_by uuid REFERENCES public.profiles(id) ON DELETE RESTRICT,
  ADD COLUMN IF NOT EXISTS submitted_at timestamptz,
  ADD COLUMN IF NOT EXISTS reviewed_by uuid REFERENCES public.profiles(id) ON DELETE RESTRICT,
  ADD COLUMN IF NOT EXISTS reviewed_at timestamptz,
  ADD COLUMN IF NOT EXISTS rejection_reason text;

DO $constraints$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='shipment_cost_lines_review_state_check') THEN
    ALTER TABLE public.shipment_cost_lines ADD CONSTRAINT shipment_cost_lines_review_state_check CHECK (
      (approval_status='draft' AND submitted_by IS NULL AND submitted_at IS NULL
        AND reviewed_by IS NULL AND reviewed_at IS NULL AND rejection_reason IS NULL)
      OR
      (approval_status='submitted' AND submitted_by IS NOT NULL AND submitted_at IS NOT NULL
        AND reviewed_by IS NULL AND reviewed_at IS NULL AND rejection_reason IS NULL)
      OR
      (approval_status='approved' AND submitted_by IS NOT NULL AND submitted_at IS NOT NULL
        AND reviewed_by IS NOT NULL AND reviewed_at IS NOT NULL AND rejection_reason IS NULL)
      OR
      (approval_status='rejected' AND submitted_by IS NOT NULL AND submitted_at IS NOT NULL
        AND reviewed_by IS NOT NULL AND reviewed_at IS NOT NULL
        AND length(trim(coalesce(rejection_reason,''))) BETWEEN 5 AND 500)
    );
  END IF;
END;
$constraints$;

CREATE INDEX IF NOT EXISTS shipment_cost_lines_company_review_queue_idx
  ON public.shipment_cost_lines(company_id,approval_status,submitted_at DESC);

-- Replace only the Shipment Cost row guard. Other foundation tables retain their
-- existing immutable trigger function. This guard allows only the exact columns
-- changed by the two SECURITY DEFINER lifecycle RPCs.
DROP TRIGGER IF EXISTS shipment_cost_lines_posted_immutable ON public.shipment_cost_lines;

CREATE OR REPLACE FUNCTION public.fn_guard_shipment_cost_approval_transition()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
DECLARE
  v_actor uuid := auth.uid();
  v_rpc boolean := coalesce(current_setting('app.shipment_cost_approval_rpc',true),'')='on';
BEGIN
  IF TG_OP='DELETE' THEN
    IF OLD.approval_status<>'draft' OR OLD.posting_status<>'unposted' THEN
      RAISE EXCEPTION 'Submitted or reviewed Shipment Cost is immutable' USING ERRCODE='55000';
    END IF;
    RETURN OLD;
  END IF;

  IF v_rpc THEN
    IF v_actor IS NULL OR NEW.company_id IS DISTINCT FROM OLD.company_id
       OR NEW.id IS DISTINCT FROM OLD.id
       OR NEW.posting_status IS DISTINCT FROM OLD.posting_status
       OR NEW.posting_status<>'unposted'
       OR NEW.fx_conversion_snapshot_id IS DISTINCT FROM OLD.fx_conversion_snapshot_id
       OR NEW.fx_rate_id IS DISTINCT FROM OLD.fx_rate_id
       OR NEW.amount IS DISTINCT FROM OLD.amount
       OR NEW.currency_code IS DISTINCT FROM OLD.currency_code
       OR NEW.functional_amount IS DISTINCT FROM OLD.functional_amount
       OR NEW.functional_currency_code IS DISTINCT FROM OLD.functional_currency_code THEN
      RAISE EXCEPTION 'Invalid Shipment Cost approval transition' USING ERRCODE='55000';
    END IF;

    IF OLD.approval_status='draft' AND NEW.approval_status='submitted' THEN
      IF NEW.submitted_by IS DISTINCT FROM v_actor OR NEW.submitted_at IS NULL
         OR NEW.reviewed_by IS NOT NULL OR NEW.reviewed_at IS NOT NULL
         OR NEW.rejection_reason IS NOT NULL
         OR (to_jsonb(NEW)-ARRAY['approval_status','submitted_by','submitted_at','updated_at'])
            IS DISTINCT FROM
            (to_jsonb(OLD)-ARRAY['approval_status','submitted_by','submitted_at','updated_at']) THEN
        RAISE EXCEPTION 'Only a valid Draft-to-Submitted transition is allowed' USING ERRCODE='55000';
      END IF;
      RETURN NEW;
    ELSIF OLD.approval_status='submitted'
       AND NEW.approval_status IN ('approved','rejected') THEN
      IF NEW.reviewed_by IS DISTINCT FROM v_actor OR NEW.reviewed_at IS NULL
         OR NEW.submitted_by IS DISTINCT FROM OLD.submitted_by
         OR NEW.submitted_at IS DISTINCT FROM OLD.submitted_at
         OR (NEW.approval_status='approved' AND NEW.rejection_reason IS NOT NULL)
         OR (NEW.approval_status='rejected' AND length(trim(coalesce(NEW.rejection_reason,''))) NOT BETWEEN 5 AND 500)
         OR (to_jsonb(NEW)-ARRAY['approval_status','reviewed_by','reviewed_at','rejection_reason','updated_at'])
            IS DISTINCT FROM
            (to_jsonb(OLD)-ARRAY['approval_status','reviewed_by','reviewed_at','rejection_reason','updated_at']) THEN
        RAISE EXCEPTION 'Only a valid Submitted-to-Reviewed transition is allowed' USING ERRCODE='55000';
      END IF;
      RETURN NEW;
    END IF;
    RAISE EXCEPTION 'Unsupported Shipment Cost approval state transition' USING ERRCODE='55000';
  END IF;

  IF OLD.approval_status<>'draft' OR OLD.posting_status<>'unposted' THEN
    RAISE EXCEPTION 'Submitted or reviewed Shipment Cost is immutable' USING ERRCODE='55000';
  END IF;
  RETURN NEW;
END;
$fn$;

CREATE TRIGGER shipment_cost_lines_approval_immutable
BEFORE UPDATE OR DELETE ON public.shipment_cost_lines
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_approval_transition();

CREATE OR REPLACE FUNCTION public.fn_shipment_cost_assert_finance_access()
RETURNS TABLE(company_id uuid,user_id uuid)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
DECLARE v_company uuid:=public.current_company_id(); v_user uuid:=auth.uid();
BEGIN
  IF v_company IS NULL OR v_user IS NULL
     OR NOT EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=v_user AND p.company_id=v_company)
     OR NOT public.fn_has_manual_permission(ARRAY['finance']) THEN
    RAISE EXCEPTION 'Active company Finance permission required' USING ERRCODE='42501';
  END IF;
  RETURN QUERY SELECT v_company,v_user;
END;
$fn$;

CREATE OR REPLACE FUNCTION public.rpc_submit_shipment_cost_line_v1(
  p_cost_line_id uuid,p_idempotency_key text
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
DECLARE
  v_company uuid; v_user uuid; v_line public.shipment_cost_lines%ROWTYPE;
  v_payload jsonb; v_replay jsonb; v_response jsonb; v_before jsonb;
BEGIN
  SELECT a.company_id,a.user_id INTO v_company,v_user
  FROM public.fn_shipment_cost_assert_finance_access() a;
  v_payload:=jsonb_build_object('cost_line_id',p_cost_line_id);
  v_replay:=public.fn_transport_request_replay(v_company,'submit_shipment_cost',p_idempotency_key,v_payload);
  IF v_replay IS NOT NULL THEN RETURN v_replay; END IF;

  SELECT * INTO v_line FROM public.shipment_cost_lines
  WHERE company_id=v_company AND id=p_cost_line_id FOR UPDATE;
  IF NOT FOUND OR v_line.approval_status<>'draft' OR v_line.posting_status<>'unposted' THEN
    RAISE EXCEPTION 'Only an unposted Draft Shipment Cost can be submitted' USING ERRCODE='22023';
  END IF;
  IF v_line.fx_conversion_snapshot_id IS NULL OR v_line.fx_rate_id IS NULL
     OR v_line.functional_currency_code IS NULL OR v_line.functional_amount IS NULL THEN
    RAISE EXCEPTION 'A verified immutable FX conversion snapshot is required before submission' USING ERRCODE='22023';
  END IF;
  IF v_line.capitalization_class='pending_policy' THEN
    RAISE EXCEPTION 'Shipment Cost capitalization policy must be resolved before submission' USING ERRCODE='22023';
  END IF;
  v_before:=jsonb_build_object('approval_status',v_line.approval_status,'posting_status',v_line.posting_status);
  PERFORM set_config('app.shipment_cost_approval_rpc','on',true);
  UPDATE public.shipment_cost_lines
  SET approval_status='submitted',submitted_by=v_user,submitted_at=now(),updated_at=now()
  WHERE company_id=v_company AND id=p_cost_line_id
  RETURNING * INTO v_line;
  PERFORM set_config('app.shipment_cost_approval_rpc','off',true);

  INSERT INTO public.shipment_cost_events(company_id,cost_line_id,event_type,actor_profile_id,
    before_snapshot,after_snapshot)
  VALUES(v_company,p_cost_line_id,'submitted',v_user,v_before,
    jsonb_build_object('approval_status',v_line.approval_status,'submitted_by',v_user,'submitted_at',v_line.submitted_at,
      'fx_conversion_snapshot_id',v_line.fx_conversion_snapshot_id));
  v_response:=jsonb_build_object('success',true,'cost_line_id',p_cost_line_id,
    'approval_status',v_line.approval_status,'idempotent_replay',false);
  PERFORM public.fn_transport_store_request(v_company,v_user,'submit_shipment_cost',p_idempotency_key,v_payload,v_response);
  RETURN v_response;
END;
$fn$;

CREATE OR REPLACE FUNCTION public.rpc_review_shipment_cost_line_v1(
  p_cost_line_id uuid,p_decision text,p_reason text,p_idempotency_key text
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
DECLARE
  v_company uuid; v_user uuid; v_line public.shipment_cost_lines%ROWTYPE;
  v_payload jsonb; v_replay jsonb; v_response jsonb; v_before jsonb;
  v_decision text:=lower(trim(coalesce(p_decision,'')));
  v_reason text:=nullif(trim(coalesce(p_reason,'')),'');
BEGIN
  SELECT a.company_id,a.user_id INTO v_company,v_user
  FROM public.fn_shipment_cost_assert_finance_access() a;
  IF p_cost_line_id IS NULL OR v_decision NOT IN ('approved','rejected')
     OR length(coalesce(v_reason,''))>500
     OR (v_decision='rejected' AND length(coalesce(v_reason,'')) NOT BETWEEN 5 AND 500) THEN
    RAISE EXCEPTION 'Invalid Shipment Cost review decision or reason' USING ERRCODE='22023';
  END IF;
  v_payload:=jsonb_build_object('cost_line_id',p_cost_line_id,'decision',v_decision,'reason',v_reason);
  v_replay:=public.fn_transport_request_replay(v_company,'review_shipment_cost',p_idempotency_key,v_payload);
  IF v_replay IS NOT NULL THEN RETURN v_replay; END IF;

  SELECT * INTO v_line FROM public.shipment_cost_lines
  WHERE company_id=v_company AND id=p_cost_line_id FOR UPDATE;
  IF NOT FOUND OR v_line.approval_status<>'submitted' OR v_line.posting_status<>'unposted' THEN
    RAISE EXCEPTION 'Only a Submitted Shipment Cost can be reviewed' USING ERRCODE='22023';
  END IF;
  IF v_line.created_by=v_user OR v_line.submitted_by=v_user THEN
    RAISE EXCEPTION 'Shipment Cost creator/submitter cannot approve or reject the same cost' USING ERRCODE='42501';
  END IF;
  v_before:=jsonb_build_object('approval_status',v_line.approval_status,'submitted_by',v_line.submitted_by);
  PERFORM set_config('app.shipment_cost_approval_rpc','on',true);
  UPDATE public.shipment_cost_lines
  SET approval_status=v_decision,reviewed_by=v_user,reviewed_at=now(),
      rejection_reason=CASE WHEN v_decision='rejected' THEN v_reason ELSE NULL END,
      updated_at=now()
  WHERE company_id=v_company AND id=p_cost_line_id
  RETURNING * INTO v_line;
  PERFORM set_config('app.shipment_cost_approval_rpc','off',true);

  INSERT INTO public.shipment_cost_events(company_id,cost_line_id,event_type,actor_profile_id,reason,
    before_snapshot,after_snapshot)
  VALUES(v_company,p_cost_line_id,v_decision,v_user,v_reason,v_before,
    jsonb_build_object('approval_status',v_line.approval_status,'reviewed_by',v_user,
      'reviewed_at',v_line.reviewed_at,'rejection_reason',v_line.rejection_reason));
  v_response:=jsonb_build_object('success',true,'cost_line_id',p_cost_line_id,
    'approval_status',v_line.approval_status,'reviewed_by',v_user,'idempotent_replay',false);
  PERFORM public.fn_transport_store_request(v_company,v_user,'review_shipment_cost',p_idempotency_key,v_payload,v_response);
  RETURN v_response;
END;
$fn$;

REVOKE ALL ON FUNCTION public.fn_guard_shipment_cost_approval_transition() FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.fn_shipment_cost_assert_finance_access() FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.rpc_submit_shipment_cost_line_v1(uuid,text) FROM PUBLIC,anon,service_role;
REVOKE ALL ON FUNCTION public.rpc_review_shipment_cost_line_v1(uuid,text,text,text) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.rpc_submit_shipment_cost_line_v1(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_review_shipment_cost_line_v1(uuid,text,text,text) TO authenticated;

NOTIFY pgrst,'reload schema';
COMMIT;
