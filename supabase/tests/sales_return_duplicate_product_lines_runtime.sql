\set ON_ERROR_STOP on
CREATE SCHEMA IF NOT EXISTS extensions;
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;
CREATE OR REPLACE FUNCTION public.uuid_generate_v4() RETURNS uuid LANGUAGE sql VOLATILE AS $$ SELECT gen_random_uuid() $$;
CREATE OR REPLACE FUNCTION public.current_company_id() RETURNS uuid LANGUAGE sql STABLE AS $$ SELECT nullif(current_setting('app.company_id',true),'')::uuid $$;
CREATE OR REPLACE FUNCTION public.fn_assert_manual_permission(p text[]) RETURNS void LANGUAGE plpgsql STABLE AS $$
BEGIN
 IF NOT (p <@ string_to_array(coalesce(current_setting('app.permissions',true),''),',')) THEN
  RAISE EXCEPTION 'Manual permission denied' USING ERRCODE='42501';
 END IF;
END $$;

CREATE TABLE public.transactions(id uuid PRIMARY KEY, company_id uuid NOT NULL, is_posted boolean NOT NULL, is_reversed boolean DEFAULT false, customer_id uuid);
CREATE TABLE public.transaction_items(transaction_id uuid NOT NULL, product_id uuid NOT NULL, quantity numeric NOT NULL, unit_price numeric NOT NULL, cost_at_sale numeric);
CREATE TABLE public.contacts(id uuid PRIMARY KEY, company_id uuid NOT NULL, is_deleted boolean DEFAULT false, current_balance numeric DEFAULT 0);
CREATE TABLE public.bank_accounts(id uuid PRIMARY KEY, company_id uuid NOT NULL, is_active boolean DEFAULT true, is_deleted boolean DEFAULT false, current_balance numeric DEFAULT 0);
CREATE TABLE public.products(id uuid PRIMARY KEY, company_id uuid NOT NULL, is_deleted boolean DEFAULT false, stock_qty numeric DEFAULT 0);
CREATE TABLE public.sales_returns(
 id uuid PRIMARY KEY, company_id uuid NOT NULL, original_transaction_id uuid, customer_id uuid,
 items jsonb NOT NULL, total_amount numeric NOT NULL, refund_method text NOT NULL,
 bank_account_id uuid, note text, ledger_entry_group_id uuid, is_voided boolean DEFAULT false,
 created_at timestamptz NOT NULL, idempotency_key text NOT NULL, request_hash text NOT NULL
);
CREATE UNIQUE INDEX sales_returns_idempotency_test_idx ON public.sales_returns(company_id,idempotency_key);
CREATE TABLE public.ledger(id bigserial PRIMARY KEY, company_id uuid NOT NULL, account_code text NOT NULL,
 debit numeric NOT NULL, credit numeric NOT NULL, entry_group_id uuid NOT NULL, ref_id uuid,
 description text, created_at timestamptz, bank_account_id uuid);
CREATE TABLE public.damaged_stock_dispositions(company_id uuid, transaction_id uuid, action text, damaged_stock_id uuid);
CREATE TABLE public.damaged_stock(id uuid PRIMARY KEY, company_id uuid, product_id uuid, qty numeric, qty_remaining numeric, disposition text);

-- Mirror the Production ledger guard: zero-value entries are invalid.
CREATE OR REPLACE FUNCTION public.test_reject_zero_ledger_rows() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
 IF (NEW.debit=0 AND NEW.credit=0) OR (NEW.debit>0 AND NEW.credit>0) THEN
  RAISE EXCEPTION 'Ledger entry must contain one positive debit or credit amount';
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER test_ledger_nonzero_guard BEFORE INSERT ON public.ledger
FOR EACH ROW EXECUTE FUNCTION public.test_reject_zero_ledger_rows();

\i supabase/migrations/20261226230000_sales_return_duplicate_product_lines.sql
\i supabase/migrations/20261231120000_sales_return_zero_cogs_ledger_guard.sql

SELECT set_config('app.company_id','11111111-1111-1111-1111-111111111111',false);
SELECT set_config('app.permissions','sales_return',false);
INSERT INTO public.contacts(id,company_id,current_balance) VALUES
 ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','11111111-1111-1111-1111-111111111111',100);
INSERT INTO public.bank_accounts(id,company_id,current_balance) VALUES
 ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','11111111-1111-1111-1111-111111111111',1000);
INSERT INTO public.products(id,company_id,stock_qty) VALUES
 ('cccccccc-cccc-cccc-cccc-cccccccccccc','11111111-1111-1111-1111-111111111111',10);
INSERT INTO public.transactions(id,company_id,is_posted,customer_id) VALUES
 ('dddddddd-dddd-dddd-dddd-dddddddddddd','11111111-1111-1111-1111-111111111111',true,'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'),
 ('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee','11111111-1111-1111-1111-111111111111',true,'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'),
 ('ffffffff-ffff-ffff-ffff-ffffffffffff','11111111-1111-1111-1111-111111111111',true,'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa');
-- The same POS product was posted on two separate source lines.
INSERT INTO public.transaction_items(transaction_id,product_id,quantity,unit_price,cost_at_sale) VALUES
 ('dddddddd-dddd-dddd-dddd-dddddddddddd','cccccccc-cccc-cccc-cccc-cccccccccccc',2,10,4),
 ('dddddddd-dddd-dddd-dddd-dddddddddddd','cccccccc-cccc-cccc-cccc-cccccccccccc',3,10,4),
 ('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee','cccccccc-cccc-cccc-cccc-cccccccccccc',2,10,4),
 ('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee','cccccccc-cccc-cccc-cccc-cccccccccccc',1,11,4),
 ('ffffffff-ffff-ffff-ffff-ffffffffffff','cccccccc-cccc-cccc-cccc-cccccccccccc',2,10,4),
 ('ffffffff-ffff-ffff-ffff-ffffffffffff','cccccccc-cccc-cccc-cccc-cccccccccccc',1,10,5);

DO $test$
DECLARE v jsonb; v_error text; v_group uuid; v_before_ledger bigint; v_before_returns bigint;
BEGIN
 v:=public.rpc_record_sales_return_v2(
  'duplicate-lines-credit-001','dddddddd-dddd-dddd-dddd-dddddddddddd',
  'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
  '[{"product_id":"cccccccc-cccc-cccc-cccc-cccccccccccc","return_qty":4,"unit_price":10}]',
  40,'credit',NULL,'duplicate POS line runtime'
 );
 IF coalesce((v->>'success')::boolean,false) IS NOT TRUE OR (v->>'cogs_reversed')::numeric<>16 THEN
  RAISE EXCEPTION 'Duplicate-line return amount/COGS mismatch: %',v;
 END IF;
 v_group:=(v->>'ledger_entry_group_id')::uuid;
 IF (SELECT stock_qty FROM public.products WHERE id='cccccccc-cccc-cccc-cccc-cccccccccccc')<>14 THEN
  RAISE EXCEPTION 'Stock was not restored by returned quantity';
 END IF;
 IF (SELECT count(*) FROM public.ledger WHERE entry_group_id=v_group)<>4 THEN
  RAISE EXCEPTION 'Credit return ledger entry count mismatch';
 END IF;
 IF (SELECT sum(debit) FROM public.ledger WHERE entry_group_id=v_group AND account_code='1200')<>16
    OR (SELECT sum(credit) FROM public.ledger WHERE entry_group_id=v_group AND account_code='5000')<>16
    OR (SELECT sum(debit) FROM public.ledger WHERE entry_group_id=v_group AND account_code='4000')<>40
    OR (SELECT sum(credit) FROM public.ledger WHERE entry_group_id=v_group AND account_code='1100')<>40 THEN
  RAISE EXCEPTION 'Credit return ledger amounts do not reconcile';
 END IF;
 IF (SELECT current_balance FROM public.contacts WHERE id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa')<>60 THEN
  RAISE EXCEPTION 'Customer credit balance was not reduced by refund amount';
 END IF;

 v_before_ledger:=(SELECT count(*) FROM public.ledger);
 v_before_returns:=(SELECT count(*) FROM public.sales_returns);
 v:=public.rpc_record_sales_return_v2(
  'duplicate-lines-credit-001','dddddddd-dddd-dddd-dddd-dddddddddddd',
  'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
  '[{"product_id":"cccccccc-cccc-cccc-cccc-cccccccccccc","return_qty":4,"unit_price":10}]',
  40,'credit',NULL,'duplicate POS line runtime'
 );
 IF coalesce((v->>'idempotent_replay')::boolean,false) IS NOT TRUE THEN
  RAISE EXCEPTION 'Exact idempotent replay was not recognized';
 END IF;
 IF (SELECT count(*) FROM public.ledger)<>v_before_ledger
    OR (SELECT count(*) FROM public.sales_returns)<>v_before_returns
    OR (SELECT stock_qty FROM public.products WHERE id='cccccccc-cccc-cccc-cccc-cccccccccccc')<>14 THEN
  RAISE EXCEPTION 'Idempotent replay repeated financial or stock side effects';
 END IF;

 v_error:=NULL;
 BEGIN
  PERFORM public.rpc_record_sales_return_v2(
   'duplicate-lines-over-limit','dddddddd-dddd-dddd-dddd-dddddddddddd',
   'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
   '[{"product_id":"cccccccc-cccc-cccc-cccc-cccccccccccc","return_qty":2,"unit_price":10}]',
   20,'credit',NULL,NULL
  );
 EXCEPTION WHEN OTHERS THEN v_error:=SQLERRM; END;
 IF v_error IS NULL OR v_error NOT LIKE 'Return quantity exceeds sold quantity%' THEN
  RAISE EXCEPTION 'Over-return did not fail at aggregate sold quantity boundary: %',v_error;
 END IF;

 v_error:=NULL;
 BEGIN
  PERFORM public.rpc_record_sales_return_v2(
   'duplicate-lines-inconsistent-price','eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee',
   'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
   '[{"product_id":"cccccccc-cccc-cccc-cccc-cccccccccccc","return_qty":1,"unit_price":10}]',
   10,'credit',NULL,NULL
  );
 EXCEPTION WHEN OTHERS THEN v_error:=SQLERRM; END;
 IF v_error IS NULL OR v_error NOT LIKE 'Original sale has inconsistent price or cost snapshots%' THEN
  RAISE EXCEPTION 'Inconsistent duplicate source prices did not fail closed: %',v_error;
 END IF;

 v_error:=NULL;
 BEGIN
  PERFORM public.rpc_record_sales_return_v2(
   'duplicate-lines-inconsistent-cost','ffffffff-ffff-ffff-ffff-ffffffffffff',
   'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
   '[{"product_id":"cccccccc-cccc-cccc-cccc-cccccccccccc","return_qty":1,"unit_price":10}]',
   10,'credit',NULL,NULL
  );
 EXCEPTION WHEN OTHERS THEN v_error:=SQLERRM; END;
 IF v_error IS NULL OR v_error NOT LIKE 'Original sale has inconsistent price or cost snapshots%' THEN
  RAISE EXCEPTION 'Inconsistent duplicate source costs did not fail closed: %',v_error;
 END IF;
END
$test$;

-- Cash refund verifies the bank-side financial path using the same aggregated source lines.
DO $cash$
DECLARE v jsonb; v_group uuid;
BEGIN
 v:=public.rpc_record_sales_return_v2(
  'duplicate-lines-cash-001','dddddddd-dddd-dddd-dddd-dddddddddddd',
  'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
  '[{"product_id":"cccccccc-cccc-cccc-cccc-cccccccccccc","return_qty":1,"unit_price":10}]',
  10,'cash','bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','cash refund'
 );
 v_group:=(v->>'ledger_entry_group_id')::uuid;
 IF (v->>'cogs_reversed')::numeric<>4 THEN RAISE EXCEPTION 'Cash return COGS mismatch'; END IF;
 IF (SELECT current_balance FROM public.bank_accounts WHERE id='bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb')<>990 THEN
  RAISE EXCEPTION 'Cash refund bank balance mismatch';
 END IF;
 IF (SELECT count(*) FROM public.ledger WHERE entry_group_id=v_group AND account_code='1001' AND credit=10)<>1 THEN
  RAISE EXCEPTION 'Cash refund ledger entry mismatch';
 END IF;
END
$cash$;


-- Anonymous POS cash refund with zero source cost: only non-zero ledger rows
-- may be inserted; inventory quantity is restored and bank balance reduced.
INSERT INTO public.transactions(id,company_id,is_posted,customer_id)
VALUES ('12121212-1212-1212-1212-121212121212','11111111-1111-1111-1111-111111111111',true,NULL);
INSERT INTO public.transaction_items(transaction_id,product_id,quantity,unit_price,cost_at_sale)
VALUES ('12121212-1212-1212-1212-121212121212','cccccccc-cccc-cccc-cccc-cccccccccccc',2,5,0);

DO $zero_cogs_anonymous_cash$
DECLARE v jsonb; v_group uuid;
BEGIN
 v:=public.rpc_record_sales_return_v2(
  'anonymous-zero-cogs-cash-001','12121212-1212-1212-1212-121212121212',
  NULL,
  '[{"product_id":"cccccccc-cccc-cccc-cccc-cccccccccccc","return_qty":1,"unit_price":5}]',
  5,'cash','bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','anonymous zero-cost cash refund'
 );
 v_group:=(v->>'ledger_entry_group_id')::uuid;
 IF coalesce((v->>'success')::boolean,false) IS NOT TRUE OR (v->>'cogs_reversed')::numeric<>0 THEN
  RAISE EXCEPTION 'Anonymous zero-COGS cash refund failed: %',v;
 END IF;
 IF (SELECT count(*) FROM public.ledger WHERE entry_group_id=v_group)<>2 THEN
  RAISE EXCEPTION 'Zero-COGS refund must post only revenue and bank rows';
 END IF;
 IF EXISTS (SELECT 1 FROM public.ledger WHERE entry_group_id=v_group AND debit=0 AND credit=0) THEN
  RAISE EXCEPTION 'Zero-value ledger row was emitted';
 END IF;
 IF (SELECT stock_qty FROM public.products WHERE id='cccccccc-cccc-cccc-cccc-cccccccccccc')<>16 THEN
  RAISE EXCEPTION 'Anonymous zero-COGS return did not restore inventory';
 END IF;
 IF (SELECT current_balance FROM public.bank_accounts WHERE id='bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb')<>985 THEN
  RAISE EXCEPTION 'Anonymous zero-COGS refund did not reduce bank balance';
 END IF;
END
$zero_cogs_anonymous_cash$;

SELECT 'sales_return_duplicate_product_lines_runtime: PASS' AS result;
