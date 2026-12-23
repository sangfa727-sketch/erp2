SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','90000000-0000-4000-8000-000000000001',false);
SELECT set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false);
SELECT set_config('test.audit_permission','true',false);

DO $tenant_and_archive$
DECLARE
  v_result jsonb;
  v_events jsonb;
BEGIN
  v_result := public.rpc_list_audit_trail(null,null,null,null,50,0);
  IF (v_result->>'total_count')::integer <> 3 OR (v_result->>'archived_count')::integer <> 1 OR jsonb_array_length(v_result->'events') <> 3 THEN
    RAISE EXCEPTION 'Expected company-A active and archived totals; got %',v_result;
  END IF;
  v_events := v_result->'events';
  v_result := public.rpc_list_audit_trail(null,null,null,null,1,0);
  IF (v_result->>'total_count')::integer <> 3 OR jsonb_array_length(v_result->'events') <> 1 THEN
    RAISE EXCEPTION 'Pagination must return one row while preserving total count: %',v_result;
  END IF;
  IF v_events::text ILIKE '%SECRET_COMPANY_B_EVENT%' OR v_events::text ILIKE '%must not leak%' THEN
    RAISE EXCEPTION 'Cross-company audit data leaked: %',v_events;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_events) e WHERE e->>'event_name'='POS_SALE_POSTED' AND e->>'actor_name'='Owner A' AND e->>'actor_role'='owner' AND e->>'actor_auth_user_id'='90000000-0000-4000-8000-000000000001') THEN
    RAISE EXCEPTION 'Actor attribution fallback or role missing: %',v_events;
  END IF;
  IF v_result->>'company_timezone' <> 'Asia/Yangon' THEN
    RAISE EXCEPTION 'Company timezone missing from RPC response: %',v_result;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_events) e WHERE e->>'event_name'='manual_bank_account_updated' AND (e->>'is_archived')::boolean AND e->>'archive_reason'='retention') THEN
    RAISE EXCEPTION 'Archived event history missing: %',v_events;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_events) e WHERE e->>'event_name'='LEGACY_POS_SALE_POSTED' AND e->>'actor_attribution_status'='not_recorded') THEN
    RAISE EXCEPTION 'Legacy event without actor must be explicitly marked as not recorded: %',v_events;
  END IF;
  IF (SELECT count(*) FROM public.audit_events) <> 2 OR (SELECT count(*) FROM public.audit_event_archive) <> 1 THEN
    RAISE EXCEPTION 'Direct table RLS did not isolate this company';
  END IF;
  v_result := public.rpc_list_audit_trail(null,null,'2026-12-20'::date,'2026-12-20'::date,50,0);
  IF (v_result->>'total_count')::integer <> 1 THEN
    RAISE EXCEPTION 'Company-local date filter did not apply timezone boundaries: %',v_result;
  END IF;
  v_result := public.rpc_list_audit_trail(null,'TR-0001',null,null,50,0);
  IF (v_result->>'total_count')::integer <> 1 THEN
    RAISE EXCEPTION 'Reference search failed: %',v_result;
  END IF;
  v_result := public.rpc_list_audit_trail('POS_SALE_POSTED',null,null,null,1,0);
  IF (v_result->>'total_count')::integer <> 1 OR jsonb_array_length(v_result->'events') <> 1 THEN
    RAISE EXCEPTION 'Event filter or page-size contract failed: %',v_result;
  END IF;
  BEGIN
    PERFORM public.rpc_list_audit_trail(null,null,null,null,101,0);
    RAISE EXCEPTION 'Pagination limit > 100 was accepted';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;
  BEGIN
    PERFORM public.rpc_list_audit_trail(null,null,'2026-12-22'::date,'2026-12-20'::date,50,0);
    RAISE EXCEPTION 'Invalid date range was accepted';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;
END
$tenant_and_archive$;

SELECT set_config('test.audit_permission','false',false);
DO $permission_denied$
BEGIN
  IF (SELECT count(*) FROM public.audit_events) <> 0 OR (SELECT count(*) FROM public.audit_event_archive) <> 0 THEN
    RAISE EXCEPTION 'Direct table SELECT bypassed the dedicated audit permission';
  END IF;
  BEGIN
    PERFORM public.rpc_list_audit_trail(null,null,null,null,50,0);
    RAISE EXCEPTION 'Caller without audit_trail permission was allowed';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;
END
$permission_denied$;

DO $acl$
BEGIN
  IF NOT has_function_privilege('authenticated','public.rpc_list_audit_trail(text,text,date,date,integer,integer)','EXECUTE') THEN
    RAISE EXCEPTION 'authenticated must execute Audit Trail RPC';
  END IF;
  IF has_function_privilege('anon','public.rpc_list_audit_trail(text,text,date,date,integer,integer)','EXECUTE') THEN
    RAISE EXCEPTION 'anon must not execute Audit Trail RPC';
  END IF;
  IF has_function_privilege('service_role','public.rpc_list_audit_trail(text,text,date,date,integer,integer)','EXECUTE') THEN
    RAISE EXCEPTION 'service_role must not execute Audit Trail RPC';
  END IF;
  IF (SELECT provolatile FROM pg_proc WHERE oid='public.rpc_list_audit_trail(text,text,date,date,integer,integer)'::regprocedure) <> 's' THEN
    RAISE EXCEPTION 'Audit Trail RPC must be STABLE/read-only';
  END IF;
END
$acl$;
RESET ROLE;
