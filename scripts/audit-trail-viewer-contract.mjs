import fs from 'node:fs'
import assert from 'node:assert/strict'

const migration = fs.readFileSync('supabase/migrations/20261224100000_audit_trail_viewer.sql','utf8')
const page = fs.readFileSync('src/app/audit/page.tsx','utf8')
const proxy = fs.readFileSync('src/proxy.ts','utf8')
const sidebar = fs.readFileSync('src/components/layout/Sidebar.tsx','utf8')
const settings = fs.readFileSync('src/app/settings/page.tsx','utf8')

const checks = [
  ['RPC derives company from authenticated context', migration.includes('public.current_company_id()') && !/p_company_id/i.test(migration)],
  ['RPC enforces dedicated permission server-side', migration.includes("fn_has_manual_permission(array['audit_trail']::text[])")],
  ['RPC returns archived count separately', migration.includes("'archived_count', v_archived")],
  ['RPC marks missing legacy actor attribution honestly', migration.includes("'actor_attribution_status'") && migration.includes("'not_recorded'")],
  ['RPC returns company timezone and actor role/auth identity', migration.includes("'company_timezone', v_timezone") && migration.includes('c.accounting_timezone') && !migration.includes('c.timezone') && migration.includes("'actor_role', f.actor_role") && migration.includes("e.payload_json->>'actor_auth_user_id'")],
  ['RPC combines active and archived history', migration.includes('public.audit_events') && migration.includes('public.audit_event_archive') && migration.includes('union all')],
  ['RPC uses stable deterministic pagination', migration.includes('order by f.created_at desc, f.event_id desc') && migration.includes('limit p_limit offset p_offset')],
  ['RPC denies anon and service role', migration.includes('from public, anon, service_role') && migration.includes('to authenticated')],
  ['Direct table reads require audit permission', migration.includes('create policy audit_events_select') && migration.includes('create policy audit_event_archive_company_read') && migration.includes("fn_has_manual_permission(array['audit_trail']::text[])")],
  ['UI shows archived count and explicit missing reason', page.includes('archivedTotal') && page.includes('audit_reason_missing')],
  ['UI distinguishes missing actor attribution from system events', page.includes('Actor not captured') && page.includes('actor_attribution_status')],
  ['UI renders company timezone and related references', page.includes('timeZone: companyTimezone') && page.includes('Related references')],
  ['UI only calls the read RPC', page.includes("rpc('rpc_list_audit_trail'") && !/\.from\(['"]audit_events['"]\)\.(insert|update|delete)/.test(page)],
  ['Route permission is enforced in proxy', proxy.includes("['/audit', 'audit_trail']")],
  ['Sidebar uses dedicated permission key', sidebar.includes("href: '/audit'") && sidebar.includes("key: 'audit_trail'")],
  ['Owner can assign the dedicated permission', settings.includes("key: 'audit_trail'")],
]
for (const [name, ok] of checks) {
  console.log(`${ok ? 'PASS' : 'FAIL'} ${name}`)
  assert.ok(ok, name)
}
