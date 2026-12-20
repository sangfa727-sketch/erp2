-- Run after bank_account_creation_runtime_fixture.sql, controlled creation migration,
-- reconciliation setup, and the bank reconciliation snapshot migration.
DO $privileges$
BEGIN
  IF NOT has_function_privilege('authenticated','public.rpc_get_bank_reconciliation_v1()','EXECUTE') THEN
    RAISE EXCEPTION 'SECURITY: authenticated cannot execute the reconciliation snapshot';
  END IF;
  IF has_function_privilege('anon','public.rpc_get_bank_reconciliation_v1()','EXECUTE')
     OR has_function_privilege('service_role','public.rpc_get_bank_reconciliation_v1()','EXECUTE') THEN
    RAISE EXCEPTION 'SECURITY: anon/service_role must not execute the browser reconciliation snapshot';
  END IF;
END
$privileges$;

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false);
DO $tenant_a$
DECLARE
  v_result jsonb;
  v_account jsonb;
BEGIN
  v_result := public.rpc_get_bank_reconciliation_v1();
  IF jsonb_array_length(v_result->'accounts') <> 1 THEN
    RAISE EXCEPTION 'TENANT: expected only Tenant A active/non-deleted bank accounts';
  END IF;
  SELECT value INTO v_account
  FROM jsonb_array_elements(v_result->'accounts')
  WHERE value->>'id'='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaa101';
  IF v_account IS NULL THEN RAISE EXCEPTION 'DATA: Tenant A bank account is missing'; END IF;
  IF (v_account->>'ledgerNet')::numeric <> 1005
     OR (v_account->>'expected')::numeric <> 1105
     OR (v_account->>'difference')::numeric <> 0
     OR v_account->>'status' <> 'reconciled' THEN
    RAISE EXCEPTION 'ACCOUNTING: server aggregate omitted ledger rows or calculated an incorrect reconciliation: %', v_account;
  END IF;
  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(v_result->'accounts') AS x(value)
    WHERE value->>'id'='bbbbbbbb-aaaa-4bbb-8bbb-bbbbbbbbb101'
       OR value->>'name'='Deleted Bank'
  ) THEN
    RAISE EXCEPTION 'TENANT/STATUS: cross-tenant or deleted bank account leaked';
  END IF;
END
$tenant_a$;

SELECT set_config('request.jwt.claim.sub','44444444-4444-4444-8444-444444444444',false);
DO $authorized_staff$
DECLARE v_result jsonb;
BEGIN
  v_result := public.rpc_get_bank_reconciliation_v1();
  IF jsonb_array_length(v_result->'accounts') <> 1 THEN
    RAISE EXCEPTION 'PERMISSION: staff with bank_accounts permission must reconcile their tenant';
  END IF;
END
$authorized_staff$;

SELECT set_config('request.jwt.claim.sub','33333333-3333-4333-8333-333333333333',false);
DO $permission$
DECLARE v_failed boolean := false;
BEGIN
  BEGIN
    PERFORM public.rpc_get_bank_reconciliation_v1();
  EXCEPTION WHEN insufficient_privilege THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'PERMISSION: non-admin user reconciled bank balances'; END IF;
END
$permission$;
RESET ROLE;
