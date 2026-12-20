-- Isolated target-privilege fixture for the Bank/Cash Integrity PR #1 contract.
-- This fixture models the intended post-cutover grants without changing the live app.
DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN BYPASSRLS; END IF;
END
$roles$;
ALTER ROLE service_role BYPASSRLS;

CREATE SCHEMA IF NOT EXISTS auth;
CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE
AS $fn$
  SELECT nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
$fn$;

CREATE TABLE public.bank_security_profiles (
  auth_user_id uuid PRIMARY KEY,
  company_id uuid NOT NULL,
  can_manage_bank_accounts boolean NOT NULL DEFAULT false
);
CREATE OR REPLACE FUNCTION public.bank_security_company_id()
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $fn$
  SELECT p.company_id
  FROM public.bank_security_profiles p
  WHERE p.auth_user_id = auth.uid()
$fn$;
CREATE OR REPLACE FUNCTION public.bank_security_has_permission()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $fn$
  SELECT coalesce((
    SELECT p.can_manage_bank_accounts
    FROM public.bank_security_profiles p
    WHERE p.auth_user_id = auth.uid()
  ), false)
$fn$;

CREATE TABLE public.bank_security_accounts (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL,
  account_name text NOT NULL,
  account_number text,
  account_type_id uuid,
  opening_balance numeric(18,2) NOT NULL DEFAULT 0,
  current_balance numeric(18,2) NOT NULL DEFAULT 0,
  is_active boolean NOT NULL DEFAULT true,
  is_deleted boolean NOT NULL DEFAULT false
);
ALTER TABLE public.bank_security_accounts ENABLE ROW LEVEL SECURITY;
CREATE POLICY bank_security_select ON public.bank_security_accounts
  FOR SELECT TO authenticated
  USING (company_id = public.bank_security_company_id()
    AND public.bank_security_has_permission());
CREATE POLICY bank_security_update ON public.bank_security_accounts
  FOR UPDATE TO authenticated
  USING (company_id = public.bank_security_company_id()
    AND public.bank_security_has_permission())
  WITH CHECK (company_id = public.bank_security_company_id()
    AND public.bank_security_has_permission());

REVOKE ALL ON public.bank_security_accounts FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.bank_security_accounts TO authenticated;
GRANT UPDATE (account_name, account_number, account_type_id, is_active, is_deleted)
  ON public.bank_security_accounts TO authenticated;
GRANT ALL ON public.bank_security_accounts TO service_role;
GRANT EXECUTE ON FUNCTION public.bank_security_company_id() TO authenticated;
GRANT EXECUTE ON FUNCTION public.bank_security_has_permission() TO authenticated;

INSERT INTO public.bank_security_profiles(auth_user_id,company_id,can_manage_bank_accounts) VALUES
 ('11111111-1111-4111-8111-111111111111','aaaaaaaa-0000-4000-8000-000000000001',true),
 ('33333333-3333-4333-8333-333333333333','aaaaaaaa-0000-4000-8000-000000000001',false),
 ('22222222-2222-4222-8222-222222222222','bbbbbbbb-0000-4000-8000-000000000002',true);
INSERT INTO public.bank_security_accounts(id,company_id,account_name,opening_balance,current_balance) VALUES
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','aaaaaaaa-0000-4000-8000-000000000001','Tenant A Bank',100,100),
 ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','bbbbbbbb-0000-4000-8000-000000000002','Tenant B Bank',200,200);
