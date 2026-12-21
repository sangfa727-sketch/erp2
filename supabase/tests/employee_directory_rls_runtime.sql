\set ON_ERROR_STOP on

DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN
    CREATE ROLE authenticated NOLOGIN;
  END IF;
END
$roles$;

CREATE SCHEMA IF NOT EXISTS auth;
CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE AS $fn$
  SELECT nullif(current_setting('test.user_id', true), '')::uuid
$fn$;

CREATE OR REPLACE FUNCTION public.get_my_company_id()
RETURNS uuid LANGUAGE sql STABLE AS $fn$
  SELECT nullif(current_setting('test.company_id', true), '')::uuid
$fn$;

CREATE OR REPLACE FUNCTION public.fn_has_manual_permission(p_required_permissions text[])
RETURNS boolean LANGUAGE sql STABLE AS $fn$
  SELECT coalesce(
    p_required_permissions && string_to_array(
      coalesce(current_setting('test.permissions', true), ''), ','
    ), false
  )
$fn$;

CREATE TABLE public.employees (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL,
  full_name text NOT NULL
);
ALTER TABLE public.employees ENABLE ROW LEVEL SECURITY;
GRANT USAGE ON SCHEMA public, auth TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_company_id() TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_has_manual_permission(text[]) TO authenticated;
GRANT EXECUTE ON FUNCTION auth.uid() TO authenticated;
GRANT SELECT ON public.employees TO authenticated;

INSERT INTO public.employees(id,company_id,full_name) VALUES
 ('10000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Company A Employee'),
 ('20000000-0000-4000-8000-000000000002','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','Company B Employee');

-- Reproduce the pre-fix company-only policy so the migration proves it replaces it.
CREATE POLICY employees_select ON public.employees
FOR SELECT TO authenticated
USING (company_id = public.get_my_company_id());

-- Preserve the existing write-policy contract in this isolated fixture.
CREATE POLICY employees_insert ON public.employees
FOR INSERT TO authenticated
WITH CHECK (
  company_id = public.get_my_company_id()
  AND public.fn_has_manual_permission(array['employees']::text[])
);
CREATE POLICY employees_update ON public.employees
FOR UPDATE TO authenticated
USING (
  company_id = public.get_my_company_id()
  AND public.fn_has_manual_permission(array['employees']::text[])
)
WITH CHECK (
  company_id = public.get_my_company_id()
  AND public.fn_has_manual_permission(array['employees']::text[])
);
CREATE POLICY employees_delete ON public.employees
FOR DELETE TO authenticated
USING (
  company_id = public.get_my_company_id()
  AND public.fn_has_manual_permission(array['employees']::text[])
);

\i supabase/migrations/20261222090000_enforce_employee_directory_permission.sql
\i supabase/tests/employee_directory_rls_contract.sql

BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('test.user_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
SELECT set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
SELECT set_config('test.permissions','inventory',true);
DO $assert$
BEGIN
  IF (SELECT count(*) FROM public.employees) <> 0 THEN
    RAISE EXCEPTION 'Unauthorized same-company user can read employee records';
  END IF;
END
$assert$;
COMMIT;

BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('test.user_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
SELECT set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
SELECT set_config('test.permissions','employees',true);
DO $assert$
BEGIN
  IF (SELECT count(*) FROM public.employees) <> 1
     OR NOT EXISTS (SELECT 1 FROM public.employees WHERE full_name='Company A Employee')
     OR EXISTS (SELECT 1 FROM public.employees WHERE full_name='Company B Employee') THEN
    RAISE EXCEPTION 'Authorized employee reader crossed tenant boundary or missed own tenant rows';
  END IF;
END
$assert$;
COMMIT;

\echo 'Employee directory RLS runtime: passed'
