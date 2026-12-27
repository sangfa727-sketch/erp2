import { readFileSync } from 'node:fs'
import assert from 'node:assert/strict'

const read = (path) => readFileSync(path, 'utf8')
const hook = read('src/lib/use-page-permission.ts')
const pages = [
  ['money-flow', 'money_flow', 'src/app/finance/money-flow/page.tsx'],
  ['ar', 'ar', 'src/app/finance/ar/page.tsx'],
  ['ap', 'ap', 'src/app/finance/ap/page.tsx'],
  ['bank_accounts', 'bank_accounts', 'src/app/finance/bank-accounts/page.tsx'],
  ['expenses', 'expenses', 'src/app/expenses/page.tsx'],
]

const checks = [
  ['permission resolver fails closed until effective auth context resolves', hook.includes("useState<PagePermissionState>({ ready: false, allowed: false, permissions: [] })") && hook.includes('getAuthProfileContext(true)')],
  ['permission changes trigger a fresh context lookup', hook.includes("window.addEventListener('permissions-updated', onPermissionsUpdated)")],
  ['auth identity changes trigger a fresh context lookup', hook.includes("event === 'SIGNED_IN'") && hook.includes("event === 'SIGNED_OUT'") && hook.includes('subscription.unsubscribe()')],
  ['stale permission lookups cannot overwrite newer auth state', hook.includes('currentRequest !== requestId') && hook.includes('active = false')],
]

for (const [name, permission, path] of pages) {
  const source = read(path)
  checks.push([name + ' page uses its exact module permission', source.includes("usePagePermission('" + permission + "')")])
  checks.push([name + ' loader fails closed before company/data queries', source.includes('if (!pageAccess.ready || !pageAccess.allowed) { setLoading(false); return }')])
  const refreshGuard = name === 'money-flow'
    ? source.includes('if (pageAccess.ready && pageAccess.allowed)') && source.includes('void load()')
    : source.includes('if (!pageAccess.ready || !pageAccess.allowed) {') && source.includes('void fetchAll()')
  checks.push([name + ' refreshes data only after permission resolution', refreshGuard])
  checks.push([name + ' renders a permission-denied state for direct URL access', source.includes('ဤစာမျက်နှာကို ကြည့်ရှုရန် သက်ဆိုင်ရာ Permission မရှိပါ။')])
}

const moneyFlow = read('src/app/finance/money-flow/page.tsx')
const moneyFlowGuardMigration = read('supabase/migrations/20261213081926_20261210100000_owner_admin_permission_ceiling.sql')
const bankReconciliationMigration = read('supabase/migrations/20261221020000_bank_reconciliation_server_aggregate.sql')
checks.push(['Money Flow skips bank reconciliation RPC when bank_accounts permission is absent', moneyFlow.includes("pageAccess.permissions.includes('bank_accounts')") && moneyFlow.includes("await supabase.rpc('rpc_get_bank_reconciliation_v1')")])
checks.push(['Money Flow full reconciliation and discrepancy writes require complete source permissions', moneyFlow.includes("const reconciliationPermissions = ['purchases', 'ar', 'ap', 'expenses', 'sales_return', 'bank_accounts']") && moneyFlow.includes('const canRunFullReconciliation = reconciliationPermissions.every') && moneyFlow.includes('if (canRunFullReconciliation) try') && moneyFlow.includes('Full reconciliation နှင့် အလိုအလျောက် Discrepancy Case သိမ်းဆည်းမှုကို ပိတ်ထားသည်။')])
checks.push(['Money Flow automatic discrepancy persistence remains behind the permission-gated loader', moneyFlow.includes("supabase.rpc('rpc_create_discrepancy_case'") && moneyFlow.includes('if (!pageAccess.ready || !pageAccess.allowed) { setLoading(false); return }')])
checks.push(['Money Flow reconciliation RPC retains its backend money_flow permission guard', moneyFlowGuardMigration.includes("fn_assert_manual_permission(array['money_flow']::text[])")])
checks.push(['bank reconciliation RPC retains its backend bank_accounts permission guard', bankReconciliationMigration.includes("fn_assert_manual_permission(ARRAY['bank_accounts']::text[])")])


const requestGuard = read('src/lib/use-page-permission.ts')
checks.push(['shared request guard invalidates stale async page reads', requestGuard.includes('usePageRequestGuard') && requestGuard.includes('sequence.current === requestId') && requestGuard.includes('return { begin, isCurrent, invalidate }')])
for (const [name, , path] of pages.filter(([name]) => ['ar', 'ap', 'bank_accounts', 'expenses'].includes(name))) {
  const source = read(path)
  checks.push([name + ' loader generation-checks async results before state commit', source.includes('requestGuard.begin()') && source.includes('requestGuard.isCurrent(requestId)')])
  checks.push([name + ' permission loss invalidates pending requests and clears private data', source.includes('requestGuard.invalidate()') && source.includes('setLoading(false)')])
  if (name === 'ar') checks.push(['AR pagination also checks current permission and request generation', source.includes('const loadMoreRows') && source.includes('!pageAccess.ready || !pageAccess.allowed || !hasMoreRows') && source.includes('requestGuard.isCurrent(requestId)')])
  if (name === 'ar') checks.push(['AR full refresh clears stale pagination loading state when superseding load-more', source.includes('const fetchAll') && source.includes('setLoadingMore(false)') && source.indexOf('setLoadingMore(false)') < source.indexOf('const loadMoreRows')])
  if (name === 'bank_accounts' || name === 'expenses') checks.push([name + ' revalidates active company immediately before state commit', source.includes('const confirmedCompanyId = await getCompanyId()') && source.includes('confirmedCompanyId !== companyId') || source.includes('confirmedCompanyId !== cid')])
}
checks.push(['Money Flow skips AR/AP/Expense/Return reads without the matching module permission', moneyFlow.includes("hasSourcePermission('ar') ? supabase.from('ar_payments')") && moneyFlow.includes("hasSourcePermission('ap') ? supabase.from('ap_payments')") && moneyFlow.includes("hasSourcePermission('expenses') ? supabase.from('expenses')") && moneyFlow.includes("hasSourcePermission('sales_return') ? supabase.from('sales_returns')")])
checks.push(['Money Flow clears all cached financial snapshots when permission is unavailable', moneyFlow.includes('setOpeningBalances({})') && moneyFlow.includes('setAuditIssues([])') && moneyFlow.includes('setIntegritySummary(null)') && moneyFlow.includes('setSelectedCaseId(null)') && moneyFlow.includes('setLedgerDetails([])')])


const salesReturn = read('src/app/sales-return/page.tsx')
checks.push(['Sales Return page resolves the exact sales_return permission', salesReturn.includes("usePagePermission('sales_return')")])
checks.push(['Sales Return list loader fails closed before company and RPC reads', salesReturn.includes('if (!pageAccess.ready || !pageAccess.allowed) { setLoading(false); return }')])
checks.push(['Sales Return direct URL renders a permission-denied state', salesReturn.includes('ဤစာမျက်နှာကို ကြည့်ရှုရန် သက်ဆိုင်ရာ Permission မရှိပါ။')])
checks.push(['Sales Return permission loss invalidates list and lookup requests', salesReturn.includes('fetchRequestRef.current += 1') && salesReturn.includes('customerLookupRequestRef.current += 1') && salesReturn.includes('bankLookupRequestRef.current += 1') && salesReturn.includes('txnRequestRef.current += 1')])
checks.push(['Sales Return permission loss clears private rows, lookups, and open form state', salesReturn.includes('setReturns([]); setTotalCount(0); setCustomers([]); setBanks([])') && salesReturn.includes('setModal(null); setTxnResult(null); setRequestKey(null)')])
checks.push(['Sales Return customer and bank lookups require resolved permission and active modal', salesReturn.includes('!pageAccess.ready || !pageAccess.allowed || !modalOpen')])
checks.push(['Sales Return transaction lookup and write action fail closed without permission', salesReturn.includes('if (!pageAccess.ready || !pageAccess.allowed || !txnSearch.trim()') && salesReturn.includes('if (!pageAccess.ready || !pageAccess.allowed || !modal || saving) return')])
checks.push(['Sales Return stale voucher lookup cannot update state after permission loss', salesReturn.includes('const requestId = ++txnRequestRef.current') && salesReturn.includes('requestId !== txnRequestRef.current || !pageAccess.ready || !pageAccess.allowed')])
checks.push(['Sales Return stale voucher lookup errors cannot update state after permission loss', salesReturn.includes('requestId === txnRequestRef.current && pageAccess.ready && pageAccess.allowed')])
checks.push(['Sales Return stale voucher lookup cannot reset loading state after permission loss', salesReturn.includes('if (requestId === txnRequestRef.current && pageAccess.ready && pageAccess.allowed) {\n        setTxnLoading(false)') && salesReturn.includes('setBankLookupLoading(false); setTxnLoading(false)')])

let failed = false
for (const [name, ok] of checks) {
  console.log((ok ? 'PASS ' : 'FAIL ') + name)
  if (!ok) failed = true
}
assert.equal(failed, false, 'Finance page permission contract failed')
console.log('Finance page permission contract passed (' + checks.length + ' checks).')
