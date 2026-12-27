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
  checks.push([
    name + ' page uses its exact module permission',
    source.includes("usePagePermission('" + permission + "')"),
  ])
  checks.push([
    name + ' loader fails closed before company/data queries',
    source.includes('if (!pageAccess.ready || !pageAccess.allowed) { setLoading(false); return }'),
  ])
  checks.push([
    name + ' refreshes data only after permission resolution',
    source.includes('if (pageAccess.ready && pageAccess.allowed)') &&
      source.includes(name === 'money-flow' ? 'void load()' : 'void fetchAll()'),
  ])
  const effects = [...source.matchAll(/useEffect\s*\(\s*\(\)\s*=>\s*\{([\s\S]*?)\}\s*,\s*\[[^\]]*\]\s*\)/g)].map(match => match[1])
  checks.push([
    name + ' every data-fetch effect checks the effective permission first',
    effects.filter(body => body.includes('fetchAll()')).every(body => body.includes('pageAccess.ready && pageAccess.allowed')) &&
      (name !== 'money-flow' || effects.filter(body => body.includes('load()')).every(body => body.includes('pageAccess.ready && pageAccess.allowed'))),
  ])
  checks.push([
    name + ' renders a permission-denied state for direct URL access',
    source.includes('ဤစာမျက်နှာကို ကြည့်ရှုရန် သက်ဆိုင်ရာ Permission မရှိပါ။'),
  ])
}

const moneyFlow = read('src/app/finance/money-flow/page.tsx')
const moneyFlowGuardMigration = read('supabase/migrations/20261213081926_20261210100000_owner_admin_permission_ceiling.sql')
const bankReconciliationMigration = read('supabase/migrations/20261221020000_bank_reconciliation_server_aggregate.sql')
checks.push(['Money Flow skips bank reconciliation RPC when bank_accounts permission is absent', moneyFlow.includes("pageAccess.permissions.includes('bank_accounts')") && moneyFlow.includes("await supabase.rpc('rpc_get_bank_reconciliation_v1')")])
checks.push(['Money Flow full reconciliation and discrepancy writes require complete source permissions', moneyFlow.includes('const canRunFullReconciliation = reconciliationPermissions.every') && moneyFlow.includes('if (canRunFullReconciliation) try') && moneyFlow.includes('Full reconciliation နှင့် အလိုအလျောက် Discrepancy Case သိမ်းဆည်းမှုကို ပိတ်ထားသည်။')])
checks.push(['Money Flow automatic discrepancy persistence remains behind the permission-gated loader', moneyFlow.includes("supabase.rpc('rpc_create_discrepancy_case'") && moneyFlow.includes('if (!pageAccess.ready || !pageAccess.allowed) { setLoading(false); return }')])
checks.push(['Money Flow reconciliation RPC retains its backend money_flow permission guard', moneyFlowGuardMigration.includes("fn_assert_manual_permission(array['money_flow']::text[])")])
checks.push(['bank reconciliation RPC retains its backend bank_accounts permission guard', bankReconciliationMigration.includes("fn_assert_manual_permission(ARRAY['bank_accounts']::text[])")])

let failed = false
for (const [name, ok] of checks) {
  console.log((ok ? 'PASS ' : 'FAIL ') + name)
  if (!ok) failed = true
}
assert.equal(failed, false, 'Finance page permission contract failed')
console.log('Finance page permission contract passed (' + checks.length + ' checks).')
