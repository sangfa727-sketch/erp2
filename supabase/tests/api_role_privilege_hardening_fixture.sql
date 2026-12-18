DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN BYPASSRLS; END IF;
END
$roles$;

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
  GRANT TRUNCATE, REFERENCES, TRIGGER ON TABLES TO PUBLIC, anon, authenticated, service_role;

CREATE SCHEMA IF NOT EXISTS private_acl_fixture;
CREATE TABLE public.acl_hardening_probe(id integer PRIMARY KEY, value text);
CREATE TABLE private_acl_fixture.acl_hardening_probe(id integer PRIMARY KEY, value text);

GRANT SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER
  ON public.acl_hardening_probe TO PUBLIC, anon, authenticated, service_role;
GRANT SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER
  ON private_acl_fixture.acl_hardening_probe TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.acl_hardening_definer_probe()
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
  INSERT INTO public.acl_hardening_probe VALUES (1,'security-definer-ok')
  ON CONFLICT (id) DO NOTHING
$fn$;

GRANT EXECUTE ON FUNCTION public.acl_hardening_definer_probe() TO authenticated;
