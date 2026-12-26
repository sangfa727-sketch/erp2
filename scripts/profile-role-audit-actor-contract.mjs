import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const migration = readFileSync('supabase/migrations/20261227060000_fix_profile_audit_actor_profile_fk.sql', 'utf8')
const fixture = readFileSync('supabase/tests/profile_role_audit_actor_fixture.sql', 'utf8')
const runtime = readFileSync('supabase/tests/profile_role_audit_actor_runtime.sql', 'utf8')

assert.match(migration, /security definer/i)
assert.match(migration, /set search_path = pg_catalog, public, pg_temp/i)
assert.match(migration, /p\.auth_user_id = v_actor_auth_user_id::text/)
assert.match(migration, /p\.company_id = new\.company_id/)
assert.match(migration, /p\.is_active is true/)
assert.match(migration, /coalesce\(p\.is_deleted, false\) is false/)
assert.match(migration, /raise exception 'Profile role audit actor is not an active profile in the target company'/)
assert.match(migration, /insert into public\.audit_events\(company_id, user_id, event_name, payload_json\)/)
assert.match(migration, /v_actor_profile_id/)
assert.doesNotMatch(migration, /values\s*\(\s*new\.company_id,\s*auth\.uid\(\)/i)

assert.match(fixture, /user_id uuid references public\.profiles\(id\)/)
assert.match(runtime, /Owner staff creation did not attribute audit to Owner profile\.id/)
assert.match(runtime, /Admin role update did not attribute audit to Admin profile\.id/)
assert.match(runtime, /Cross-company actor was accepted/)
assert.match(runtime, /Inactive actor was accepted/)
assert.match(runtime, /trusted_backend/)
assert.match(runtime, /has_function_privilege\('authenticated','public\.fn_audit_profile_role_change\(\)','EXECUTE'\)/)
console.log('PASS profile role audit actor profile FK contract')
