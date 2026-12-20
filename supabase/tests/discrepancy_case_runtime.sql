-- Isolated PostgreSQL 17 runtime for persistent discrepancy cases.
\set ON_ERROR_STOP on

DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN; END IF;
END
$roles$;

GRANT USAGE ON SCHEMA public TO anon,authenticated,service_role;

CREATE SCHEMA IF NOT EXISTS auth;
CREATE SCHEMA IF NOT EXISTS storage;
GRANT USAGE ON SCHEMA auth TO anon,authenticated,service_role;
GRANT USAGE ON SCHEMA storage TO anon,authenticated,service_role;
CREATE TABLE storage.buckets(id text PRIMARY KEY,name text NOT NULL,public boolean NOT NULL,file_size_limit bigint,allowed_mime_types text[]);
CREATE TABLE storage.objects(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),bucket_id text NOT NULL,name text NOT NULL,owner_id text);
ALTER TABLE storage.objects ENABLE ROW LEVEL SECURITY;
GRANT SELECT,INSERT,DELETE ON storage.objects TO authenticated;
CREATE OR REPLACE FUNCTION auth.jwt()
RETURNS jsonb LANGUAGE sql STABLE AS $jwt$
 SELECT coalesce(nullif(current_setting('test.jwt',true),'')::jsonb,jsonb_build_object('role',current_user))
$jwt$;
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
CREATE OR REPLACE FUNCTION public.get_my_company_id()
RETURNS uuid LANGUAGE sql STABLE AS $company$
  SELECT public.current_company_id()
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
\ir ../migrations/20261220233001_discrepancy_evidence_private_upload.sql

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
    v_case,'note',NULL,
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
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',v_case,'note',repeat('b',64),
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

-- Private evidence upload and trusted finalization checks.
SELECT set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false);
SELECT set_config('test.user_id','11111111-1111-4111-8111-111111111111',false);
SELECT set_config('test.money_flow_permission','yes',false);
SELECT set_config('test.jwt','{"role":"authenticated"}',false);
SELECT set_config('test.case_id',(SELECT id::text FROM public.discrepancy_cases WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa' LIMIT 1),false);
SET ROLE authenticated;
DO $storage_upload$
DECLARE v_case uuid;
BEGIN
 v_case := current_setting('test.case_id')::uuid;
 INSERT INTO storage.objects(bucket_id,name,owner_id)
 VALUES('discrepancy-evidence','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa/'||v_case::text||'/44444444-4444-4444-8444-444444444444.pdf',auth.uid()::text);
 IF (SELECT count(*) FROM storage.objects WHERE bucket_id='discrepancy-evidence')<>1 THEN RAISE EXCEPTION 'Tenant A cannot read its own evidence'; END IF;
 INSERT INTO storage.objects(bucket_id,name,owner_id)
 VALUES('discrepancy-evidence','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa/'||v_case::text||'/66666666-6666-4666-8666-666666666666.pdf',auth.uid()::text);
 INSERT INTO storage.objects(bucket_id,name,owner_id)
 VALUES('discrepancy-evidence','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa/'||v_case::text||'/88888888-8888-4888-8888-888888888888.pdf','33333333-3333-4333-8333-333333333333');
 IF (SELECT count(*) FROM storage.objects WHERE bucket_id='discrepancy-evidence')<>2 THEN
  RAISE EXCEPTION 'A user can read another user’s unfinalized upload';
 END IF;
 BEGIN
  PERFORM public.rpc_add_discrepancy_evidence(v_case,'document',
   'storage://discrepancy-evidence/aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa/'||v_case::text||'/77777777-7777-4777-8777-777777777777.pdf',
   repeat('a',64),'Forged client file hash');
  RAISE EXCEPTION 'Authenticated caller forged a file evidence record';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;
 BEGIN
  PERFORM public.rpc_add_discrepancy_evidence(v_case,'document',NULL,repeat('c',64),'Forged document metadata');
  RAISE EXCEPTION 'Authenticated caller forged a document without private storage';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;
 BEGIN
  INSERT INTO storage.objects(bucket_id,name,owner_id)
  VALUES('discrepancy-evidence','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb/'||v_case::text||'/55555555-5555-4555-8555-555555555555.pdf',auth.uid()::text);
  RAISE EXCEPTION 'Cross-tenant evidence upload unexpectedly succeeded';
 EXCEPTION WHEN insufficient_privilege OR check_violation THEN NULL;
 END;
 DELETE FROM storage.objects WHERE name='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa/'||v_case::text||'/44444444-4444-4444-8444-444444444444.pdf';
 IF EXISTS(SELECT 1 FROM storage.objects WHERE name='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa/'||v_case::text||'/44444444-4444-4444-8444-444444444444.pdf') THEN
  RAISE EXCEPTION 'Owner could not clean up an unfinalized upload';
 END IF;
END
$storage_upload$;
RESET ROLE;

DO $finalize_acl$
BEGIN
 IF has_function_privilege('authenticated','public.rpc_finalize_discrepancy_evidence(uuid,uuid,uuid,text,text,text,text,text,text,bigint)','EXECUTE')
  OR NOT has_function_privilege('service_role','public.rpc_finalize_discrepancy_evidence(uuid,uuid,uuid,text,text,text,text,text,text,bigint)','EXECUTE') THEN
  RAISE EXCEPTION 'Evidence finalizer RPC is not service-role-only';
 END IF;
END
$finalize_acl$;

SELECT set_config('test.jwt','{"role":"service_role"}',false);
SET ROLE service_role;
DO $finalize_runtime$
DECLARE v_case uuid; v_id uuid; v_replay uuid; v_uri text;
BEGIN
 v_case := current_setting('test.case_id')::uuid;
 v_uri := 'storage://discrepancy-evidence/aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa/'||v_case::text||'/66666666-6666-4666-8666-666666666666.pdf';
 v_id := public.rpc_finalize_discrepancy_evidence('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',v_case,
  '11111111-1111-4111-8111-111111111111',v_uri,repeat('b',64),'Synthetic invoice','document','invoice.pdf','application/pdf',128);
 v_replay := public.rpc_finalize_discrepancy_evidence('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',v_case,
  '11111111-1111-4111-8111-111111111111',v_uri,repeat('b',64),'Synthetic invoice','document','invoice.pdf','application/pdf',128);
 IF v_replay IS DISTINCT FROM v_id THEN RAISE EXCEPTION 'Evidence replay was not idempotent'; END IF;
 PERFORM set_config('test.finalized_evidence_id',v_id::text,false);
END
$finalize_runtime$;
RESET ROLE;
DO $finalize_assert$
DECLARE v_id uuid := current_setting('test.finalized_evidence_id')::uuid;
BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.discrepancy_evidence WHERE id=v_id AND file_size_bytes=128 AND mime_type='application/pdf')
  OR NOT EXISTS(SELECT 1 FROM public.discrepancy_case_events WHERE payload->>'hash_verified_server_side'='true') THEN
  RAISE EXCEPTION 'Finalizer did not record metadata and event atomically';
 END IF;
END
$finalize_assert$;

SELECT set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false);
SELECT set_config('test.user_id','11111111-1111-4111-8111-111111111111',false);
SELECT set_config('test.money_flow_permission','yes',false);
SELECT set_config('test.jwt','{"role":"authenticated"}',false);
SET ROLE authenticated;
DO $finalized_object_immutable$
DECLARE v_case uuid := current_setting('test.case_id')::uuid;
BEGIN
 DELETE FROM storage.objects WHERE name='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa/'||v_case::text||'/66666666-6666-4666-8666-666666666666.pdf';
 IF NOT EXISTS(SELECT 1 FROM storage.objects WHERE name='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa/'||v_case::text||'/66666666-6666-4666-8666-666666666666.pdf') THEN
  RAISE EXCEPTION 'Finalized evidence object was deletable';
 END IF;
END
$finalized_object_immutable$;
RESET ROLE;

SELECT set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false);
SELECT set_config('test.user_id','11111111-1111-4111-8111-111111111111',false);
SELECT set_config('test.money_flow_permission','yes',false);
SELECT set_config('test.jwt','{"role":"authenticated"}',false);
SET ROLE authenticated;
DO $finalized_object_immutable$
DECLARE v_case uuid := current_setting('test.case_id')::uuid;
BEGIN
 DELETE FROM storage.objects WHERE name='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa/'||v_case::text||'/66666666-6666-4666-8666-666666666666.pdf';
 IF NOT EXISTS(SELECT 1 FROM storage.objects WHERE name='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa/'||v_case::text||'/66666666-6666-4666-8666-666666666666.pdf') THEN
  RAISE EXCEPTION 'Finalized evidence object was deletable';
 END IF;
END
$finalized_object_immutable$;
RESET ROLE;
SELECT set_config('test.user_id','22222222-2222-4222-8222-222222222222',false);
SET ROLE authenticated;
DO $finalized_object_shared_read$
BEGIN
 IF (SELECT count(*) FROM storage.objects WHERE bucket_id='discrepancy-evidence')<>1 THEN
  RAISE EXCEPTION 'Authorized company user cannot read finalized evidence or can read another user’s pending upload';
 END IF;
END
$finalized_object_shared_read$;
RESET ROLE;

-- Exercise the actual authenticated RLS boundary, not only the SECURITY DEFINER RPC guard.
SELECT set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false);
SELECT set_config('test.money_flow_permission','yes',false);
SET ROLE authenticated;
DO $tenant_a_read$
BEGIN
  IF (SELECT count(*) FROM public.discrepancy_cases) <> 1
     OR (SELECT count(*) FROM public.discrepancy_case_events) <> 8
     OR (SELECT count(*) FROM public.discrepancy_evidence) <> 2 THEN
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
     OR (SELECT count(*) FROM public.discrepancy_evidence) <> 0
     OR (SELECT count(*) FROM storage.objects WHERE bucket_id='discrepancy-evidence') <> 0 THEN
    RAISE EXCEPTION 'Tenant B can read Tenant A discrepancy data';
  END IF;
END
$tenant_b_read$;
RESET ROLE;
