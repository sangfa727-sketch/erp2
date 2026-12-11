import { readFileSync } from 'node:fs'
import assert from 'node:assert/strict'

const read = path => readFileSync(new URL(path, import.meta.url), 'utf8')
const auth = read('../src/lib/auth-profile-context.ts')
const proxy = read('../src/proxy.ts')
const dashboard = read('../src/app/dashboard/page.tsx')
const sidebar = read('../src/components/layout/Sidebar.tsx')
const settings = read('../src/app/settings/page.tsx')
const login = read('../src/app/api/staff-login/route.ts')
const migration = read('../supabase/migrations/20261210100000_owner_admin_permission_ceiling.sql')
const shared = read('../supabase/migrations/20261210110000_company_admin_permission_ceiling.sql')
const runtime = read('../supabase/tests/owner_admin_permission_ceiling_runtime.sql')
const individual = read('../supabase/migrations/20261211120000_individual_admin_permissions.sql')

assert.match(auth, /isOwner: boolean/)
assert.match(auth, /const isOwner = role === 'owner'/)
assert.match(auth, /admin_permission_ceiling/)
assert.match(auth, /individual\.filter\(permission => ceiling\.includes\(permission\)\)/)
assert.match(auth, /value !== 'all'/)
assert.match(proxy, /if \(role === 'owner'\) return response/)
assert.match(proxy, /admin_permission_ceiling/)
assert.match(proxy, /individual\.filter\(permission => ceiling\.includes\(permission\)\)/)
assert.match(proxy, /permissions\.includes\('employees'\)/)
assert.match(dashboard, /isOwner \|\| permissions\.includes\('all'\)/)
assert.match(sidebar, /isOwner \|\| permissions\.includes\('all'/)
assert.match(settings, /saveAdminCeiling/)
assert.match(settings, /actorIsOwner/)
assert.match(settings, /admin_permission_template/)
assert.match(settings, /ADMIN_PERMISSION_TEMPLATES/)
assert.match(settings, /Individual Permission/)
assert.doesNotMatch(settings, /permissions: String\(u\.role[^\n]+\? null/)
assert.match(settings, /admin_permission_ceiling: ceiling/)
assert.doesNotMatch(settings, /permissions: \['all'\]/)
assert.match(login, /Owner အကောင့်သည် Company Email နှင့် Password/)
assert.match(login, /admin_permission_ceiling/)
assert.match(login, /normalizedRole === 'admin'/)
assert.match(login, /individual\.filter\(permission => ceiling\.includes\(permission\)\)/)

for (const required of [
  'fn_has_manual_permission',
  'fn_admin_permission_ceiling_allows',
  'fn_admin_role_permission_ceiling_allows',
  'fn_guard_profile_role_changes',
  'set_staff_pin',
  'fn_guard_company_critical_settings',
]) assert.ok(migration.includes(required), 'Base RBAC migration missing: ' + required)
assert.match(migration, /new\.role,''\)\)+\s*=\s*'admin'/)
assert.match(migration, /new\.role_id is not null or new\.permissions is not null/)
assert.match(migration, /new\.login_pin := null/)
assert.match(migration, /Admins may only set the initial PIN/)
assert.match(shared, /admin_permission_ceiling text\[\]/)
assert.match(shared, /Only the company Owner can change the shared Admin permission ceiling/)
assert.match(shared, /verify_staff_pin_shared_ceiling/)
assert.match(runtime, /Staff to Admin promotion/)
assert.match(runtime, /initial PIN for a newly appointed Admin/)
assert.match(runtime, /Admin created an Owner profile/)
assert.match(individual, /profiles_admin_permission_template_check/)
assert.match(individual, /fn_guard_admin_profile_owner_only/)
assert.match(individual, /Only the company Owner can create or manage Admin accounts and permissions/)
assert.match(individual, /individual\.permission\) = lower\(ceiling\.permission/)
assert.match(individual, /verify_staff_pin_individual_admin/)
console.log('Owner/Admin individual permission ceiling contract: PASS')
