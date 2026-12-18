\set ON_ERROR_STOP on
DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN; END IF;
END
$roles$;
CREATE SCHEMA IF NOT EXISTS auth;
CREATE OR REPLACE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE
AS $fn$ SELECT nullif(current_setting('test.user_id',true),'')::uuid $fn$;
CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE
AS $fn$ SELECT jsonb_build_object('role',current_setting('test.jwt_role',true)) $fn$;
CREATE TABLE public.companies(id uuid PRIMARY KEY,name text NOT NULL);
CREATE TABLE public.profiles(
 id uuid PRIMARY KEY, auth_user_id text NOT NULL, company_id uuid NOT NULL REFERENCES public.companies(id),
 is_active boolean DEFAULT true,is_deleted boolean DEFAULT false,created_at timestamptz DEFAULT now()
);
CREATE TABLE public.products(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),company_id uuid NOT NULL REFERENCES public.companies(id),
 sku text NOT NULL,name text NOT NULL,unit text DEFAULT 'ခု',selling_price numeric DEFAULT 0,
 base_cost numeric DEFAULT 0,landing_cost numeric,stock_qty numeric DEFAULT 0,
 reorder_level numeric DEFAULT 5,is_deleted boolean DEFAULT false
);
CREATE TABLE public.chart_of_accounts(code text PRIMARY KEY,name text NOT NULL,account_type text NOT NULL);
CREATE TABLE public.company_chart_of_accounts(
 company_id uuid NOT NULL REFERENCES public.companies(id),code text NOT NULL REFERENCES public.chart_of_accounts(code),
 name text NOT NULL,account_type text NOT NULL,is_active boolean NOT NULL DEFAULT true,
 PRIMARY KEY(company_id,code)
);
CREATE TABLE public.ledger(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),company_id uuid NOT NULL REFERENCES public.companies(id),
 account_code text, debit numeric DEFAULT 0,credit numeric DEFAULT 0,
 entry_group_id uuid DEFAULT gen_random_uuid(),ref_id uuid,description text,
 created_at timestamptz DEFAULT now(),reversal_of_entry_group_id uuid,reversal_reason text,bank_account_id uuid,
 FOREIGN KEY(company_id,account_code) REFERENCES public.company_chart_of_accounts(company_id,code)
);
CREATE TABLE public.audit_events(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),company_id uuid NOT NULL REFERENCES public.companies(id),
 user_id uuid,request_id uuid,event_name text NOT NULL,payload_json jsonb NOT NULL DEFAULT '{}',created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE public.idempotency_keys(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),company_id uuid NOT NULL REFERENCES public.companies(id),
 scope text NOT NULL,key text NOT NULL,first_request_id uuid,created_at timestamptz NOT NULL DEFAULT now(),
 UNIQUE(company_id,scope,key)
);
CREATE OR REPLACE FUNCTION public.current_company_id() RETURNS uuid
LANGUAGE sql STABLE AS $fn$ SELECT nullif(current_setting('test.company_id',true),'')::uuid $fn$;
CREATE OR REPLACE FUNCTION public.fn_assert_manual_permission(p_required_permissions text[]) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $fn$
BEGIN
 IF auth.uid() IS NULL OR current_setting('test.permission',true) IS DISTINCT FROM 'yes' THEN
   RAISE EXCEPTION 'Permission denied' USING ERRCODE='42501';
 END IF;
END
$fn$;
CREATE OR REPLACE FUNCTION public.fn_claim_idempotency(p_company_id uuid,p_scope text,p_key text,p_request_id uuid)
RETURNS boolean LANGUAGE plpgsql SET search_path=pg_catalog,public,pg_temp AS $fn$
BEGIN
 INSERT INTO public.idempotency_keys(company_id,scope,key,first_request_id)
 VALUES(p_company_id,p_scope,p_key,p_request_id) ON CONFLICT(company_id,scope,key) DO NOTHING;
 RETURN FOUND;
END
$fn$;
CREATE OR REPLACE FUNCTION public.test_ledger_guard()
RETURNS trigger LANGUAGE plpgsql AS $fn$
BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.company_chart_of_accounts c
   WHERE c.company_id=NEW.company_id AND c.code=NEW.account_code AND c.is_active) THEN
   RAISE EXCEPTION 'Inactive or unmapped ledger account';
 END IF;
 IF NEW.debit < 0 OR NEW.credit < 0 OR
   ((NEW.debit > 0)::int + (NEW.credit > 0)::int) <> 1 THEN
   RAISE EXCEPTION 'Invalid debit/credit shape';
 END IF;
 RETURN NEW;
END
$fn$;
CREATE TRIGGER trg_test_ledger_guard BEFORE INSERT ON public.ledger
FOR EACH ROW EXECUTE FUNCTION public.test_ledger_guard();

INSERT INTO public.companies(id,name) VALUES
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Synthetic Company A'),
 ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','Synthetic Company B');
INSERT INTO public.profiles(id,auth_user_id,company_id) VALUES
 ('11111111-1111-4111-8111-111111111111','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa');
INSERT INTO public.chart_of_accounts(code,name,account_type) VALUES
 ('1200','Inventory','Asset'),('3000','Opening Balance Equity','Equity');
INSERT INTO public.company_chart_of_accounts(company_id,code,name,account_type) VALUES
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','1200','Inventory','Asset'),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','3000','Opening Balance Equity','Equity');
GRANT USAGE ON SCHEMA public,auth TO authenticated;
GRANT EXECUTE ON FUNCTION auth.uid(),auth.jwt() TO authenticated,service_role;
