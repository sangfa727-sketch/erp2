import { readFileSync } from 'node:fs'
import assert from 'node:assert/strict'

const migration = readFileSync('supabase/migrations/20261214164834_enforce_owner_initial_pin_change.sql', 'utf8')
const proxy = readFileSync('src/proxy.ts', 'utf8')
const page = readFileSync('src/app/change-pin/page.tsx', 'utf8')
const shell = readFileSync('src/components/layout/AppShell.tsx', 'utf8')
const context = readFileSync('src/lib/auth-profile-context.ts', 'utf8')
const checks = [
  ['flagged Owner has no tenant company context', /case when coalesce\(p\.pin_change_required,false\) then null else p\.company_id end/i.test(migration)],
  ['flagged Owner has no resolved application role', /create or replace function public\.current_user_role[\s\S]*?case when coalesce\(p\.pin_change_required,false\) then null else p\.role end/i.test(migration)],
  ['PIN gate state is exposed only through self-identity RPC', /fn_is_initial_owner_pin_change_required[\s\S]*?p\.auth_user_id = auth\.uid\(\)::text/i.test(migration)],
  ['initial PIN RPC is restricted to the caller Owner profile', /p_profile_id is distinct from v_self_profile_id/i.test(migration)],
  ['temporary PIN 0000 is rejected server-side', /if p_pin = '0000' then/i.test(migration)],
  ['PIN hash and gate clear are atomic', /set login_pin = extensions\.crypt\(p_pin[\s\S]*?pin_change_required = false/i.test(migration)],
  ['purchase receiving RPC uses the gated tenant context', migration.includes('create or replace function public.rpc_receive_purchase') && migration.includes('v_my_company_id := public.current_company_id()')],
  ['same migration preserves GRN and Purchase permission checks before commit', migration.includes("fn_assert_manual_permission(array['grn'])") && migration.includes("fn_assert_manual_permission(array['purchases'])")],
  ['same migration preserves complete GRN quantity gate before commit', /received_qty\s*<\s*pi\.qty/i.test(migration) && /receive all ordered quantities through grn before finalizing this purchase/i.test(migration)],
  ['proxy fails closed if PIN gate check errors', /pinGateError[\s\S]*?status: 503/i.test(proxy)],
  ['proxy redirects flagged Owner to mandatory PIN route', proxy.includes("normalizedPath !== '/change-pin'") && proxy.includes("new URL('/change-pin'")],
  ['change PIN page reuses existing set_staff_pin RPC', /rpc\('set_staff_pin'/i.test(page)],
  ['change PIN page rejects temporary PIN', /pin === '0000'/i.test(page)],
  ['change PIN page is standalone', /'\/change-pin'/.test(shell)],
  ['workspace context is withheld while PIN change is required', /fn_is_initial_owner_pin_change_required[\s\S]*?pinChangeRequired === true/i.test(context)],
]
for (const [name, ok] of checks) {
  process.stdout.write(`${ok ? 'PASS' : 'FAIL'} ${name}\n`)
  assert.ok(ok, name)
}
