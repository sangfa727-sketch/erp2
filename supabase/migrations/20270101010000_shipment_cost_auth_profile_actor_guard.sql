-- Correct Auth UUID vs Profile UUID comparison in the Shipment Cost row guard.
-- The AP lifecycle migration replaced the earlier profile-aware trigger with auth.uid().
BEGIN;

DO $preflight$
BEGIN
  IF to_regprocedure('public.fn_shipment_cost_assert_finance_access()') IS NULL
     OR to_regprocedure('public.fn_guard_shipment_cost_approval_transition()') IS NULL
     OR to_regclass('public.shipment_cost_lines') IS NULL THEN
    RAISE EXCEPTION 'Shipment Cost Auth/Profile actor guard prerequisites are missing';
  END IF;
END;
$preflight$;

CREATE OR REPLACE FUNCTION public.fn_guard_shipment_cost_approval_transition()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
DECLARE
  v_actor uuid;
  v_approval_rpc boolean:=coalesce(current_setting('app.shipment_cost_approval_rpc',true),'')='on';
  v_posting_rpc boolean:=coalesce(current_setting('app.shipment_cost_posting_rpc',true),'')='on';
BEGIN
  -- RPC metadata stores profiles.id, while auth.uid() is profiles.auth_user_id.
  -- Resolve the active tenant Profile UUID for both approval and posting paths.
  IF v_approval_rpc OR v_posting_rpc THEN
    SELECT a.user_id INTO v_actor
    FROM public.fn_shipment_cost_assert_finance_access() a;
  END IF;

  IF TG_OP='DELETE' THEN
    IF OLD.approval_status<>'draft' OR OLD.posting_status<>'unposted' THEN
      RAISE EXCEPTION 'Submitted, reviewed or posted Shipment Cost is immutable' USING ERRCODE='55000';
    END IF;
    RETURN OLD;
  END IF;

  IF v_posting_rpc THEN
    IF v_actor IS NULL OR OLD.approval_status<>'approved' OR OLD.posting_status<>'unposted'
       OR NEW.approval_status IS DISTINCT FROM OLD.approval_status
       OR NEW.posting_status<>'posted'
       OR NEW.company_id IS DISTINCT FROM OLD.company_id OR NEW.id IS DISTINCT FROM OLD.id
       OR NEW.recognized_by IS DISTINCT FROM v_actor OR NEW.recognized_at IS NULL
       OR NEW.recognition_method IS DISTINCT FROM 'credit'
       OR (to_jsonb(NEW)-ARRAY['posting_status','recognized_by','recognized_at','recognition_method','updated_at'])
          IS DISTINCT FROM
          (to_jsonb(OLD)-ARRAY['posting_status','recognized_by','recognized_at','recognition_method','updated_at']) THEN
      RAISE EXCEPTION 'Only a valid Approved-to-Credit-Posted transition is allowed' USING ERRCODE='55000';
    END IF;
    RETURN NEW;
  END IF;

  IF v_approval_rpc THEN
    IF v_actor IS NULL OR NEW.company_id IS DISTINCT FROM OLD.company_id
       OR NEW.id IS DISTINCT FROM OLD.id OR NEW.posting_status IS DISTINCT FROM OLD.posting_status
       OR NEW.posting_status<>'unposted'
       OR NEW.fx_conversion_snapshot_id IS DISTINCT FROM OLD.fx_conversion_snapshot_id
       OR NEW.fx_rate_id IS DISTINCT FROM OLD.fx_rate_id
       OR NEW.amount IS DISTINCT FROM OLD.amount OR NEW.currency_code IS DISTINCT FROM OLD.currency_code
       OR NEW.functional_amount IS DISTINCT FROM OLD.functional_amount
       OR NEW.functional_currency_code IS DISTINCT FROM OLD.functional_currency_code
       OR NEW.recognized_by IS DISTINCT FROM OLD.recognized_by
       OR NEW.recognized_at IS DISTINCT FROM OLD.recognized_at
       OR NEW.recognition_method IS DISTINCT FROM OLD.recognition_method THEN
      RAISE EXCEPTION 'Invalid Shipment Cost approval transition' USING ERRCODE='55000';
    END IF;

    IF OLD.approval_status='draft' AND NEW.approval_status='submitted' THEN
      IF NEW.submitted_by IS DISTINCT FROM v_actor OR NEW.submitted_at IS NULL
         OR NEW.reviewed_by IS NOT NULL OR NEW.reviewed_at IS NOT NULL OR NEW.rejection_reason IS NOT NULL
         OR (to_jsonb(NEW)-ARRAY['approval_status','submitted_by','submitted_at','updated_at'])
            IS DISTINCT FROM
            (to_jsonb(OLD)-ARRAY['approval_status','submitted_by','submitted_at','updated_at']) THEN
        RAISE EXCEPTION 'Only a valid Draft-to-Submitted transition is allowed' USING ERRCODE='55000';
      END IF;
      RETURN NEW;
    ELSIF OLD.approval_status='submitted' AND NEW.approval_status IN ('approved','rejected') THEN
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
    RAISE EXCEPTION 'Submitted, reviewed or posted Shipment Cost is immutable' USING ERRCODE='55000';
  END IF;
  RETURN NEW;
END;
$fn$;

NOTIFY pgrst,'reload schema';
COMMIT;
