import { readFileSync } from 'node:fs'

const migration = readFileSync('supabase/migrations/20261207120000_fix_pos_reversal_bank_integrity.sql', 'utf8').toLowerCase()
const contract = readFileSync('supabase/tests/pos_reversal_financial_integrity_contract.sql', 'utf8').toLowerCase()
const moneyFlow = readFileSync('src/app/finance/money-flow/page.tsx', 'utf8')

const manualPosMigration = readFileSync('supabase/migrations/20261201210832_enforce_manual_auth_and_tenant_isolation.sql', 'utf8').toLowerCase()
const dashboard = readFileSync('src/app/dashboard/page.tsx', 'utf8')
const salesReport = readFileSync('src/app/reports/sales/page.tsx', 'utf8')
const arReport = readFileSync('src/app/finance/ar/page.tsx', 'utf8')
const expensesPage = readFileSync('src/app/expenses/page.tsx', 'utf8')
const dashboard = readFileSync('src/app/dashboard/page.tsx', 'utf8')
const salesReport = readFileSync('src/app/reports/sales/page.tsx', 'utf8')
const arReport = readFileSync('src/app/finance/ar/page.tsx', 'utf8')
const expensesPage = readFileSync('src/app/expenses/page.tsx', 'utf8')
const manualPosWrapperMarker = 'create or replace function public.rpc_post_pos_sale_from_draft_v2('
const manualPosWrappers = []
let manualPosSearchFrom = 0
while (true) {
  const wrapperStart = manualPosMigration.indexOf(manualPosWrapperMarker, manualPosSearchFrom)
  if (wrapperStart < 0) break
  const wrapperEnd = manualPosMigration.indexOf('$function$;', wrapperStart)
  if (wrapperEnd < 0) break
  manualPosWrappers.push(manualPosMigration.slice(wrapperStart, wrapperEnd + '$function$;'.length))
  manualPosSearchFrom = wrapperEnd + '$function$;'.length
}
const manualPosMismatchGuards = manualPosWrappers.map((definition) => {
  const totalAccumulation = definition.indexOf('v_line_total := v_line_total + (v_line_qty * v_line_price)')
  const mismatchGuard = definition.indexOf("raise exception 'draft line total does not match grand_total'")
  const canonicalPosting = definition.indexOf('public.rpc_post_pos_sale_from_draft(')
  return totalAccumulation >= 0 && mismatchGuard > totalAccumulation && canonicalPosting > mismatchGuard
})
const checks = [
  ['reversal copies bank account dimension', migration.includes('reversal_reason,bank_account_id') && migration.includes('coalesce(l.bank_account_id')],
  ['reversal adjusts bank balance', migration.includes('update public.bank_accounts') && migration.includes('current_balance=coalesce(current_balance,0)-v_bank_flow.net_amount')],
  ['reversal preserves one-time row lock', migration.includes('for update') && migration.includes('is_reversed=true')],
  ['reversal rejects missing source ledger', migration.includes('original pos ledger group is missing') && migration.includes('v_original_ledger_rows')], 
  ['reversal rejects unbalanced source ledger', migration.includes('original pos ledger group is unbalanced') && migration.includes('abs(v_original_debit-v_original_credit)>0.01')],
  ['reversal requires valid stock item rows', migration.includes('v_transaction_item_rows') && migration.includes('v_invalid_item_rows') && migration.includes('pos sale has no transaction items')],
  ['reversal copies every source journal row', migration.includes('get diagnostics v_reversal_rows = row_count') && migration.includes('v_reversal_rows<>v_original_ledger_rows')],
  ['database contract checks missing source guards', contract.includes('source ledger existence and balance must be validated') && contract.includes('stock restoration requires valid transaction item rows')],

  ['database contract asserts bank accounting', contract.includes('update public.bank_accounts') && contract.includes('bank_account_id')],
  ['money flow selects reversal state', moneyFlow.includes('is_reversed')],
  ['money flow reports reversal separately', moneyFlow.includes('POS Sale Reversal') && moneyFlow.includes("direction:'out'")],
  ['reconciliation no longer exempts reversal groups', migration.includes('unbalanced_ledger_groups') && !migration.includes("not like 'reversal:%'")],
  ['money flow audits every ledger group', moneyFlow.includes('Math.abs(g.debit - g.credit) > 0.005) issues.push')],
]
checks.push(
  ['manual POS has two wrapper definitions with mismatch guards before canonical posting', manualPosWrappers.length === 2 && manualPosMismatchGuards.every(Boolean)],
  ['manual POS wrapper is authenticated-only', manualPosMigration.includes('revoke all on function public.rpc_post_pos_sale_from_draft_v2(uuid, text, jsonb) from public, anon, service_role') && manualPosMigration.includes('grant execute on function public.rpc_post_pos_sale_from_draft_v2(uuid, text, jsonb) to authenticated')],
)
checks.push(
  ['dashboard sales excludes unposted and reversed transactions', (dashboard.match(/\\.eq\\('is_posted', true\\)/g) || []).length >= 2 && (dashboard.match(/\\.eq\\('is_reversed', false\\)/g) || []).length >= 4],
  ['dashboard COGS joins and filters posted non-reversed source sales', dashboard.includes('transactions!inner(company_id,created_at,is_posted,is_reversed)') && dashboard.includes(".eq('transactions.is_posted', true)") && dashboard.includes(".eq('transactions.is_reversed', false)")],
  ['dashboard expense totals exclude voided expenses', (dashboard.match(/\\.eq\\('is_voided', false\\)/g) || []).length >= 2],
  ['sales report selects payment type and posting state', salesReport.includes('payment_type,is_posted,is_reversed')],
  ['sales report excludes unposted and reversed transactions', salesReport.includes(".eq('is_posted', true)") && salesReport.includes(".eq('is_reversed', false)")],
  ['sales report classifies cash and credit/split using stored payment type', salesReport.includes("x.payment_type === 'cash'") && salesReport.includes("x.payment_type === 'credit' || x.payment_type === 'split'")],
  ['AR report excludes reversed sales from receivables', arReport.includes(".eq('is_posted', true).eq('is_reversed', false)")],
  ['expenses page excludes voided records', expensesPage.includes(".eq('is_voided', false)")),
)
checks.push(
  ['dashboard sales excludes unposted and reversed transactions', (dashboard.match(/\\.eq\\('is_posted', true\\)/g) || []).length >= 2 && (dashboard.match(/\\.eq\\('is_reversed', false\\)/g) || []).length >= 4],
  ['dashboard COGS joins and filters posted non-reversed source sales', dashboard.includes('transactions!inner(company_id,created_at,is_posted,is_reversed)') && dashboard.includes(".eq('transactions.is_posted', true)") && dashboard.includes(".eq('transactions.is_reversed', false)")],
  ['dashboard expense totals exclude voided expenses', (dashboard.match(/\\.eq\\('is_voided', false\\)/g) || []).length >= 2],
  ['sales report selects payment type and posting state', salesReport.includes('payment_type,is_posted,is_reversed')],
  ['sales report excludes unposted and reversed transactions', salesReport.includes(".eq('is_posted', true)") && salesReport.includes(".eq('is_reversed', false)")],
  ['sales report separates received and outstanding transactions by actual balances', salesReport.includes('Number(x.amount_received) > 0') && salesReport.includes('Number(x.total_amount) > Number(x.amount_received)')],
  ['sales report labels fully received vs outstanding rows by remaining balance', salesReport.includes('const hasBalance = balance > 0') && salesReport.includes('t.rep_received')],
  ['AR report excludes reversed sales from receivables', arReport.includes(".eq('is_posted', true).eq('is_reversed', false)")],
  ['expenses page excludes voided records', expensesPage.includes(".eq('is_voided', false)")),
)
const failed = checks.filter(([, ok]) => !ok)
for (const [name, ok] of checks) process.stdout.write(`${ok ? 'PASS' : 'FAIL'} ${name}\n`)
if (failed.length) process.exit(1)
