DO $owner_signup_contract$
DECLARE
  v_company_id uuid;
  v_role text;
  v_pin text;
  v_permissions text[];
  v_auth_id uuid := 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
BEGIN
  -- The legacy trusted signup RPC must establish an unrestricted Owner.
  v_company_id := public.fn_signup_create_company(
    'legacy-rpc-auth-id', 'Legacy RPC Company', 'Legacy RPC Owner'
  );
  SELECT role, login_pin, permissions INTO v_role, v_pin, v_permissions
  FROM public.profiles
  WHERE company_id = v_company_id AND auth_user_id = 'legacy-rpc-auth-id';

  IF v_role <> 'Owner' THEN
    RAISE EXCEPTION 'OWNER SIGNUP: trusted signup RPC did not create Owner role';
  END IF;
  IF v_permissions IS NULL OR NOT ('all' = ANY(v_permissions)) THEN
    RAISE EXCEPTION 'OWNER SIGNUP: Owner does not have full company permissions';
  END IF;
  IF v_pin IS NOT NULL THEN
    RAISE EXCEPTION 'OWNER SIGNUP: signup must not assign a shared/default PIN';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.audit_events
    WHERE company_id = v_company_id
      AND event_name = 'profile.role_assigned'
      AND payload_json->>'new_role' = 'Owner'
  ) THEN
    RAISE EXCEPTION 'OWNER SIGNUP: Owner role assignment was not audited';
  END IF;

  -- The legacy Auth trigger must also create Owner if attached in a deployment.
  INSERT INTO auth.users(id, email, raw_user_meta_data)
  VALUES (v_auth_id, 'trigger-owner@example.invalid', '{"full_name":"Trigger Owner"}'::jsonb);

  SELECT role INTO v_role
  FROM public.profiles
  WHERE auth_user_id = v_auth_id::text;

  IF v_role <> 'Owner' THEN
    RAISE EXCEPTION 'OWNER SIGNUP: Auth trigger did not create Owner role';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles
    WHERE auth_user_id = v_auth_id::text
      AND permissions @> ARRAY['all']::text[]
      AND login_pin IS NULL
  ) THEN
    RAISE EXCEPTION 'OWNER SIGNUP: Auth trigger Owner permissions/PIN policy is incorrect';
  END IF;

  -- Existing delegated Admin identities must remain unchanged.
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles
    WHERE auth_user_id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
      AND company_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
      AND role = 'Admin'
      AND login_pin = 'existing-hash'
  ) THEN
    RAISE EXCEPTION 'OWNER SIGNUP: existing Admin profile was changed';
  END IF;

  -- Signup helper remains server-only.
  IF has_function_privilege('anon', 'public.fn_signup_create_company(text,text,text)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.fn_signup_create_company(text,text,text)', 'EXECUTE')
     OR NOT has_function_privilege('service_role', 'public.fn_signup_create_company(text,text,text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'OWNER SIGNUP: signup helper is not restricted to service_role';
  END IF;

  -- Recovery RPC is no longer an available database API.
  IF to_regprocedure('public.rpc_recover_company_owner(uuid,uuid,text)') IS NOT NULL THEN
    RAISE EXCEPTION 'OWNER PROTECTION: obsolete recovery RPC still exists';
  END IF;

  -- Owner actions must remain tenant-scoped and cannot self-appoint other Owners.
  IF position('Owners may manage profiles only inside their own company' in
       pg_get_functiondef('public.fn_guard_profile_role_changes()'::regprocedure)) = 0
     OR position('Only trusted server operations can promote a profile to Owner' in
       pg_get_functiondef('public.fn_guard_profile_role_changes()'::regprocedure)) = 0 THEN
    RAISE EXCEPTION 'OWNER PROTECTION: role guard is missing Owner tenant/role boundaries';
  END IF;

  -- Role protections must remain enabled after the one-time promotion.
  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger t
    JOIN pg_class c ON c.oid = t.tgrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = 'profiles'
      AND t.tgname = 'trg_profiles_guard_owner_role'
      AND t.tgenabled = 'O' AND NOT t.tgisinternal
  ) THEN
    RAISE EXCEPTION 'OWNER PROTECTION: profile role guard trigger is not enabled';
  END IF;
END;
$owner_signup_contract$;
