-- Enforce customer blacklist and credit limits inside the authenticated POS posting boundary.
-- Customer row locking serializes concurrent credit sales for the same customer.
-- Existing committed idempotent replays intentionally bypass current mutable credit rules.
CREATE OR REPLACE FUNCTION public.rpc_post_pos_sale_from_draft_v2(
  p_request_id uuid,
  p_idempotency_key text,
  p_draft jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'extensions', 'public', 'pg_temp'
AS $function$
DECLARE
  v_company uuid := public.current_company_id();
  v_profile_id uuid;
  v_draft jsonb := p_draft;
  v_allow_price_edit boolean := false;
  v_line jsonb;
  v_line_product uuid;
  v_line_qty numeric(18,2);
  v_line_price numeric(18,2);
  v_product_price numeric(18,2);
  v_line_total numeric(18,2) := 0;
  v_result jsonb;
  v_replay jsonb;
  v_tx uuid;
  v_bank uuid;
  v_type text := lower(coalesce(p_draft #>> '{payment,payment_type}', 'cash'));
  v_paid numeric(18,2) := coalesce(nullif(p_draft #>> '{totals,amount_paid}', '')::numeric(18,2), 0);
  v_total numeric(18,2) := coalesce(nullif(p_draft #>> '{totals,grand_total}', '')::numeric(18,2), 0);
  v_customer uuid := nullif(p_draft #>> '{parties,customer_id}', '')::uuid;
  v_customer_blacklisted boolean := false;
  v_customer_credit_limit numeric(18,2) := 0;
  v_customer_balance numeric(18,2) := 0;
  v_ar numeric(18,2) := 0;
  v_existing_type text;
  v_existing_bank uuid;
  v_customer_type text;
BEGIN
  PERFORM public.fn_assert_manual_permission(array['pos']);
  IF v_company IS NULL THEN RAISE EXCEPTION 'No company context'; END IF;

  SELECT p.id INTO v_profile_id
  FROM public.profiles p
  WHERE p.auth_user_id = auth.uid()::text
    AND p.company_id = v_company
    AND coalesce(p.is_active, true) = true
    AND coalesce(p.is_deleted, false) = false
  ORDER BY p.created_at NULLS LAST, p.id
  LIMIT 1;
  IF v_profile_id IS NULL THEN
    RAISE EXCEPTION 'Active staff profile not found' USING ERRCODE = '42501';
  END IF;

  IF p_request_id IS NULL OR p_idempotency_key IS NULL OR length(p_idempotency_key) < 8 THEN
    RAISE EXCEPTION 'Missing/invalid POS request identity';
  END IF;
  IF jsonb_typeof(p_draft) IS DISTINCT FROM 'object' THEN
    RAISE EXCEPTION 'POS draft must be an object';
  END IF;
  IF jsonb_typeof(p_draft->'lines') IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Draft.lines must be an array';
  END IF;
  IF jsonb_array_length(p_draft->'lines') = 0 THEN
    RAISE EXCEPTION 'Draft must contain at least one sale line';
  END IF;

  -- Serialize retries sharing a company/idempotency key.
  PERFORM pg_advisory_xact_lock(hashtextextended(v_company::text || ':POS_SALE_POST:' || p_idempotency_key, 0));

  v_replay := public.fn_replay_pos_sale_from_idempotency(
    v_company, p_request_id, p_idempotency_key, p_draft
  );
  IF v_replay IS NOT NULL THEN
    RETURN v_replay;
  END IF;

  v_draft := jsonb_set(
    jsonb_set(coalesce(v_draft, '{}'::jsonb), '{parties}', coalesce(v_draft->'parties', '{}'::jsonb), true),
    '{parties,staff_profile_id}',
    to_jsonb(v_profile_id::text),
    true
  );

  SELECT coalesce(c.allow_price_edit, false) INTO v_allow_price_edit
  FROM public.companies c WHERE c.id = v_company;

  FOR v_line IN SELECT * FROM jsonb_array_elements(v_draft->'lines')
  LOOP
    v_line_product := nullif(v_line->>'product_id', '')::uuid;
    v_line_qty := coalesce(nullif(v_line->>'qty', '')::numeric(18,2), 0);
    v_line_price := coalesce(nullif(v_line->>'unit_price', '')::numeric(18,2), 0);
    IF v_line_product IS NULL OR v_line_qty <= 0 OR v_line_price < 0 THEN
      RAISE EXCEPTION 'Invalid sale line';
    END IF;

    SELECT p.selling_price INTO v_product_price
    FROM public.products p
    WHERE p.id = v_line_product
      AND p.company_id = v_company
      AND coalesce(p.is_deleted, false) = false;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Product not found in current company';
    END IF;
    IF NOT v_allow_price_edit AND abs(v_line_price - v_product_price) > 0.01 THEN
      RAISE EXCEPTION 'Price override is not allowed for this company';
    END IF;

    v_line_total := v_line_total + (v_line_qty * v_line_price);
  END LOOP;

  IF abs(v_line_total - v_total) > 0.05 THEN
    RAISE EXCEPTION 'Draft line total does not match grand_total';
  END IF;

  IF v_customer IS NOT NULL THEN
    SELECT coalesce(c.is_blacklisted, false),
           coalesce(c.credit_limit, 0),
           coalesce(c.current_balance, 0),
           lower(coalesce(c.contact_type, ''))
      INTO v_customer_blacklisted, v_customer_credit_limit, v_customer_balance, v_customer_type
    FROM public.contacts c
    WHERE c.id = v_customer
      AND c.company_id = v_company
      AND lower(coalesce(c.contact_type, '')) IN ('customer', 'both')
      AND coalesce(c.is_deleted, false) = false
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Customer not found in current company';
    END IF;
  END IF;

  IF v_type NOT IN ('cash', 'bank', 'credit', 'split') THEN
    RAISE EXCEPTION 'payment_type must be cash, bank, credit or split';
  END IF;
  IF v_total <= 0 OR v_paid < 0 OR v_paid > v_total THEN
    RAISE EXCEPTION 'Invalid payment amount';
  END IF;
  IF v_type IN ('cash', 'bank') AND v_paid <> v_total THEN
    RAISE EXCEPTION 'Cash and bank sales must be paid in full; use split or credit for outstanding balances';
  END IF;
  IF v_type IN ('credit', 'split') AND v_customer IS NULL THEN
    RAISE EXCEPTION 'Customer is required for credit or split sale';
  END IF;
  IF v_type = 'credit' AND v_paid <> 0 THEN
    RAISE EXCEPTION 'Credit sale must have amount_paid = 0';
  END IF;
  IF v_type = 'split' AND (v_paid <= 0 OR v_paid >= v_total) THEN
    RAISE EXCEPTION 'Split sale requires partial payment between zero and grand_total';
  END IF;

  -- Only the unpaid portion consumes customer credit. The locked row keeps
  -- concurrent POS credit/split checkouts from exceeding the configured limit.
  v_ar := v_total - v_paid;
  IF v_ar > 0 THEN
    -- contacts.current_balance is shared by AR and AP for contact_type='both'.
    -- No approved AR-only opening-balance subledger exists yet, so never use
    -- that mixed scalar to authorize new credit exposure. Fully paid sales remain valid.
    IF v_customer_type = 'both' THEN
      RAISE EXCEPTION 'POS_CREDIT_BOTH_CUSTOMER_UNSUPPORTED' USING ERRCODE = '23514';
    END IF;
    IF v_customer_blacklisted THEN
      RAISE EXCEPTION 'POS_CREDIT_CUSTOMER_BLACKLISTED' USING ERRCODE = '23514';
    END IF;
    -- PostgreSQL numeric NaN compares greater than finite values, so a NaN
    -- credit limit would otherwise bypass the upper-bound comparison. Reject
    -- non-finite values explicitly; numeric(18,2) casts also fail closed for infinities.
    IF v_customer_credit_limit = 'NaN'::numeric THEN
      RAISE EXCEPTION 'POS_CREDIT_LIMIT_INVALID' USING ERRCODE = '23514';
    END IF;
    IF v_customer_balance = 'NaN'::numeric THEN
      RAISE EXCEPTION 'POS_CREDIT_LIMIT_INVALID' USING ERRCODE = '23514';
    END IF;
    IF v_customer_credit_limit < 0 THEN
      RAISE EXCEPTION 'POS_CREDIT_LIMIT_INVALID' USING ERRCODE = '23514';
    END IF;
    IF v_customer_credit_limit > 0
       AND v_customer_balance + v_ar > v_customer_credit_limit THEN
      RAISE EXCEPTION 'POS_CREDIT_LIMIT_EXCEEDED' USING ERRCODE = '23514';
    END IF;
  END IF;

  IF v_type = 'bank' OR (v_type = 'split' AND nullif(p_draft #>> '{payment,bank_account_id}', '') IS NOT NULL) THEN
    v_bank := nullif(p_draft #>> '{payment,bank_account_id}', '')::uuid;
    IF v_bank IS NULL THEN RAISE EXCEPTION 'Bank account is required'; END IF;
    PERFORM 1 FROM public.bank_accounts
      WHERE id = v_bank AND company_id = v_company AND is_active = true AND is_deleted = false
      FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Bank account not found or inactive'; END IF;
  END IF;

  v_result := public.rpc_post_pos_sale_from_draft(p_request_id, p_idempotency_key, v_draft);
  IF coalesce(v_result->>'status', '') = 'DUPLICATE' THEN
    v_replay := public.fn_replay_pos_sale_from_idempotency(
      v_company, p_request_id, p_idempotency_key, p_draft
    );
    IF v_replay IS NULL THEN
      RAISE EXCEPTION 'POS duplicate could not be reconciled to a committed sale'
        USING ERRCODE = '40001';
    END IF;
    RETURN v_replay;
  END IF;
  IF coalesce(v_result->>'status', '') <> 'POSTED' THEN RETURN v_result; END IF;
  v_tx := (v_result->>'transaction_id')::uuid;

  SELECT payment_type, bank_account_id INTO v_existing_type, v_existing_bank
  FROM public.transactions WHERE id = v_tx AND company_id = v_company FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Posted transaction not found in current company'; END IF;

  IF v_type = 'bank' THEN
    UPDATE public.transactions SET bank_account_id = v_bank, payment_type = 'bank'
    WHERE id = v_tx AND company_id = v_company;
    IF v_existing_type IS DISTINCT FROM 'bank' OR v_existing_bank IS DISTINCT FROM v_bank THEN
      INSERT INTO public.ledger(
        company_id, account_code, debit, credit, entry_group_id, ref_id, bank_account_id, description
      ) VALUES
        (v_company, '1001', 0, v_paid, (v_result->>'entry_group_id')::uuid, v_tx, null,
          'POS Bank Reclassification - reverse cash'),
        (v_company, '1001', v_paid, 0, (v_result->>'entry_group_id')::uuid, v_tx, v_bank,
          'POS Bank Reclassification - bank receipt');
      UPDATE public.bank_accounts SET current_balance = coalesce(current_balance, 0) + v_paid
      WHERE id = v_bank AND company_id = v_company;
    END IF;
  ELSIF v_type = 'split' THEN
    UPDATE public.transactions SET bank_account_id = v_bank, payment_type = 'split'
    WHERE id = v_tx AND company_id = v_company;
    IF v_bank IS NOT NULL AND (v_existing_type IS DISTINCT FROM 'split' OR v_existing_bank IS DISTINCT FROM v_bank) THEN
      INSERT INTO public.ledger(
        company_id, account_code, debit, credit, entry_group_id, ref_id, bank_account_id, description
      ) VALUES
        (v_company, '1001', 0, v_paid, (v_result->>'entry_group_id')::uuid, v_tx, null,
          'POS Split Reclassification - reverse cash'),
        (v_company, '1001', v_paid, 0, (v_result->>'entry_group_id')::uuid, v_tx, v_bank,
          'POS Split Reclassification - bank receipt');
      UPDATE public.bank_accounts SET current_balance = coalesce(current_balance, 0) + v_paid
      WHERE id = v_bank AND company_id = v_company;
    END IF;
  ELSIF v_type = 'credit' THEN
    UPDATE public.transactions SET payment_type = 'credit', bank_account_id = null
    WHERE id = v_tx AND company_id = v_company;
  ELSE
    UPDATE public.transactions SET payment_type = 'cash', bank_account_id = null
    WHERE id = v_tx AND company_id = v_company;
  END IF;

  RETURN v_result;
END
$function$;

REVOKE ALL ON FUNCTION public.rpc_post_pos_sale_from_draft_v2(uuid, text, jsonb)
  FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.rpc_post_pos_sale_from_draft_v2(uuid, text, jsonb)
  TO authenticated;
