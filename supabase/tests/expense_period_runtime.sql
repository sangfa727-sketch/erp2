\set ON_ERROR_STOP on
\ir shipment_expense_runtime.sql

-- Shipment runtime fixture now defines public.companies for its timezone assertions.
-- Recreate this test's own company fixture so the period-lock test remains isolated.
DROP TABLE IF EXISTS public.companies CASCADE;

-- Model the legacy Production overload, which must remain non-executable.
CREATE OR REPLACE FUNCTION public.rpc_record_expense_v2(
 p_expense_date date,p_category text,p_description text,p_amount numeric,
 p_paid_by text DEFAULT 'cash',p_bank_account_id uuid DEFAULT NULL,
 p_ref_type text DEFAULT 'general',p_ref_id uuid DEFAULT NULL
) RETURNS jsonb LANGUAGE sql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp AS $fn$
 SELECT jsonb_build_object('legacy_fixture',true)
$fn$;
GRANT EXECUTE ON FUNCTION public.rpc_record_expense_v2(date,text,text,numeric,text,uuid,text,uuid)
 TO authenticated;

DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN
    CREATE ROLE service_role NOLOGIN;
  END IF;
END
$roles$;

-- Add the same company-local accounting-date and period-lock primitives used
-- by Production. The existing fixture supplies auth, profiles, permissions,
-- Expense, Bank and Ledger tables plus the canonical pre-guard Expense RPC.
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
  CHECK (period_start <= period_end)
);
CREATE OR REPLACE FUNCTION public.fn_company_accounting_date(
  p_company_id uuid, p_instant timestamptz DEFAULT NULL
) RETURNS date LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp AS $fn$
DECLARE v_timezone text; v_instant timestamptz;
BEGIN
  SELECT accounting_timezone INTO v_timezone FROM public.companies
  WHERE id=p_company_id FOR SHARE;
  IF NOT FOUND OR NOT EXISTS (SELECT 1 FROM pg_timezone_names WHERE name=v_timezone) THEN
    RAISE EXCEPTION 'Invalid company accounting timezone' USING ERRCODE='22023';
  END IF;
  v_instant:=coalesce(p_instant,clock_timestamp());
  RETURN (v_instant AT TIME ZONE v_timezone)::date;
END
$fn$;
CREATE OR REPLACE FUNCTION public.fn_assert_accounting_period_open_date(
  p_company_id uuid, p_effective_date date
) RETURNS void LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp AS $fn$
BEGIN
  IF p_company_id IS NULL OR p_effective_date IS NULL THEN
    RAISE EXCEPTION 'Company and accounting date are required' USING ERRCODE='22023';
  END IF;
  PERFORM 1 FROM public.companies WHERE id=p_company_id FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Company does not exist' USING ERRCODE='23503'; END IF;
  IF EXISTS (SELECT 1 FROM public.company_accounting_period_locks
    WHERE company_id=p_company_id AND is_locked
      AND p_effective_date BETWEEN period_start AND period_end) THEN
    RAISE EXCEPTION 'Accounting period is locked for the selected transaction date'
      USING ERRCODE='55000';
  END IF;
END
$fn$;

INSERT INTO public.companies(id,accounting_timezone) VALUES
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Asia/Yangon'),
 ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','Asia/Tokyo');

INSERT INTO public.profiles(id,auth_user_id,company_id,role,permissions)
VALUES
 ('90000000-0000-4000-8000-000000000001','11111111-1111-4111-8111-111111111111',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','owner',ARRAY['expenses']),
 ('90000000-0000-4000-8000-000000000002','22222222-2222-4222-8222-222222222222',
  'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','owner',ARRAY['expenses']);

INSERT INTO public.bank_accounts(id,company_id,current_balance)
VALUES
 ('91000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',1000),
 ('91000000-0000-4000-8000-000000000002','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',1000);

\ir ../migrations/20261219020000_expense_accounting_period_guard.sql

DO $direct$
DECLARE v_date date := public.fn_company_accounting_date('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',NULL);
BEGIN
  INSERT INTO public.company_accounting_period_locks(id,company_id,period_start,period_end,is_locked)
  VALUES ('92000000-0000-4000-8000-000000000001',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',v_date,v_date,true);

  BEGIN
    INSERT INTO public.expenses(id,company_id,expense_date,category,amount)
    VALUES ('93000000-0000-4000-8000-000000000001',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',v_date,'Locked',10);
    RAISE EXCEPTION 'Direct Expense insert bypassed the locked period';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
  IF EXISTS (SELECT 1 FROM public.expenses WHERE id='93000000-0000-4000-8000-000000000001') THEN
    RAISE EXCEPTION 'Rejected direct insert persisted';
  END IF;

  -- Tenant B has no lock for the same date and must remain writable.
  INSERT INTO public.expenses(id,company_id,expense_date,category,amount)
  VALUES ('93000000-0000-4000-8000-000000000002',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',v_date,'Tenant B',10);

  UPDATE public.company_accounting_period_locks SET is_locked=false
  WHERE id='92000000-0000-4000-8000-000000000001';
  INSERT INTO public.expenses(id,company_id,expense_date,category,amount)
  VALUES ('93000000-0000-4000-8000-000000000003',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',v_date,'Existing',10);
  UPDATE public.company_accounting_period_locks SET is_locked=true
  WHERE id='92000000-0000-4000-8000-000000000001';

  BEGIN
    UPDATE public.expenses SET expense_date=v_date+1
    WHERE id='93000000-0000-4000-8000-000000000003';
    RAISE EXCEPTION 'Expense moved out of its locked original period';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
  IF (SELECT expense_date FROM public.expenses WHERE id='93000000-0000-4000-8000-000000000003') <> v_date THEN
    RAISE EXCEPTION 'Rejected Expense date move changed the source row';
  END IF;

  BEGIN
    UPDATE public.expenses SET expense_date=v_date
    WHERE id='93000000-0000-4000-8000-000000000003';
    RAISE EXCEPTION 'Expense date update into locked period succeeded';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;

  BEGIN
    DELETE FROM public.expenses WHERE id='93000000-0000-4000-8000-000000000003';
    RAISE EXCEPTION 'Expense delete in locked period succeeded';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
  IF NOT EXISTS (SELECT 1 FROM public.expenses WHERE id='93000000-0000-4000-8000-000000000003') THEN
    RAISE EXCEPTION 'Rejected Expense delete removed the source row';
  END IF;

  BEGIN
    UPDATE public.expenses SET company_id='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
    WHERE id='93000000-0000-4000-8000-000000000003';
    RAISE EXCEPTION 'Expense company reassignment succeeded';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  -- The direct-mutation test's lock must not leak into the independent RPC test.
  UPDATE public.company_accounting_period_locks SET is_locked=false
  WHERE id='92000000-0000-4000-8000-000000000001';
END
$direct$;

DO $rpc$
DECLARE
  v_date date := public.fn_company_accounting_date('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',NULL);
  v_first jsonb; v_replay jsonb; v_id uuid;
  v_bank_before numeric; v_ledger_before integer;
BEGIN
  PERFORM set_config('test.user_id','11111111-1111-4111-8111-111111111111',true);
  INSERT INTO public.company_accounting_period_locks(id,company_id,period_start,period_end,is_locked)
  VALUES ('92000000-0000-4000-8000-000000000002',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',v_date,v_date,true);

  SELECT current_balance INTO v_bank_before FROM public.bank_accounts
  WHERE id='91000000-0000-4000-8000-000000000001';
  SELECT count(*) INTO v_ledger_before FROM public.ledger;

  BEGIN
    PERFORM public.rpc_record_expense_v2(
      'expense-period-locked-01',NULL,'Transport','locked test',25,'bank',
      '91000000-0000-4000-8000-000000000001','general',NULL
    );
    RAISE EXCEPTION 'Real Expense RPC posted inside a locked period';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
  IF EXISTS (SELECT 1 FROM public.expenses WHERE idempotency_key='expense-period-locked-01')
     OR (SELECT current_balance FROM public.bank_accounts
         WHERE id='91000000-0000-4000-8000-000000000001') <> v_bank_before
     OR (SELECT count(*) FROM public.ledger) <> v_ledger_before THEN
    RAISE EXCEPTION 'Rejected Expense RPC partially mutated Bank, Expense or Ledger';
  END IF;

  UPDATE public.company_accounting_period_locks SET is_locked=false
  WHERE id='92000000-0000-4000-8000-000000000002';
  v_first := public.rpc_record_expense_v2(
    'expense-period-locked-01',NULL,'Transport','locked test',25,'bank',
    '91000000-0000-4000-8000-000000000001','general',NULL
  );
  v_id := (v_first->>'expense_id')::uuid;
  IF coalesce((v_first->>'success')::boolean,false) IS NOT TRUE
     OR (SELECT expense_date FROM public.expenses WHERE id=v_id) <> v_date
     OR (SELECT current_balance FROM public.bank_accounts
         WHERE id='91000000-0000-4000-8000-000000000001') <> v_bank_before-25
     OR (SELECT count(*) FROM public.ledger WHERE ref_id=v_id) <> 2
     OR (SELECT coalesce(sum(debit-credit),0) FROM public.ledger WHERE ref_id=v_id) <> 0 THEN
    RAISE EXCEPTION 'Expense RPC did not post company-local date and balanced ledger atomically';
  END IF;

  -- A posted expense must remain immutable even while its period is open.
  BEGIN
    UPDATE public.expenses SET amount=amount+1 WHERE id=v_id;
    RAISE EXCEPTION 'Posted Expense amount mutation was accepted';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
  BEGIN
    DELETE FROM public.expenses WHERE id=v_id;
    RAISE EXCEPTION 'Posted Expense delete was accepted';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
  IF (SELECT amount FROM public.expenses WHERE id=v_id) <> 25
     OR (SELECT count(*) FROM public.ledger WHERE ref_id=v_id) <> 2 THEN
    RAISE EXCEPTION 'Rejected posted Expense mutation changed accounting records';
  END IF;

  INSERT INTO public.company_accounting_period_locks(id,company_id,period_start,period_end,is_locked)
  VALUES ('92000000-0000-4000-8000-000000000003',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',v_date,v_date,true);
  v_replay := public.rpc_record_expense_v2(
    'expense-period-locked-01',NULL,'Transport','locked test',25,'bank',
    '91000000-0000-4000-8000-000000000001','general',NULL
  );
  IF coalesce((v_replay->>'idempotent_replay')::boolean,false) IS NOT TRUE
     OR (v_replay->>'expense_id')::uuid <> v_id
     OR (SELECT count(*) FROM public.expenses WHERE idempotency_key='expense-period-locked-01') <> 1
     OR (SELECT current_balance FROM public.bank_accounts
         WHERE id='91000000-0000-4000-8000-000000000001') <> v_bank_before-25
     OR (SELECT count(*) FROM public.ledger WHERE ref_id=v_id) <> 2 THEN
    RAISE EXCEPTION 'Exact Expense idempotent replay was not read-only while period locked';
  END IF;

  -- Tenant B may post the same calendar date because locks are company-scoped.
  PERFORM set_config('test.user_id','22222222-2222-4222-8222-222222222222',true);
  v_first := public.rpc_record_expense_v2(
    'expense-tenant-b-0001',v_date,'Other','tenant B',5,'cash',NULL,'general',NULL
  );
  IF coalesce((v_first->>'success')::boolean,false) IS NOT TRUE THEN
    RAISE EXCEPTION 'Tenant B Expense incorrectly inherited Tenant A period lock';
  END IF;
END
$rpc$;

DO $acl$
BEGIN
  IF has_function_privilege('anon','public.fn_guard_expense_accounting_period()','EXECUTE')
     OR has_function_privilege('authenticated','public.fn_guard_expense_accounting_period()','EXECUTE')
     OR has_function_privilege('service_role','public.fn_guard_expense_accounting_period()','EXECUTE') THEN
    RAISE EXCEPTION 'Expense period trigger function is directly executable by API roles';
  END IF;
  IF NOT has_function_privilege('authenticated',
       'public.rpc_record_expense_v2(text,date,text,text,numeric,text,uuid,text,uuid)','EXECUTE')
     OR has_function_privilege('anon',
       'public.rpc_record_expense_v2(text,date,text,text,numeric,text,uuid,text,uuid)','EXECUTE')
     OR has_function_privilege('service_role',
       'public.rpc_record_expense_v2(text,date,text,text,numeric,text,uuid,text,uuid)','EXECUTE') THEN
    RAISE EXCEPTION 'Expense RPC ACL changed unexpectedly';
  END IF;
  IF has_function_privilege('authenticated',
       'public.rpc_record_expense_v2(date,text,text,numeric,text,uuid,text,uuid)','EXECUTE') THEN
    RAISE EXCEPTION 'Legacy Expense RPC overload remains executable';
  END IF;
END
$acl$;

SELECT 'Expense accounting-period PostgreSQL 17 runtime passed' AS result;
