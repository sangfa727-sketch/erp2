\set ON_ERROR_STOP on
\ir sales_period_lock_fixture.sql

CREATE TABLE public.ar_payments (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL REFERENCES public.companies(id),
  payment_date date NOT NULL
);

CREATE OR REPLACE FUNCTION public.rpc_record_ar_payment_v2(
  text,uuid,numeric,text,uuid,uuid,date,text
) RETURNS jsonb
LANGUAGE sql SECURITY DEFINER
SET search_path=pg_catalog,public
AS $fn$ SELECT '{}'::jsonb $fn$;
REVOKE ALL ON FUNCTION public.rpc_record_ar_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text)
  FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.rpc_record_ar_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text)
  TO authenticated;
