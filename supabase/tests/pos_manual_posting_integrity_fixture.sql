-- Isolated PostgreSQL 17 fixture for source-scoped POS / Manual AR posting integrity.
CREATE SCHEMA IF NOT EXISTS extensions;
CREATE EXTENSION IF NOT EXISTS "uuid-ossp" WITH SCHEMA extensions;
DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN; END IF;
END
$roles$;

CREATE TABLE public.contacts (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL
);
INSERT INTO public.contacts(id,company_id)
VALUES ('50000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'),
       ('50000000-0000-4000-8000-000000000002','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb');

CREATE TABLE public.bank_accounts (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL,
  is_active boolean NOT NULL DEFAULT true,
  is_deleted boolean NOT NULL DEFAULT false
);

CREATE TABLE public.products (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL,
  is_deleted boolean NOT NULL DEFAULT false
);
INSERT INTO public.products(id,company_id) VALUES
 ('20000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'),
 ('20000000-0000-4000-8000-000000000002','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb');

CREATE TABLE public.transactions (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL,
  customer_id uuid,
  staff_id uuid,
  trans_no text,
  total_amount numeric(18,2) NOT NULL,
  amount_received numeric(18,2) NOT NULL DEFAULT 0,
  is_posted boolean NOT NULL DEFAULT false,
  is_reversed boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now(),
  ledger_entry_group_id uuid,
  payment_type text,
  bank_account_id uuid,
  idempotency_key text,
  request_hash text
);
CREATE TABLE public.transaction_items (
  id uuid PRIMARY KEY DEFAULT extensions.uuid_generate_v4(),
  transaction_id uuid NOT NULL REFERENCES public.transactions(id),
  product_id uuid NOT NULL,
  quantity numeric(18,2) NOT NULL,
  unit_price numeric(18,2) NOT NULL,
  cost_at_sale numeric(18,4) NOT NULL DEFAULT 0
);
CREATE TABLE public.ledger (
  id uuid PRIMARY KEY DEFAULT extensions.uuid_generate_v4(),
  company_id uuid NOT NULL,
  account_code text NOT NULL,
  debit numeric(18,2) NOT NULL DEFAULT 0,
  credit numeric(18,2) NOT NULL DEFAULT 0,
  entry_group_id uuid NOT NULL,
  ref_id uuid,
  reversal_of_entry_group_id uuid,
  bank_account_id uuid
);

-- Pre-existing legacy posted row: no source marker and intentionally incomplete.
INSERT INTO public.transactions(id,company_id,total_amount,amount_received,is_posted,ledger_entry_group_id)
VALUES ('10000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',25,0,true,NULL);

CREATE OR REPLACE FUNCTION public.rpc_post_pos_sale_from_draft(
  p_request_id uuid, p_idempotency_key text, p_draft jsonb
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,extensions,public,pg_temp AS $fn$
DECLARE
  v_trans_id uuid := extensions.uuid_generate_v4();
  v_entry_group_id uuid := extensions.uuid_generate_v4();
  v_company_id uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  v_customer_id uuid;
  v_staff_id uuid;
  v_grand_total numeric(18,2) := coalesce((p_draft->>'total')::numeric,100);
  v_amount_paid numeric(18,2) := coalesce((p_draft->>'paid')::numeric,100);
  v_occurred_at timestamptz := now();
BEGIN
  INSERT INTO public.transactions(id, company_id, customer_id, staff_id, total_amount, amount_received, is_posted, created_at, ledger_entry_group_id)
  VALUES (v_trans_id, v_company_id, v_customer_id, v_staff_id, v_grand_total, v_amount_paid, true, v_occurred_at, v_entry_group_id);

  INSERT INTO public.transaction_items(transaction_id,product_id,quantity,unit_price,cost_at_sale)
  VALUES (v_trans_id,'20000000-0000-4000-8000-000000000001',1,v_grand_total,20);

  IF v_amount_paid > 0 THEN
    INSERT INTO public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id)
    VALUES(v_company_id,'1001',v_amount_paid,0,v_entry_group_id,v_trans_id);
  END IF;
  IF v_grand_total-v_amount_paid > 0 THEN
    INSERT INTO public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id)
    VALUES(v_company_id,'1100',v_grand_total-v_amount_paid,0,v_entry_group_id,v_trans_id);
  END IF;
  IF v_grand_total > 0 THEN
    INSERT INTO public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id)
    VALUES(v_company_id,'4000',0,v_grand_total,v_entry_group_id,v_trans_id);
  END IF;
  IF 20 > 0 THEN
    INSERT INTO public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id)
    VALUES(v_company_id,'5000',20,0,v_entry_group_id,v_trans_id),
          (v_company_id,'1200',0,20,v_entry_group_id,v_trans_id);
  END IF;
  RETURN jsonb_build_object('transaction_id',v_trans_id,'entry_group_id',v_entry_group_id);
END
$fn$;

CREATE OR REPLACE FUNCTION public.rpc_record_sale(
  p_company_id uuid,p_customer_id uuid,p_staff_id uuid,p_items jsonb,p_payment_type text,p_amount_received numeric
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,extensions,public,pg_temp AS $fn$
DECLARE
  v_trans_id uuid := extensions.uuid_generate_v4();
  v_entry_group uuid := extensions.uuid_generate_v4();
  v_trans_no text := 'LEGACY-POS';
  v_total_amount numeric(18,2) := 30;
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
  INSERT INTO public.transaction_items(transaction_id,product_id,quantity,unit_price,cost_at_sale)
  VALUES(v_trans_id,'20000000-0000-4000-8000-000000000001',1,30,5);
  INSERT INTO public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id)
  VALUES(p_company_id,'1001',30,0,v_entry_group,v_trans_id),
        (p_company_id,'4000',0,30,v_entry_group,v_trans_id),
        (p_company_id,'5000',5,0,v_entry_group,v_trans_id),
        (p_company_id,'1200',0,5,v_entry_group,v_trans_id);
  RETURN jsonb_build_object('transaction_id',v_trans_id);
END
$fn$;

CREATE OR REPLACE FUNCTION public.rpc_create_manual_ar(
  p_idempotency_key text,p_customer_id uuid,p_amount numeric,p_transaction_date date,p_notes text
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,extensions,public,pg_temp AS $fn$
DECLARE
  v_transaction_id uuid := extensions.uuid_generate_v4();
  v_entry_group_id uuid := extensions.uuid_generate_v4();
  v_company_id uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  v_profile_id uuid := '30000000-0000-4000-8000-000000000001';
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
  INSERT INTO public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id)
  VALUES(v_company_id,'1100',p_amount,0,v_entry_group_id,v_transaction_id),
        (v_company_id,'4000',0,p_amount,v_entry_group_id,v_transaction_id);
  RETURN jsonb_build_object('transaction_id',v_transaction_id);
END
$fn$;
