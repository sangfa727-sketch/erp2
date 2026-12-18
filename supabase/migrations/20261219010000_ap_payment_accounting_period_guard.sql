-- Enforce company-local accounting dates and period locks for AP payment posting.
-- Preserve the existing RPC signature, ACL, lock order and idempotency request-hash semantics.
BEGIN;

DO $preflight$
BEGIN
  IF to_regclass('public.ap_payments') IS NULL
     OR to_regclass('public.companies') IS NULL
     OR to_regclass('public.company_accounting_period_locks') IS NULL
     OR to_regprocedure('public.fn_company_accounting_date(uuid,timestamptz)') IS NULL
     OR to_regprocedure('public.fn_assert_accounting_period_open_date(uuid,date)') IS NULL
     OR to_regprocedure('public.rpc_record_ap_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text)') IS NULL THEN
    RAISE EXCEPTION 'AP payment accounting-period migration prerequisites are missing';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='ap_payments'
      AND column_name IN ('company_id','payment_date')
    GROUP BY table_schema,table_name HAVING count(*)=2
  ) THEN RAISE EXCEPTION 'AP payment source columns are missing'; END IF;
END;
$preflight$;

CREATE OR REPLACE FUNCTION public.fn_guard_ap_payment_period()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
BEGIN
  IF TG_OP = 'UPDATE' THEN
    IF NEW.company_id IS DISTINCT FROM OLD.company_id THEN
      RAISE EXCEPTION 'AP payment company cannot be changed' USING ERRCODE = '42501';
    END IF;
    -- A payment cannot be moved out of a period after that original period is locked.
    IF NEW.payment_date IS DISTINCT FROM OLD.payment_date THEN
      PERFORM public.fn_assert_accounting_period_open_date(
        OLD.company_id,
        coalesce(OLD.payment_date, public.fn_company_accounting_date(OLD.company_id, NULL))
      );
    END IF;
  END IF;
  PERFORM public.fn_assert_accounting_period_open_date(
    NEW.company_id,
    coalesce(NEW.payment_date, public.fn_company_accounting_date(NEW.company_id, NULL))
  );
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION public.fn_guard_ap_payment_period()
  FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS ap_payments_accounting_period_guard ON public.ap_payments;
CREATE TRIGGER ap_payments_accounting_period_guard
BEFORE INSERT OR UPDATE OF company_id, payment_date ON public.ap_payments
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_ap_payment_period();

CREATE OR REPLACE FUNCTION public.rpc_record_ap_payment_v2(
  p_idempotency_key text,
  p_contact_id uuid,
  p_amount numeric,
  p_payment_method text DEFAULT 'cash',
  p_purchase_id uuid DEFAULT NULL,
  p_bank_account_id uuid DEFAULT NULL,
  p_payment_date date DEFAULT NULL,
  p_notes text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid := public.current_company_id();
  v_payment_id uuid := uuid_generate_v4();
  v_entry_group uuid := uuid_generate_v4();
  v_date date;
  v_balance numeric;
  v_name text;
  v_paid numeric;
  v_purchase_total numeric := 0;
  v_purchase_paid numeric := 0;
  v_unlinked_payment_total numeric := 0;
  v_source_ap numeric := 0;
  v_payment_ledger numeric := 0;
  v_has_posting boolean := false;
  v_grn_ids uuid[] := array[]::uuid[];
  v_request_hash text;
  v_existing_id uuid;
  v_existing_hash text;
  v_existing_group uuid;
  v_purchase_group uuid;
  v_purchase_received boolean := false;
BEGIN
  PERFORM public.fn_assert_manual_permission(array['ap']);
  IF v_company_id IS NULL THEN RAISE EXCEPTION 'No company context'; END IF;
  IF p_idempotency_key IS NULL OR length(trim(p_idempotency_key)) < 8 OR length(p_idempotency_key) > 128 THEN
    RAISE EXCEPTION 'A valid idempotency key is required' USING errcode = '22023';
  END IF;

  v_request_hash := encode(digest(jsonb_build_object(
    'contact_id', p_contact_id, 'amount', p_amount,
    'payment_method', lower(coalesce(p_payment_method,'cash')),
    'purchase_id', p_purchase_id, 'bank_account_id', p_bank_account_id,
    'payment_date', coalesce(p_payment_date,current_date), 'notes', p_notes
  )::text, 'sha256'), 'hex');

  PERFORM pg_advisory_xact_lock(hashtextextended(v_company_id::text || ':ap:' || p_idempotency_key, 0));
  SELECT p.id, p.request_hash,
    (SELECT l.entry_group_id FROM public.ledger l WHERE l.company_id=v_company_id AND l.ref_id=p.id ORDER BY l.created_at DESC LIMIT 1)
  INTO v_existing_id, v_existing_hash, v_existing_group
  FROM public.ap_payments p
  WHERE p.company_id=v_company_id AND p.idempotency_key=p_idempotency_key;

  IF FOUND THEN
    IF v_existing_hash IS DISTINCT FROM v_request_hash THEN
      RAISE EXCEPTION 'Idempotency key was already used for a different AP payment' USING errcode = '22023';
    END IF;
    RETURN jsonb_build_object('success',true,'payment_id',v_existing_id,'ledger_entry_group_id',v_existing_group,'idempotent_replay',true);
  END IF;

  IF p_amount IS NULL OR p_amount <= 0
     OR p_amount::text IN ('NaN', 'Infinity', '-Infinity') THEN
    RAISE EXCEPTION 'amount must be positive and finite' USING errcode = '22023';
  END IF;
  IF lower(coalesce(p_payment_method,'cash')) NOT IN ('cash','bank') THEN
    RAISE EXCEPTION 'payment_method must be cash or bank';
  END IF;

  -- Preserve the existing GRN lock order: Purchase first, then Supplier, then Bank.
  IF p_purchase_id IS NOT NULL THEN
    SELECT coalesce(grand_total,items_total,0),coalesce(amount_paid,0),
           coalesce(is_received,false),ledger_entry_group_id
      INTO v_purchase_total,v_purchase_paid,v_purchase_received,v_purchase_group
    FROM public.purchases
    WHERE id=p_purchase_id AND company_id=v_company_id AND supplier_id=p_contact_id
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Purchase not found for supplier'; END IF;
  END IF;

  -- Resolve the company-local date only after the Purchase lock: the helper locks the company row.
  -- This preserves GRN's Purchase -> Company lock order and avoids a company/purchase deadlock.
  v_date := coalesce(p_payment_date, public.fn_company_accounting_date(v_company_id, NULL));

  -- The guard remains before Supplier/Bank locks and all source/balance/ledger mutations.
  PERFORM public.fn_assert_accounting_period_open_date(v_company_id, v_date);

  SELECT current_balance,contact_name INTO v_balance,v_name
  FROM public.contacts
  WHERE id=p_contact_id AND company_id=v_company_id
    AND lower(contact_type) IN ('supplier','both') AND is_deleted=false
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Supplier not found'; END IF;
  IF coalesce(v_balance,0) <= 0 THEN RAISE EXCEPTION 'Supplier has no outstanding balance'; END IF;
  IF p_amount > v_balance THEN RAISE EXCEPTION 'Payment exceeds supplier balance'; END IF;

  IF p_purchase_id IS NOT NULL THEN
    SELECT coalesce(array_agg(g.id),array[]::uuid[]) INTO v_grn_ids
    FROM public.grn g WHERE g.company_id=v_company_id AND g.purchase_id=p_purchase_id;

    IF NOT v_purchase_received AND cardinality(v_grn_ids)=0 THEN
      RAISE EXCEPTION 'Purchase has no received GRN; AP payment is blocked' USING errcode='22023';
    END IF;

    SELECT count(*) > 0,
           coalesce(sum(l.credit-l.debit) FILTER (WHERE l.account_code='2100'),0)
      INTO v_has_posting,v_source_ap
    FROM public.ledger l
    WHERE l.company_id=v_company_id
      AND (l.ref_id=p_purchase_id
        OR l.ref_id=ANY(v_grn_ids)
        OR EXISTS (
          SELECT 1
          FROM public.damaged_stock_supplier_returns sr
          WHERE sr.company_id=v_company_id
            AND sr.source_grn_id=ANY(v_grn_ids)
            AND sr.disposition_id=l.ref_id
            AND sr.credit_note_amount>0
        )
        OR (v_purchase_group IS NOT NULL AND (
          l.entry_group_id=v_purchase_group
          OR l.reversal_of_entry_group_id=v_purchase_group
        )));

    IF NOT v_has_posting THEN
      RAISE EXCEPTION 'Purchase has no verified receipt ledger; AP payment is blocked' USING errcode='22023';
    END IF;

    SELECT coalesce(sum(ap.amount),0),
           coalesce(sum(l.debit-l.credit),0)
      INTO v_paid,v_payment_ledger
    FROM public.ap_payments ap
    LEFT JOIN public.ledger l
      ON l.company_id=ap.company_id AND l.ref_id=ap.id AND l.account_code='2100'
    WHERE ap.company_id=v_company_id AND ap.purchase_id=p_purchase_id;

    IF abs(v_paid-v_payment_ledger)>0.01 THEN
      RAISE EXCEPTION 'Purchase AP payment ledger does not reconcile; payment is blocked' USING errcode='22023';
    END IF;

    SELECT coalesce(sum(ap.amount),0) INTO v_unlinked_payment_total
    FROM public.ap_payments ap
    WHERE ap.company_id=v_company_id AND ap.contact_id=p_contact_id
      AND ap.purchase_id IS NULL;
    IF v_unlinked_payment_total>0 THEN
      RAISE EXCEPTION 'Unallocated supplier-level AP payments must be reconciled before purchase-level payment' USING errcode='22023';
    END IF;
    IF v_source_ap-v_paid <= 0 THEN
      RAISE EXCEPTION 'Purchase has no verified outstanding AP balance' USING errcode='22023';
    END IF;
    IF p_amount > greatest(0,v_source_ap-v_paid) THEN
      RAISE EXCEPTION 'Payment exceeds verified purchase AP balance' USING errcode='22023';
    END IF;
    IF p_amount > greatest(0,v_purchase_total-v_purchase_paid) THEN
      RAISE EXCEPTION 'Payment exceeds remaining purchase amount after recorded payments' USING errcode='22023';
    END IF;
  END IF;

  IF lower(coalesce(p_payment_method,'cash'))='bank' THEN
    IF p_bank_account_id IS NULL THEN RAISE EXCEPTION 'Bank account is required'; END IF;
    PERFORM 1 FROM public.bank_accounts
    WHERE id=p_bank_account_id AND company_id=v_company_id
      AND is_active=true AND is_deleted=false
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Bank account not found or inactive'; END IF;
  ELSIF p_bank_account_id IS NOT NULL THEN
    RAISE EXCEPTION 'Cash payment cannot include bank account';
  END IF;

  INSERT INTO public.ap_payments(
    id,company_id,contact_id,purchase_id,payment_date,amount,bank_account_id,
    payment_method,notes,created_at,idempotency_key,request_hash
  ) VALUES (
    v_payment_id,v_company_id,p_contact_id,p_purchase_id,v_date,p_amount,
    p_bank_account_id,lower(coalesce(p_payment_method,'cash')),p_notes,now(),
    p_idempotency_key,v_request_hash
  );

  IF p_purchase_id IS NOT NULL THEN
    UPDATE public.purchases SET amount_paid=coalesce(amount_paid,0)+p_amount
    WHERE id=p_purchase_id AND company_id=v_company_id;
  END IF;

  UPDATE public.contacts SET current_balance=coalesce(current_balance,0)-p_amount
  WHERE id=p_contact_id AND company_id=v_company_id;

  IF p_bank_account_id IS NOT NULL THEN
    UPDATE public.bank_accounts SET current_balance=coalesce(current_balance,0)-p_amount
    WHERE id=p_bank_account_id AND company_id=v_company_id;
  END IF;

  INSERT INTO public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at,bank_account_id)
  VALUES
    (v_company_id,'2100',p_amount,0,v_entry_group,v_payment_id,'AP Payment - '||v_name,now(),NULL),
    (v_company_id,'1001',0,p_amount,v_entry_group,v_payment_id,'AP Payment - '||v_name,now(),p_bank_account_id);

  RETURN jsonb_build_object('success',true,'payment_id',v_payment_id,'ledger_entry_group_id',v_entry_group);
END;
$function$;

NOTIFY pgrst, 'reload schema';
COMMIT;
