-- Production-reference runtime fixture for the canonical POS posting RPC.
-- Definitions below were read from Production with pg_get_functiondef on 2026-12-15.
-- This is a disposable test copy, NOT a migration and NOT a source-of-truth migration.
-- The canonical RPC fixture includes the POS item-total rejection introduced by the corresponding source-controlled migration.

CREATE SCHEMA IF NOT EXISTS auth;
CREATE SCHEMA IF NOT EXISTS extensions;
CREATE EXTENSION IF NOT EXISTS "uuid-ossp" WITH SCHEMA extensions;

CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE
AS $$ SELECT nullif(current_setting('test.user_id', true), '')::uuid $$;

CREATE OR REPLACE FUNCTION auth.jwt()
RETURNS jsonb LANGUAGE sql STABLE
AS $$ SELECT jsonb_build_object('role', nullif(current_setting('test.jwt_role', true), '')) $$;

CREATE TABLE public.companies (
  id uuid PRIMARY KEY,
  allow_negative_stock boolean NOT NULL DEFAULT false
);
CREATE TABLE public.profiles (
  id uuid PRIMARY KEY,
  auth_user_id text,
  company_id uuid NOT NULL,
  role text,
  is_active boolean DEFAULT true,
  is_deleted boolean DEFAULT false,
  pin_change_required boolean DEFAULT false,
  created_at timestamptz DEFAULT now()
);
CREATE TABLE public.contacts (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL,
  current_balance numeric(18,2) NOT NULL DEFAULT 0
);
CREATE TABLE public.products (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL,
  stock_qty numeric(18,2) NOT NULL,
  landing_cost numeric(18,4) NOT NULL DEFAULT 0,
  is_deleted boolean NOT NULL DEFAULT false
);
CREATE TABLE public.idempotency_keys (
  id uuid PRIMARY KEY DEFAULT extensions.uuid_generate_v4(),
  company_id uuid NOT NULL,
  scope text NOT NULL,
  key text NOT NULL,
  first_request_id uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(company_id, scope, key)
);
CREATE TABLE public.transactions (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL,
  customer_id uuid,
  staff_id uuid,
  trans_no text,
  total_amount numeric(18,2) NOT NULL,
  amount_received numeric(18,2) NOT NULL,
  is_posted boolean NOT NULL,
  is_reversed boolean NOT NULL DEFAULT false,
  payment_type text,
  bank_account_id uuid,
  idempotency_key text,
  request_hash text,
  created_at timestamptz NOT NULL,
  ledger_entry_group_id uuid NOT NULL
);
CREATE TABLE public.transaction_items (
  id uuid PRIMARY KEY,
  transaction_id uuid NOT NULL,
  product_id uuid NOT NULL,
  quantity numeric(18,2) NOT NULL,
  unit_price numeric(18,2) NOT NULL,
  cost_at_sale numeric(18,4) NOT NULL
);
CREATE TABLE public.ledger (
  id uuid PRIMARY KEY DEFAULT extensions.uuid_generate_v4(),
  company_id uuid NOT NULL,
  account_code text NOT NULL,
  debit numeric(18,2) NOT NULL DEFAULT 0,
  credit numeric(18,2) NOT NULL DEFAULT 0,
  entry_group_id uuid NOT NULL,
  ref_id uuid,
  description text,
  bank_account_id uuid,
  reversal_of_entry_group_id uuid,
  reversal_reason text
);
CREATE TABLE public.bank_accounts (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL,
  current_balance numeric(18,2) NOT NULL DEFAULT 0
);
CREATE TABLE public.chart_of_accounts (
  code text PRIMARY KEY,
  account_type text NOT NULL
);
CREATE TABLE public.company_chart_of_accounts (
  company_id uuid NOT NULL,
  code text NOT NULL,
  account_type text NOT NULL,
  is_active boolean NOT NULL DEFAULT true,
  PRIMARY KEY(company_id, code)
);
CREATE TABLE public.grn (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL,
  ledger_entry_group_id uuid
);
CREATE TABLE public.audit_events (
  id uuid PRIMARY KEY DEFAULT extensions.uuid_generate_v4(),
  company_id uuid NOT NULL,
  user_id uuid,
  request_id uuid,
  event_name text NOT NULL,
  payload_json jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE OR REPLACE FUNCTION public.current_company_id()
 RETURNS uuid
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public', 'pg_temp'
AS $function$
  select case
    when auth.jwt() ->> 'role' = 'service_role'
      then nullif(current_setting('app.current_company_id', true), '')::uuid
    else (
      select case when coalesce(p.pin_change_required,false) then null else p.company_id end
      from public.profiles p
      where p.auth_user_id = auth.uid()::text
        and coalesce(p.is_deleted, false) = false
        and coalesce(p.is_active, true) = true
      order by p.created_at nulls last, p.id
      limit 1
    )
  end;
$function$;


CREATE OR REPLACE FUNCTION public.current_user_role()
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public', 'pg_temp'
AS $function$
  select case when coalesce(p.pin_change_required,false) then null else p.role end
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and coalesce(p.is_deleted, false) = false
    and coalesce(p.is_active, true) = true
  order by p.created_at nulls last, p.id
  limit 1;
$function$;


CREATE OR REPLACE FUNCTION public.fn_assert_same_company(p_table text, p_id uuid, p_company_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO 'pg_catalog', 'extensions', 'public', 'pg_temp'
AS $function$
DECLARE
  v_ok boolean;
BEGIN
  IF p_id IS NULL THEN
    RETURN;
  END IF;

  EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I WHERE id = $1 AND company_id = $2)', p_table)
    INTO v_ok
    USING p_id, p_company_id;

  IF NOT v_ok THEN
    RAISE EXCEPTION 'Cross-tenant or missing reference: % id=%', p_table, p_id
      USING ERRCODE = '42501';
  END IF;
END;
$function$;


CREATE OR REPLACE FUNCTION public.fn_claim_idempotency(p_company_id uuid, p_scope text, p_key text, p_request_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SET search_path TO 'pg_catalog', 'extensions', 'public', 'pg_temp'
AS $function$
BEGIN
  INSERT INTO public.idempotency_keys(company_id, scope, key, first_request_id)
  VALUES (p_company_id, p_scope, p_key, p_request_id)
  ON CONFLICT (company_id, scope, key) DO NOTHING;

  RETURN FOUND;
END;
$function$;


CREATE OR REPLACE FUNCTION public.rpc_post_pos_sale_from_draft(p_request_id uuid, p_idempotency_key text, p_draft jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'extensions', 'public', 'pg_temp'
AS $function$
DECLARE
  v_company_id uuid := public.current_company_id();
  v_profile_id uuid;
  v_role text := public.current_user_role();
  v_ok boolean;
  v_customer_id uuid;
  v_staff_id uuid;
  v_occurred_at timestamptz;
  v_external_ref text;
  v_trans_id uuid := uuid_generate_v4();
  v_entry_group_id uuid := uuid_generate_v4();
  v_items_total numeric(18,2) := 0;
  v_grand_total numeric(18,2) := 0;
  v_amount_paid numeric(18,2) := 0;
  v_ar numeric(18,2) := 0;
  v_neg_allowed boolean := false;
  v_line jsonb;
  v_qty numeric(18,2);
  v_unit_price numeric(18,2);
  v_cost numeric(18,4);
  v_cogs numeric(18,2) := 0;
  v_product_id uuid;
  v_available numeric(18,2);
BEGIN
  IF v_company_id IS NULL THEN
    RAISE EXCEPTION 'No company context';
  END IF;

  IF p_request_id IS NULL THEN
    RAISE EXCEPTION 'Missing request_id';
  END IF;

  IF p_idempotency_key IS NULL OR length(p_idempotency_key) < 8 THEN
    RAISE EXCEPTION 'Missing/invalid idempotency_key';
  END IF;

  v_ok := public.fn_claim_idempotency(v_company_id, 'POS_SALE_POST', p_idempotency_key, p_request_id);
  IF NOT v_ok THEN
    RETURN jsonb_build_object('status','DUPLICATE','request_id',p_request_id);
  END IF;

  v_customer_id := NULLIF((p_draft #>> '{parties,customer_id}'),'')::uuid;
  v_staff_id := NULLIF((p_draft #>> '{parties,staff_profile_id}'),'')::uuid;
  v_occurred_at := COALESCE(NULLIF((p_draft #>> '{occurred_at}'),'' )::timestamptz, now());
  v_external_ref := NULLIF((p_draft #>> '{references,external_ref}'),'');
  v_grand_total := COALESCE(NULLIF((p_draft #>> '{totals,grand_total}'),'' )::numeric(18,2), 0);
  v_amount_paid := COALESCE(NULLIF((p_draft #>> '{totals,amount_paid}'),'' )::numeric(18,2), 0);

  IF v_grand_total < 0 OR v_amount_paid < 0 THEN
    RAISE EXCEPTION 'Totals must be non-negative';
  END IF;

  IF v_amount_paid > v_grand_total THEN
    RAISE EXCEPTION 'amount_paid cannot exceed grand_total';
  END IF;

  v_ar := v_grand_total - v_amount_paid;

  PERFORM public.fn_assert_same_company('contacts', v_customer_id, v_company_id);
  PERFORM public.fn_assert_same_company('profiles', v_staff_id, v_company_id);

  SELECT allow_negative_stock INTO v_neg_allowed
  FROM public.companies
  WHERE id = v_company_id;

  IF jsonb_typeof(p_draft->'lines') IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Draft.lines must be an array';
  END IF;

  IF jsonb_array_length(p_draft->'lines') = 0 THEN
    RAISE EXCEPTION 'No sale lines';
  END IF;

  INSERT INTO public.transactions(id, company_id, customer_id, staff_id, total_amount, amount_received, is_posted, created_at, ledger_entry_group_id)
  VALUES (v_trans_id, v_company_id, v_customer_id, v_staff_id, v_grand_total, v_amount_paid, true, v_occurred_at, v_entry_group_id);

  FOR v_line IN SELECT * FROM jsonb_array_elements(p_draft->'lines')
  LOOP
    v_product_id := NULLIF((v_line->>'product_id'),'')::uuid;
    v_qty := COALESCE(NULLIF((v_line->>'qty'),'' )::numeric(18,2), 0);
    v_unit_price := COALESCE(NULLIF((v_line->>'unit_price'),'' )::numeric(18,2), 0);

    IF v_product_id IS NULL THEN
      RAISE EXCEPTION 'Missing product_id in line';
    END IF;

    IF v_qty <= 0 THEN
      RAISE EXCEPTION 'qty must be > 0';
    END IF;

    IF v_unit_price < 0 THEN
      RAISE EXCEPTION 'unit_price must be >= 0';
    END IF;

    PERFORM public.fn_assert_same_company('products', v_product_id, v_company_id);

    SELECT stock_qty, landing_cost INTO v_available, v_cost
    FROM public.products
    WHERE id = v_product_id
      AND company_id = v_company_id
      AND is_deleted = false
    FOR UPDATE;

    IF v_available IS NULL THEN
      RAISE EXCEPTION 'Product not found or deleted: %', v_product_id;
    END IF;

    IF (NOT v_neg_allowed) AND v_available < v_qty THEN
      RAISE EXCEPTION 'Stock out for product % (available %, requested %)', v_product_id, v_available, v_qty;
    END IF;

    UPDATE public.products
    SET stock_qty = stock_qty - v_qty
    WHERE id = v_product_id
      AND company_id = v_company_id;

    v_items_total := v_items_total + (v_qty * v_unit_price);
    v_cogs := v_cogs + (v_qty * COALESCE(v_cost,0));

    INSERT INTO public.transaction_items(id, transaction_id, product_id, quantity, unit_price, cost_at_sale)
    VALUES (uuid_generate_v4(), v_trans_id, v_product_id, v_qty, v_unit_price, COALESCE(v_cost,0));
  END LOOP;

  -- A posted sale must reconcile exactly to its source item lines.
  IF abs(v_items_total - v_grand_total) > 0.05 THEN
    RAISE EXCEPTION 'POS sale item total (%) does not match grand total (%)',
      v_items_total, v_grand_total
      USING ERRCODE = '22000';
  END IF;

  IF v_customer_id IS NOT NULL AND v_ar > 0 THEN
    UPDATE public.contacts
    SET current_balance = current_balance + v_ar
    WHERE id = v_customer_id
      AND company_id = v_company_id;
  END IF;

  -- The central ledger guard rejects zero-value rows. Omit absent legs;
  -- preserve exact account totals and the balanced journal.
  INSERT INTO public.ledger(company_id, account_code, debit, credit, entry_group_id, ref_id, description)
  SELECT v_company_id, '1001', v_amount_paid, 0, v_entry_group_id, v_trans_id, 'POS Sale - Cash received'
  WHERE v_amount_paid > 0;
  INSERT INTO public.ledger(company_id, account_code, debit, credit, entry_group_id, ref_id, description)
  SELECT v_company_id, '1100', v_ar, 0, v_entry_group_id, v_trans_id, 'POS Sale - Accounts receivable'
  WHERE v_ar > 0;
  INSERT INTO public.ledger(company_id, account_code, debit, credit, entry_group_id, ref_id, description)
  SELECT v_company_id, '4000', 0, v_grand_total, v_entry_group_id, v_trans_id, 'POS Sale - Revenue'
  WHERE v_grand_total > 0;
  INSERT INTO public.ledger(company_id, account_code, debit, credit, entry_group_id, ref_id, description)
  SELECT v_company_id, '5000', v_cogs, 0, v_entry_group_id, v_trans_id, 'POS Sale - COGS'
  WHERE v_cogs > 0;
  INSERT INTO public.ledger(company_id, account_code, debit, credit, entry_group_id, ref_id, description)
  SELECT v_company_id, '1200', 0, v_cogs, v_entry_group_id, v_trans_id, 'POS Sale - Inventory reduction'
  WHERE v_cogs > 0;

  INSERT INTO public.audit_events(company_id, user_id, request_id, event_name, payload_json)
  VALUES (
    v_company_id,
    (SELECT id FROM public.profiles WHERE auth_user_id = auth.uid()::text LIMIT 1),
    p_request_id,
    'POS_SALE_POSTED',
    jsonb_build_object(
      'transaction_id', v_trans_id,
      'entry_group_id', v_entry_group_id,
      'grand_total', v_grand_total,
      'amount_paid', v_amount_paid,
      'ar', v_ar,
      'cogs', v_cogs,
      'external_ref', v_external_ref
    )
  );

  RETURN jsonb_build_object(
    'status','POSTED',
    'request_id', p_request_id,
    'transaction_id', v_trans_id,
    'entry_group_id', v_entry_group_id,
    'grand_total', v_grand_total,
    'amount_paid', v_amount_paid,
    'ar', v_ar,
    'cogs', v_cogs
  );

EXCEPTION
  WHEN others THEN
    INSERT INTO public.audit_events(company_id, user_id, request_id, event_name, payload_json)
    VALUES (
      v_company_id,
      (SELECT id FROM public.profiles WHERE auth_user_id = auth.uid()::text LIMIT 1),
      p_request_id,
      'POS_SALE_POST_FAILED',
      jsonb_build_object('error', SQLERRM, 'draft', p_draft)
    );
    RAISE;
END;
$function$;


-- Minimal legacy/Manual AR writer definitions let the posting-integrity migration
-- patch every production transaction-creation path in this isolated fixture.
CREATE OR REPLACE FUNCTION public.rpc_record_sale(
  p_company_id uuid, p_customer_id uuid, p_staff_id uuid,
  p_items jsonb, p_payment_type text, p_amount_received numeric
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,extensions,public,pg_temp
AS $writer$
DECLARE
  v_trans_id uuid := uuid_generate_v4();
  v_entry_group uuid := uuid_generate_v4();
  v_trans_no text := 'LEGACY-FIXTURE';
  v_total_amount numeric(18,2) := 1;
BEGIN
  INSERT INTO transactions (
    id, company_id, customer_id, staff_id, trans_no,
    total_amount, amount_received, is_posted, ledger_entry_group_id, created_at
  ) VALUES (
    v_trans_id, p_company_id, p_customer_id, p_staff_id, v_trans_no,
    v_total_amount,
    CASE WHEN p_payment_type = 'cash' THEN v_total_amount ELSE COALESCE(p_amount_received, 0) END,
    true, v_entry_group, now()
  );
  RETURN jsonb_build_object('transaction_id',v_trans_id);
END;
$writer$;

CREATE OR REPLACE FUNCTION public.rpc_create_manual_ar(
  p_idempotency_key text, p_customer_id uuid, p_amount numeric,
  p_transaction_date date DEFAULT CURRENT_DATE, p_notes text DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,extensions,public,pg_temp
AS $writer$
DECLARE
  v_transaction_id uuid := uuid_generate_v4();
  v_entry_group_id uuid := uuid_generate_v4();
  v_company_id uuid := '10000000-0000-4000-8000-000000000001';
  v_profile_id uuid;
  v_created_at timestamptz := now();
  v_request_hash text := 'fixture-hash';
BEGIN
  INSERT INTO public.transactions(
    id, company_id, customer_id, staff_id, total_amount, amount_received,
    is_posted, created_at, ledger_entry_group_id, payment_type, idempotency_key, request_hash
  ) VALUES (
    v_transaction_id, v_company_id, p_customer_id, v_profile_id, p_amount, 0,
    true, v_created_at, v_entry_group_id, 'credit', p_idempotency_key, v_request_hash
  );
  RETURN jsonb_build_object('transaction_id',v_transaction_id);
END;
$writer$;

-- Install the original replay helper in this isolated fixture so the forward
-- compatibility migration exercises both canonical posting and replay patches.
\ir ../migrations/20261226100000_pos_idempotent_replay_recovery.sql

INSERT INTO public.companies(id, allow_negative_stock) VALUES
 ('10000000-0000-4000-8000-000000000001', false),
 ('10000000-0000-4000-8000-000000000002', false);
INSERT INTO public.chart_of_accounts(code, account_type) VALUES
 ('1001','asset'),('1100','asset'),('1200','asset'),('4000','income'),('5000','expense');
INSERT INTO public.company_chart_of_accounts(company_id, code, account_type)
SELECT '10000000-0000-4000-8000-000000000001', code, account_type
FROM public.chart_of_accounts;
\ir ../migrations/20261218120000_ledger_insert_reversal_integrity.sql
INSERT INTO public.profiles(id, auth_user_id, company_id, role) VALUES
 ('20000000-0000-4000-8000-000000000001', 'test-auth-user', '10000000-0000-4000-8000-000000000001', 'staff');
INSERT INTO public.products(id, company_id, stock_qty, landing_cost) VALUES
 ('30000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', 10, 15),
 ('30000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000002', 10, 9),
 ('30000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000001', 0, 7),
 ('30000000-0000-4000-8000-000000000004', '10000000-0000-4000-8000-000000000001', 1, 4);

SELECT set_config('test.jwt_role', 'service_role', false);
SELECT set_config('app.current_company_id', '10000000-0000-4000-8000-000000000001', false);
SELECT set_config('test.user_id', '', false);

DO $runtime$
DECLARE
  v_result jsonb;
  v_tx uuid;
  v_group uuid;
  v_count integer;
  v_debit numeric(18,2);
  v_credit numeric(18,2);
BEGIN
  -- Happy path: stock decrement, cost snapshot, ledger balance and audit.
  v_result := public.rpc_post_pos_sale_from_draft(
    '40000000-0000-4000-8000-000000000001',
    'pos-runtime-key-0001',
    '{"parties":{"staff_profile_id":"20000000-0000-4000-8000-000000000001"},"totals":{"grand_total":100,"amount_paid":100},"lines":[{"product_id":"30000000-0000-4000-8000-000000000001","qty":2,"unit_price":50}]}'
  );
  IF v_result->>'status' <> 'POSTED' OR (v_result->>'cogs')::numeric <> 30 THEN
    RAISE EXCEPTION 'Happy-path posting/COGS failed: %', v_result;
  END IF;
  v_tx := (v_result->>'transaction_id')::uuid;
  v_group := (v_result->>'entry_group_id')::uuid;
  IF (SELECT stock_qty FROM public.products WHERE id='30000000-0000-4000-8000-000000000001') <> 8 THEN
    RAISE EXCEPTION 'Stock decrement did not persist';
  END IF;
  IF (SELECT cost_at_sale FROM public.transaction_items WHERE transaction_id=v_tx) <> 15 THEN
    RAISE EXCEPTION 'COGS snapshot did not preserve landing_cost';
  END IF;
  SELECT sum(debit), sum(credit) INTO v_debit, v_credit FROM public.ledger WHERE entry_group_id=v_group;
  IF v_debit <> 130 OR v_credit <> 130 THEN
    RAISE EXCEPTION 'Ledger group is not balanced: debit %, credit %', v_debit, v_credit;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.audit_events WHERE request_id='40000000-0000-4000-8000-000000000001' AND event_name='POS_SALE_POSTED') THEN
    RAISE EXCEPTION 'POS_SALE_POSTED audit event missing';
  END IF;

  -- Idempotent replay must not post a second sale or decrement stock again.
  v_result := public.rpc_post_pos_sale_from_draft(
    '40000000-0000-4000-8000-000000000001',
    'pos-runtime-key-0001',
    '{"totals":{"grand_total":100,"amount_paid":100},"lines":[{"product_id":"30000000-0000-4000-8000-000000000001","qty":2,"unit_price":50}]}'
  );
  IF v_result->>'status' <> 'DUPLICATE' THEN
    RAISE EXCEPTION 'Duplicate idempotency replay was not rejected: %', v_result;
  END IF;
  IF (SELECT count(*) FROM public.transactions) <> 1 OR
     (SELECT stock_qty FROM public.products WHERE id='30000000-0000-4000-8000-000000000001') <> 8 THEN
    RAISE EXCEPTION 'Duplicate replay changed financial or stock state';
  END IF;

  -- Item/transaction total mismatch must reject atomically before any sale is committed.
  BEGIN
    PERFORM public.rpc_post_pos_sale_from_draft(
      '40000000-0000-4000-8000-000000000002',
      'pos-runtime-key-0002',
      '{"totals":{"grand_total":40,"amount_paid":40},"lines":[{"product_id":"30000000-0000-4000-8000-000000000001","qty":1,"unit_price":50}]}'
    );
    RAISE EXCEPTION 'Item total mismatch unexpectedly posted';
  EXCEPTION WHEN OTHERS THEN
    IF position('POS sale item total' in SQLERRM) <> 1 THEN RAISE; END IF;
  END;
  IF (SELECT count(*) FROM public.transactions) <> 1 OR
     (SELECT stock_qty FROM public.products WHERE id='30000000-0000-4000-8000-000000000001') <> 8 OR
     (SELECT count(*) FROM public.ledger) <> 4 OR
     EXISTS (SELECT 1 FROM public.idempotency_keys WHERE key='pos-runtime-key-0002') THEN
    RAISE EXCEPTION 'Rejected total mismatch left transaction, stock, ledger, or idempotency changes';
  END IF;
  IF EXISTS (SELECT 1 FROM public.audit_events WHERE request_id='40000000-0000-4000-8000-000000000002' AND event_name IN ('POS_SALE_POSTED','POS_SALE_TOTAL_MISMATCH')) THEN
    RAISE EXCEPTION 'Rejected total mismatch left a posted or mismatch audit event';
  END IF;

  -- Cross-tenant product references must fail and leave no committed transaction.
  BEGIN
    PERFORM public.rpc_post_pos_sale_from_draft(
      '40000000-0000-4000-8000-000000000003',
      'pos-runtime-key-0003',
      '{"totals":{"grand_total":9,"amount_paid":9},"lines":[{"product_id":"30000000-0000-4000-8000-000000000002","qty":1,"unit_price":9}]}'
    );
    RAISE EXCEPTION 'Cross-tenant product reference unexpectedly succeeded';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
  IF EXISTS (SELECT 1 FROM public.audit_events WHERE request_id='40000000-0000-4000-8000-000000000003' AND event_name='POS_SALE_POSTED') THEN
    RAISE EXCEPTION 'Cross-tenant reference created a posted sale';
  END IF;

  -- A later line fails after an earlier product update; the whole sale must roll back.
  BEGIN
    PERFORM public.rpc_post_pos_sale_from_draft(
      '40000000-0000-4000-8000-000000000004',
      'pos-runtime-key-0004',
      '{"totals":{"grand_total":75,"amount_paid":75},"lines":[{"product_id":"30000000-0000-4000-8000-000000000001","qty":1,"unit_price":5},{"product_id":"30000000-0000-4000-8000-000000000003","qty":1,"unit_price":70}]}'
    );
    RAISE EXCEPTION 'Out-of-stock second line unexpectedly succeeded';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM = 'Out-of-stock second line unexpectedly succeeded' THEN RAISE; END IF;
  END;
  IF EXISTS (SELECT 1 FROM public.audit_events WHERE request_id='40000000-0000-4000-8000-000000000004' AND event_name='POS_SALE_POST_FAILED') THEN
    RAISE EXCEPTION 'Expected failed-post audit to roll back with the failed statement';
  END IF;
  IF (SELECT stock_qty FROM public.products WHERE id='30000000-0000-4000-8000-000000000001') <> 8 THEN
    RAISE EXCEPTION 'Earlier valid line stock decrement was not rolled back';
  END IF;
  IF (SELECT stock_qty FROM public.products WHERE id='30000000-0000-4000-8000-000000000003') <> 0 THEN
    RAISE EXCEPTION 'Failed sale unexpectedly changed out-of-stock product';
  END IF;
  IF EXISTS (SELECT 1 FROM public.idempotency_keys WHERE key='pos-runtime-key-0004') THEN
    RAISE EXCEPTION 'Failed sale unexpectedly retained its idempotency claim';
  END IF;
  IF (SELECT count(*) FROM public.ledger) <> 4 THEN
    RAISE EXCEPTION 'Failed sale unexpectedly retained partial ledger rows';
  END IF;

  RAISE NOTICE 'POS production-reference runtime assertions passed; mismatch rejection, atomic rollback, and failed-audit rollback reproduced.';
END;
$runtime$;
