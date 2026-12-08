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
  IF position('v_role' in lower(v_definition)) = 0
     OR position('<> ''owner''' in lower(v_definition)) = 0
     OR position('fn_delete_own_account_legacy' in lower(v_definition)) = 0 THEN
    RAISE EXCEPTION 'SECURITY: wrapper must enforce Owner-only access and preserve legacy deletion implementation';
  END IF;
END;
$contract$;

-- Admin is explicitly denied and must not reach the destructive implementation.
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', false);
DO $admin_denied$
BEGIN
  BEGIN
    PERFORM public.fn_delete_own_account();
    RAISE EXCEPTION 'SECURITY: Admin unexpectedly deleted the company';
  EXCEPTION WHEN SQLSTATE '42501' THEN
    NULL;
  END;
END;
$admin_denied$;
RESET ROLE;

DO $admin_no_side_effect$
BEGIN
  IF (SELECT count(*) FROM public.owner_delete_test_calls) <> 0 THEN
    RAISE EXCEPTION 'DATA INTEGRITY: denied Admin deletion invoked the legacy destructive function';
  END IF;
END;
$admin_no_side_effect$;

-- Owner retains the existing deletion capability.
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', false);
SELECT public.fn_delete_own_account();
RESET ROLE;

DO $owner_allowed$
BEGIN
  IF (SELECT count(*) FROM public.owner_delete_test_calls) <> 1 THEN
    RAISE EXCEPTION 'FUNCTIONAL: Owner could not invoke the existing deletion implementation exactly once';
  END IF;
END;
$owner_allowed$;
