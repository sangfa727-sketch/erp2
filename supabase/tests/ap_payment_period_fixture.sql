\set ON_ERROR_STOP on
\ir ar_payment_period_fixture.sql

CREATE SCHEMA IF NOT EXISTS extensions;
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;

CREATE OR REPLACE FUNCTION public.uuid_generate_v4()
RETURNS uuid LANGUAGE sql VOLATILE
AS $fn$ SELECT gen_random_uuid() $fn$;

CREATE OR REPLACE FUNCTION public.current_company_id()
RETURNS uuid LANGUAGE sql STABLE
AS $fn$ SELECT nullif(current_setting('app.company_id', true), '')::uuid $fn$;

CREATE OR REPLACE FUNCTION public.fn_assert_manual_permission(text[])
RETURNS void LANGUAGE sql STABLE
AS $fn$ SELECT NULL::void $fn$;

CREATE TABLE public.contacts (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL REFERENCES public.companies(id),
  contact_name text NOT NULL,
  contact_type text NOT NULL,
  current_balance numeric NOT NULL DEFAULT 0,
  is_deleted boolean NOT NULL DEFAULT false
);

CREATE TABLE public.purchases (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL REFERENCES public.companies(id),
  supplier_id uuid NOT NULL REFERENCES public.contacts(id),
  grand_total numeric,
  items_total numeric,
  amount_paid numeric DEFAULT 0,
  is_received boolean DEFAULT false,
  ledger_entry_group_id uuid
);

CREATE TABLE public.grn (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL REFERENCES public.companies(id),
  purchase_id uuid
);

CREATE TABLE public.damaged_stock_supplier_returns (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL REFERENCES public.companies(id),
  source_grn_id uuid,
  disposition_id uuid,
  credit_note_amount numeric DEFAULT 0
);

CREATE TABLE public.bank_accounts (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL REFERENCES public.companies(id),
  is_active boolean NOT NULL DEFAULT true,
  is_deleted boolean NOT NULL DEFAULT false,
  current_balance numeric NOT NULL DEFAULT 0
);

CREATE TABLE public.ledger (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  company_id uuid NOT NULL REFERENCES public.companies(id),
  account_code text NOT NULL,
  debit numeric NOT NULL DEFAULT 0,
  credit numeric NOT NULL DEFAULT 0,
  entry_group_id uuid,
  ref_id uuid,
  description text,
  created_at timestamptz NOT NULL DEFAULT now(),
  bank_account_id uuid,
  reversal_of_entry_group_id uuid
);

CREATE TABLE public.ap_payments (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL REFERENCES public.companies(id),
  contact_id uuid NOT NULL,
  purchase_id uuid,
  payment_date date,
  amount numeric NOT NULL,
  bank_account_id uuid,
  payment_method text NOT NULL,
  notes text,
  created_at timestamptz NOT NULL DEFAULT now(),
  idempotency_key text NOT NULL,
  request_hash text NOT NULL,
  UNIQUE(company_id, idempotency_key)
);

CREATE OR REPLACE FUNCTION public.rpc_record_ap_payment_v2(
  text,uuid,numeric,text,uuid,uuid,date,text
) RETURNS jsonb
LANGUAGE sql SECURITY DEFINER
SET search_path=pg_catalog,public
AS $fn$ SELECT '{}'::jsonb $fn$;
REVOKE ALL ON FUNCTION public.rpc_record_ap_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text)
  FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.rpc_record_ap_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text)
  TO authenticated;