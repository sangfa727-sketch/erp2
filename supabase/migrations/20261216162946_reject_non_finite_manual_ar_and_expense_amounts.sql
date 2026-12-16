-- Reject PostgreSQL special numeric values before they can reach financial ledgers.
-- Numeric NaN compares greater than zero in PostgreSQL, so a plain p_amount <= 0
-- guard is insufficient. CREATE OR REPLACE preserves the existing function ACLs.

CREATE OR REPLACE FUNCTION public.rpc_create_manual_ar(
  p_idempotency_key text,
  p_customer_id uuid,
  p_amount numeric,
  p_transaction_date date DEFAULT CURRENT_DATE,
  p_notes text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid := public.current_company_id();
  v_profile_id uuid;
  v_customer_name text;
  v_transaction_id uuid := uuid_generate_v4();
  v_entry_group_id uuid := uuid_generate_v4();
  v_created_at timestamptz;
  v_trans_no text;
  v_request_hash text;
  v_existing_id uuid;
  v_existing_hash text;
  v_existing_trans_no text;
  v_existing_group uuid;
BEGIN
  PERFORM public.fn_assert_manual_permission(array['ar']);

  IF v_company_id IS NULL THEN
    RAISE EXCEPTION 'No company context' USING errcode = '42501';
  END IF;
  IF p_amount IS NULL OR p_amount <= 0 OR p_amount::text IN ('NaN', 'Infinity', '-Infinity') THEN
    RAISE EXCEPTION 'Amount must be positive and finite' USING errcode = '22023';
  END IF;
  IF p_idempotency_key IS NULL OR length(trim(p_idempotency_key)) < 8 OR length(p_idempotency_key) > 128 THEN
    RAISE EXCEPTION 'A valid idempotency key is required' USING errcode = '22023';
  END IF;

  v_request_hash := encode(digest(jsonb_build_object(
    'customer_id', p_customer_id, 'amount', p_amount,
    'transaction_date', coalesce(p_transaction_date, current_date), 'notes', p_notes
  )::text, 'sha256'), 'hex');
  PERFORM pg_advisory_xact_lock(hashtextextended(v_company_id::text || ':manual_ar:' || p_idempotency_key, 0));

  SELECT t.id, t.request_hash, t.trans_no, t.ledger_entry_group_id
  INTO v_existing_id, v_existing_hash, v_existing_trans_no, v_existing_group
  FROM public.transactions t
  WHERE t.company_id = v_company_id AND t.idempotency_key = p_idempotency_key;
  IF FOUND THEN
    IF v_existing_hash IS DISTINCT FROM v_request_hash THEN
      RAISE EXCEPTION 'Idempotency key was already used for a different manual AR posting' USING errcode = '22023';
    END IF;
    RETURN jsonb_build_object(
      'success', true, 'transaction_id', v_existing_id, 'transaction_no', v_existing_trans_no,
      'ledger_entry_group_id', v_existing_group, 'amount', p_amount, 'customer_id', p_customer_id,
      'idempotent_replay', true
    );
  END IF;
  IF p_customer_id IS NULL THEN
    RAISE EXCEPTION 'Customer is required' USING errcode = '22023';
  END IF;

  v_created_at := coalesce(p_transaction_date, current_date)::timestamp AT TIME ZONE 'Asia/Yangon';

  SELECT p.id INTO v_profile_id
  FROM public.profiles p
  WHERE p.auth_user_id = auth.uid()::text
    AND p.company_id = v_company_id
    AND coalesce(p.is_deleted, false) = false
    AND coalesce(p.is_active, true) = true
  ORDER BY p.created_at NULLS LAST, p.id
  LIMIT 1;
  IF v_profile_id IS NULL THEN
    RAISE EXCEPTION 'Active staff profile not found' USING errcode = '42501';
  END IF;

  SELECT c.contact_name INTO v_customer_name
  FROM public.contacts c
  WHERE c.id = p_customer_id
    AND c.company_id = v_company_id
    AND lower(coalesce(c.contact_type, '')) IN ('customer', 'both')
    AND coalesce(c.is_deleted, false) = false
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Customer not found in current company' USING errcode = '42501';
  END IF;

  INSERT INTO public.transactions(
    id, company_id, customer_id, staff_id, total_amount, amount_received,
    is_posted, created_at, ledger_entry_group_id, payment_type, idempotency_key, request_hash
  ) VALUES (
    v_transaction_id, v_company_id, p_customer_id, v_profile_id, p_amount, 0,
    true, v_created_at, v_entry_group_id, 'credit', p_idempotency_key, v_request_hash
  );

  UPDATE public.contacts
  SET current_balance = coalesce(current_balance, 0) + p_amount
  WHERE id = p_customer_id AND company_id = v_company_id;

  INSERT INTO public.ledger(
    company_id, account_code, debit, credit, entry_group_id, ref_id, description, created_at
  ) VALUES
    (v_company_id, '1100', p_amount, 0, v_entry_group_id, v_transaction_id,
      'Manual AR - ' || v_customer_name || coalesce(' - ' || nullif(trim(p_notes), ''), ''), v_created_at),
    (v_company_id, '4000', 0, p_amount, v_entry_group_id, v_transaction_id,
      'Manual AR Revenue - ' || v_customer_name, v_created_at);

  SELECT trans_no INTO v_trans_no
  FROM public.transactions
  WHERE id = v_transaction_id AND company_id = v_company_id;

  RETURN jsonb_build_object(
    'success', true,
    'transaction_id', v_transaction_id,
    'transaction_no', v_trans_no,
    'ledger_entry_group_id', v_entry_group_id,
    'amount', p_amount,
    'customer_id', p_customer_id
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.rpc_record_expense_v2(
  p_idempotency_key text,
  p_expense_date date,
  p_category text,
  p_description text,
  p_amount numeric,
  p_paid_by text DEFAULT 'cash'::text,
  p_bank_account_id uuid DEFAULT NULL::uuid,
  p_ref_type text DEFAULT 'general'::text,
  p_ref_id uuid DEFAULT NULL::uuid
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
    v_expense_id, v_company_id, coalesce(p_expense_date, current_date), coalesce(p_category, 'Other'),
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

-- CREATE OR REPLACE preserves the deployed function ACLs and owners.


-- Manual stock adjustments must reject NaN as well as infinities. PostgreSQL
-- treats NaN as greater than zero, so the negative-stock guard alone is unsafe.
CREATE OR REPLACE FUNCTION public.rpc_adjust_product_stock_v2(
  p_product_id uuid,
  p_delta numeric,
  p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid := public.current_company_id();
  v_profile_id uuid;
  v_old_qty numeric;
  v_new_qty numeric;
  v_reason text := nullif(trim(p_reason), '');
BEGIN
  PERFORM public.fn_assert_manual_permission(array['products', 'inventory', 'grn']);
  IF v_company_id IS NULL THEN
    RAISE EXCEPTION 'No company context' USING errcode = '42501';
  END IF;
  IF p_product_id IS NULL OR p_delta IS NULL OR p_delta = 0
     OR p_delta::text IN ('NaN', 'Infinity', '-Infinity') THEN
    RAISE EXCEPTION 'Product and finite non-zero stock delta are required' USING errcode = '22023';
  END IF;
  IF v_reason IS NULL OR length(v_reason) > 500 THEN
    RAISE EXCEPTION 'A stock adjustment reason (max 500 characters) is required' USING errcode = '22023';
  END IF;

  SELECT coalesce(p.stock_qty, 0) INTO v_old_qty
  FROM public.products p
  WHERE p.id = p_product_id AND p.company_id = v_company_id AND coalesce(p.is_deleted, false) = false
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Product not found in current company' USING errcode = '42501';
  END IF;

  v_new_qty := v_old_qty + p_delta;
  IF v_new_qty < 0 OR v_new_qty::text IN ('NaN', 'Infinity', '-Infinity') THEN
    RAISE EXCEPTION 'Stock adjustment result must remain finite and non-negative' USING errcode = '22023';
  END IF;

  SELECT p.id INTO v_profile_id
  FROM public.profiles p
  WHERE p.auth_user_id = auth.uid()::text AND p.company_id = v_company_id
    AND coalesce(p.is_active, true) AND NOT coalesce(p.is_deleted, false)
  ORDER BY p.created_at NULLS LAST, p.id
  LIMIT 1;
  IF v_profile_id IS NULL THEN
    RAISE EXCEPTION 'Active staff profile not found' USING errcode = '42501';
  END IF;

  UPDATE public.products SET stock_qty = v_new_qty
  WHERE id = p_product_id AND company_id = v_company_id;
  INSERT INTO public.audit_events(company_id, user_id, event_name, payload_json)
  VALUES (v_company_id, v_profile_id, 'manual_stock_adjustment', jsonb_build_object(
    'product_id', p_product_id, 'previous_qty', v_old_qty, 'delta', p_delta,
    'new_qty', v_new_qty, 'reason', v_reason
  ));
  RETURN jsonb_build_object('success', true, 'product_id', p_product_id,
    'previous_qty', v_old_qty, 'delta', p_delta, 'new_qty', v_new_qty);
END;
$function$;
