-- Runtime tests prove actor auth UUID is mapped to profiles.id before audit insert.
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','90000000-0000-4000-8000-000000000001',false);

DO $owner_insert$
BEGIN
  INSERT INTO public.profiles(id,company_id,auth_user_id,role)
  VALUES('20000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    '91000000-0000-4000-8000-000000000001','Cashier');
  IF NOT EXISTS (
    SELECT 1 FROM public.audit_events
    WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
      AND user_id='10000000-0000-4000-8000-000000000001'
      AND event_name='profile.role_assigned'
      AND payload_json->>'target_profile_id'='20000000-0000-4000-8000-000000000001'
  ) THEN RAISE EXCEPTION 'Owner staff creation did not attribute audit to Owner profile.id'; END IF;
END
$owner_insert$;

SELECT set_config('request.jwt.claim.sub','90000000-0000-4000-8000-000000000003',false);
DO $admin_update$
BEGIN
  UPDATE public.profiles SET role='Stock' WHERE id='20000000-0000-4000-8000-000000000001';
  IF NOT EXISTS (
    SELECT 1 FROM public.audit_events
    WHERE user_id='10000000-0000-4000-8000-000000000003'
      AND event_name='profile.role_changed'
      AND payload_json->>'previous_role'='Cashier'
      AND payload_json->>'new_role'='Stock'
  ) THEN RAISE EXCEPTION 'Admin role update did not attribute audit to Admin profile.id'; END IF;
END
$admin_update$;

DO $cross_company_actor$
BEGIN
  BEGIN
    INSERT INTO public.profiles(id,company_id,auth_user_id,role)
    VALUES('20000000-0000-4000-8000-000000000002','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
      '92000000-0000-4000-8000-000000000002','Cashier');
    RAISE EXCEPTION 'Cross-company actor was accepted';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;
  IF EXISTS (SELECT 1 FROM public.profiles WHERE id='20000000-0000-4000-8000-000000000002') THEN
    RAISE EXCEPTION 'Cross-company actor failure did not roll back target profile insert';
  END IF;
END
$cross_company_actor$;

SELECT set_config('request.jwt.claim.sub','90000000-0000-4000-8000-000000000004',false);
UPDATE public.profiles SET is_active=false WHERE id='10000000-0000-4000-8000-000000000004';
DO $inactive_actor$
BEGIN
  BEGIN
    INSERT INTO public.profiles(id,company_id,auth_user_id,role)
    VALUES('20000000-0000-4000-8000-000000000003','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      '93000000-0000-4000-8000-000000000003','Cashier');
    RAISE EXCEPTION 'Inactive actor was accepted';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;
  IF EXISTS (SELECT 1 FROM public.profiles WHERE id='20000000-0000-4000-8000-000000000003') THEN
    RAISE EXCEPTION 'Inactive actor failure did not roll back profile insert';
  END IF;
END
$inactive_actor$;
RESET ROLE;

-- Trusted backend provisioning retains NULL actor attribution by design.
SET ROLE service_role;
SELECT set_config('request.jwt.claim.sub','',false);
INSERT INTO public.profiles(id,company_id,auth_user_id,role)
VALUES('20000000-0000-4000-8000-000000000004','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  '94000000-0000-4000-8000-000000000004','Cashier');
RESET ROLE;

DO $trusted_backend_and_acl$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.audit_events
    WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
      AND user_id IS NULL
      AND event_name='profile.role_assigned'
      AND payload_json->>'actor_type'='trusted_backend'
      AND payload_json->>'target_profile_id'='20000000-0000-4000-8000-000000000004'
  ) THEN RAISE EXCEPTION 'Trusted backend must retain NULL actor and trusted_backend marker'; END IF;

  IF has_function_privilege('anon','public.fn_audit_profile_role_change()','EXECUTE')
     OR has_function_privilege('authenticated','public.fn_audit_profile_role_change()','EXECUTE')
     OR has_function_privilege('service_role','public.fn_audit_profile_role_change()','EXECUTE') THEN
    RAISE EXCEPTION 'Trigger function must remain non-executable by application roles';
  END IF;
  IF NOT (SELECT prosecdef FROM pg_proc WHERE oid='public.fn_audit_profile_role_change()'::regprocedure) THEN
    RAISE EXCEPTION 'Trigger function must remain SECURITY DEFINER';
  END IF;
  IF (SELECT proconfig FROM pg_proc WHERE oid='public.fn_audit_profile_role_change()'::regprocedure)
      IS DISTINCT FROM ARRAY['search_path=pg_catalog, public, pg_temp']::text[] THEN
    RAISE EXCEPTION 'Trigger function search_path changed unexpectedly: %',
      (SELECT proconfig FROM pg_proc WHERE oid='public.fn_audit_profile_role_change()'::regprocedure);
  END IF;
END
$trusted_backend_and_acl$;
