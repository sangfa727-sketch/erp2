DO $owner_signup_contract$
DECLARE
  v_company_id uuid;
  v_role text;
  v_pin text;
  v_permissions text[];
  v_auth_id uuid := 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
  v_api_auth_id uuid := 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
  v_company_count_before integer;
  v_profile_count_before integer;
  v_new_company_id uuid;
  v_new_username text;
  v_new_pin text;
  v_new_pin_change_required boolean;
  v_new_owner_auth_id uuid := 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
  v_new_owner_profile_id uuid;
  v_other_profile_id uuid;
  v_secondary_company_id uuid;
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
  IF (SELECT pin_change_required FROM public.profiles WHERE company_id = v_company_id AND auth_user_id = 'legacy-rpc-auth-id') IS DISTINCT FROM false THEN
    RAISE EXCEPTION 'OWNER SIGNUP: legacy signup profile must keep the safe default flag';
  END IF;
  IF v_permissions IS NULL OR NOT ('all' = ANY(v_permissions)) THEN
    RAISE EXCEPTION 'OWNER SIGNUP: Owner does not have full company permissions';
  END IF;
  IF v_pin IS NOT NULL THEN
    RAISE EXCEPTION 'OWNER SIGNUP: signup must not assign a shared/default PIN';
  END IF;

  -- The new Staff PIN signup contract provisions a company-scoped Owner username
  -- and stores the temporary PIN only as a bcrypt hash.
  v_new_company_id := public.fn_signup_create_company(
    v_new_owner_auth_id::text, 'New Owner Company', 'New Owner', 'owner01'
  );
  SELECT username, login_pin, pin_change_required INTO v_new_username, v_new_pin, v_new_pin_change_required
  FROM public.profiles
  WHERE company_id = v_new_company_id AND auth_user_id = v_new_owner_auth_id::text;
  IF v_new_username <> 'owner01'
     OR v_new_pin IS NULL
     OR v_new_pin = '0000'
     OR extensions.crypt('0000', v_new_pin) <> v_new_pin
     OR v_new_pin_change_required IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'OWNER SIGNUP: username or hashed initial PIN was not provisioned correctly';
  END IF;

  -- The flagged Owner must have no tenant context or effective role until
  -- changing the PIN through the existing set_staff_pin RPC.
  SELECT id INTO v_new_owner_profile_id
  FROM public.profiles
  WHERE auth_user_id = v_new_owner_auth_id::text AND company_id = v_new_company_id;
  SELECT id INTO v_other_profile_id
  FROM public.profiles
  WHERE auth_user_id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';

  -- A later unflagged profile on the same Auth identity must not become a
  -- fallback tenant while the primary Owner profile still requires PIN change.
  INSERT INTO public.companies(name)
  VALUES ('Secondary Linked Company')
  RETURNING id INTO v_secondary_company_id;
  INSERT INTO public.profiles(
    auth_user_id, company_id, full_name, role, is_active, is_deleted, pin_change_required, created_at
  ) VALUES (
    v_new_owner_auth_id::text, v_secondary_company_id, 'Secondary Linked Profile',
    'Staff', true, false, false, now() + interval '1 minute'
  );

  PERFORM set_config('request.jwt.claim.sub', v_new_owner_auth_id::text, false);
  IF public.current_company_id() IS NOT NULL
     OR public.current_user_role() IS NOT NULL
     OR public.fn_is_initial_owner_pin_change_required() IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'OWNER PIN GATE: flagged Owner retained tenant or role context';
  END IF;

  BEGIN
    PERFORM public.rpc_receive_purchase(
      v_new_company_id, '99999999-9999-4999-8999-999999999999', 'PIN gate test'
    );
    RAISE EXCEPTION 'OWNER PIN GATE: flagged Owner bypassed tenant gate through purchase receiving RPC';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;

  BEGIN
    PERFORM public.set_staff_pin(v_other_profile_id, '2468');
    RAISE EXCEPTION 'OWNER PIN GATE: flagged Owner changed another profile PIN';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;

  BEGIN
    PERFORM public.set_staff_pin(v_new_owner_profile_id, '0000');
    RAISE EXCEPTION 'OWNER PIN GATE: temporary PIN 0000 was accepted';
  EXCEPTION WHEN invalid_parameter_value THEN
    NULL;
  END;

  PERFORM public.set_staff_pin(v_new_owner_profile_id, '2468');
  SELECT login_pin, pin_change_required
    INTO v_new_pin, v_new_pin_change_required
  FROM public.profiles WHERE id = v_new_owner_profile_id;
  IF v_new_pin IS NULL
     OR v_new_pin = '2468'
     OR extensions.crypt('2468', v_new_pin) <> v_new_pin
     OR v_new_pin_change_required IS DISTINCT FROM false
     OR public.fn_is_initial_owner_pin_change_required() IS DISTINCT FROM false
     OR public.current_company_id() IS DISTINCT FROM v_new_company_id
     OR lower(public.current_user_role()) <> 'owner' THEN
    RAISE EXCEPTION 'OWNER PIN GATE: PIN hash and gate flag were not atomically updated';
  END IF;

  PERFORM set_config('request.jwt.claim.sub', '', false);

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

  -- The trusted API flow owns company/profile provisioning; a future attached
  -- Auth trigger must not create a second default company for that identity.
  SELECT count(*) INTO v_company_count_before FROM public.companies;
  SELECT count(*) INTO v_profile_count_before FROM public.profiles;
  INSERT INTO auth.users(id, email, raw_user_meta_data, raw_app_meta_data)
  VALUES (
    v_api_auth_id,
    'api-owner@example.invalid',
    '{"full_name":"API Owner"}'::jsonb,
    '{"erp2_signup_flow":"api"}'::jsonb
  );
  IF (SELECT count(*) FROM public.companies) <> v_company_count_before
     OR (SELECT count(*) FROM public.profiles) <> v_profile_count_before
     OR EXISTS (SELECT 1 FROM public.profiles WHERE auth_user_id = v_api_auth_id::text) THEN
    RAISE EXCEPTION 'OWNER SIGNUP: API signup marker did not prevent duplicate trigger provisioning';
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

  IF has_function_privilege('anon', 'public.fn_signup_create_company(text,text,text,text)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.fn_signup_create_company(text,text,text,text)', 'EXECUTE')
     OR NOT has_function_privilege('service_role', 'public.fn_signup_create_company(text,text,text,text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'OWNER SIGNUP: username signup helper is not restricted to service_role';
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
