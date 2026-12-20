-- Isolated PostgreSQL 17 fixture for controlled bank-account creation.
DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN BYPASSRLS; END IF;
END
$roles$;

CREATE SCHEMA IF NOT EXISTS auth;
CREATE SCHEMA IF NOT EXISTS extensions;
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;

CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE
AS $fn$
  SELECT nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
$fn$;

CREATE TABLE public.companies (id uuid PRIMARY KEY);
CREATE TABLE public.profiles (
  auth_user_id uuid PRIMARY KEY,
  company_id uuid NOT NULL REFERENCES public.companies(id),
  can_manage_bank_accounts boolean NOT NULL DEFAULT false
);
CREATE OR REPLACE FUNCTION public.current_company_id()
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $fn$
  SELECT p.company_id FROM public.profiles p
  WHERE p.auth_user_id = auth.uid()
$fn$;
CREATE OR REPLACE FUNCTION public.fn_assert_manual_permission(p_permissions text[])
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $fn$
BEGIN
  IF auth.uid() IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.auth_user_id = auth.uid()
      AND p.can_manage_bank_accounts = true
      AND 'bank_accounts' = ANY(p_permissions)
  ) THEN
    RAISE EXCEPTION 'Manual permission denied' USING ERRCODE = '42501';
  END IF;
END
$fn$;

CREATE TABLE public.bank_account_types (
  id uuid PRIMARY KEY,
  company_id uuid REFERENCES public.companies(id),
  name text NOT NULL,
  icon text,
  is_active boolean DEFAULT true
);
CREATE TABLE public.bank_accounts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid REFERENCES public.companies(id),
  account_type_id uuid REFERENCES public.bank_account_types(id),
  account_name text NOT NULL,
  account_number text,
  opening_balance numeric DEFAULT 0,
  current_balance numeric DEFAULT 0,
  is_active boolean DEFAULT true,
  is_deleted boolean DEFAULT false,
  created_at timestamptz DEFAULT now()
);
ALTER TABLE public.bank_accounts ENABLE ROW LEVEL SECURITY;
-- Mirror the Production manual-permission boundary in the isolated fixture.
CREATE OR REPLACE FUNCTION public.fn_has_manual_permission(p_permissions text[])
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $fn$
  SELECT auth.uid() IS NOT NULL AND EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.auth_user_id = auth.uid()
      AND p.can_manage_bank_accounts IS TRUE
      AND 'bank_accounts' = ANY(p_permissions)
  )
$fn$;

CREATE POLICY bank_accounts_select ON public.bank_accounts
  FOR SELECT TO authenticated
  USING (
    company_id = public.current_company_id()
    AND is_deleted IS FALSE
    AND public.fn_has_manual_permission(ARRAY['bank_accounts']::text[])
  );
CREATE POLICY bank_accounts_update ON public.bank_accounts
  FOR UPDATE TO authenticated
  USING (
    company_id = public.current_company_id()
    AND public.fn_has_manual_permission(ARRAY['bank_accounts']::text[])
  )
  WITH CHECK (
    company_id = public.current_company_id()
    AND public.fn_has_manual_permission(ARRAY['bank_accounts']::text[])
  );

GRANT ALL ON TABLE public.bank_accounts TO authenticated;
GRANT SELECT ON TABLE public.bank_account_types TO authenticated;
GRANT EXECUTE ON FUNCTION public.current_company_id() TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_assert_manual_permission(text[]) TO authenticated;

INSERT INTO public.companies(id) VALUES
 ('aaaaaaaa-0000-4000-8000-000000000001'),
 ('bbbbbbbb-0000-4000-8000-000000000002');
INSERT INTO public.profiles(auth_user_id,company_id,can_manage_bank_accounts) VALUES
 ('11111111-1111-4111-8111-111111111111','aaaaaaaa-0000-4000-8000-000000000001',true),
 ('22222222-2222-4222-8222-222222222222','bbbbbbbb-0000-4000-8000-000000000002',true),
 ('33333333-3333-4333-8333-333333333333','aaaaaaaa-0000-4000-8000-000000000001',false);
INSERT INTO public.bank_account_types(id,company_id,name,is_active) VALUES
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1',NULL,'Global Bank',true),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2','aaaaaaaa-0000-4000-8000-000000000001','Tenant A Bank',true),
 ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1','bbbbbbbb-0000-4000-8000-000000000002','Tenant B Bank',true),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3','aaaaaaaa-0000-4000-8000-000000000001','Inactive Bank',false);

-- Verify that a failed downstream insert rolls back the idempotency record too.
CREATE OR REPLACE FUNCTION public.test_reject_bank_account_insert()
RETURNS trigger LANGUAGE plpgsql
AS $fn$
BEGIN
  IF NEW.account_name = 'TRIGGER_FAIL' THEN
    RAISE EXCEPTION 'Synthetic insert failure';
  END IF;
  IF NEW.account_name = 'RACE_BANK' THEN
    PERFORM pg_sleep(3);
  END IF;
  RETURN NEW;
END
$fn$;
CREATE TRIGGER test_reject_bank_account_insert
BEFORE INSERT ON public.bank_accounts
FOR EACH ROW EXECUTE FUNCTION public.test_reject_bank_account_insert();
