import { readFileSync } from 'node:fs'

const read = (path) => readFileSync(path, 'utf8')
const bank = read('src/app/finance/bank-accounts/page.tsx')
const expenses = read('src/app/expenses/page.tsx')
const migration = read('supabase/migrations/20261217110000_manual_bank_expense_audit.sql')

const checks = [
  ['bank account creation remains on the existing UI path and is covered by the database trigger', bank.includes("supabase.from('bank_accounts').insert(") && migration.includes('AFTER INSERT OR UPDATE OR DELETE ON public.bank_accounts')],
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
]

let failed = false
for (const [name, ok] of checks) {
  console.log(`${ok ? 'PASS' : 'FAIL'} ${name}`)
  if (!ok) failed = true
}
if (failed) process.exit(1)
console.log(`Manual finance audit source contract passed (${checks.length} checks).`)
