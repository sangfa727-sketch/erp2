import { readFileSync } from 'node:fs'

const migration = readFileSync('supabase/migrations/20261207120000_fix_pos_reversal_bank_integrity.sql', 'utf8').toLowerCase()
const contract = readFileSync('supabase/tests/pos_reversal_financial_integrity_contract.sql', 'utf8').toLowerCase()
const moneyFlow = readFileSync('src/app/finance/money-flow/page.tsx', 'utf8')

const manualPosMigration = readFileSync('supabase/migrations/20261201210832_enforce_manual_auth_and_tenant_isolation.sql', 'utf8').toLowerCase()
const canonicalPosMigration = readFileSync('supabase/migrations/20261215170000_reject_pos_total_mismatch.sql', 'utf8').toLowerCase()
const canonicalPosRuntime = readFileSync('supabase/tests/pos_posting_production_reference_runtime.sql', 'utf8').toLowerCase()
const dashboard = readFileSync('src/app/dashboard/page.tsx', 'utf8')
const salesReport = readFileSync('src/app/reports/sales/page.tsx', 'utf8')
const arReport = readFileSync('src/app/finance/ar/page.tsx', 'utf8')
const expensesPage = readFileSync('src/app/expenses/page.tsx', 'utf8')
const apPage = readFileSync('src/app/finance/ap/page.tsx', 'utf8')
const apMigration = readFileSync('supabase/migrations/20261216162900_secure_ap_ledger_reconciliation.sql', 'utf8').toLowerCase()
const apContract = readFileSync('supabase/tests/ap_reconciliation_contract.sql', 'utf8').toLowerCase()
const arMigration = readFileSync('supabase/migrations/20261216162938_secure_ar_ledger_reconciliation.sql', 'utf8').toLowerCase()
const arContract = readFileSync('supabase/tests/ar_reconciliation_contract.sql', 'utf8').toLowerCase()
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
  ['dashboard AR uses the permission-gated ledger reconciliation RPC and exposes verified plus review totals', dashboard.includes("client.rpc('rpc_ar_reconciliation_v1'") && dashboard.includes('arSummary.verified_receivable') && dashboard.includes('arSummary.review_receivable')],
  ['dashboard AP uses the permission-gated paginated ledger reconciliation RPC and sums only verified payable_amount', dashboard.includes("client.rpc('rpc_ap_reconciliation_v1'") && dashboard.includes('purchase.payable_amount') && dashboard.includes('apReviewCount') && dashboard.includes('open_commitment_balance')],
  ['dashboard no longer calculates AP/AR from contact current_balance aggregates', !dashboard.includes("scoped('contacts').select('id,current_balance')")],
  ['dashboard sales excludes unposted and reversed transactions', (dashboard.match(/\.eq\('is_posted', true\)/g) || []).length >= 2 && (dashboard.match(/\.eq\('is_reversed', false\)/g) || []).length >= 2],
  ['dashboard COGS joins and filters posted non-reversed source sales', dashboard.includes('transactions!inner(company_id,created_at,is_posted,is_reversed)') && dashboard.includes(".eq('transactions.is_posted', true)") && dashboard.includes(".eq('transactions.is_reversed', false)")],
  ['dashboard expense totals exclude voided expenses', (dashboard.match(/\.eq\('is_voided', false\)/g) || []).length >= 2],
  ['dashboard expense totals and trend use expense_date consistently', dashboard.includes("select('id,amount,expense_date')") && dashboard.includes(".gte('expense_date', startDate).lte('expense_date', endDate)") && dashboard.includes('bucketKey(`${e.expense_date}T00:00:00`)')],
  ['sales report excludes unposted and reversed transactions', salesReport.includes(".eq('is_posted', true)") && salesReport.includes(".eq('is_reversed', false)")],
  ['sales report uses local-day UTC bounds with exclusive next-day end', salesReport.includes('new Date(`${selectedDate}T00:00:00`)') && salesReport.includes('endDate.setDate(endDate.getDate() + 1)') && salesReport.includes(".lt('created_at', endDate.toISOString())")],
  ['sales report paginates every matching transaction without row-cap truncation', salesReport.includes('const pageSize = 1000') && salesReport.includes('.range(from, from + pageSize - 1)') && salesReport.includes('if (batch.length < pageSize) break')],
  ['sales report separates received and outstanding transactions by actual balances', salesReport.includes('Number(x.amount_received) > 0') && salesReport.includes('Number(x.total_amount) > Number(x.amount_received)')],
  ['sales report labels fully received vs outstanding rows by remaining balance', salesReport.includes('const hasBalance = balance > 0') && salesReport.includes('t.rep_received')],
  ['AR reconciliation excludes unposted and reversed sales from receivables', arMigration.includes('coalesce(t.is_posted,false)=true') && arMigration.includes('not coalesce(t.is_reversed,false)')],
  ['expenses page excludes voided records', expensesPage.includes(".eq('is_voided', false)")],
  ['AP page reads the permission-gated ledger reconciliation RPC', apPage.includes("supabase.rpc('rpc_ap_reconciliation_v1'") && apPage.includes('p_limit: reconciliationPageSize') && apPage.includes('p_offset: offset')],
  ['AP refresh revalidates tenant identity before committing its atomic snapshot', apPage.includes("if (confirmedCompanyId !== initialCompanyId) throw new Error('Active company changed during AP refresh')") && apPage.includes('requestedCompanyId = null')],
  ['AP refresh commits a complete snapshot atomically after payment pagination succeeds', apPage.includes('const verifiedPurchases = reconciled.filter') && apPage.includes('// Commit the refreshed snapshot only after every required source has loaded.') && apPage.indexOf('setPayments(allPayments)') > apPage.indexOf('for (let offset = 0; ; offset += paymentPageSize)')],
  ['AP failed refresh preserves data only for the same verified tenant', apPage.includes('const [loadedCompanyId, setLoadedCompanyId] = useState<string | null>(null)') && apPage.includes('let requestedCompanyId: string | null = null') && apPage.includes('requestedCompanyId !== loadedCompanyId') && apPage.includes('setLoadedCompanyId(cid)')],
  ['AP page only enables payment for verified positive balances', apPage.includes('p.payment_enabled && debt > 0') && apPage.includes('Number(p.payable_amount)')],
  ['AP page separates unresolved legacy balances from verified AP', apPage.includes("source_status === 'unresolved_legacy'") && apPage.includes('unresolved_candidate_balance')],
  ['AP page separates unreceived commitments and supplier advances', apPage.includes('Number(p.open_commitment_balance) > 0') && apPage.includes('open_commitment_balance') && apPage.includes('advance_amount')],
  ['AP page paginates purchase rows at RPC/database boundary and loads complete payment history', apPage.includes('slice((purchasePage - 1) * 50') && apPage.includes('p_limit: reconciliationPageSize') && apPage.includes('.range(offset, offset + paymentPageSize - 1)')],
  ['AP page removes naive items_total minus amount_paid payable formula', !apPage.includes('Number(p.items_total) - Number(p.amount_paid)')],
  ['AP RPC gates reads by AP permission and active company', apMigration.includes("fn_assert_manual_permission(array['ap'])") && apMigration.includes('current_company_id()')],
  ['AP payment RPC requires a completed legacy receipt or linked partial GRN with verified 2100 ledger posting', apMigration.includes('purchase has no verified receipt ledger') && apMigration.includes("l.account_code='2100'") && apMigration.includes('v_purchase_received') && apMigration.includes('cardinality(v_grn_ids)=0') && apMigration.includes('reversal_of_entry_group_id')],
  ['AP reconciliation preserves unreceived goods commitments after partial GRN receipts', apMigration.includes('remaining_goods_total') && apMigration.includes('allocated_prepaid') && apMigration.includes('grn.grn_count>0 and not src.has_posting') && apPage.includes('Number(p.open_commitment_balance) > 0')],
  ['AP payment RPC reconciles payment records to payment ledger before allowing settlement', apMigration.includes('purchase ap payment ledger does not reconcile') && apMigration.includes('payment exceeds verified purchase ap balance') && apMigration.includes('payment exceeds remaining purchase amount after recorded payments')],
  ['AP payment actions require a positive supplier balance while retaining verified AP visibility', apMigration.includes('coalesce(c.current_balance,0)>0') && apPage.includes("p.source_status === 'verified_grn' || p.source_status === 'verified_legacy'") && apPage.includes('Math.min(Number(purchase.payable_amount), Number(purchase.supplier_current_balance))')],
  ['AP reconciliation and payment RPC quarantine unallocated supplier-level payments', apMigration.includes('unlinked_supplier_payment_total') && apMigration.includes('unlinked.unlinked_payment_total=0') && apMigration.includes('review_reason') && apMigration.includes('unallocated supplier-level ap payments must be reconciled') && apPage.includes('unlinked_supplier_payment_total')],
  ['AP reconciliation contract covers tenant boundary, source states, partial GRN, and RPC grants', apContract.includes('unresolved_legacy') && apContract.includes('payment_integrity_review') && apContract.includes('cardinality(v_grn_ids)=0') && apContract.includes('remaining_goods_total') && apContract.includes('has_function_privilege')],
  ['AP reconciliation adds tenant-scoped ledger and payment lookup indexes', apMigration.includes('idx_ledger_company_ref_account') && apMigration.includes('idx_ledger_company_reversal_group') && apMigration.includes('idx_ap_payments_company_purchase') && apMigration.includes('idx_ap_payments_company_unlinked_supplier')],
  ['AR page reads the permission-gated ledger reconciliation RPC', arReport.includes("supabase.rpc('rpc_ar_reconciliation_v1'") && arReport.includes('p_limit: 1000') && arReport.includes('p_offset: loadedRows')],
  ['AR refresh revalidates tenant identity before committing reconciliation data', arReport.includes("if (confirmedCompanyId !== initialCompanyId) throw new Error('Active company changed during AR refresh')") && arReport.includes('requestedCompanyId = null')],
  ['AR Load More clears the prior tenant snapshot when company identity is unavailable and revalidates after pagination', arReport.includes("if (!cid) {") && arReport.includes("// Reuse the full refresh's no-company path to clear any prior tenant snapshot.") && arReport.includes('if (cid !== loadedCompanyId)') && arReport.includes('confirmedCompanyId !== cid || confirmedCompanyId !== loadedCompanyId') && arReport.includes('await fetchAll()')],
  ['AR failed refresh preserves data only for the same verified tenant', arReport.includes('const [loadedCompanyId, setLoadedCompanyId] = useState<string | null>(null)') && arReport.includes('let requestedCompanyId: string | null = null') && arReport.includes('requestedCompanyId !== loadedCompanyId') && arReport.includes('setLoadedCompanyId(cid)')],
  ['AR page totals only verified invoice balances and separates review/customer control buckets', arReport.includes('reconciliationSummary.verified_receivable') && arReport.includes('reconciliationSummary.review_receivable') && arReport.includes('visibleReviewRows') && arReport.includes('customerReconciliation') && arReport.includes('balance_variance')],
  ['AR page disables unsafe invoice and batch payment actions', arReport.includes('s.payment_enabled') && arReport.includes('txn.payment_max') && arReport.includes('customerBalance')],
  ['AR page supports server-side reconciliation pagination', arReport.includes('loadMoreRows') && arReport.includes('setLoadedRows(previous => previous + rows.length)') && arReport.includes('hasMoreRows')],
  ['AR page chunks invoice detail lookups to avoid oversized REST filters', arReport.includes('const fetchTransactionDetails = async') && arReport.includes('const chunkSize = 100') && arReport.includes('transactionIds.slice(offset, offset + chunkSize)') && (arReport.match(/fetchTransactionDetails\(cid, transactionIds\)/g) || []).length === 2],
  ['AR reconciliation gates reads by AR permission and active company', arMigration.includes("fn_assert_manual_permission(array['ar'])") && arMigration.includes('current_company_id()')],
  ['AR reconciliation classifies missing, mismatched, deleted, and unallocated sources for review', arMigration.includes('unassigned_customer') && arMigration.includes('deleted_customer') && arMigration.includes('missing_source_ledger') && arMigration.includes('source_ledger_mismatch') && arMigration.includes('unallocated_customer_payment')],
  ['AR reconciliation nets linked payments and credit returns against invoice source ledger', arMigration.includes('payment_ledger') && arMigration.includes('return_ledger') && arMigration.includes("refund_method,''))='credit'") && arMigration.includes('verified_outstanding')],
  ['AR payment RPC blocks mismatched sources, unallocated payments, and return ledger discrepancies', arMigration.includes('unallocated customer-level ar payments must be reconciled') && arMigration.includes('credit sales return ledger does not reconcile') && arMigration.includes('transaction ar source ledger does not match')],
  ['AR reconciliation uses tenant-scoped payment and sales-return lookup indexes', arMigration.includes('idx_ar_payments_company_transaction') && arMigration.includes('idx_ar_payments_company_unlinked_contact') && arMigration.includes('idx_sales_returns_company_original_credit')],
  ['AR reconciliation contract covers authenticated grants, source integrity, and review states', arContract.includes('has_function_privilege') && arContract.includes('source_ledger_mismatch') && arContract.includes('return_ledger_mismatch') && arContract.includes('unallocated_customer_payment') && arContract.includes('balance_variance') && arContract.includes('lock transaction then customer') && arContract.includes('amount must be positive and finite')],
)
const canonicalPosReplacement = canonicalPosMigration.split('v_new text := $new$')[1]?.split('$new$;')[0] || ''
checks.push(
  ['canonical POS RPC rejects item/transaction total mismatch instead of audit-and-post', canonicalPosReplacement.includes("raise exception 'pos sale item total (%) does not match grand total (%)'") && !canonicalPosReplacement.includes('pos_sale_total_mismatch')],
  ['POS runtime verifies mismatch rejection leaves transaction, stock, ledger, and idempotency unchanged', canonicalPosRuntime.includes('item/transaction total mismatch must reject atomically') && canonicalPosRuntime.includes('rejected total mismatch left transaction, stock, ledger, or idempotency changes')],
)
const failed = checks.filter(([, ok]) => !ok)
for (const [name, ok] of checks) process.stdout.write(`${ok ? 'PASS' : 'FAIL'} ${name}\n`)
if (failed.length) process.exit(1)
