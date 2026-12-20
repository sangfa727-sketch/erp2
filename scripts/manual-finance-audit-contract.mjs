import { readFileSync } from 'node:fs'

const read = (path) => readFileSync(path, 'utf8')
const bank = read('src/app/finance/bank-accounts/page.tsx')
const expenses = read('src/app/expenses/page.tsx')
const migration = read('supabase/migrations/20261217110000_manual_bank_expense_audit.sql')
const bankCreation = read('supabase/migrations/20261221010000_controlled_bank_account_creation.sql')
const bankReconciliation = read('supabase/migrations/20261221020000_bank_reconciliation_server_aggregate.sql')
const moneyFlow = read('src/app/finance/money-flow/page.tsx')

const checks = [
  ['bank account creation uses the controlled RPC and does not expose direct browser INSERT', bank.includes("supabase.rpc('rpc_create_bank_account_v1'") && !bank.includes("supabase.from('bank_accounts').insert(") && bankCreation.includes('rpc_create_bank_account_v1')],
  ['controlled creation forces both balances to zero and exposes no opening-balance input', bankCreation.includes('opening_balance, current_balance') && bankCreation.includes('0, 0, p_is_active, false') && !bank.includes('value={d.opening_balance}')],
  ['creation idempotency is company-scoped, payload-hashed, and serialized', bankCreation.includes('request_hash') && bankCreation.includes('pg_advisory_xact_lock') && bankCreation.includes('idempotent_replay')],
  ['authenticated direct INSERT and hard DELETE are revoked', bankCreation.includes('REVOKE INSERT, DELETE, UPDATE ON TABLE public.bank_accounts')],
  ['authenticated balance updates remain denied while metadata allowlist remains granted', bankCreation.includes('GRANT UPDATE (account_name, account_number, account_type_id, is_active, is_deleted)') && bankCreation.includes('REVOKE UPDATE (id, company_id, account_type_id, account_name, account_number,')],
  ['account type metadata updates enforce active and same-tenant ownership', bankCreation.includes('fn_guard_bank_account_type_tenant') && bankCreation.includes('NEW.account_type_id IS DISTINCT FROM OLD.account_type_id') && bankCreation.includes('t.company_id = NEW.company_id')],
  ['bank account soft-delete remains on the existing UI path and emits a dedicated archive event', bank.includes("update({ is_deleted: true })") && migration.includes("'manual_bank_account_archived'")],
  ['bank account snapshots redact full account numbers', migration.includes("v_before - 'account_number'") && migration.includes("v_after - 'account_number'")],
  ['expense create remains idempotent through the guarded posting RPC', expenses.includes("supabase.rpc('rpc_record_expense_v2'")],
  ['unposted expense edit and delete remain supported and are covered by triggers', expenses.includes("supabase.from('expenses').update(payload)") && expenses.includes("supabase.from('expenses').delete()") && migration.includes('AFTER INSERT OR UPDATE OR DELETE ON public.expenses')],
  ['posted expenses remain protected by the existing UI guard', expenses.includes('if (e.ledger_entry_group_id)') && expenses.includes('if (row?.ledger_entry_group_id)')],
  ['expense audit distinguishes draft creation from ledger posting', migration.includes("THEN 'manual_expense_created'") && migration.includes("THEN 'manual_expense_posted'") && migration.includes("OLD.ledger_entry_group_id IS NULL AND NEW.ledger_entry_group_id IS NOT NULL")],
  ['audit payload contains before/after snapshots and ledger linkage', migration.includes("'before', v_before") && migration.includes("'after', v_after") && migration.includes("'ledger_entry_group_id'")],
  ['company deletion does not append orphan child-row events', migration.includes("current_setting('app.audit_archive_reason', true) = 'company_deletion'")],
  ['legacy unscoped bank accounts remain maintainable without fabricated tenant audit events', migration.includes('Legacy bank-account rows with NULL company_id') && migration.includes("TG_OP = 'INSERT' OR (TG_OP = 'UPDATE' AND OLD.company_id IS NOT NULL)")],
  ['trigger function is SECURITY DEFINER with fixed search_path and revoked API execution', migration.includes('SECURITY DEFINER') && migration.includes('SET search_path = pg_catalog, public, pg_temp') && migration.includes('FROM PUBLIC, anon, authenticated, service_role')],
  ['bank reconciliation uses a server-side aggregate instead of a row-limited client ledger scan', moneyFlow.includes("supabase.rpc('rpc_get_bank_reconciliation_v1')") && !moneyFlow.includes("select('bank_account_id,debit,credit')")],
  ['bank reconciliation snapshot is tenant-scoped, bank-permission guarded, non-deleted, and aggregates all ledger rows', bankReconciliation.includes('current_company_id()') && bankReconciliation.includes("fn_assert_manual_permission(ARRAY['bank_accounts']::text[])") && bankReconciliation.includes("coalesce(b.is_deleted, false) = false") && bankReconciliation.includes('sum(coalesce(l.debit, 0) - coalesce(l.credit, 0))')],
  ['bank reconciliation snapshot RPC execution is restricted to authenticated users', bankReconciliation.includes('FROM PUBLIC, anon, service_role') && bankReconciliation.includes('TO authenticated')],
]

let failed = false
for (const [name, ok] of checks) {
  console.log(`${ok ? 'PASS' : 'FAIL'} ${name}`)
  if (!ok) failed = true
}
if (failed) process.exit(1)
console.log(`Manual finance audit source contract passed (${checks.length} checks).`)
