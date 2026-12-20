-- Run after bank_account_creation_runtime_fixture.sql and the PR #2 migration.
DO $privileges$
BEGIN
  IF has_table_privilege('authenticated','public.bank_accounts','INSERT')
     OR has_table_privilege('authenticated','public.bank_accounts','DELETE') THEN
    RAISE EXCEPTION 'SECURITY: authenticated must not directly INSERT or hard-DELETE bank accounts';
  END IF;
  IF has_column_privilege('authenticated','public.bank_accounts','id','INSERT')
     OR has_column_privilege('authenticated','public.bank_accounts','company_id','INSERT')
     OR has_column_privilege('authenticated','public.bank_accounts','account_type_id','INSERT')
     OR has_column_privilege('authenticated','public.bank_accounts','account_name','INSERT')
     OR has_column_privilege('authenticated','public.bank_accounts','account_number','INSERT')
     OR has_column_privilege('authenticated','public.bank_accounts','opening_balance','INSERT')
     OR has_column_privilege('authenticated','public.bank_accounts','current_balance','INSERT')
     OR has_column_privilege('authenticated','public.bank_accounts','is_active','INSERT')
     OR has_column_privilege('authenticated','public.bank_accounts','is_deleted','INSERT')
     OR has_column_privilege('authenticated','public.bank_accounts','created_at','INSERT') THEN
    RAISE EXCEPTION 'SECURITY: authenticated retains an unexpected column-level INSERT privilege';
  END IF;
  IF has_column_privilege('authenticated','public.bank_accounts','id','UPDATE')
     OR has_column_privilege('authenticated','public.bank_accounts','company_id','UPDATE')
     OR has_column_privilege('authenticated','public.bank_accounts','created_at','UPDATE') THEN
    RAISE EXCEPTION 'SECURITY: immutable identity/company/timestamp columns remain directly updateable';
  END IF;
  IF has_column_privilege('authenticated','public.bank_accounts','opening_balance','UPDATE')
     OR has_column_privilege('authenticated','public.bank_accounts','current_balance','UPDATE') THEN
    RAISE EXCEPTION 'SECURITY: authenticated must not update balance columns';
  END IF;
  IF NOT has_column_privilege('authenticated','public.bank_accounts','account_name','UPDATE')
     OR NOT has_column_privilege('authenticated','public.bank_accounts','account_number','UPDATE')
     OR NOT has_column_privilege('authenticated','public.bank_accounts','account_type_id','UPDATE')
     OR NOT has_column_privilege('authenticated','public.bank_accounts','is_active','UPDATE')
     OR NOT has_column_privilege('authenticated','public.bank_accounts','is_deleted','UPDATE') THEN
    RAISE EXCEPTION 'SECURITY: metadata/status update allowlist is incomplete';
  END IF;
  IF NOT has_function_privilege('authenticated',
    'public.rpc_create_bank_account_v1(text,text,uuid,text,boolean)','EXECUTE') THEN
    RAISE EXCEPTION 'SECURITY: authenticated cannot execute the controlled creation RPC';
  END IF;
  IF has_function_privilege('anon',
       'public.rpc_create_bank_account_v1(text,text,uuid,text,boolean)','EXECUTE')
     OR has_function_privilege('service_role',
       'public.rpc_create_bank_account_v1(text,text,uuid,text,boolean)','EXECUTE') THEN
    RAISE EXCEPTION 'SECURITY: untrusted/privileged API roles must not execute the browser creation RPC';
  END IF;
  IF has_table_privilege('authenticated','public.bank_account_creation_requests','SELECT')
     OR has_table_privilege('authenticated','public.bank_account_creation_requests','INSERT') THEN
    RAISE EXCEPTION 'SECURITY: idempotency records must not be directly accessible';
  END IF;
END
$privileges$;

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false);

DO $creation$
DECLARE
  v_first jsonb;
  v_replay jsonb;
  v_id uuid;
  v_count integer;
  v_failed boolean := false;
BEGIN
  v_first := public.rpc_create_bank_account_v1(
    'bank-create-key-0001', 'Main Bank', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1',
    '123456789012', true
  );
  v_id := (v_first->>'bank_account_id')::uuid;
  IF coalesce((v_first->>'success')::boolean,false) IS NOT TRUE
     OR coalesce((v_first->>'idempotent_replay')::boolean,true) IS NOT FALSE THEN
    RAISE EXCEPTION 'RPC: initial creation response is invalid';
  END IF;

  SELECT count(*) INTO v_count FROM public.bank_accounts
  WHERE id=v_id AND company_id='aaaaaaaa-0000-4000-8000-000000000001'
    AND opening_balance=0 AND current_balance=0 AND is_deleted=false;
  IF v_count <> 1 THEN RAISE EXCEPTION 'ACCOUNTING: account must be created with zero balances only'; END IF;

  v_replay := public.rpc_create_bank_account_v1(
    'bank-create-key-0001', 'Main Bank', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1',
    '123456789012', true
  );
  IF (v_replay->>'bank_account_id')::uuid IS DISTINCT FROM v_id
     OR coalesce((v_replay->>'idempotent_replay')::boolean,false) IS NOT TRUE THEN
    RAISE EXCEPTION 'IDEMPOTENCY: identical retry did not return the original account';
  END IF;

  BEGIN
    PERFORM public.rpc_create_bank_account_v1(
      'bank-create-key-0001', 'Different Bank', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1',
      '123456789012', true
    );
  EXCEPTION WHEN invalid_parameter_value THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'IDEMPOTENCY: changed payload reused the same key'; END IF;

  v_failed := false;
  BEGIN
    PERFORM public.rpc_create_bank_account_v1(
      'bank-create-key-cross-tenant', 'Wrong Tenant Type', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1',
      NULL, true
    );
  EXCEPTION WHEN insufficient_privilege THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'TENANT: cross-company account type was accepted'; END IF;

  v_failed := false;
  BEGIN
    PERFORM public.rpc_create_bank_account_v1(
      'bank-create-key-inactive', 'Inactive Type', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3',
      NULL, true
    );
  EXCEPTION WHEN insufficient_privilege THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'VALIDATION: inactive account type was accepted'; END IF;

  v_failed := false;
  BEGIN
    PERFORM public.rpc_create_bank_account_v1(
      'bank-create-key-rollback', 'TRIGGER_FAIL', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1',
      NULL, true
    );
  EXCEPTION WHEN OTHERS THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'ROLLBACK: synthetic insert failure did not surface'; END IF;

  -- Direct client writes remain blocked while the metadata allowlist works.
  UPDATE public.bank_accounts SET account_name='Main Bank Renamed'
  WHERE id=v_id;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 1 THEN RAISE EXCEPTION 'COMPATIBILITY: metadata update was unexpectedly blocked'; END IF;

  v_failed := false;
  BEGIN
    UPDATE public.bank_accounts
    SET account_type_id='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'
    WHERE id=v_id;
  EXCEPTION WHEN insufficient_privilege THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'TENANT: metadata update attached a cross-company account type'; END IF;

  v_failed := false;
  BEGIN
    UPDATE public.bank_accounts SET opening_balance=500 WHERE id=v_id;
  EXCEPTION WHEN insufficient_privilege THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'SECURITY: direct opening balance update succeeded'; END IF;

  v_failed := false;
  BEGIN
    UPDATE public.bank_accounts SET current_balance=500 WHERE id=v_id;
  EXCEPTION WHEN insufficient_privilege THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'SECURITY: direct current balance update succeeded'; END IF;

  v_failed := false;
  BEGIN
    DELETE FROM public.bank_accounts WHERE id=v_id;
  EXCEPTION WHEN insufficient_privilege THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'SECURITY: direct hard delete succeeded'; END IF;
END
$creation$;

-- Same-company users without the bank_accounts permission cannot create or read accounts.
SELECT set_config('request.jwt.claim.sub','33333333-3333-4333-8333-333333333333',false);
DO $permission$
DECLARE v_failed boolean := false; v_count integer;
BEGIN
  SELECT count(*) INTO v_count FROM public.bank_accounts;
  IF v_count <> 0 THEN RAISE EXCEPTION 'PERMISSION: user without bank permission can read bank accounts'; END IF;
  BEGIN
    PERFORM public.rpc_create_bank_account_v1(
      'bank-create-no-permission', 'Denied Bank', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1',
      NULL, true
    );
  EXCEPTION WHEN insufficient_privilege THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'PERMISSION: user without bank permission created an account'; END IF;
END
$permission$;
RESET ROLE;

-- Check the private idempotency table as the fixture owner, not as the API role.
DO $rollback_assert$
BEGIN
  IF EXISTS (SELECT 1 FROM public.bank_account_creation_requests
    WHERE company_id='aaaaaaaa-0000-4000-8000-000000000001'
      AND idempotency_key='bank-create-key-rollback') THEN
    RAISE EXCEPTION 'ROLLBACK: failed create left an idempotency record';
  END IF;
  IF EXISTS (SELECT 1 FROM public.bank_accounts WHERE account_name='TRIGGER_FAIL') THEN
    RAISE EXCEPTION 'ROLLBACK: failed create left a bank account';
  END IF;
END
$rollback_assert$;

-- A separate tenant may use the same idempotency key without colliding with Tenant A.
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','22222222-2222-4222-8222-222222222222',false);
DO $tenant_b$
DECLARE v_result jsonb; v_count integer;
BEGIN
  SELECT count(*) INTO v_count FROM public.bank_accounts;
  IF v_count <> 0 THEN RAISE EXCEPTION 'TENANT: Tenant B can read Tenant A bank accounts'; END IF;
  v_result := public.rpc_create_bank_account_v1(
    'bank-create-key-0001', 'Tenant B Bank', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1',
    NULL, true
  );
  IF coalesce((v_result->>'success')::boolean,false) IS NOT TRUE THEN
    RAISE EXCEPTION 'TENANT: Tenant B creation failed';
  END IF;
END
$tenant_b$;
RESET ROLE;

DO $final$
BEGIN
  IF (SELECT count(*) FROM public.bank_accounts) <> 2 THEN
    RAISE EXCEPTION 'DATA INTEGRITY: expected exactly two isolated zero-balance accounts';
  END IF;
  IF EXISTS (SELECT 1 FROM public.bank_accounts
    WHERE opening_balance <> 0 OR current_balance <> 0) THEN
    RAISE EXCEPTION 'ACCOUNTING: non-zero opening balance entered through the creation RPC';
  END IF;
END
$final$;
