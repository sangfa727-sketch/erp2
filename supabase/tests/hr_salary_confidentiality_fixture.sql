\set ON_ERROR_STOP on

DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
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
  SELECT coalesce(current_setting('test.permissions', true) = 'all', false)
    OR exists (
      SELECT 1
      FROM unnest(coalesce(p_required_permissions, array[]::text[])) required(permission)
      JOIN unnest(string_to_array(coalesce(current_setting('test.permissions', true), ''), ',')) granted(permission)
        ON lower(required.permission) = lower(granted.permission)
    )
$fn$;

CREATE TABLE public.companies (id uuid PRIMARY KEY);
CREATE TABLE public.employees (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL REFERENCES public.companies(id),
  full_name text NOT NULL,
  position text,
  phone text,
  join_date date,
  base_salary numeric DEFAULT 0,
  notes text,
  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now(),
  unique(company_id,id)
);
CREATE TABLE public.expenses (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL REFERENCES public.companies(id),
  expense_date date NOT NULL,
  category text NOT NULL,
  description text,
  amount numeric NOT NULL,
  paid_by text,
  ref_type text,
  ref_id uuid,
  created_at timestamptz DEFAULT now(),
  bank_account_id uuid,
  ledger_entry_group_id uuid,
  is_voided boolean NOT NULL DEFAULT false,
  idempotency_key text,
  request_hash text
);
GRANT ALL ON public.expenses TO authenticated, anon;

ALTER TABLE public.employees ENABLE ROW LEVEL SECURITY;
GRANT ALL ON public.employees TO authenticated, anon;

CREATE POLICY employees_select ON public.employees
FOR SELECT TO authenticated USING (company_id = public.get_my_company_id());
CREATE POLICY employees_insert ON public.employees
FOR INSERT TO authenticated WITH CHECK (
  company_id = public.get_my_company_id()
  AND public.fn_has_manual_permission(array['employees']::text[])
);
CREATE POLICY employees_update ON public.employees
FOR UPDATE TO authenticated USING (
  company_id = public.get_my_company_id()
  AND public.fn_has_manual_permission(array['employees']::text[])
) WITH CHECK (
  company_id = public.get_my_company_id()
  AND public.fn_has_manual_permission(array['employees']::text[])
);
CREATE POLICY employees_delete ON public.employees
FOR DELETE TO authenticated USING (
  company_id = public.get_my_company_id()
  AND public.fn_has_manual_permission(array['employees']::text[])
);

INSERT INTO public.companies VALUES
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'),
 ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb');
INSERT INTO public.employees(id,company_id,full_name,join_date,base_salary) VALUES
 ('10000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Company A Employee','2025-01-01',500000),
 ('20000000-0000-4000-8000-000000000002','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','Company B Employee','2025-02-01',700000);

\i supabase/migrations/20261222090000_enforce_employee_directory_permission.sql
\i supabase/migrations/20261222100000_hr_salary_confidentiality_foundation.sql

DO $assert$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='employees' AND column_name='base_salary'
  ) THEN
    RAISE EXCEPTION 'HR Salary: sensitive base_salary column remains in employees';
  END IF;
  IF (SELECT count(*) FROM public.employee_salary_profiles) <> 2 THEN
    RAISE EXCEPTION 'HR Salary: existing employee salaries were not fully migrated';
  END IF;
  IF (SELECT count(*) FROM public.employee_salary_history) <> 2 THEN
    RAISE EXCEPTION 'HR Salary: initial salary history snapshots were not created';
  END IF;
END
$assert$;

-- Employee directory permission alone must not expose salary rows.
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('test.user_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
SELECT set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
SELECT set_config('test.permissions','employees',true);
DO $assert$
BEGIN
  IF (SELECT count(*) FROM public.employees) <> 1 THEN
    RAISE EXCEPTION 'HR Salary: employees permission lost directory access';
  END IF;
  IF (SELECT count(*) FROM public.employee_salary_profiles) <> 0 THEN
    RAISE EXCEPTION 'HR Salary: employees-only user can read salary profiles';
  END IF;
  IF (SELECT count(*) FROM public.employee_salary_history) <> 0 THEN
    RAISE EXCEPTION 'HR Salary: employees-only user can read salary history';
  END IF;
END
$assert$;
COMMIT;

-- Both permissions grant salary access, but tenant scope remains enforced.
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('test.user_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
SELECT set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
SELECT set_config('test.permissions','employees,hr_salary',true);
DO $assert$
BEGIN
  IF (SELECT count(*) FROM public.employee_salary_profiles) <> 1
     OR NOT EXISTS (
       SELECT 1 FROM public.employee_salary_profiles
       WHERE employee_id='10000000-0000-4000-8000-000000000001' AND base_salary=500000
     )
     OR EXISTS (
       SELECT 1 FROM public.employee_salary_profiles
       WHERE employee_id='20000000-0000-4000-8000-000000000002'
     ) THEN
    RAISE EXCEPTION 'HR Salary: authorized salary access crossed tenant boundary or lost data';
  END IF;
  UPDATE public.employee_salary_profiles
  SET base_salary=550000, change_reason='Annual review'
  WHERE employee_id='10000000-0000-4000-8000-000000000001';
  IF (SELECT count(*) FROM public.employee_salary_history
      WHERE employee_id='10000000-0000-4000-8000-000000000001') <> 2 THEN
    RAISE EXCEPTION 'HR Salary: salary change did not append immutable history';
  END IF;
END
$assert$;
COMMIT;

-- HR Salary is a separate grant: salary-only roles can see salary data
-- without gaining access to the employee directory.
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('test.user_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
SELECT set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
SELECT set_config('test.permissions','hr_salary',true);
DO $assert$
BEGIN
  IF (SELECT count(*) FROM public.employees) <> 0 THEN
    RAISE EXCEPTION 'HR Salary: salary-only user unexpectedly accessed employee directory';
  END IF;
  IF (SELECT count(*) FROM public.employee_salary_profiles) <> 1
     OR EXISTS (
       SELECT 1 FROM public.employee_salary_profiles
       WHERE employee_id='20000000-0000-4000-8000-000000000002'
     ) THEN
    RAISE EXCEPTION 'HR Salary: salary-only access missing or crossed tenant boundary';
  END IF;
END
$assert$;
COMMIT;

-- History is readable by authorized HR but cannot be directly rewritten.
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('test.user_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
SELECT set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
SELECT set_config('test.permissions','employees,hr_salary',true);
DO $assert$
BEGIN
  BEGIN
    UPDATE public.employee_salary_history SET base_salary=1 WHERE employee_id='10000000-0000-4000-8000-000000000001';
    RAISE EXCEPTION 'HR Salary: direct history update unexpectedly succeeded';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
  BEGIN
    DELETE FROM public.employee_salary_history WHERE employee_id='10000000-0000-4000-8000-000000000001';
    RAISE EXCEPTION 'HR Salary: direct history delete unexpectedly succeeded';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
END
$assert$;
COMMIT;

-- Generic expense RPC callers cannot create employee-linked expenses
-- without the separate HR Salary grant, even when they hold Expenses access.
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('test.user_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
SELECT set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
SELECT set_config('test.permissions','employees,expenses',true);
DO $assert$
BEGIN
  BEGIN
    INSERT INTO public.expenses(id,company_id,expense_date,category,amount,ref_type,ref_id)
    VALUES (
      '30000000-0000-4000-8000-000000000003',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      current_date,'Salary',1000,' employee ',
      '10000000-0000-4000-8000-000000000001'
    );
    RAISE EXCEPTION 'HR Salary: expenses-only user created an employee-linked expense';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
END
$assert$;
COMMIT;

-- Authorized HR + Expenses can create a valid employee-linked expense.
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('test.user_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
SELECT set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
SELECT set_config('test.permissions','employees,hr_salary,expenses',true);
INSERT INTO public.expenses(id,company_id,expense_date,category,amount,paid_by,ref_type,ref_id)
VALUES (
  '40000000-0000-4000-8000-000000000004',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  current_date,'Salary',1000,'cash','employee',
  '10000000-0000-4000-8000-000000000001'
);
COMMIT;

-- Authorized HR cannot reference another tenant's employee.
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('test.user_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
SELECT set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
SELECT set_config('test.permissions','employees,hr_salary,expenses',true);
DO $assert$
BEGIN
  BEGIN
    INSERT INTO public.expenses(id,company_id,expense_date,category,amount,ref_type,ref_id)
    VALUES (
      '50000000-0000-4000-8000-000000000005',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      current_date,'Salary',1000,'employee',
      '20000000-0000-4000-8000-000000000002'
    );
    RAISE EXCEPTION 'HR Salary: cross-tenant employee reference unexpectedly succeeded';
  EXCEPTION WHEN foreign_key_violation THEN
    NULL;
  END;
END
$assert$;
COMMIT;

-- Salary-only + Expenses is enough for cash payroll disbursement, but bank
-- disbursement additionally requires Bank Accounts permission.
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('test.user_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
SELECT set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
SELECT set_config('test.permissions','hr_salary,expenses',true);
DO $assert$
BEGIN
  BEGIN
    INSERT INTO public.expenses(id,company_id,expense_date,category,amount,paid_by,ref_type,ref_id)
    VALUES (
      '60000000-0000-4000-8000-000000000006',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      current_date,'Salary',1000,' bank ','employee',
      '10000000-0000-4000-8000-000000000001'
    );
    RAISE EXCEPTION 'HR Salary: bank payment bypassed Bank Accounts permission';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
END
$assert$;
COMMIT;

-- Bank-paid employee expenses succeed when the full permission set is present.
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('test.user_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
SELECT set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
SELECT set_config('test.permissions','hr_salary,expenses,bank_accounts',true);
INSERT INTO public.expenses(id,company_id,expense_date,category,amount,paid_by,ref_type,ref_id)
VALUES (
  '70000000-0000-4000-8000-000000000007',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  current_date,'Salary',1000,'bank','employee',
  '10000000-0000-4000-8000-000000000001'
);
COMMIT;

-- Updating an employee expense from cash to bank must re-check Bank Accounts permission.
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('test.user_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
SELECT set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
SELECT set_config('test.permissions','hr_salary,expenses',true);
DO $assert$
BEGIN
  BEGIN
    UPDATE public.expenses SET paid_by=' bank '
    WHERE id='40000000-0000-4000-8000-000000000004';
    RAISE EXCEPTION 'HR Salary: cash-to-bank update bypassed Bank Accounts permission';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
END
$assert$;
COMMIT;

-- Employee identity and tenant ownership cannot be changed through salary upsert.
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('test.user_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
SELECT set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
SELECT set_config('test.permissions','employees,hr_salary',true);
DO $assert$
BEGIN
  BEGIN
    UPDATE public.employee_salary_profiles
    SET employee_id='20000000-0000-4000-8000-000000000002'
    WHERE employee_id='10000000-0000-4000-8000-000000000001';
    RAISE EXCEPTION 'HR Salary: salary profile ownership was mutable';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
END
$assert$;
COMMIT;

\echo 'HR salary confidentiality runtime: passed'
