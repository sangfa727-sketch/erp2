DO $contract$
DECLARE
  v_definition text;
BEGIN
  IF has_function_privilege('authenticated', 'public.fn_delete_own_account_legacy()'::regprocedure, 'EXECUTE')
     OR has_function_privilege('anon', 'public.fn_delete_own_account_legacy()'::regprocedure, 'EXECUTE')
     OR has_function_privilege('service_role', 'public.fn_delete_own_account_legacy()'::regprocedure, 'EXECUTE') THEN
    RAISE EXCEPTION 'SECURITY: legacy destructive implementation is directly executable';
  END IF;

  IF NOT has_function_privilege('authenticated', 'public.fn_delete_own_account()'::regprocedure, 'EXECUTE')
     OR has_function_privilege('anon', 'public.fn_delete_own_account()'::regprocedure, 'EXECUTE')
     OR has_function_privilege('service_role', 'public.fn_delete_own_account()'::regprocedure, 'EXECUTE') THEN
    RAISE EXCEPTION 'SECURITY: company deletion wrapper grants are incorrect';
  END IF;

  SELECT pg_get_functiondef('public.fn_delete_own_account()'::regprocedure) INTO v_definition;
  IF position('current_company_id' in lower(v_definition)) = 0
     OR position('p.company_id = v_company_id' in lower(v_definition)) = 0
     OR position('lower(btrim(coalesce(p.role' in lower(v_definition)) = 0
     OR position('fn_delete_own_account_legacy' in lower(v_definition)) = 0 THEN
    RAISE EXCEPTION 'SECURITY: wrapper must enforce active-tenant Owner access and preserve legacy deletion implementation';
  END IF;

  IF has_table_privilege('anon', 'public.audit_events', 'SELECT')
     OR has_table_privilege('anon', 'public.audit_events', 'INSERT')
     OR has_table_privilege('authenticated', 'public.audit_events', 'INSERT')
     OR has_table_privilege('authenticated', 'public.audit_events', 'UPDATE')
     OR has_table_privilege('authenticated', 'public.audit_events', 'DELETE')
     OR has_table_privilege('authenticated', 'public.audit_events', 'TRUNCATE')
     OR has_table_privilege('service_role', 'public.audit_events', 'INSERT')
     OR has_table_privilege('service_role', 'public.audit_events', 'TRUNCATE') THEN
    RAISE EXCEPTION 'SECURITY: audit_events grants must be read-only for API roles';
  END IF;

  IF has_table_privilege('authenticated', 'public.audit_event_archive', 'INSERT')
     OR has_table_privilege('authenticated', 'public.audit_event_archive', 'UPDATE')
     OR has_table_privilege('authenticated', 'public.audit_event_archive', 'DELETE')
     OR has_table_privilege('authenticated', 'public.audit_event_archive', 'TRUNCATE')
     OR has_table_privilege('service_role', 'public.audit_event_archive', 'INSERT')
     OR has_table_privilege('service_role', 'public.audit_event_archive', 'TRUNCATE') THEN
    RAISE EXCEPTION 'SECURITY: audit archive grants must be read-only for API roles';
  END IF;
END;
$contract$;

-- An identity that is Admin in the active company but Owner in another company
-- must not gain company-deletion authority through the other tenant.
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', false);
SELECT set_config('test.company_id', '11111111-1111-4111-8111-111111111111', false);
DO $cross_tenant_owner_denied$
BEGIN
  BEGIN
    PERFORM public.fn_delete_own_account();
    RAISE EXCEPTION 'SECURITY: cross-tenant Owner identity unexpectedly deleted the active company';
  EXCEPTION WHEN SQLSTATE '42501' THEN
    NULL;
  END;
END;
$cross_tenant_owner_denied$;
RESET ROLE;

DO $cross_tenant_no_side_effect$
BEGIN
  IF (SELECT count(*) FROM public.owner_delete_test_calls) <> 0 THEN
    RAISE EXCEPTION 'DATA INTEGRITY: cross-tenant denied deletion invoked legacy implementation';
  END IF;
  IF (SELECT count(*) FROM public.audit_events) <> 1
     OR (SELECT count(*) FROM public.audit_event_archive) <> 0 THEN
    RAISE EXCEPTION 'DATA INTEGRITY: denied company deletion changed audit history';
  END IF;
END;
$cross_tenant_no_side_effect$;

-- The active Owner deletion still runs, but every old event is retained in the
-- immutable archive before the source table row is removed.
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', false);
SELECT set_config('test.company_id', '22222222-2222-4222-8222-222222222222', false);
SELECT public.fn_delete_own_account();
RESET ROLE;

DO $owner_allowed_and_audit_retained$
BEGIN
  IF (SELECT count(*) FROM public.owner_delete_test_calls) <> 1 THEN
    RAISE EXCEPTION 'FUNCTIONAL: active company Owner could not invoke deletion implementation exactly once';
  END IF;
  IF EXISTS (SELECT 1 FROM public.audit_events
             WHERE id='eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee') THEN
    RAISE EXCEPTION 'DATA INTEGRITY: source audit row should be moved out of the deleted tenant table';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.audit_event_archive
    WHERE event_id='eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee'
      AND company_id='22222222-2222-4222-8222-222222222222'
      AND event_name='test_before_company_deletion'
      AND payload_json->>'source'='owner_delete_fixture'
      AND archived_by='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
      AND archive_reason='company_deletion'
  ) THEN
    RAISE EXCEPTION 'DATA INTEGRITY: company deletion failed to preserve the original audit evidence';
  END IF;
END;
$owner_allowed_and_audit_retained$;

-- Leave a live source row so the UPDATE and TRUNCATE guards are exercised.
INSERT INTO public.audit_events(id, company_id, event_name)
VALUES ('ffffffff-ffff-4fff-8fff-ffffffffffff',
        '33333333-3333-4333-8333-333333333333', 'immutable_guard_probe');

-- Even the table owner cannot silently rewrite or truncate either history store.
DO $immutable_guards$
BEGIN
  BEGIN
    UPDATE public.audit_events SET event_name='tampered';
    RAISE EXCEPTION 'SECURITY: audit_events UPDATE unexpectedly succeeded';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;

  BEGIN
    TRUNCATE public.audit_events;
    RAISE EXCEPTION 'SECURITY: audit_events TRUNCATE unexpectedly succeeded';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;

  BEGIN
    UPDATE public.audit_event_archive SET event_name='tampered';
    RAISE EXCEPTION 'SECURITY: audit archive UPDATE unexpectedly succeeded';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;

  BEGIN
    DELETE FROM public.audit_event_archive;
    RAISE EXCEPTION 'SECURITY: audit archive DELETE unexpectedly succeeded';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;

  BEGIN
    TRUNCATE public.audit_event_archive;
    RAISE EXCEPTION 'SECURITY: audit archive TRUNCATE unexpectedly succeeded';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
END;
$immutable_guards$;
