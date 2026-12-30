-- Isolated PostgreSQL fixture for secure contact creation runtime tests.
DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN; END IF;
END;
$roles$;

CREATE SCHEMA IF NOT EXISTS auth;
CREATE SCHEMA IF NOT EXISTS extensions;
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;

CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE
AS $fn$ SELECT nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $fn$;

CREATE TABLE public.companies (
  id uuid PRIMARY KEY,
  name text NOT NULL
);
CREATE TABLE public.profiles (
  id uuid PRIMARY KEY,
  auth_user_id text NOT NULL,
  company_id uuid NOT NULL REFERENCES public.companies(id),
  role text NOT NULL,
  permissions text[] NOT NULL DEFAULT ARRAY[]::text[],
  is_active boolean NOT NULL DEFAULT true,
  is_deleted boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE public.contacts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id),
  contact_name text NOT NULL,
  contact_type text,
  phone text,
  address text,
  is_blacklisted boolean DEFAULT false,
  blacklist_reason text,
  credit_limit numeric DEFAULT 0,
  credit_days integer DEFAULT 0,
  current_balance numeric DEFAULT 0,
  internal_remarks text,
  created_at timestamptz DEFAULT now(),
  is_deleted boolean DEFAULT false,
  telegram_chat_id text
);

INSERT INTO public.companies(id,name) VALUES
 ('aaaaaaaa-0000-4000-8000-000000000001','Tenant A'),
 ('bbbbbbbb-0000-4000-8000-000000000002','Tenant B');
INSERT INTO public.profiles(id,auth_user_id,company_id,role,permissions) VALUES
 ('aaaaaaaa-1111-4111-8111-111111111111','11111111-1111-4111-8111-111111111111','aaaaaaaa-0000-4000-8000-000000000001','owner',ARRAY['all']),
 ('aaaaaaaa-2222-4222-8222-222222222222','22222222-2222-4222-8222-222222222222','aaaaaaaa-0000-4000-8000-000000000001','staff',ARRAY['pos']),
 ('aaaaaaaa-4444-4444-8444-444444444444','44444444-4444-4444-8444-444444444444','aaaaaaaa-0000-4000-8000-000000000001','staff',ARRAY['suppliers']),
 ('bbbbbbbb-3333-4333-8333-333333333333','33333333-3333-4333-8333-333333333333','bbbbbbbb-0000-4000-8000-000000000002','owner',ARRAY['all']),
 ('aaaaaaaa-5555-4555-8555-555555555555','55555555-5555-4555-8555-555555555555','aaaaaaaa-0000-4000-8000-000000000001','staff',ARRAY['customers']),
 ('aaaaaaaa-6666-4666-8666-666666666666','66666666-6666-4666-8666-666666666666','aaaaaaaa-0000-4000-8000-000000000001','staff',ARRAY['ar']);

CREATE OR REPLACE FUNCTION public.current_company_id()
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
  SELECT p.company_id FROM public.profiles p
  WHERE p.auth_user_id=auth.uid()::text AND p.is_active AND NOT p.is_deleted
  ORDER BY p.created_at,p.id LIMIT 1
$fn$;

CREATE OR REPLACE FUNCTION public.get_my_company_id()
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$ SELECT public.current_company_id() $fn$;

CREATE OR REPLACE FUNCTION public.fn_has_manual_permission(p_required_permissions text[])
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
  SELECT EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.auth_user_id=auth.uid()::text
      AND p.company_id=public.current_company_id()
      AND p.is_active AND NOT p.is_deleted
      AND (lower(p.role)='owner' OR p.permissions && p_required_permissions)
  )
$fn$;

CREATE OR REPLACE FUNCTION public.fn_assert_manual_permission(p_required_permissions text[])
RETURNS void LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE='42501'; END IF;
  IF p_required_permissions IS NULL OR cardinality(p_required_permissions)=0 THEN
    RAISE EXCEPTION 'Required permission list is empty' USING ERRCODE='22023';
  END IF;
  IF NOT public.fn_has_manual_permission(p_required_permissions) THEN
    RAISE EXCEPTION 'Permission denied: required module permission missing' USING ERRCODE='42501';
  END IF;
END
$fn$;

ALTER TABLE public.contacts ENABLE ROW LEVEL SECURITY;
CREATE POLICY contacts_select ON public.contacts FOR SELECT TO authenticated
USING (company_id=public.current_company_id() AND NOT coalesce(is_deleted,false));
GRANT SELECT ON public.contacts TO authenticated;
-- Mirror Production's pre-hardening grants so the forward migration proves it revokes them.
GRANT DELETE ON public.contacts TO authenticated;
GRANT UPDATE (is_deleted,credit_limit,credit_days,is_blacklisted,blacklist_reason) ON public.contacts TO authenticated;
GRANT USAGE ON SCHEMA public TO authenticated;
