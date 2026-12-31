\ir pos_posting_production_reference_runtime.sql

-- Extend the canonical fixture with the authenticated v2 wrapper's dependencies.
DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN CREATE ROLE service_role NOLOGIN; END IF;
END
$roles$;

ALTER TABLE public.companies ADD COLUMN allow_price_edit boolean NOT NULL DEFAULT false;
ALTER TABLE public.companies ADD COLUMN name text DEFAULT 'POS Test Shop';
ALTER TABLE public.companies ADD COLUMN address text DEFAULT 'Test Address';
ALTER TABLE public.companies ADD COLUMN phone text DEFAULT '000000';
ALTER TABLE public.products ADD COLUMN selling_price numeric(18,2);
ALTER TABLE public.products ADD COLUMN name text DEFAULT 'POS Test Product';
ALTER TABLE public.contacts ADD COLUMN contact_type text;
ALTER TABLE public.contacts ADD COLUMN contact_name text DEFAULT 'POS Test Customer';
ALTER TABLE public.contacts ADD COLUMN is_deleted boolean NOT NULL DEFAULT false;
ALTER TABLE public.contacts ADD COLUMN IF NOT EXISTS is_blacklisted boolean NOT NULL DEFAULT false;
ALTER TABLE public.contacts ADD COLUMN IF NOT EXISTS credit_limit numeric(18,2) NOT NULL DEFAULT 0;
ALTER TABLE public.transactions ADD COLUMN IF NOT EXISTS payment_type text;
ALTER TABLE public.transactions ADD COLUMN IF NOT EXISTS bank_account_id uuid;
ALTER TABLE public.transactions ADD COLUMN IF NOT EXISTS is_reversed boolean NOT NULL DEFAULT false;
ALTER TABLE public.ledger ADD COLUMN IF NOT EXISTS bank_account_id uuid;

CREATE TABLE IF NOT EXISTS public.bank_accounts (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL,
  is_active boolean NOT NULL DEFAULT true,
  is_deleted boolean NOT NULL DEFAULT false,
  current_balance numeric(18,2) NOT NULL DEFAULT 0
);
ALTER TABLE public.bank_accounts
  ADD COLUMN IF NOT EXISTS is_active boolean NOT NULL DEFAULT true,
  ADD COLUMN IF NOT EXISTS is_deleted boolean NOT NULL DEFAULT false;

CREATE OR REPLACE FUNCTION public.fn_assert_manual_permission(p_modules text[])
RETURNS void LANGUAGE plpgsql SECURITY DEFINER
AS $stub$
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
END
$stub$;

UPDATE public.products
SET selling_price = 50
WHERE id = '30000000-0000-4000-8000-000000000001';

INSERT INTO public.profiles(id, auth_user_id, company_id, role, is_active, is_deleted)
VALUES (
  '20000000-0000-4000-8000-000000000002',
  '20000000-0000-4000-8000-000000000002',
  '10000000-0000-4000-8000-000000000001',
  'staff', true, false
);

INSERT INTO public.contacts(id, company_id, current_balance, contact_type, is_deleted)
VALUES (
  '50000000-0000-4000-8000-000000000001',
  '10000000-0000-4000-8000-000000000001',
  0, 'customer', false
);

INSERT INTO public.bank_accounts(id, company_id, current_balance)
VALUES (
  '60000000-0000-4000-8000-000000000001',
  '10000000-0000-4000-8000-000000000001',
  0
);

SELECT set_config('test.jwt_role', 'authenticated', false);
SELECT set_config('test.user_id', '20000000-0000-4000-8000-000000000002', false);
SELECT set_config('app.current_company_id', '', false);

\ir ../migrations/20261226100000_pos_idempotent_replay_recovery.sql
\ir ../migrations/20261228110000_pos_idempotency_auth_owner.sql
\ir ../migrations/20261227010000_pos_ledger_zero_value_guard_compatibility.sql
\ir ../migrations/20261227020000_pos_manual_posting_integrity_guard.sql
\ir ../migrations/20261231181103_pos_credit_control_guard.sql

DO $replay_tests$
DECLARE
  v_first jsonb;
  v_replay jsonb;
  v_tx uuid;
  v_stock numeric;
  v_ledger_count integer;
  v_bank_balance numeric;
  v_customer_balance numeric;
  v_draft jsonb;
BEGIN
  -- Cash: response-loss retry survives both a changed price and soft deletion.
  v_draft := '{
    "parties":{"customer_id":"","staff_profile_id":""},
    "totals":{"grand_total":50,"amount_paid":50},
    "payment":{"payment_type":"cash","bank_account_id":""},
    "lines":[{"product_id":"30000000-0000-4000-8000-000000000001","qty":1,"unit_price":50}]
  }'::jsonb;
  v_first := public.rpc_post_pos_sale_from_draft_v2(
    '70000000-0000-4000-8000-000000000001',
    'pos-v2-cash-replay-0001',
    v_draft
  );
  IF v_first->>'status' <> 'POSTED' THEN RAISE EXCEPTION 'Cash initial post failed: %', v_first; END IF;
  v_tx := (v_first->>'transaction_id')::uuid;
  SELECT stock_qty INTO v_stock FROM public.products
  WHERE id='30000000-0000-4000-8000-000000000001';
  SELECT count(*) INTO v_ledger_count FROM public.ledger;
  UPDATE public.products SET selling_price=999, is_deleted=true
  WHERE id='30000000-0000-4000-8000-000000000001';

  v_replay := public.rpc_get_pos_receipt_v1('70000000-0000-4000-8000-000000000001');
  IF v_replay->>'status' <> 'POSTED'
     OR v_replay->>'authUserId' <> '20000000-0000-4000-8000-000000000002'
     OR v_replay->>'companyId' <> '10000000-0000-4000-8000-000000000001'
     OR v_replay->>'companyName' <> 'POS Test Shop'
     OR (v_replay->>'totalAmount')::numeric IS DISTINCT FROM 50::numeric
     OR jsonb_array_length(v_replay->'items') <> 1
     OR v_replay->'items'->0->>'name' <> 'POS Test Product' THEN
    RAISE EXCEPTION 'Auth-scoped POS receipt recovery returned invalid data: %', v_replay;
  END IF;

  -- A second active profile for the same Auth user must not hide a valid receipt
  -- posted under the first profile, even when the second profile sorts first.
  INSERT INTO public.profiles(id, auth_user_id, company_id, role, is_active, is_deleted, created_at)
  VALUES (
    '10000000-0000-4000-8000-000000000002',
    '20000000-0000-4000-8000-000000000002',
    '10000000-0000-4000-8000-000000000001',
    'staff', true, false, '2000-01-01 00:00:00+00'
  );
  v_replay := public.rpc_get_pos_receipt_v1('70000000-0000-4000-8000-000000000001');
  IF v_replay->>'status' <> 'POSTED'
     OR (v_replay->>'transactionId')::uuid IS DISTINCT FROM v_tx THEN
    RAISE EXCEPTION 'Receipt recovery failed for a user with multiple active profiles: %', v_replay;
  END IF;

  v_replay := public.rpc_post_pos_sale_from_draft_v2(
    '70000000-0000-4000-8000-000000000001',
    'pos-v2-cash-replay-0001',
    v_draft
  );
  IF v_replay->>'status' <> 'POSTED'
     OR coalesce((v_replay->>'replayed')::boolean,false) IS NOT TRUE
     OR (v_replay->>'transaction_id')::uuid IS DISTINCT FROM v_tx THEN
    RAISE EXCEPTION 'Cash replay did not recover the original transaction: %', v_replay;
  END IF;
  -- A second authenticated Staff member in the same company cannot replay
  -- the first user's committed POS idempotency key.
  INSERT INTO public.profiles(id, auth_user_id, company_id, role, is_active, is_deleted)
  VALUES (
    '20000000-0000-4000-8000-000000000003',
    '20000000-0000-4000-8000-000000000003',
    '10000000-0000-4000-8000-000000000001',
    'staff', true, false
  );
  PERFORM set_config('test.user_id', '20000000-0000-4000-8000-000000000003', true);
  BEGIN
    PERFORM public.rpc_get_pos_receipt_v1('70000000-0000-4000-8000-000000000001');
    RAISE EXCEPTION 'Different authenticated user unexpectedly recovered a POS receipt';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;
  BEGIN
    PERFORM public.rpc_post_pos_sale_from_draft_v2(
      '70000000-0000-4000-8000-000000000001',
      'pos-v2-cash-replay-0001',
      v_draft
    );
    RAISE EXCEPTION 'Different authenticated user unexpectedly replayed a POS key';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;
  PERFORM set_config('test.user_id', '20000000-0000-4000-8000-000000000002', true);

  IF (SELECT stock_qty FROM public.products WHERE id='30000000-0000-4000-8000-000000000001') IS DISTINCT FROM v_stock
     OR (SELECT count(*) FROM public.ledger) <> v_ledger_count
     OR (SELECT count(*) FROM public.transactions) <> 2 THEN
    RAISE EXCEPTION 'Cash replay changed stock, ledger, or transaction count';
  END IF;
  UPDATE public.products SET selling_price=50, is_deleted=false
  WHERE id='30000000-0000-4000-8000-000000000001';

  -- A key cannot be rebound to another request or another payload.
  BEGIN
    PERFORM public.rpc_post_pos_sale_from_draft_v2(
      '70000000-0000-4000-8000-000000000099',
      'pos-v2-cash-replay-0001',
      v_draft
    );
    RAISE EXCEPTION 'Different request id unexpectedly reused a POS key';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;
  BEGIN
    v_draft := jsonb_set(v_draft, '{lines,0,unit_price}', '49'::jsonb);
    PERFORM public.rpc_post_pos_sale_from_draft_v2(
      '70000000-0000-4000-8000-000000000001',
      'pos-v2-cash-replay-0001',
      v_draft
    );
    RAISE EXCEPTION 'Different payload unexpectedly reused a POS key';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;
  v_draft := jsonb_set(v_draft, '{lines,0,unit_price}', '50'::jsonb);

  -- Bank: replay must not append a second reclassification or increment balance.
  v_draft := jsonb_set(v_draft, '{payment,payment_type}', '"bank"'::jsonb);
  v_draft := jsonb_set(v_draft, '{payment,bank_account_id}', '"60000000-0000-4000-8000-000000000001"'::jsonb);
  v_first := public.rpc_post_pos_sale_from_draft_v2(
    '70000000-0000-4000-8000-000000000002',
    'pos-v2-bank-replay-0002',
    v_draft
  );
  v_tx := (v_first->>'transaction_id')::uuid;
  SELECT current_balance INTO v_bank_balance FROM public.bank_accounts
  WHERE id='60000000-0000-4000-8000-000000000001';
  SELECT count(*) INTO v_ledger_count FROM public.ledger;
  v_replay := public.rpc_post_pos_sale_from_draft_v2(
    '70000000-0000-4000-8000-000000000002',
    'pos-v2-bank-replay-0002',
    v_draft
  );
  IF v_replay->>'status' <> 'POSTED' OR (v_replay->>'transaction_id')::uuid IS DISTINCT FROM v_tx
     OR coalesce((v_replay->>'replayed')::boolean,false) IS NOT TRUE
     OR (SELECT current_balance FROM public.bank_accounts WHERE id='60000000-0000-4000-8000-000000000001') IS DISTINCT FROM v_bank_balance
     OR (SELECT count(*) FROM public.ledger) <> v_ledger_count THEN
    RAISE EXCEPTION 'Bank replay duplicated ledger or bank balance effects: %', v_replay;
  END IF;

  -- Split-bank: only the paid portion is attributed to the bank, exactly once.
  v_draft := jsonb_set(v_draft, '{totals,grand_total}', '50'::jsonb);
  v_draft := jsonb_set(v_draft, '{totals,amount_paid}', '20'::jsonb);
  v_draft := jsonb_set(v_draft, '{payment,payment_type}', '"split"'::jsonb);
  v_draft := jsonb_set(v_draft, '{parties,customer_id}', '"50000000-0000-4000-8000-000000000001"'::jsonb);
  v_first := public.rpc_post_pos_sale_from_draft_v2(
    '70000000-0000-4000-8000-000000000003',
    'pos-v2-split-replay-0003',
    v_draft
  );
  v_tx := (v_first->>'transaction_id')::uuid;
  SELECT current_balance INTO v_bank_balance FROM public.bank_accounts
  WHERE id='60000000-0000-4000-8000-000000000001';
  SELECT count(*) INTO v_ledger_count FROM public.ledger;
  v_replay := public.rpc_post_pos_sale_from_draft_v2(
    '70000000-0000-4000-8000-000000000003',
    'pos-v2-split-replay-0003',
    v_draft
  );
  IF v_replay->>'status' <> 'POSTED' OR (v_replay->>'transaction_id')::uuid IS DISTINCT FROM v_tx
     OR coalesce((v_replay->>'replayed')::boolean,false) IS NOT TRUE
     OR (SELECT current_balance FROM public.bank_accounts WHERE id='60000000-0000-4000-8000-000000000001') IS DISTINCT FROM v_bank_balance
     OR (SELECT count(*) FROM public.ledger) <> v_ledger_count THEN
    RAISE EXCEPTION 'Split replay duplicated ledger or bank balance effects: %', v_replay;
  END IF;

  -- Credit: AR is increased once; replay must not create a second receivable.
  v_draft := jsonb_set(v_draft, '{totals,amount_paid}', '0'::jsonb);
  v_draft := jsonb_set(v_draft, '{payment,payment_type}', '"credit"'::jsonb);
  v_draft := jsonb_set(v_draft, '{payment,bank_account_id}', '""'::jsonb);
  v_first := public.rpc_post_pos_sale_from_draft_v2(
    '70000000-0000-4000-8000-000000000004',
    'pos-v2-credit-replay-0004',
    v_draft
  );
  v_tx := (v_first->>'transaction_id')::uuid;
  SELECT current_balance INTO v_customer_balance FROM public.contacts
  WHERE id='50000000-0000-4000-8000-000000000001';
  SELECT count(*) INTO v_ledger_count FROM public.ledger;
  v_replay := public.rpc_post_pos_sale_from_draft_v2(
    '70000000-0000-4000-8000-000000000004',
    'pos-v2-credit-replay-0004',
    v_draft
  );
  IF v_replay->>'status' <> 'POSTED' OR (v_replay->>'transaction_id')::uuid IS DISTINCT FROM v_tx
     OR coalesce((v_replay->>'replayed')::boolean,false) IS NOT TRUE
     OR (SELECT current_balance FROM public.contacts WHERE id='50000000-0000-4000-8000-000000000001') IS DISTINCT FROM v_customer_balance
     OR (SELECT count(*) FROM public.ledger) <> v_ledger_count THEN
    RAISE EXCEPTION 'Credit replay duplicated AR or ledger effects: %', v_replay;
  END IF;

  -- Zero-COGS cash sale: only nonzero cash and revenue legs are written;
  -- the production ledger guard rejects any attempted zero-value row.
  UPDATE public.products SET landing_cost=0
  WHERE id='30000000-0000-4000-8000-000000000001';
  v_draft := jsonb_set(v_draft, '{totals,amount_paid}', '50'::jsonb);
  v_draft := jsonb_set(v_draft, '{payment,payment_type}', '"cash"'::jsonb);
  v_draft := jsonb_set(v_draft, '{payment,bank_account_id}', '""'::jsonb);
  v_draft := jsonb_set(v_draft, '{parties,customer_id}', '""'::jsonb);
  v_first := public.rpc_post_pos_sale_from_draft_v2(
    '70000000-0000-4000-8000-000000000005',
    'pos-v2-zero-cogs-0005',
    v_draft
  );
  IF v_first->>'status' <> 'POSTED' OR (v_first->>'cogs')::numeric <> 0 THEN
    RAISE EXCEPTION 'Zero-COGS POS sale failed: %', v_first;
  END IF;
  v_tx := (v_first->>'transaction_id')::uuid;
  SELECT count(*) INTO v_ledger_count FROM public.ledger WHERE ref_id=v_tx;
  IF v_ledger_count <> 2
     OR EXISTS (SELECT 1 FROM public.ledger WHERE ref_id=v_tx AND (debit=0 AND credit=0)) THEN
    RAISE EXCEPTION 'Zero-COGS sale must contain exactly two positive ledger legs';
  END IF;
  v_replay := public.rpc_post_pos_sale_from_draft_v2(
    '70000000-0000-4000-8000-000000000005',
    'pos-v2-zero-cogs-0005',
    v_draft
  );
  IF v_replay->>'status' <> 'POSTED'
     OR coalesce((v_replay->>'replayed')::boolean,false) IS NOT TRUE
     OR (v_replay->>'transaction_id')::uuid IS DISTINCT FROM v_tx THEN
    RAISE EXCEPTION 'Zero-COGS sale replay failed semantic ledger validation: %', v_replay;
  END IF;

  RAISE NOTICE 'POS v2 replay runtime assertions passed with production ledger guard: cash, bank, split-bank, credit, zero-COGS, payload binding, changed price, soft deletion.';
END
$replay_tests$;

-- The canonical posting RPC remains service_role-only for trusted server
-- integrations. Such claims have no Auth actor and must remain non-replayable
-- through the user-scoped receipt endpoint without breaking the post itself.
SELECT set_config('test.jwt_role', 'service_role', false);
SELECT set_config('test.user_id', '', false);
SELECT set_config('app.current_company_id', '10000000-0000-4000-8000-000000000001', false);

DO $service_role_compat$
DECLARE
  v_result jsonb;
  v_actor uuid;
  v_tx_count integer;
  v_ledger_count integer;
  v_stock numeric;
BEGIN
  v_result := public.rpc_post_pos_sale_from_draft(
    '70000000-0000-4000-8000-000000000006',
    'pos-v2-service-role-0006',
    '{
      "parties":{"customer_id":"","staff_profile_id":"20000000-0000-4000-8000-000000000002"},
      "totals":{"grand_total":50,"amount_paid":50},
      "lines":[{"product_id":"30000000-0000-4000-8000-000000000001","qty":1,"unit_price":50}]
    }'::jsonb
  );
  IF v_result->>'status' <> 'POSTED' THEN
    RAISE EXCEPTION 'Trusted service-role POS posting regressed: %', v_result;
  END IF;

  SELECT actor_auth_user_id INTO v_actor
  FROM public.idempotency_keys
  WHERE company_id='10000000-0000-4000-8000-000000000001'
    AND scope='POS_SALE_POST'
    AND key='pos-v2-service-role-0006';
  IF v_actor IS NOT NULL THEN
    RAISE EXCEPTION 'Service-role POS claim must not be assigned a browser Auth actor';
  END IF;

  SELECT count(*) INTO v_tx_count FROM public.transactions;
  SELECT count(*) INTO v_ledger_count FROM public.ledger;
  SELECT stock_qty INTO v_stock FROM public.products
  WHERE id='30000000-0000-4000-8000-000000000001';

  -- The trusted service-role RPC owns its duplicate handling and must not be
  -- routed through the authenticated-user replay helper on retry.
  v_result := public.rpc_post_pos_sale_from_draft(
    '70000000-0000-4000-8000-000000000006',
    'pos-v2-service-role-0006',
    '{
      "parties":{"customer_id":"","staff_profile_id":"20000000-0000-4000-8000-000000000002"},
      "totals":{"grand_total":50,"amount_paid":50},
      "lines":[{"product_id":"30000000-0000-4000-8000-000000000001","qty":1,"unit_price":50}]
    }'::jsonb
  );
  IF v_result->>'status' <> 'DUPLICATE'
     OR (SELECT count(*) FROM public.transactions) <> v_tx_count
     OR (SELECT count(*) FROM public.ledger) <> v_ledger_count
     OR (SELECT stock_qty FROM public.products
         WHERE id='30000000-0000-4000-8000-000000000001') IS DISTINCT FROM v_stock THEN
    RAISE EXCEPTION 'Trusted service-role POS retry duplicated financial or stock effects: %', v_result;
  END IF;
END
$service_role_compat$;


-- Authenticated POS credit-control runtime coverage. All writes are confined
-- to this disposable PostgreSQL fixture.
SELECT set_config('test.jwt_role', 'authenticated', false);
SELECT set_config('test.user_id', '20000000-0000-4000-8000-000000000002', false);
SELECT set_config('app.current_company_id', '', false);

DO $credit_control_tests$
DECLARE
  v_draft jsonb;
  v_result jsonb;
  v_failed boolean;
  v_tx_count integer;
  v_ledger_count integer;
  v_stock numeric;
  v_balance numeric;
BEGIN
  -- Earlier replay/ledger tests intentionally consume this shared fixture product.
  -- Reset isolated stock before credit-control assertions begin.
  UPDATE public.products
  SET selling_price = 50, is_deleted = false, stock_qty = 100
  WHERE id = '30000000-0000-4000-8000-000000000001';
  UPDATE public.contacts
  SET is_blacklisted = true, credit_limit = 50, current_balance = 0
  WHERE id = '50000000-0000-4000-8000-000000000001';

  v_draft := '{
    "parties":{"customer_id":"50000000-0000-4000-8000-000000000001","staff_profile_id":""},
    "totals":{"grand_total":50,"amount_paid":0},
    "payment":{"payment_type":"credit","bank_account_id":""},
    "lines":[{"product_id":"30000000-0000-4000-8000-000000000001","qty":1,"unit_price":50}]
  }'::jsonb;

  SELECT count(*) INTO v_tx_count FROM public.transactions;
  SELECT count(*) INTO v_ledger_count FROM public.ledger;
  SELECT stock_qty INTO v_stock FROM public.products WHERE id='30000000-0000-4000-8000-000000000001';
  v_failed := false;
  BEGIN
    PERFORM public.rpc_post_pos_sale_from_draft_v2(
      '71000000-0000-4000-8000-000000000001','pos-credit-blacklist-0001',v_draft
    );
  EXCEPTION WHEN check_violation THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'Blacklisted customer credit sale unexpectedly succeeded'; END IF;
  IF (SELECT count(*) FROM public.transactions) <> v_tx_count
     OR (SELECT count(*) FROM public.ledger) <> v_ledger_count
     OR (SELECT stock_qty FROM public.products WHERE id='30000000-0000-4000-8000-000000000001') IS DISTINCT FROM v_stock
     OR (SELECT current_balance FROM public.contacts WHERE id='50000000-0000-4000-8000-000000000001') <> 0 THEN
    RAISE EXCEPTION 'Blacklisted credit rejection left transaction, ledger, stock, or AR side effects';
  END IF;

  -- A credit sale exactly at the configured limit is allowed.
  UPDATE public.contacts SET is_blacklisted=false, credit_limit=50, current_balance=0
  WHERE id='50000000-0000-4000-8000-000000000001';
  v_result := public.rpc_post_pos_sale_from_draft_v2(
    '71000000-0000-4000-8000-000000000002','pos-credit-boundary-0002',v_draft
  );
  IF v_result->>'status' <> 'POSTED'
     OR (SELECT current_balance FROM public.contacts WHERE id='50000000-0000-4000-8000-000000000001') <> 50 THEN
    RAISE EXCEPTION 'Credit sale exactly at the limit was not accepted: %', v_result;
  END IF;

  -- Split sale consumes only its unpaid amount; 50 + 30 reaches limit 80 exactly.
  UPDATE public.contacts SET credit_limit=80
  WHERE id='50000000-0000-4000-8000-000000000001';
  v_draft := jsonb_set(v_draft, '{totals,amount_paid}', '20'::jsonb);
  v_draft := jsonb_set(v_draft, '{payment,payment_type}', '"split"'::jsonb);
  v_result := public.rpc_post_pos_sale_from_draft_v2(
    '71000000-0000-4000-8000-000000000003','pos-credit-split-boundary-0003',v_draft
  );
  IF v_result->>'status' <> 'POSTED'
     OR (SELECT current_balance FROM public.contacts WHERE id='50000000-0000-4000-8000-000000000001') <> 80 THEN
    RAISE EXCEPTION 'Split sale should consume only the unpaid 30 and reach the limit: %', v_result;
  END IF;

  -- One additional unit of unpaid credit is rejected without any side effects.
  v_draft := jsonb_set(v_draft, '{totals,amount_paid}', '49'::jsonb);
  SELECT count(*) INTO v_tx_count FROM public.transactions;
  SELECT count(*) INTO v_ledger_count FROM public.ledger;
  SELECT stock_qty INTO v_stock FROM public.products WHERE id='30000000-0000-4000-8000-000000000001';
  v_failed := false;
  BEGIN
    PERFORM public.rpc_post_pos_sale_from_draft_v2(
      '71000000-0000-4000-8000-000000000004','pos-credit-over-limit-0004',v_draft
    );
  EXCEPTION WHEN check_violation THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'Credit amount above limit unexpectedly succeeded'; END IF;
  IF (SELECT count(*) FROM public.transactions) <> v_tx_count
     OR (SELECT count(*) FROM public.ledger) <> v_ledger_count
     OR (SELECT stock_qty FROM public.products WHERE id='30000000-0000-4000-8000-000000000001') IS DISTINCT FROM v_stock
     OR (SELECT current_balance FROM public.contacts WHERE id='50000000-0000-4000-8000-000000000001') <> 80 THEN
    RAISE EXCEPTION 'Over-limit rejection left transaction, ledger, stock, or AR side effects';
  END IF;

  -- Blacklist blocks only new credit exposure; fully paid cash sale remains allowed.
  UPDATE public.contacts SET is_blacklisted=true
  WHERE id='50000000-0000-4000-8000-000000000001';
  v_draft := jsonb_set(v_draft, '{totals,amount_paid}', '50'::jsonb);
  v_draft := jsonb_set(v_draft, '{payment,payment_type}', '"cash"'::jsonb);
  v_result := public.rpc_post_pos_sale_from_draft_v2(
    '71000000-0000-4000-8000-000000000005','pos-blacklist-cash-0005',v_draft
  );
  IF v_result->>'status' <> 'POSTED'
     OR (SELECT current_balance FROM public.contacts WHERE id='50000000-0000-4000-8000-000000000001') <> 80 THEN
    RAISE EXCEPTION 'Blacklist incorrectly blocked fully paid cash sale or changed AR: %', v_result;
  END IF;

  -- A zero limit retains the established unlimited-credit convention.
  UPDATE public.contacts SET is_blacklisted=false, credit_limit=0
  WHERE id='50000000-0000-4000-8000-000000000001';
  v_draft := jsonb_set(v_draft, '{totals,amount_paid}', '0'::jsonb);
  v_draft := jsonb_set(v_draft, '{payment,payment_type}', '"credit"'::jsonb);
  v_result := public.rpc_post_pos_sale_from_draft_v2(
    '71000000-0000-4000-8000-000000000006','pos-credit-unlimited-0006',v_draft
  );
  IF v_result->>'status' <> 'POSTED'
     OR (SELECT current_balance FROM public.contacts WHERE id='50000000-0000-4000-8000-000000000001') <> 130 THEN
    RAISE EXCEPTION 'Zero credit limit no longer behaves as unlimited: %', v_result;
  END IF;

  -- An already committed request remains replayable after the customer is
  -- subsequently blacklisted; replay must not post or charge AR a second time.
  UPDATE public.contacts SET is_blacklisted=true
  WHERE id='50000000-0000-4000-8000-000000000001';
  v_balance := (SELECT current_balance FROM public.contacts WHERE id='50000000-0000-4000-8000-000000000001');
  v_result := public.rpc_post_pos_sale_from_draft_v2(
    '71000000-0000-4000-8000-000000000006','pos-credit-unlimited-0006',v_draft
  );
  IF v_result->>'status' <> 'POSTED'
     OR coalesce((v_result->>'replayed')::boolean,false) IS NOT TRUE
     OR (SELECT current_balance FROM public.contacts WHERE id='50000000-0000-4000-8000-000000000001') IS DISTINCT FROM v_balance THEN
    RAISE EXCEPTION 'Committed credit replay was blocked or duplicated AR after blacklist: %', v_result;
  END IF;

  UPDATE public.contacts SET is_blacklisted=false, credit_limit=-1
  WHERE id='50000000-0000-4000-8000-000000000001';
  v_failed := false;
  BEGIN
    PERFORM public.rpc_post_pos_sale_from_draft_v2(
      '71000000-0000-4000-8000-000000000007','pos-credit-invalid-limit-0007',v_draft
    );
  EXCEPTION WHEN check_violation THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'Negative credit limit configuration did not fail closed'; END IF;

  -- PostgreSQL numeric NaN sorts above finite values. A NaN credit limit
  -- must not turn the configured ceiling into an accidental unlimited limit.
  UPDATE public.contacts SET is_blacklisted=false, credit_limit='NaN'::numeric, current_balance=0
  WHERE id='50000000-0000-4000-8000-000000000001';
  v_failed := false;
  BEGIN
    PERFORM public.rpc_post_pos_sale_from_draft_v2(
      '71000000-0000-4000-8000-000000000012','pos-credit-nan-limit-0012',v_draft
    );
  EXCEPTION WHEN check_violation THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'NaN credit limit did not fail closed'; END IF;

  -- A NaN customer balance is invalid too; it must never be used to authorize
  -- new credit exposure.
  UPDATE public.contacts SET credit_limit=50, current_balance='NaN'::numeric
  WHERE id='50000000-0000-4000-8000-000000000001';
  v_failed := false;
  BEGIN
    PERFORM public.rpc_post_pos_sale_from_draft_v2(
      '71000000-0000-4000-8000-000000000013','pos-credit-nan-balance-0013',v_draft
    );
  EXCEPTION WHEN check_violation THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'NaN customer balance did not fail closed'; END IF;

  -- Both contacts share current_balance across AR and AP. Until an AR-only
  -- opening/subledger source is approved, credit must fail closed regardless
  -- of whether the scalar is AP-only or a mixture of AR and AP. Fully paid cash
  -- remains unaffected by the guard.
  UPDATE public.contacts
  SET contact_type='both', is_blacklisted=false, credit_limit=50, current_balance=1000
  WHERE id='50000000-0000-4000-8000-000000000001';
  v_draft := jsonb_set(v_draft, '{totals,amount_paid}', '0'::jsonb);
  v_draft := jsonb_set(v_draft, '{payment,payment_type}', '"credit"'::jsonb);
  v_failed := false;
  BEGIN
    PERFORM public.rpc_post_pos_sale_from_draft_v2(
      '71000000-0000-4000-8000-000000000008','pos-credit-both-ap-only-0008',v_draft
    );
  EXCEPTION WHEN check_violation THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'Both-contact credit with AP-only shared balance did not fail closed'; END IF;

  UPDATE public.contacts SET current_balance=1100
  WHERE id='50000000-0000-4000-8000-000000000001';
  v_failed := false;
  BEGIN
    PERFORM public.rpc_post_pos_sale_from_draft_v2(
      '71000000-0000-4000-8000-000000000009','pos-credit-both-ar-ap-0009',v_draft
    );
  EXCEPTION WHEN check_violation THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'Both-contact credit with mixed AR/AP balance did not fail closed'; END IF;

  -- Simulate AP settlement reducing the shared scalar: it must not make
  -- Both-contact POS credit eligible.
  UPDATE public.contacts SET current_balance=100
  WHERE id='50000000-0000-4000-8000-000000000001';
  v_failed := false;
  BEGIN
    PERFORM public.rpc_post_pos_sale_from_draft_v2(
      '71000000-0000-4000-8000-000000000010','pos-credit-both-after-ap-pay-0010',v_draft
    );
  EXCEPTION WHEN check_violation THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'AP balance change incorrectly enabled Both-contact credit'; END IF;

  -- A fully paid cash sale for a Both contact is still allowed.
  v_draft := jsonb_set(v_draft, '{totals,amount_paid}', '50'::jsonb);
  v_draft := jsonb_set(v_draft, '{payment,payment_type}', '"cash"'::jsonb);
  v_result := public.rpc_post_pos_sale_from_draft_v2(
    '71000000-0000-4000-8000-000000000011','pos-both-cash-paid-0011',v_draft
  );
  IF v_result->>'status' <> 'POSTED' THEN
    RAISE EXCEPTION 'Fully paid cash sale for Both contact was incorrectly blocked: %', v_result;
  END IF;

  UPDATE public.contacts SET contact_type='customer', current_balance=0, credit_limit=0
  WHERE id='50000000-0000-4000-8000-000000000001';

  RAISE NOTICE 'POS credit-control runtime assertions passed: blacklist, exact limit, split unpaid amount, over-limit rollback, cash exception, zero-limit compatibility, replay, invalid limit, Both-contact fail-closed cases.';
END
$credit_control_tests$;
