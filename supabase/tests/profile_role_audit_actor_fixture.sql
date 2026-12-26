-- Isolated PostgreSQL 17 fixture for profile role audit actor attribution.
DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN; END IF;
END
$roles$;

CREATE SCHEMA IF NOT EXISTS auth;
CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE AS
$$ SELECT nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;

CREATE TABLE public.profiles (
  id uuid primary key,
  company_id uuid not null,
  auth_user_id text unique,
  role text not null,
  is_active boolean not null default true,
  is_deleted boolean not null default false
);
CREATE TABLE public.audit_events (
  id bigint generated always as identity primary key,
  company_id uuid not null,
  user_id uuid references public.profiles(id),
  event_name text not null,
  payload_json jsonb not null
);

INSERT INTO public.profiles(id,company_id,auth_user_id,role) VALUES
 ('10000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','90000000-0000-4000-8000-000000000001','Owner'),
 ('10000000-0000-4000-8000-000000000002','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','90000000-0000-4000-8000-000000000002','Owner'),
 ('10000000-0000-4000-8000-000000000003','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','90000000-0000-4000-8000-000000000003','Admin'),
 ('10000000-0000-4000-8000-000000000004','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','90000000-0000-4000-8000-000000000004','Owner');

CREATE OR REPLACE FUNCTION public.fn_audit_profile_role_change()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $function$
BEGIN
  IF TG_OP='UPDATE' AND OLD.role IS NOT DISTINCT FROM NEW.role THEN RETURN NEW; END IF;
  INSERT INTO public.audit_events(company_id,user_id,event_name,payload_json)
  VALUES(NEW.company_id,auth.uid(),
    CASE WHEN TG_OP='INSERT' THEN 'profile.role_assigned' ELSE 'profile.role_changed' END,
    jsonb_build_object('target_profile_id',NEW.id,'target_auth_user_id',NEW.auth_user_id,
      'previous_role',CASE WHEN TG_OP='UPDATE' THEN OLD.role ELSE NULL END,
      'new_role',NEW.role,
      'actor_type',CASE WHEN auth.uid() IS NULL THEN 'trusted_backend' ELSE 'authenticated_user' END));
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION public.fn_audit_profile_role_change() FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER trg_profiles_audit_role_change
AFTER INSERT OR UPDATE OF role ON public.profiles
FOR EACH ROW EXECUTE FUNCTION public.fn_audit_profile_role_change();

GRANT USAGE ON SCHEMA public,auth TO authenticated,service_role;
GRANT EXECUTE ON FUNCTION auth.uid() TO authenticated,service_role;
GRANT SELECT,INSERT,UPDATE ON public.profiles TO authenticated,service_role;
GRANT SELECT,INSERT ON public.audit_events TO authenticated,service_role;
