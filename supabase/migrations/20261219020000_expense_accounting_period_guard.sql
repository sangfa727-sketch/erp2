-- Enforce company-local accounting dates and period locks for manual Expense posting and mutation.
-- Preserve the active idempotent RPC signature, request-hash semantics and ACL.
BEGIN;

DO $preflight$
BEGIN
  IF to_regclass('public.expenses') IS NULL
     OR to_regclass('public.bank_accounts') IS NULL
     OR to_regclass('public.ledger') IS NULL
     OR to_regclass('public.company_accounting_period_locks') IS NULL
     OR to_regprocedure('public.current_company_id()') IS NULL
     OR to_regprocedure('public.fn_assert_manual_permission(text[])') IS NULL
     OR to_regprocedure('public.fn_company_accounting_date(uuid,timestamptz)') IS NULL
     OR to_regprocedure('public.fn_assert_accounting_period_open_date(uuid,date)') IS NULL
     OR to_regprocedure('public.rpc_record_expense_v2(text,date,text,text,numeric,text,uuid,text,uuid)') IS NULL THEN
    RAISE EXCEPTION 'Expense accounting-period migration prerequisites are missing';
  END IF;
END;
$preflight$;

CREATE OR REPLACE FUNCTION public.fn_guard_expense_accounting_period()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
DECLARE
  v_effective_date date;
BEGIN
  IF TG_OP = 'DELETE' THEN
    IF OLD.ledger_entry_group_id IS NOT NULL THEN
      RAISE EXCEPTION 'Posted Expense cannot be deleted; use an approved reversal workflow'
        USING ERRCODE = '55000';
    END IF;
    PERFORM public.fn_assert_accounting_period_open_date(OLD.company_id, OLD.expense_date);
    RETURN OLD;
  END IF;

  IF TG_OP = 'UPDATE' THEN
    IF NEW.company_id IS DISTINCT FROM OLD.company_id THEN
      RAISE EXCEPTION 'Expense company cannot be changed' USING ERRCODE = '42501';
    END IF;
    IF OLD.ledger_entry_group_id IS NOT NULL AND
       ROW(NEW.expense_date, NEW.category, NEW.description, NEW.amount, NEW.paid_by,
           NEW.bank_account_id, NEW.ref_type, NEW.ref_id, NEW.ledger_entry_group_id, NEW.is_voided)
       IS DISTINCT FROM
       ROW(OLD.expense_date, OLD.category, OLD.description, OLD.amount, OLD.paid_by,
           OLD.bank_account_id, OLD.ref_type, OLD.ref_id, OLD.ledger_entry_group_id, OLD.is_voided) THEN
      RAISE EXCEPTION 'Posted Expense is immutable; use an approved correction or reversal workflow'
        USING ERRCODE = '55000';
    END IF;
    -- Check both the original and destination accounting periods for every update.
    PERFORM public.fn_assert_accounting_period_open_date(OLD.company_id, OLD.expense_date);
  END IF;

  v_effective_date := coalesce(NEW.expense_date, public.fn_company_accounting_date(NEW.company_id, NULL));
  NEW.expense_date := v_effective_date;
  PERFORM public.fn_assert_accounting_period_open_date(NEW.company_id, v_effective_date);
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.fn_guard_expense_accounting_period()
  FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS expenses_accounting_period_guard ON public.expenses;
CREATE TRIGGER expenses_accounting_period_guard
BEFORE INSERT OR UPDATE OR DELETE
ON public.expenses
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_expense_accounting_period();

CREATE OR REPLACE FUNCTION public.rpc_record_expense_v2(
  p_idempotency_key text,
  p_expense_date date,
  p_category text,
  p_description text,
  p_amount numeric,
  p_paid_by text DEFAULT 'cash',
  p_bank_account_id uuid DEFAULT NULL,
  p_ref_type text DEFAULT 'general',
  p_ref_id uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid := public.current_company_id();
  v_expense_id uuid := uuid_generate_v4();
  v_group uuid := uuid_generate_v4();
  v_request_hash text;
  v_existing_id uuid;
  v_existing_hash text;
  v_existing_group uuid;
  v_effective_date date;
BEGIN
  PERFORM public.fn_assert_manual_permission(array['expenses']);
  IF v_company_id IS NULL THEN
    RAISE EXCEPTION 'No company context' USING errcode = '42501';
  END IF;
  IF p_amount IS NULL OR p_amount <= 0 OR p_amount::text IN ('NaN', 'Infinity', '-Infinity') THEN
    RAISE EXCEPTION 'Amount must be positive and finite' USING errcode = '22023';
  END IF;
  IF p_idempotency_key IS NULL OR length(trim(p_idempotency_key)) < 8 OR length(p_idempotency_key) > 128 THEN
    RAISE EXCEPTION 'A valid idempotency key is required' USING errcode = '22023';
  END IF;

  -- Keep the established request hash unchanged so retries created before this
  -- migration remain compatible, including retries after a date boundary.
  v_request_hash := encode(digest(jsonb_build_object(
    'expense_date', coalesce(p_expense_date, current_date), 'category', coalesce(p_category, 'Other'),
    'description', p_description, 'amount', p_amount,
    'paid_by', lower(coalesce(p_paid_by, 'cash')), 'bank_account_id', p_bank_account_id,
    'ref_type', coalesce(p_ref_type, 'general'), 'ref_id', p_ref_id
  )::text, 'sha256'), 'hex');
  PERFORM pg_advisory_xact_lock(hashtextextended(v_company_id::text || ':expense:' || p_idempotency_key, 0));

  SELECT e.id, e.request_hash, e.ledger_entry_group_id
  INTO v_existing_id, v_existing_hash, v_existing_group
  FROM public.expenses e
  WHERE e.company_id = v_company_id AND e.idempotency_key = p_idempotency_key;

  -- Exact replay remains read-only and is resolved before period validation.
  IF FOUND THEN
    IF v_existing_hash IS DISTINCT FROM v_request_hash THEN
      RAISE EXCEPTION 'Idempotency key was already used for a different expense' USING errcode = '22023';
    END IF;
    RETURN jsonb_build_object('success', true, 'expense_id', v_existing_id,
      'ledger_entry_group_id', v_existing_group, 'idempotent_replay', true);
  END IF;

  IF lower(coalesce(p_paid_by, 'cash')) NOT IN ('cash', 'bank') THEN
    RAISE EXCEPTION 'paid_by must be cash or bank' USING errcode = '22023';
  END IF;

  -- Resolve and validate the accounting date before Bank, Expense or Ledger mutation.
  v_effective_date := coalesce(
    p_expense_date,
    public.fn_company_accounting_date(v_company_id, NULL)
  );
  PERFORM public.fn_assert_accounting_period_open_date(v_company_id, v_effective_date);

  IF lower(coalesce(p_paid_by, 'cash')) = 'bank' THEN
    IF p_bank_account_id IS NULL THEN RAISE EXCEPTION 'Bank account is required' USING errcode = '22023'; END IF;
    PERFORM 1 FROM public.bank_accounts
    WHERE id = p_bank_account_id AND company_id = v_company_id AND is_active = true AND is_deleted = false
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Bank account not found or inactive' USING errcode = '42501'; END IF;
  ELSIF p_bank_account_id IS NOT NULL THEN
    RAISE EXCEPTION 'Cash expense cannot include bank account' USING errcode = '22023';
  END IF;

  INSERT INTO public.expenses(
    id, company_id, expense_date, category, description, amount, paid_by, bank_account_id,
    ref_type, ref_id, ledger_entry_group_id, is_voided, created_at, idempotency_key, request_hash
  ) VALUES (
    v_expense_id, v_company_id, v_effective_date, coalesce(p_category, 'Other'),
    p_description, p_amount, lower(coalesce(p_paid_by, 'cash')), p_bank_account_id,
    p_ref_type, p_ref_id, v_group, false, now(), p_idempotency_key, v_request_hash
  );

  IF p_bank_account_id IS NOT NULL THEN
    UPDATE public.bank_accounts SET current_balance = coalesce(current_balance, 0) - p_amount
    WHERE id = p_bank_account_id AND company_id = v_company_id;
  END IF;

  INSERT INTO public.ledger(company_id, account_code, debit, credit, entry_group_id, ref_id,
    description, created_at, bank_account_id)
  VALUES
    (v_company_id, '5200', p_amount, 0, v_group, v_expense_id, 'Expense - ' || coalesce(p_category, 'Other'), now(), NULL),
    (v_company_id, '1001', 0, p_amount, v_group, v_expense_id, 'Expense payment - ' || coalesce(p_category, 'Other'), now(), p_bank_account_id);

  RETURN jsonb_build_object('success', true, 'expense_id', v_expense_id, 'ledger_entry_group_id', v_group);
END;
$function$;

-- Keep the existing authenticated-only RPC ACL; explicitly deny the legacy overload.
REVOKE ALL ON FUNCTION public.rpc_record_expense_v2(text,date,text,text,numeric,text,uuid,text,uuid)
  FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.rpc_record_expense_v2(text,date,text,text,numeric,text,uuid,text,uuid)
  TO authenticated;
DO $legacy_acl$
BEGIN
  IF to_regprocedure('public.rpc_record_expense_v2(date,text,text,numeric,text,uuid,text,uuid)') IS NOT NULL THEN
    EXECUTE 'REVOKE ALL ON FUNCTION public.rpc_record_expense_v2(date,text,text,numeric,text,uuid,text,uuid) FROM PUBLIC, anon, authenticated, service_role';
  END IF;
END
$legacy_acl$;

NOTIFY pgrst, 'reload schema';
COMMIT;
