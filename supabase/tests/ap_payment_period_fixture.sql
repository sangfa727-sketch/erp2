\set ON_ERROR_STOP on
\ir ar_payment_period_fixture.sql

CREATE TABLE public.ap_payments (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL REFERENCES public.companies(id),
  contact_id uuid,
  payment_date date,
  amount numeric,
  idempotency_key text,
  request_hash text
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
