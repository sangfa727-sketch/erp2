-- Run after bank_account_security_contract_fixture.sql in an isolated PostgreSQL 17 database.
DO $privileges$
BEGIN
  IF has_table_privilege('authenticated','public.bank_security_accounts','INSERT')
     OR has_table_privilege('authenticated','public.bank_security_accounts','DELETE') THEN
    RAISE EXCEPTION 'SECURITY: authenticated must not directly INSERT or hard-DELETE bank accounts';
  END IF;
  IF has_column_privilege('authenticated','public.bank_security_accounts','opening_balance','UPDATE')
     OR has_column_privilege('authenticated','public.bank_security_accounts','current_balance','UPDATE') THEN
    RAISE EXCEPTION 'SECURITY: authenticated must not update bank balance columns';
  END IF;
  IF NOT has_column_privilege('authenticated','public.bank_security_accounts','account_name','UPDATE')
     OR NOT has_column_privilege('authenticated','public.bank_security_accounts','account_number','UPDATE')
     OR NOT has_column_privilege('authenticated','public.bank_security_accounts','account_type_id','UPDATE')
     OR NOT has_column_privilege('authenticated','public.bank_security_accounts','is_active','UPDATE')
     OR NOT has_column_privilege('authenticated','public.bank_security_accounts','is_deleted','UPDATE') THEN
    RAISE EXCEPTION 'SECURITY: existing metadata/status update allowlist is incomplete';
  END IF;
END
$privileges$;

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false);

DO $tenant$
DECLARE v_count integer; v_failed boolean;
BEGIN
  SELECT count(*) INTO v_count FROM public.bank_security_accounts;
  IF v_count <> 1 THEN RAISE EXCEPTION 'TENANT: authenticated user must see only its own permitted bank account'; END IF;

  UPDATE public.bank_security_accounts
    SET account_name='Tenant A Bank Renamed',
        account_number='A-UPDATED',
        account_type_id='aaaaaaaa-0000-4000-8000-000000000010',
        is_active=false
    WHERE id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 1 THEN RAISE EXCEPTION 'SECURITY: own-company metadata update should be allowed'; END IF;

  UPDATE public.bank_security_accounts
    SET account_name='Cross Tenant Attempt'
    WHERE id='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 0 THEN RAISE EXCEPTION 'TENANT: cross-company metadata update unexpectedly changed a row'; END IF;

  v_failed := false;
  BEGIN
    UPDATE public.bank_security_accounts SET opening_balance=999
    WHERE id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  EXCEPTION WHEN insufficient_privilege THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'SECURITY: direct opening_balance UPDATE unexpectedly succeeded'; END IF;

  v_failed := false;
  BEGIN
    UPDATE public.bank_security_accounts SET current_balance=999
    WHERE id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  EXCEPTION WHEN insufficient_privilege THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'SECURITY: direct current_balance UPDATE unexpectedly succeeded'; END IF;

  v_failed := false;
  BEGIN
    INSERT INTO public.bank_security_accounts(id,company_id,account_name,opening_balance,current_balance)
    VALUES ('cccccccc-cccc-4ccc-8ccc-cccccccccccc',
      'aaaaaaaa-0000-4000-8000-000000000001','Client Insert',500,500);
  EXCEPTION WHEN insufficient_privilege THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'SECURITY: direct bank-account INSERT unexpectedly succeeded'; END IF;

  v_failed := false;
  BEGIN
    DELETE FROM public.bank_security_accounts
    WHERE id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  EXCEPTION WHEN insufficient_privilege THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'SECURITY: direct bank-account DELETE unexpectedly succeeded'; END IF;
END
$tenant$;

-- A same-company user without the feature permission must see no rows and cannot update.
SELECT set_config('request.jwt.claim.sub','33333333-3333-4333-8333-333333333333',false);
DO $permission$
DECLARE v_count integer;
BEGIN
  SELECT count(*) INTO v_count FROM public.bank_security_accounts;
  IF v_count <> 0 THEN RAISE EXCEPTION 'PERMISSION: user without bank_accounts permission can read bank rows'; END IF;
  UPDATE public.bank_security_accounts SET account_name='Permission Bypass'
  WHERE id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 0 THEN RAISE EXCEPTION 'PERMISSION: user without bank_accounts permission changed a bank row'; END IF;
END
$permission$;
RESET ROLE;

DO $immutability$
BEGIN
  IF (SELECT opening_balance FROM public.bank_security_accounts
      WHERE id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa') <> 100
     OR (SELECT current_balance FROM public.bank_security_accounts
      WHERE id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa') <> 100 THEN
    RAISE EXCEPTION 'DATA INTEGRITY: denied client balance writes changed persisted balances';
  END IF;
  IF EXISTS (SELECT 1 FROM public.bank_security_accounts
             WHERE id='cccccccc-cccc-4ccc-8ccc-cccccccccccc') THEN
    RAISE EXCEPTION 'DATA INTEGRITY: denied client INSERT created a bank account';
  END IF;
END
$immutability$;

-- Trusted service operations retain the ability to create and remove fixture rows.
SET ROLE service_role;
INSERT INTO public.bank_security_accounts(id,company_id,account_name,opening_balance,current_balance)
VALUES ('cccccccc-cccc-4ccc-8ccc-cccccccccccc',
  'aaaaaaaa-0000-4000-8000-000000000001','Trusted Setup',0,0);
DELETE FROM public.bank_security_accounts
WHERE id='cccccccc-cccc-4ccc-8ccc-cccccccccccc';
RESET ROLE;
