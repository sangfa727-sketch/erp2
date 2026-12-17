-- Capture complete before/after evidence for manual bank-account and expense mutations.
-- Company-wide deletion already archives the pre-existing audit stream; avoid
-- generating new child-row events while that destructive workflow is running.

CREATE OR REPLACE FUNCTION public.fn_audit_manual_finance_row()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid;
  v_profile_id uuid;
  v_before jsonb := NULL;
  v_after jsonb := NULL;
  v_event_name text;
  v_record_id uuid;
  v_request_id uuid := NULL;
BEGIN
  IF current_setting('app.audit_archive_reason', true) = 'company_deletion' THEN
    IF TG_OP = 'DELETE' THEN RETURN OLD; ELSE RETURN NEW; END IF;
  END IF;

  IF TG_OP = 'DELETE' THEN
    v_company_id := OLD.company_id;
    v_record_id := OLD.id;
    v_before := to_jsonb(OLD);
  ELSIF TG_OP = 'INSERT' THEN
    v_company_id := NEW.company_id;
    v_record_id := NEW.id;
    v_after := to_jsonb(NEW);
  ELSE
    v_company_id := NEW.company_id;
    v_record_id := NEW.id;
    v_before := to_jsonb(OLD);
    v_after := to_jsonb(NEW);
  END IF;

  IF v_record_id IS NULL THEN
    RAISE EXCEPTION 'Audit source row must have an id'
      USING ERRCODE = '23502';
  END IF;

  -- Legacy bank-account rows with NULL company_id are unscoped reference
  -- records hidden by tenant RLS. Permit trusted maintenance of those existing
  -- rows without fabricating a tenant audit event. Never allow new unscoped
  -- rows or a company-owned row to be moved into the unscoped state.
  IF v_company_id IS NULL THEN
    IF TG_OP = 'INSERT' OR (TG_OP = 'UPDATE' AND OLD.company_id IS NOT NULL) THEN
      RAISE EXCEPTION 'Company-scoped finance rows require company_id'
        USING ERRCODE = '23502';
    END IF;
    IF TG_OP = 'DELETE' THEN RETURN OLD; ELSE RETURN NEW; END IF;
  END IF;

  SELECT p.id INTO v_profile_id
  FROM public.profiles p
  WHERE p.auth_user_id = auth.uid()::text
    AND p.company_id = v_company_id
    AND coalesce(p.is_active, true) = true
    AND coalesce(p.is_deleted, false) = false
  ORDER BY p.created_at NULLS LAST, p.id
  LIMIT 1;

  IF TG_TABLE_NAME = 'bank_accounts' THEN
    -- Never copy full bank account numbers into the audit payload.
    IF v_before IS NOT NULL THEN
      v_before := (v_before - 'account_number') || jsonb_build_object(
        'account_number_present', nullif(btrim(OLD.account_number), '') IS NOT NULL,
        'account_number_last4', CASE WHEN nullif(btrim(OLD.account_number), '') IS NULL
          THEN NULL ELSE right(btrim(OLD.account_number), 4) END
      );
    END IF;
    IF v_after IS NOT NULL THEN
      v_after := (v_after - 'account_number') || jsonb_build_object(
        'account_number_present', nullif(btrim(NEW.account_number), '') IS NOT NULL,
        'account_number_last4', CASE WHEN nullif(btrim(NEW.account_number), '') IS NULL
          THEN NULL ELSE right(btrim(NEW.account_number), 4) END
      );
    END IF;

    v_event_name := CASE
      WHEN TG_OP = 'INSERT' THEN 'manual_bank_account_created'
      WHEN TG_OP = 'DELETE' THEN 'manual_bank_account_deleted'
      WHEN coalesce(OLD.is_deleted, false) = false AND coalesce(NEW.is_deleted, false) = true
        THEN 'manual_bank_account_archived'
      WHEN coalesce(OLD.is_active, true) = true AND coalesce(NEW.is_active, true) = false
        THEN 'manual_bank_account_deactivated'
      ELSE 'manual_bank_account_updated'
    END;
  ELSIF TG_TABLE_NAME = 'expenses' THEN
    v_event_name := CASE
      WHEN TG_OP = 'INSERT' AND NEW.ledger_entry_group_id IS NOT NULL
        THEN 'manual_expense_posted'
      WHEN TG_OP = 'INSERT' THEN 'manual_expense_created'
      WHEN TG_OP = 'DELETE' AND OLD.ledger_entry_group_id IS NOT NULL
        THEN 'manual_expense_posted_deleted'
      WHEN TG_OP = 'DELETE' THEN 'manual_expense_deleted'
      WHEN OLD.ledger_entry_group_id IS NULL AND NEW.ledger_entry_group_id IS NOT NULL
        THEN 'manual_expense_posted'
      ELSE 'manual_expense_updated'
    END;
  ELSE
    RAISE EXCEPTION 'Unsupported audit source table: %', TG_TABLE_NAME
      USING ERRCODE = '22023';
  END IF;

  BEGIN
    v_request_id := nullif(current_setting('request.headers', true)::jsonb ->> 'x-request-id', '')::uuid;
  EXCEPTION WHEN OTHERS THEN
    v_request_id := NULL;
  END;

  INSERT INTO public.audit_events (
    company_id, user_id, request_id, event_name, payload_json
  ) VALUES (
    v_company_id,
    v_profile_id,
    v_request_id,
    v_event_name,
    jsonb_build_object(
      'source_table', TG_TABLE_NAME,
      'operation', TG_OP,
      'record_id', v_record_id,
      'actor_auth_user_id', auth.uid(),
      'before', v_before,
      'after', v_after,
      'amount_before', CASE WHEN TG_TABLE_NAME = 'expenses' AND v_before IS NOT NULL
        THEN nullif(v_before ->> 'amount', '')::numeric ELSE NULL END,
      'amount_after', CASE WHEN TG_TABLE_NAME = 'expenses' AND v_after IS NOT NULL
        THEN nullif(v_after ->> 'amount', '')::numeric ELSE NULL END,
      'ledger_entry_group_id', coalesce(v_after ->> 'ledger_entry_group_id',
                                        v_before ->> 'ledger_entry_group_id')
    )
  );

  IF TG_OP = 'DELETE' THEN RETURN OLD; ELSE RETURN NEW; END IF;
END;
$function$;

DROP TRIGGER IF EXISTS trg_audit_bank_accounts_manual_mutation ON public.bank_accounts;
CREATE TRIGGER trg_audit_bank_accounts_manual_mutation
AFTER INSERT OR UPDATE OR DELETE ON public.bank_accounts
FOR EACH ROW EXECUTE FUNCTION public.fn_audit_manual_finance_row();

DROP TRIGGER IF EXISTS trg_audit_expenses_manual_mutation ON public.expenses;
CREATE TRIGGER trg_audit_expenses_manual_mutation
AFTER INSERT OR UPDATE OR DELETE ON public.expenses
FOR EACH ROW EXECUTE FUNCTION public.fn_audit_manual_finance_row();

REVOKE ALL ON FUNCTION public.fn_audit_manual_finance_row()
  FROM PUBLIC, anon, authenticated, service_role;
