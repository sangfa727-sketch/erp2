\set ON_ERROR_STOP on

DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN; END IF;
END
$roles$;


CREATE FUNCTION public.rpc_save_shipment_v2(
  uuid,text,text,uuid,date,text,text,text,text,text,text,text,numeric,numeric,numeric,text,text
) RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,public AS $rpc$
  SELECT '{}'::jsonb
$rpc$;
REVOKE ALL ON FUNCTION public.rpc_save_shipment_v2(uuid,text,text,uuid,date,text,text,text,text,text,text,text,numeric,numeric,numeric,text,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rpc_save_shipment_v2(uuid,text,text,uuid,date,text,text,text,text,text,text,text,numeric,numeric,numeric,text,text) TO authenticated;

CREATE TABLE public.companies (
  id uuid PRIMARY KEY,
  accounting_timezone text NOT NULL DEFAULT 'Asia/Yangon'
);
CREATE TABLE public.company_accounting_period_locks (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL REFERENCES public.companies(id),
  period_start date NOT NULL,
  period_end date NOT NULL,
  is_locked boolean NOT NULL DEFAULT true,
  CHECK (period_end >= period_start)
);
CREATE TABLE public.shipments (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL REFERENCES public.companies(id),
  shipment_date date NOT NULL,
  status text NOT NULL CHECK (status IN ('pending','in_transit','delivered','cancelled'))
);

CREATE OR REPLACE FUNCTION public.fn_company_accounting_date(
  p_company_id uuid, p_instant timestamptz DEFAULT NULL
) RETURNS date
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp AS $fn$
DECLARE v_tz text; v_instant timestamptz;
BEGIN
  SELECT accounting_timezone INTO v_tz FROM public.companies WHERE id=p_company_id FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Company missing'; END IF;
  v_instant := coalesce(p_instant,clock_timestamp());
  RETURN (v_instant AT TIME ZONE v_tz)::date;
END
$fn$;

CREATE OR REPLACE FUNCTION public.fn_assert_accounting_period_open_date(
  p_company_id uuid, p_effective_date date
) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp AS $fn$
BEGIN
  PERFORM 1 FROM public.companies WHERE id=p_company_id FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Company missing'; END IF;
  IF EXISTS (
    SELECT 1 FROM public.company_accounting_period_locks l
    WHERE l.company_id=p_company_id AND l.is_locked
      AND p_effective_date BETWEEN l.period_start AND l.period_end
  ) THEN
    RAISE EXCEPTION 'Accounting period is locked' USING ERRCODE='55000';
  END IF;
END
$fn$;

INSERT INTO public.companies(id,accounting_timezone)
VALUES
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Asia/Yangon'),
 ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','America/Los_Angeles');

INSERT INTO public.company_accounting_period_locks(id,company_id,period_start,period_end,is_locked)
VALUES
 ('10000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2026-12-01','2026-12-31',true),
 ('10000000-0000-4000-8000-000000000002','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','2026-12-01','2026-12-31',true);
