-- Isolated PostgreSQL 17 runtime for persistent discrepancy cases.
\set ON_ERROR_STOP on

DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN; END IF;
END
$roles$;

CREATE SCHEMA IF NOT EXISTS auth;
CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE AS $uid$
  SELECT nullif(current_setting('test.user_id',true),'')::uuid
$uid$;

CREATE TABLE public.companies(id uuid PRIMARY KEY);
CREATE TABLE public.profiles(
  id uuid PRIMARY KEY,
  auth_user_id text,
  company_id uuid NOT NULL,
  role text NOT NULL,
  is_active boolean DEFAULT true,
  is_deleted boolean DEFAULT false
);
CREATE OR REPLACE FUNCTION public.current_company_id()
RETURNS uuid LANGUAGE sql STABLE AS $company$
  SELECT nullif(current_setting('test.company_id',true),'')::uuid
$company$;
CREATE OR REPLACE FUNCTION public.fn_has_manual_permission(p_required text[])
RETURNS boolean LANGUAGE sql STABLE AS $permission$
  SELECT current_setting('test.money_flow_permission',true)='yes'
$permission$;
CREATE OR REPLACE FUNCTION public.fn_assert_manual_permission(p_required text[])
RETURNS void LANGUAGE plpgsql AS $permission$
BEGIN
  IF NOT public.fn_has_manual_permission(p_required) THEN
    RAISE EXCEPTION 'Permission denied' USING ERRCODE='42501';
  END IF;
END
$permission$;

INSERT INTO public.companies VALUES
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'),
 ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb');
INSERT INTO public.profiles(id,auth_user_id,company_id,role) VALUES
 ('11111111-1111-4111-8111-111111111111','11111111-1111-4111-8111-111111111111','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','owner'),
 ('22222222-2222-4222-8222-222222222222','22222222-2222-4222-8222-222222222222','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','admin'),
 ('33333333-3333-4333-8333-333333333333','33333333-3333-4333-8333-333333333333','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','owner');

\ir ../migrations/20261219100000_persistent_discrepancy_case_foundation.sql
\ir ../migrations/20261219100000_persistent_discrepancy_case_foundation.sql

DO $runtime$
DECLARE
  v_case uuid;
  v_replay uuid;
  v_evidence uuid;
  v_result jsonb;
  v_denied boolean := false;
  v_count integer;
BEGIN
  PERFORM set_config('test.user_id','11111111-1111-4111-8111-111111111111',true);
  PERFORM set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
  PERFORM set_config('test.money_flow_permission','yes',true);

  v_case := public.rpc_create_discrepancy_case(
    'ledger:entry-group:0001','ledger','critical','Unbalanced ledger group',
    jsonb_build_object('entry_group_id','00000000-0000-4000-8000-000000000001'),
    jsonb_build_object('debit',300000,'credit',0),
    jsonb_build_object('debit',300000,'credit',300000)
  );
  v_replay := public.rpc_create_discrepancy_case(
    'ledger:entry-group:0001','ledger','critical','Unbalanced ledger group',
    jsonb_build_object('entry_group_id','00000000-0000-4000-8000-000000000001'),
    jsonb_build_object('debit',300000,'credit',0),
    jsonb_build_object('debit',300000,'credit',300000)
  );
  IF v_case IS DISTINCT FROM v_replay
     OR (SELECT before_snapshot FROM public.discrepancy_cases WHERE id=v_case) <> '{"debit": 300000, "credit": 0}'::jsonb
     OR (SELECT after_snapshot FROM public.discrepancy_cases WHERE id=v_case) <> '{"debit": 300000, "credit": 300000}'::jsonb
     OR (SELECT count(*) FROM public.discrepancy_cases WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa')<>1
     OR (SELECT count(*) FROM public.discrepancy_case_events WHERE case_id=v_case AND event_type='case_opened')<>1 THEN
    RAISE EXCEPTION 'Idempotent case creation created duplicate cases or opening events';
  END IF;

  v_result := public.rpc_transition_discrepancy_case(v_case,'investigating','Assigned for investigation');
  v_result := public.rpc_transition_discrepancy_case(v_case,'awaiting_approval','Evidence review requested');

  -- Submitter cannot approve their own investigation.
  BEGIN
    PERFORM public.rpc_transition_discrepancy_case(v_case,'resolved','Approve findings','Unknown / Under Investigation');
    RAISE EXCEPTION 'Self-approval unexpectedly succeeded';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;

  -- A different authenticated company member approves the resolution.
  PERFORM set_config('test.user_id','22222222-2222-4222-8222-222222222222',true);
  v_result := public.rpc_transition_discrepancy_case(v_case,'resolved','Independent approval','Unknown / Under Investigation');
  IF v_result->>'status' <> 'resolved' THEN RAISE EXCEPTION 'Independent approval did not resolve case'; END IF;

  -- Evidence requires a valid digest and is recorded in the event stream atomically.
  v_evidence := public.rpc_add_discrepancy_evidence(
    v_case,'document','storage://synthetic/evidence-1',
    repeat('a',64),'Synthetic supplier statement'
  );
  IF NOT EXISTS (SELECT 1 FROM public.discrepancy_evidence WHERE id=v_evidence AND case_id=v_case)
     OR NOT EXISTS (SELECT 1 FROM public.discrepancy_case_events WHERE case_id=v_case AND event_type='evidence_added') THEN
    RAISE EXCEPTION 'Evidence row and append-only event were not both recorded';
  END IF;

  -- Verification must be performed by a person other than the resolver.
  BEGIN
    PERFORM public.rpc_transition_discrepancy_case(v_case,'verified','Verify result');
    RAISE EXCEPTION 'Resolver unexpectedly verified own resolution';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
  PERFORM set_config('test.user_id','11111111-1111-4111-8111-111111111111',true);
  v_result := public.rpc_transition_discrepancy_case(v_case,'verified','Independent verification');
  IF v_result->>'status' <> 'verified' THEN RAISE EXCEPTION 'Independent verification failed'; END IF;
  BEGIN
    PERFORM public.rpc_transition_discrepancy_case(v_case,'closed','Close case');
    RAISE EXCEPTION 'Verifier unexpectedly closed own case';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
  PERFORM set_config('test.user_id','22222222-2222-4222-8222-222222222222',true);
  v_result := public.rpc_transition_discrepancy_case(v_case,'closed','Independent closure');
  IF v_result->>'status' <> 'closed' THEN RAISE EXCEPTION 'Independent closure failed'; END IF;

  -- Append-only history must reject update, delete and truncate.
  BEGIN
    UPDATE public.discrepancy_case_events SET reason='tampered' WHERE case_id=v_case;
    RAISE EXCEPTION 'Event update unexpectedly succeeded';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
  BEGIN
    DELETE FROM public.discrepancy_case_events WHERE case_id=v_case;
    RAISE EXCEPTION 'Event delete unexpectedly succeeded';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
  BEGIN
    TRUNCATE public.discrepancy_case_events;
    RAISE EXCEPTION 'Event truncate unexpectedly succeeded';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;

  -- Evidence is append-only and cannot be reassigned or deleted.
  BEGIN
    UPDATE public.discrepancy_evidence SET caption='tampered' WHERE id=v_evidence;
    RAISE EXCEPTION 'Evidence update unexpectedly succeeded';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
  BEGIN
    DELETE FROM public.discrepancy_evidence WHERE id=v_evidence;
    RAISE EXCEPTION 'Evidence delete unexpectedly succeeded';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
  BEGIN
    INSERT INTO public.discrepancy_evidence(
      company_id,case_id,evidence_type,content_sha256,caption,added_by
    ) VALUES (
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',v_case,'hash',repeat('b',64),
      'Cross-company evidence link','33333333-3333-4333-8333-333333333333'
    );
    RAISE EXCEPTION 'Cross-company evidence link unexpectedly succeeded';
  EXCEPTION WHEN foreign_key_violation THEN NULL;
  END;

  -- Tenant B cannot transition Tenant A's case.
  PERFORM set_config('test.user_id','33333333-3333-4333-8333-333333333333',true);
  PERFORM set_config('test.company_id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',true);
  BEGIN
    PERFORM public.rpc_transition_discrepancy_case(v_case,'investigating','Cross tenant attempt');
    RAISE EXCEPTION 'Cross-tenant case transition unexpectedly succeeded';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  IF EXISTS (SELECT 1 FROM public.discrepancy_cases WHERE id=v_case AND company_id='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb') THEN
    RAISE EXCEPTION 'Tenant B observed Tenant A case as its own';
  END IF;

  -- Missing permission is fail-closed.
  PERFORM set_config('test.user_id','11111111-1111-4111-8111-111111111111',true);
  PERFORM set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
  PERFORM set_config('test.money_flow_permission','no',true);
  BEGIN
    PERFORM public.rpc_create_discrepancy_case('should-deny','other','info','Should be denied','{}');
    RAISE EXCEPTION 'Case creation without Money Flow permission unexpectedly succeeded';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;

  IF has_function_privilege('anon','public.rpc_create_discrepancy_case(text,text,text,text,jsonb,jsonb,jsonb)','EXECUTE')
     OR has_function_privilege('service_role','public.rpc_create_discrepancy_case(text,text,text,text,jsonb,jsonb,jsonb)','EXECUTE')
     OR NOT has_function_privilege('authenticated','public.rpc_create_discrepancy_case(text,text,text,text,jsonb,jsonb,jsonb)','EXECUTE') THEN
    RAISE EXCEPTION 'Case RPC execution ACL is not least-privilege';
  END IF;
  IF has_table_privilege('authenticated','public.discrepancy_cases','INSERT')
     OR has_table_privilege('authenticated','public.discrepancy_cases','UPDATE')
     OR has_table_privilege('authenticated','public.discrepancy_cases','DELETE') THEN
    RAISE EXCEPTION 'Authenticated clients can mutate case tables outside trusted RPCs';
  END IF;
  SELECT count(*) INTO v_count FROM public.discrepancy_case_events WHERE case_id=v_case;
  IF v_count <> 7 THEN
    RAISE EXCEPTION 'Unexpected immutable case event count: %',v_count;
  END IF;
END
$runtime$;

-- Exercise the actual authenticated RLS boundary, not only the SECURITY DEFINER RPC guard.
SELECT set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false);
SELECT set_config('test.money_flow_permission','yes',false);
SET ROLE authenticated;
DO $tenant_a_read$
BEGIN
  IF (SELECT count(*) FROM public.discrepancy_cases) <> 1
     OR (SELECT count(*) FROM public.discrepancy_case_events) <> 7
     OR (SELECT count(*) FROM public.discrepancy_evidence) <> 1 THEN
    RAISE EXCEPTION 'Tenant A cannot read its complete discrepancy case history';
  END IF;
END
$tenant_a_read$;
RESET ROLE;

SELECT set_config('test.company_id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',false);
SET ROLE authenticated;
DO $tenant_b_read$
BEGIN
  IF (SELECT count(*) FROM public.discrepancy_cases) <> 0
     OR (SELECT count(*) FROM public.discrepancy_case_events) <> 0
     OR (SELECT count(*) FROM public.discrepancy_evidence) <> 0 THEN
    RAISE EXCEPTION 'Tenant B can read Tenant A discrepancy data';
  END IF;
END
$tenant_b_read$;
RESET ROLE;
