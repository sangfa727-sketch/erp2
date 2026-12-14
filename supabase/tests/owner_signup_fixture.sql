DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN CREATE ROLE service_role NOLOGIN; END IF;
END
$roles$;

CREATE SCHEMA IF NOT EXISTS extensions;
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;
CREATE SCHEMA IF NOT EXISTS auth;

CREATE TABLE public.companies (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  created_at timestamptz DEFAULT now()
);

CREATE TABLE public.roles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid REFERENCES public.companies(id),
  permissions jsonb
);

CREATE TABLE public.profiles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  auth_user_id text NOT NULL,
  company_id uuid NOT NULL REFERENCES public.companies(id),
  full_name text NOT NULL,
  username text,
  role text NOT NULL,
  role_id uuid,
  permissions text[],
  admin_permission_template text,
  login_pin text,
  pin_change_required boolean NOT NULL DEFAULT false,
  is_active boolean DEFAULT true,
  is_deleted boolean DEFAULT false,
  created_at timestamptz DEFAULT now()
);

CREATE TABLE public.audit_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id),
  user_id uuid,
  request_id uuid,
  event_name text NOT NULL,
  payload_json jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE AS $function$
  SELECT nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
$function$;

CREATE OR REPLACE FUNCTION auth.jwt()
RETURNS jsonb LANGUAGE sql STABLE AS $function$
  SELECT coalesce(nullif(current_setting('request.jwt.claims', true), '')::jsonb, '{}'::jsonb)
$function$;

CREATE OR REPLACE FUNCTION public.current_company_id()
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $function$
  SELECT p.company_id FROM public.profiles p
  WHERE p.auth_user_id = auth.uid()::text
    AND coalesce(p.is_active,true) AND NOT coalesce(p.is_deleted,false)
  ORDER BY p.created_at NULLS LAST,p.id LIMIT 1
$function$;

CREATE OR REPLACE FUNCTION public.current_user_role()
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $function$
  SELECT p.role FROM public.profiles p
  WHERE p.auth_user_id = auth.uid()::text
    AND coalesce(p.is_active,true) AND NOT coalesce(p.is_deleted,false)
  ORDER BY p.created_at NULLS LAST,p.id LIMIT 1
$function$;

CREATE OR REPLACE FUNCTION public.fn_has_manual_permission(p_required_permissions text[])
RETURNS boolean LANGUAGE sql STABLE AS $function$ SELECT false $function$;

CREATE OR REPLACE FUNCTION public.set_staff_pin(p_profile_id uuid,p_pin text)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $function$ SELECT '{}'::jsonb $function$;

CREATE OR REPLACE FUNCTION public.rpc_receive_purchase(p_company_id uuid,p_purchase_id uuid,p_received_by text DEFAULT NULL)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $function$ SELECT '{}'::jsonb $function$;

CREATE OR REPLACE FUNCTION public.fn_guard_profile_role_changes()
RETURNS trigger LANGUAGE plpgsql AS $function$ BEGIN RETURN NEW; END $function$;
CREATE TRIGGER trg_profiles_guard_owner_role
BEFORE INSERT OR UPDATE ON public.profiles
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_profile_role_changes();

CREATE TABLE auth.users (
  id uuid PRIMARY KEY,
  email text NOT NULL,
  email_confirmed_at timestamptz DEFAULT now(),
  raw_user_meta_data jsonb DEFAULT '{}'::jsonb,
  raw_app_meta_data jsonb DEFAULT '{}'::jsonb
);

-- Existing Admin data must survive this migration unchanged.
INSERT INTO public.companies(id, name)
VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'Existing Admin Company');
INSERT INTO public.profiles(auth_user_id, company_id, full_name, role, login_pin)
VALUES ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        'Existing Admin', 'Admin', 'existing-hash');

-- Model the pre-migration function definitions so this test exercises replacement.
CREATE OR REPLACE FUNCTION public.fn_signup_create_company(
  p_auth_user_id text, p_company_name text, p_full_name text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE v_company_id uuid;
BEGIN
  INSERT INTO public.companies(name) VALUES (p_company_name) RETURNING id INTO v_company_id;
  INSERT INTO public.profiles(auth_user_id, company_id, full_name, role, login_pin)
  VALUES (p_auth_user_id, v_company_id, p_full_name, 'Admin', extensions.crypt('0000', extensions.gen_salt('bf')));
  RETURN v_company_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE v_company_id uuid; v_company_name text;
BEGIN
  v_company_name := split_part(NEW.email, '@', 1) || '''s Company';
  INSERT INTO public.companies(name, created_at) VALUES (v_company_name, now()) RETURNING id INTO v_company_id;
  INSERT INTO public.profiles(auth_user_id, company_id, full_name, role, login_pin, is_active, is_deleted, created_at)
  VALUES (NEW.id::text, v_company_id, coalesce(NEW.raw_user_meta_data->>'full_name', split_part(NEW.email, '@', 1)),
          'Admin', extensions.crypt('0000', extensions.gen_salt('bf')), true, false, now());
  RETURN NEW;
END;
$function$;

CREATE TRIGGER on_auth_user_created
AFTER INSERT ON auth.users
FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();
