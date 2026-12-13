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
END;
$cross_tenant_no_side_effect$;

-- The active Owner of the selected company retains the existing deletion capability.
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', false);
SELECT set_config('test.company_id', '22222222-2222-4222-8222-222222222222', false);
SELECT public.fn_delete_own_account();
RESET ROLE;

DO $owner_allowed$
BEGIN
  IF (SELECT count(*) FROM public.owner_delete_test_calls) <> 1 THEN
    RAISE EXCEPTION 'FUNCTIONAL: active company Owner could not invoke deletion implementation exactly once';
  END IF;
END;
$owner_allowed$;
