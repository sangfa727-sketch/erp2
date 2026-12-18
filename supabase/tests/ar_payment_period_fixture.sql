\set ON_ERROR_STOP on
\ir sales_period_lock_fixture.sql

-- Company A locks 2027-01-01 while company B has no lock for that date.
INSERT INTO public.company_accounting_period_locks(id,company_id,period_start,period_end,is_locked)
VALUES ('10000000-0000-4000-8000-000000000004',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2027-01-01','2027-01-01',true);

CREATE TABLE public.ar_payments (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL REFERENCES public.companies(id),
  payment_date date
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
