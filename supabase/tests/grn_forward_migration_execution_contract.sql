-- Isolated forward-migration execution contract.
-- The stub represents the already-deployed 8-argument RPC and its existing ACL.
DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    CREATE ROLE anon NOLOGIN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN
    CREATE ROLE authenticated NOLOGIN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN
    CREATE ROLE service_role NOLOGIN;
  END IF;
END
$roles$;

CREATE SCHEMA IF NOT EXISTS extensions;
CREATE TABLE public.purchases (
  id uuid PRIMARY KEY,
  company_id uuid,
  supplier_id uuid,
  items_total numeric,
  amount_paid numeric,
  prepaid_amount numeric,
  is_received boolean,
  transport_fee numeric,
  grand_total numeric,
  ledger_entry_group_id uuid
);

CREATE FUNCTION public.rpc_create_grn_v2(
  p_grn_no text,
  p_supplier_id uuid,
  p_received_date date,
  p_vehicle_no text,
  p_carrier_name text,
  p_notes text,
  p_items jsonb,
  p_purchase_id uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $stub$ SELECT '{}'::jsonb $stub$;

REVOKE ALL ON FUNCTION public.rpc_create_grn_v2(text,uuid,date,text,text,text,jsonb,uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rpc_create_grn_v2(text,uuid,date,text,text,text,jsonb,uuid) TO authenticated;

\ir ../migrations/20261216162928_replace_grn_rpc_generated_cost_fix.sql

CREATE FUNCTION public.current_company_id()
RETURNS uuid LANGUAGE sql STABLE AS $company$ SELECT nullif(current_setting('test.company_id', true), '')::uuid $company$;
CREATE FUNCTION public.fn_assert_manual_permission(text[])
RETURNS void LANGUAGE plpgsql AS 'BEGIN RETURN; END;';
CREATE FUNCTION public.rpc_delete_grn_v2(uuid)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS 'SELECT ''{}''::jsonb';
REVOKE ALL ON FUNCTION public.rpc_delete_grn_v2(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rpc_delete_grn_v2(uuid) TO authenticated;

CREATE TABLE public.companies (
  id uuid PRIMARY KEY,
  name text NOT NULL DEFAULT 'Synthetic company',
  allow_negative_stock boolean DEFAULT false,
  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now(),
  receipt_header text DEFAULT '',
  receipt_footer text DEFAULT '',
  show_logo boolean DEFAULT true,
  printer_paper text DEFAULT 'thermal80',
  printer_connection text DEFAULT 'browser',
  printer_ip text DEFAULT '',
  printer_auto_print boolean DEFAULT false,
  allow_price_edit boolean DEFAULT false,
  address text,
  phone text,
  email text,
  logo_url text,
  admin_permission_ceiling text[] NOT NULL DEFAULT ARRAY[]::text[]
);
CREATE TABLE public.profiles (
  id uuid PRIMARY KEY,
  auth_user_id text,
  company_id uuid,
  role text,
  is_active boolean DEFAULT true,
  is_deleted boolean DEFAULT false,
  created_at timestamptz DEFAULT now()
);
CREATE TABLE public.audit_events (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  company_id uuid,
  user_id uuid,
  event_name text,
  payload_json jsonb,
  created_at timestamptz DEFAULT now()
);
CREATE TABLE public.company_accounting_period_locks (
  company_id uuid NOT NULL,
  period_start date NOT NULL,
  period_end date NOT NULL,
  is_locked boolean NOT NULL DEFAULT true
);
\ir ../migrations/20261218193000_grn_accounting_period_enforcement.sql

INSERT INTO public.companies(id)
VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa');
INSERT INTO public.company_accounting_period_locks(
  company_id, period_start, period_end, is_locked
) VALUES (
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', DATE '2026-11-01', DATE '2026-11-30', true
);

-- Date-only GRN periods must remain stable under a non-UTC session timezone.
SET TIME ZONE 'Pacific/Kiritimati';

DO $period_runtime$
BEGIN
  PERFORM public.fn_assert_accounting_period_open_date(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', DATE '2026-10-31'
  );
  BEGIN
    PERFORM public.fn_assert_accounting_period_open_date(
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', DATE '2026-11-15'
    );
    RAISE EXCEPTION 'Locked GRN accounting date unexpectedly passed period guard';
  EXCEPTION WHEN object_not_in_prerequisite_state THEN
    NULL;
  END;
  IF has_function_privilege('authenticated',
      'public.fn_assert_accounting_period_open_date(uuid,date)', 'EXECUTE')
     OR has_function_privilege('anon',
      'public.fn_assert_accounting_period_open_date(uuid,date)', 'EXECUTE') THEN
    RAISE EXCEPTION 'Internal date-based period guard is exposed to API roles';
  END IF;
END
$period_runtime$;


-- Company-local accounting date is independent of the PostgreSQL session TZ.
\ir ../migrations/20261218200000_company_accounting_timezone.sql

-- Supabase normally provisions this schema; the isolated PostgreSQL fixture must do so explicitly.
CREATE SCHEMA IF NOT EXISTS auth;
CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE AS $uid$
  SELECT nullif(current_setting('test.user_id', true), '')::uuid
$uid$;

DO $timezone_runtime$
DECLARE
  v_company uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  v_lock_start date;
  v_lock_end date;
  v_instant timestamptz := clock_timestamp();
BEGIN
  IF public.fn_company_accounting_date(v_company, TIMESTAMPTZ '2026-12-18 18:30:00+00')
     <> DATE '2026-12-19' THEN
    RAISE EXCEPTION 'Asia/Yangon accounting date did not cross UTC midnight correctly';
  END IF;

  IF has_function_privilege('authenticated',
       'public.fn_company_accounting_date(uuid,timestamptz)', 'EXECUTE')
     OR has_function_privilege('anon',
       'public.fn_company_accounting_date(uuid,timestamptz)', 'EXECUTE') THEN
    RAISE EXCEPTION 'Internal company accounting date helper is exposed to API roles';
  END IF;
  IF has_column_privilege('anon','public.companies','accounting_timezone','INSERT')
     OR has_column_privilege('authenticated','public.companies','accounting_timezone','INSERT')
     OR has_column_privilege('service_role','public.companies','accounting_timezone','INSERT')
     OR has_column_privilege('anon','public.companies','accounting_timezone','UPDATE')
     OR has_column_privilege('authenticated','public.companies','accounting_timezone','UPDATE')
     OR has_column_privilege('service_role','public.companies','accounting_timezone','UPDATE') THEN
    RAISE EXCEPTION 'API roles can directly insert or update the company timezone';
  END IF;
  IF NOT has_column_privilege('anon','public.companies','name','INSERT')
     OR NOT has_column_privilege('authenticated','public.companies','name','INSERT')
     OR NOT has_column_privilege('service_role','public.companies','name','INSERT')
     OR NOT has_column_privilege('authenticated','public.companies','name','UPDATE')
     OR NOT has_column_privilege('authenticated','public.companies','admin_permission_ceiling','UPDATE')
     OR NOT has_column_privilege('service_role','public.companies','logo_url','UPDATE') THEN
    RAISE EXCEPTION 'Existing Company insert/update permissions were not preserved';
  END IF;
  IF NOT has_function_privilege('authenticated',
       'public.rpc_owner_set_company_timezone(text)', 'EXECUTE')
     OR has_function_privilege('anon',
       'public.rpc_owner_set_company_timezone(text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'Company timezone RPC execution ACL is incorrect';
  END IF;

  INSERT INTO public.profiles(id,auth_user_id,company_id,role)
  VALUES
    ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1',v_company,'owner'),
    ('cccccccc-cccc-4ccc-8ccc-cccccccccccc','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2',v_company,'staff');

  PERFORM set_config('test.company_id',v_company::text,true);
  PERFORM set_config('test.user_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1',true);

  v_lock_start := least(
    (v_instant AT TIME ZONE 'Asia/Yangon')::date,
    (v_instant AT TIME ZONE 'America/Los_Angeles')::date
  ) - 1;
  v_lock_end := greatest(
    (clock_timestamp() AT TIME ZONE 'Asia/Yangon')::date,
    (clock_timestamp() AT TIME ZONE 'America/Los_Angeles')::date
  ) + 1;
  INSERT INTO public.company_accounting_period_locks(company_id,period_start,period_end,is_locked)
  VALUES (v_company,v_lock_start,v_lock_end,true);
  BEGIN
    PERFORM public.rpc_owner_set_company_timezone('America/Los_Angeles');
    RAISE EXCEPTION 'Timezone change unexpectedly bypassed a locked accounting period';
  EXCEPTION WHEN object_not_in_prerequisite_state THEN
    NULL;
  END;
  IF (SELECT accounting_timezone FROM public.companies WHERE id=v_company) <> 'Asia/Yangon'
     OR EXISTS (SELECT 1 FROM public.audit_events
       WHERE company_id=v_company AND event_name='company_accounting_timezone_changed') THEN
    RAISE EXCEPTION 'Blocked timezone change modified company state or audit history';
  END IF;
  DELETE FROM public.company_accounting_period_locks
  WHERE company_id=v_company AND period_start=v_lock_start AND period_end=v_lock_end;

  PERFORM public.rpc_owner_set_company_timezone('America/Los_Angeles');

  IF public.fn_company_accounting_date(v_company, TIMESTAMPTZ '2026-12-18 18:30:00+00')
     <> DATE '2026-12-18' THEN
    RAISE EXCEPTION 'Owner timezone RPC did not update the company accounting date';
  END IF;
  IF (SELECT count(*) FROM public.audit_events
      WHERE company_id=v_company AND event_name='company_accounting_timezone_changed'
        AND payload_json->>'before'='Asia/Yangon'
        AND payload_json->>'after'='America/Los_Angeles') <> 1 THEN
    RAISE EXCEPTION 'Timezone change did not record exact before/after audit evidence';
  END IF;

  PERFORM set_config('test.user_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1',true);
  BEGIN
    PERFORM public.rpc_owner_set_company_timezone('Mars/Olympus');
    RAISE EXCEPTION 'Invalid IANA timezone unexpectedly succeeded';
  EXCEPTION WHEN invalid_parameter_value THEN
    NULL;
  END;
  IF (SELECT accounting_timezone FROM public.companies WHERE id=v_company) <> 'America/Los_Angeles'
     OR (SELECT count(*) FROM public.audit_events
         WHERE company_id=v_company AND event_name='company_accounting_timezone_changed') <> 1 THEN
    RAISE EXCEPTION 'Invalid timezone changed company state or created an audit event';
  END IF;

  PERFORM set_config('test.user_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2',true);
  BEGIN
    PERFORM public.rpc_owner_set_company_timezone('Asia/Singapore');
    RAISE EXCEPTION 'Non-owner unexpectedly changed company timezone';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
  IF (SELECT accounting_timezone FROM public.companies WHERE id=v_company) <> 'America/Los_Angeles' THEN
    RAISE EXCEPTION 'Rejected non-owner timezone change modified company state';
  END IF;
END
$timezone_runtime$;

DO $assert$
DECLARE
  v_oid oid := 'public.rpc_create_grn_v2(text,uuid,date,text,text,text,jsonb,uuid)'::regprocedure;
  v_definition text;
  v_acl aclitem[];
BEGIN
  SELECT pg_get_functiondef(v_oid), p.proacl
    INTO v_definition, v_acl
  FROM pg_proc p
  WHERE p.oid = v_oid;

  IF NOT EXISTS (SELECT 1 FROM pg_proc WHERE oid = v_oid AND prosecdef) THEN
    RAISE EXCEPTION 'Forward migration did not preserve SECURITY DEFINER';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_proc p
    WHERE p.oid = v_oid
      AND 'search_path=pg_catalog, extensions, public, pg_temp' = ANY(p.proconfig)
  ) THEN
    RAISE EXCEPTION 'Forward migration did not preserve the restricted search_path';
  END IF;
  IF has_function_privilege('authenticated', v_oid, 'EXECUTE') IS NOT TRUE
     OR has_function_privilege('anon', v_oid, 'EXECUTE') IS TRUE
     OR EXISTS (
       SELECT 1 FROM aclexplode(coalesce(v_acl, acldefault('f', (SELECT proowner FROM pg_proc WHERE oid = v_oid))))
       WHERE grantee = 0 AND privilege_type = 'EXECUTE'
     ) THEN
    RAISE EXCEPTION 'Forward migration changed the deployed RPC execution boundary';
  END IF;
  IF v_definition ~* 'insert\s+into\s+public\.damaged_stock\s*\([^)]*\btotal_cost\b' THEN
    RAISE EXCEPTION 'Forward RPC still explicitly writes GENERATED ALWAYS total_cost';
  END IF;
  IF v_definition !~* 'landed_unit_cost, qty_remaining' THEN
    RAISE EXCEPTION 'Forward RPC lost the separate landed unit cost fields';
  END IF;
END
$assert$;
