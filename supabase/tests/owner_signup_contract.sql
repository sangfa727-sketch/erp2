DO $owner_signup_contract$
DECLARE
  v_company_id uuid;
  v_role text;
  v_pin text;
  v_auth_id uuid := 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
BEGIN
  -- The legacy trusted signup RPC must now establish an Owner.
  v_company_id := public.fn_signup_create_company(
    'legacy-rpc-auth-id', 'Legacy RPC Company', 'Legacy RPC Owner'
  );
  SELECT role, login_pin INTO v_role, v_pin
  FROM public.profiles
  WHERE company_id = v_company_id AND auth_user_id = 'legacy-rpc-auth-id';

  IF v_role <> 'Owner' THEN
    RAISE EXCEPTION 'OWNER SIGNUP: trusted signup RPC did not create Owner role';
  END IF;
  IF v_pin IS NULL OR v_pin = '0000' OR v_pin NOT LIKE '$2%' THEN
    RAISE EXCEPTION 'OWNER SIGNUP: initial PIN is not bcrypt-hashed';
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

  -- This migration must never rewrite existing delegated Admin identities.
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles
    WHERE auth_user_id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
      AND company_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
      AND role = 'Admin'
      AND login_pin = 'existing-hash'
  ) THEN
    RAISE EXCEPTION 'OWNER SIGNUP: existing Admin profile was changed';
  END IF;
END;
$owner_signup_contract$;
