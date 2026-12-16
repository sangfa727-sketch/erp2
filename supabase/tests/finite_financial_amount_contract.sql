\set ON_ERROR_STOP on

DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN CREATE ROLE service_role NOLOGIN; END IF;
END
$roles$;

CREATE SCHEMA IF NOT EXISTS auth;
CREATE SCHEMA IF NOT EXISTS extensions;
CREATE EXTENSION IF NOT EXISTS "uuid-ossp" WITH SCHEMA extensions;
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;

CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE AS 'SELECT NULL::uuid';

CREATE OR REPLACE FUNCTION public.current_company_id()
RETURNS uuid LANGUAGE sql STABLE AS $$ SELECT 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::uuid $$;

CREATE OR REPLACE FUNCTION public.fn_assert_manual_permission(text[])
RETURNS void LANGUAGE plpgsql AS $$ BEGIN RETURN; END $$;

-- Seed the exact existing signatures and ACLs so CREATE OR REPLACE must preserve them.
CREATE OR REPLACE FUNCTION public.rpc_create_manual_ar(
  p_idempotency_key text, p_customer_id uuid, p_amount numeric,
  p_transaction_date date DEFAULT CURRENT_DATE, p_notes text DEFAULT NULL
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $$ BEGIN RETURN '{}'::jsonb; END $$;

CREATE OR REPLACE FUNCTION public.rpc_adjust_product_stock_v2(
  p_product_id uuid, p_delta numeric, p_reason text
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $stub$ BEGIN RETURN '{}'::jsonb; END $stub$;

CREATE OR REPLACE FUNCTION public.rpc_record_expense_v2(
  p_idempotency_key text, p_expense_date date, p_category text, p_description text,
  p_amount numeric, p_paid_by text DEFAULT 'cash', p_bank_account_id uuid DEFAULT NULL,
  p_ref_type text DEFAULT 'general', p_ref_id uuid DEFAULT NULL
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $$ BEGIN RETURN '{}'::jsonb; END $$;

REVOKE ALL ON FUNCTION public.rpc_create_manual_ar(text,uuid,numeric,date,text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_create_manual_ar(text,uuid,numeric,date,text) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.rpc_record_expense_v2(text,date,text,text,numeric,text,uuid,text,uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.rpc_adjust_product_stock_v2(uuid,numeric,text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_adjust_product_stock_v2(uuid,numeric,text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.rpc_record_expense_v2(text,date,text,text,numeric,text,uuid,text,uuid) TO authenticated;

\ir ../migrations/20261216162946_reject_non_finite_manual_ar_and_expense_amounts.sql

DO $contract$
DECLARE
  v_ar_def text;
  v_expense_def text;
  v_stock_def text;
  v_amount numeric;
  v_ar_oid oid := 'public.rpc_create_manual_ar(text,uuid,numeric,date,text)'::regprocedure;
  v_expense_oid oid := 'public.rpc_record_expense_v2(text,date,text,text,numeric,text,uuid,text,uuid)'::regprocedure;
  v_stock_oid oid := 'public.rpc_adjust_product_stock_v2(uuid,numeric,text)'::regprocedure;
BEGIN
  v_ar_def := lower(pg_get_functiondef(v_ar_oid));
  v_expense_def := lower(pg_get_functiondef(v_expense_oid));
  v_stock_def := lower(pg_get_functiondef(v_stock_oid));

  IF position('p_amount::text in (' IN v_ar_def) = 0
     OR position('p_amount::text in (' IN v_ar_def) > position('pg_advisory_xact_lock' IN v_ar_def)
     OR position('p_amount::text in (' IN v_expense_def) = 0
     OR position('p_amount::text in (' IN v_expense_def) > position('pg_advisory_xact_lock' IN v_expense_def)
     OR position('p_delta::text in (' IN v_stock_def) = 0 THEN
    RAISE EXCEPTION 'Finite amount guards must run before idempotency hashing/locking';
  END IF;

  IF NOT (SELECT prosecdef FROM pg_proc WHERE oid = v_ar_oid)
     OR NOT (SELECT prosecdef FROM pg_proc WHERE oid = v_expense_oid)
     OR NOT (SELECT proconfig @> ARRAY['search_path=pg_catalog, extensions, public, pg_temp'] FROM pg_proc WHERE oid = v_ar_oid)
     OR NOT (SELECT prosecdef FROM pg_proc WHERE oid = v_stock_oid)
     OR NOT (SELECT proconfig @> ARRAY['search_path=pg_catalog, extensions, public, pg_temp'] FROM pg_proc WHERE oid = v_expense_oid)
     OR NOT (SELECT proconfig @> ARRAY['search_path=pg_catalog, extensions, public, pg_temp'] FROM pg_proc WHERE oid = v_stock_oid) THEN
    RAISE EXCEPTION 'SECURITY DEFINER or restricted search_path changed unexpectedly';
  END IF;

  IF NOT has_function_privilege('authenticated', v_ar_oid, 'EXECUTE')
     OR NOT has_function_privilege('service_role', v_ar_oid, 'EXECUTE')
     OR has_function_privilege('anon', v_ar_oid, 'EXECUTE')
     OR has_function_privilege('public', v_ar_oid, 'EXECUTE')
     OR NOT has_function_privilege('authenticated', v_expense_oid, 'EXECUTE')
     OR has_function_privilege('service_role', v_expense_oid, 'EXECUTE')
     OR has_function_privilege('anon', v_expense_oid, 'EXECUTE')
     OR has_function_privilege('public', v_expense_oid, 'EXECUTE')
     OR NOT has_function_privilege('authenticated', v_stock_oid, 'EXECUTE')
     OR NOT has_function_privilege('service_role', v_stock_oid, 'EXECUTE')
     OR has_function_privilege('anon', v_stock_oid, 'EXECUTE')
     OR has_function_privilege('public', v_stock_oid, 'EXECUTE') THEN
    RAISE EXCEPTION 'CREATE OR REPLACE did not preserve the expected financial RPC ACLs';
  END IF;

  FOREACH v_amount IN ARRAY ARRAY['NaN'::numeric, 'Infinity'::numeric, '-Infinity'::numeric] LOOP
    BEGIN
      PERFORM public.rpc_create_manual_ar('manual-ar-finite-001', NULL, v_amount, CURRENT_DATE, NULL);
      RAISE EXCEPTION 'Manual AR unexpectedly accepted non-finite amount %', v_amount;
    EXCEPTION WHEN SQLSTATE '22023' THEN
      NULL;
    END;

    BEGIN
      PERFORM public.rpc_record_expense_v2('expense-finite-001', CURRENT_DATE, 'test', 'test', v_amount, 'cash', NULL, 'general', NULL);
      RAISE EXCEPTION 'Expense unexpectedly accepted non-finite amount %', v_amount;
    EXCEPTION WHEN SQLSTATE '22023' THEN
      NULL;
    END;

    BEGIN
      PERFORM public.rpc_adjust_product_stock_v2('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', v_amount, 'finite amount contract');
      RAISE EXCEPTION 'Stock adjustment unexpectedly accepted non-finite delta %', v_amount;
    EXCEPTION WHEN SQLSTATE '22023' THEN
      NULL;
    END;
  END LOOP;
END
$contract$;
