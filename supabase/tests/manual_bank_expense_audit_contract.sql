-- Run after manual_bank_expense_audit migration in an isolated database.
DO $metadata$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger
    WHERE tgrelid='public.bank_accounts'::regclass
      AND tgname='trg_audit_bank_accounts_manual_mutation' AND NOT tgisinternal
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_trigger
    WHERE tgrelid='public.expenses'::regclass
      AND tgname='trg_audit_expenses_manual_mutation' AND NOT tgisinternal
  ) THEN
    RAISE EXCEPTION 'AUDIT: required finance mutation triggers are missing';
  END IF;
  IF has_column_privilege('authenticated','public.bank_accounts','opening_balance','UPDATE')
     OR has_column_privilege('authenticated','public.bank_accounts','current_balance','UPDATE')
     OR has_column_privilege('authenticated','public.bank_accounts','company_id','UPDATE') THEN
    RAISE EXCEPTION 'SECURITY: bank balances and tenant ownership must not be client-updatable';
  END IF;
  IF NOT (SELECT prosecdef FROM pg_proc WHERE oid='public.fn_audit_manual_finance_row()'::regprocedure)
     OR position('pg_catalog, public, pg_temp' in
       (SELECT array_to_string(proconfig, ',') FROM pg_proc WHERE oid='public.fn_audit_manual_finance_row()'::regprocedure)) = 0
     OR has_function_privilege('authenticated','public.fn_audit_manual_finance_row()','EXECUTE')
     OR has_function_privilege('anon','public.fn_audit_manual_finance_row()','EXECUTE') THEN
    RAISE EXCEPTION 'SECURITY: finance audit trigger function must be fixed-search-path SECURITY DEFINER and non-callable by API roles';
  END IF;
END;
$metadata$;

-- Bank account create + metadata update + soft-delete must each create a
-- tenant-scoped event with complete snapshots and no full account number.
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false);
INSERT INTO public.bank_accounts(id,company_id,account_name,account_number,opening_balance,current_balance)
VALUES ('cccccccc-cccc-4ccc-8ccc-cccccccccccc',
        'aaaaaaaa-0000-4000-8000-000000000001','Primary Bank','123456789012',500,500);
UPDATE public.bank_accounts
SET account_name='Primary Bank Updated'
WHERE id='cccccccc-cccc-4ccc-8ccc-cccccccccccc';
UPDATE public.bank_accounts
SET is_deleted=true
WHERE id='cccccccc-cccc-4ccc-8ccc-cccccccccccc';
RESET ROLE;

DO $bank_audit$
DECLARE v_count integer;
BEGIN
  SELECT count(*) INTO v_count FROM public.audit_events
  WHERE company_id='aaaaaaaa-0000-4000-8000-000000000001'
    AND event_name IN ('manual_bank_account_created','manual_bank_account_updated','manual_bank_account_archived');
  IF v_count <> 3 THEN RAISE EXCEPTION 'AUDIT: expected three bank account lifecycle events, got %',v_count; END IF;
  IF EXISTS (
    SELECT 1 FROM public.audit_events
    WHERE payload_json::text LIKE '%123456789012%'
  ) THEN RAISE EXCEPTION 'PRIVACY: full bank account number leaked into audit payload'; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.audit_events
    WHERE event_name='manual_bank_account_created'
      AND user_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
      AND payload_json->'after'->>'opening_balance'='500.00'
      AND payload_json->'after'->>'account_number_last4'='9012'
      AND payload_json->'after'->>'account_number_present'='true'
  ) THEN RAISE EXCEPTION 'AUDIT: bank account creation snapshot or actor attribution missing'; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.audit_events
    WHERE event_name='manual_bank_account_archived'
      AND payload_json->'before'->>'is_deleted'='false'
      AND payload_json->'after'->>'is_deleted'='true'
  ) THEN RAISE EXCEPTION 'AUDIT: bank account soft-delete before/after evidence missing'; END IF;
END;
$bank_audit$;

-- Legacy unscoped bank-account rows must remain maintainable by trusted
-- service operations. They cannot be attributed to a tenant, so changes while
-- company_id remains NULL are intentionally not written to tenant audit_events.
INSERT INTO public.bank_accounts(id,company_id,account_name)
VALUES ('22222222-2222-4222-8222-222222222223',NULL,'Legacy Unscoped');

SET ROLE service_role;
UPDATE public.bank_accounts SET account_name='Legacy Unscoped Updated'
WHERE id='22222222-2222-4222-8222-222222222223';
UPDATE public.bank_accounts SET company_id='aaaaaaaa-0000-4000-8000-000000000001'
WHERE id='22222222-2222-4222-8222-222222222223';
DELETE FROM public.bank_accounts
WHERE id='22222222-2222-4222-8222-222222222223';
RESET ROLE;

DO $legacy_bank$
BEGIN
  IF (SELECT count(*) FROM public.audit_events
      WHERE payload_json->>'record_id'='22222222-2222-4222-8222-222222222223'
        AND event_name IN ('manual_bank_account_updated','manual_bank_account_deleted')) <> 2 THEN
    RAISE EXCEPTION 'AUDIT: assigning a tenant to a legacy bank account and deleting it must be audited';
  END IF;

  BEGIN
    INSERT INTO public.bank_accounts(id,company_id,account_name)
    VALUES ('33333333-3333-4333-8333-333333333333',NULL,'New Unscoped');
    RAISE EXCEPTION 'SECURITY: new unscoped bank account unexpectedly accepted';
  EXCEPTION WHEN not_null_violation THEN
    NULL;
  END;
END;
$legacy_bank$;

-- Seed unposted and posted expenses as the trusted database owner, then verify
-- authenticated users can change/delete only unposted rows and every mutation
-- is recorded atomically.
INSERT INTO public.expenses(id,company_id,category,amount,ledger_entry_group_id)
VALUES
 ('dddddddd-dddd-4ddd-8ddd-dddddddddddd','aaaaaaaa-0000-4000-8000-000000000001','Office',10,NULL),
 ('eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee','aaaaaaaa-0000-4000-8000-000000000001','Transport',20,NULL),
 ('ffffffff-ffff-4fff-8fff-ffffffffffff','aaaaaaaa-0000-4000-8000-000000000001','Posted',30,'99999999-9999-4999-8999-999999999999'),
 ('11111111-1111-4111-8111-111111111111','bbbbbbbb-0000-4000-8000-000000000002','Tenant B',50,NULL);

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false);
UPDATE public.expenses SET amount=12,description='corrected draft'
WHERE id='dddddddd-dddd-4ddd-8ddd-dddddddddddd';
DELETE FROM public.expenses WHERE id='eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
-- Posted expenses are read-only: RLS must block both update and delete.
UPDATE public.expenses SET amount=999
WHERE id='ffffffff-ffff-4fff-8fff-ffffffffffff';
DELETE FROM public.expenses
WHERE id='ffffffff-ffff-4fff-8fff-ffffffffffff';
-- Cross-tenant row must be invisible and cannot generate a forged audit event.
UPDATE public.expenses SET amount=999
WHERE id='11111111-1111-4111-8111-111111111111';
RESET ROLE;

-- Simulate the trusted posting RPC linking the existing draft to its ledger group.
UPDATE public.expenses
SET ledger_entry_group_id='88888888-8888-4888-8888-888888888888'
WHERE id='dddddddd-dddd-4ddd-8ddd-dddddddddddd';

DO $expense_audit$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.audit_events
    WHERE event_name='manual_expense_created'
      AND payload_json->>'record_id'='dddddddd-dddd-4ddd-8ddd-dddddddddddd'
      AND payload_json->'after'->>'ledger_entry_group_id' IS NULL
  ) THEN RAISE EXCEPTION 'AUDIT: unposted expense creation must not be labeled as posted'; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.audit_events
    WHERE event_name='manual_expense_updated'
      AND payload_json->>'record_id'='dddddddd-dddd-4ddd-8ddd-dddddddddddd'
      AND payload_json->'before'->>'amount'='10.00'
      AND payload_json->'after'->>'amount'='12.00'
      AND payload_json->>'amount_before'='10.00'
      AND payload_json->>'amount_after'='12.00'
      AND user_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
  ) THEN RAISE EXCEPTION 'AUDIT: expense update before/after or actor attribution missing'; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.audit_events
    WHERE event_name='manual_expense_deleted'
      AND payload_json->>'record_id'='eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee'
      AND payload_json->'before'->>'amount'='20.00'
      AND payload_json->>'amount_before'='20.00'
  ) THEN RAISE EXCEPTION 'AUDIT: unposted expense deletion evidence missing'; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.audit_events
    WHERE event_name='manual_expense_posted'
      AND payload_json->>'record_id'='ffffffff-ffff-4fff-8fff-ffffffffffff'
      AND payload_json->>'ledger_entry_group_id'='99999999-9999-4999-8999-999999999999'
  ) THEN RAISE EXCEPTION 'AUDIT: posted expense source-to-ledger linkage missing'; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.audit_events
    WHERE event_name='manual_expense_posted'
      AND payload_json->>'record_id'='dddddddd-dddd-4ddd-8ddd-dddddddddddd'
      AND payload_json->'before'->>'ledger_entry_group_id' IS NULL
      AND payload_json->'after'->>'ledger_entry_group_id'='88888888-8888-4888-8888-888888888888'
  ) THEN RAISE EXCEPTION 'AUDIT: draft-to-posted transition must emit a posted event with ledger linkage'; END IF;
  IF EXISTS (
    SELECT 1 FROM public.audit_events
    WHERE payload_json->>'record_id'='11111111-1111-4111-8111-111111111111'
      AND user_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
  ) THEN RAISE EXCEPTION 'TENANT: cross-tenant mutation generated an actor-attributed audit event'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.expenses
                 WHERE id='ffffffff-ffff-4fff-8fff-ffffffffffff' AND amount=30) THEN
    RAISE EXCEPTION 'SECURITY: posted expense was modified or deleted by authenticated client';
  END IF;
  IF EXISTS (SELECT 1 FROM public.audit_events
             WHERE event_name IN ('manual_expense_updated','manual_expense_deleted')
               AND payload_json->>'record_id'='ffffffff-ffff-4fff-8fff-ffffffffffff') THEN
    RAISE EXCEPTION 'AUDIT: blocked posted-expense mutation unexpectedly emitted an event';
  END IF;
END;
$expense_audit$;

-- The company deletion wrapper sets this transaction-local marker before
-- deleting children; child cleanup must not append orphan events afterward.
SELECT set_config('app.audit_archive_reason','company_deletion',false);
DELETE FROM public.bank_accounts WHERE id='cccccccc-cccc-4ccc-8ccc-cccccccccccc';
DELETE FROM public.expenses WHERE id='ffffffff-ffff-4fff-8fff-ffffffffffff';
DO $deletion_suppression$
BEGIN
  IF (SELECT count(*) FROM public.audit_events
      WHERE event_name='manual_bank_account_deleted') <> 0
     OR (SELECT count(*) FROM public.audit_events
      WHERE event_name='manual_expense_deleted'
        AND payload_json->>'record_id'='ffffffff-ffff-4fff-8fff-ffffffffffff') <> 0 THEN
    RAISE EXCEPTION 'AUDIT: company deletion child cleanup created orphan audit events';
  END IF;
END;
$deletion_suppression$;
