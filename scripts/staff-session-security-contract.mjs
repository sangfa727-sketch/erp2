import assert from 'node:assert/strict'
import { existsSync, readFileSync } from 'node:fs'

const login = readFileSync('src/app/api/staff-login/route.ts', 'utf8')
const session = readFileSync('src/app/api/staff-login/session/route.ts', 'utf8')
const browserClient = readFileSync('src/lib/supabase.ts', 'utf8')
const pinMigration = readFileSync(
  'supabase/migrations/20261221000000_upgrade_legacy_staff_pin_hash_after_login.sql',
  'utf8',
)

assert.match(login, /process\.env\.VERCEL === '1' \|\| process\.env\.ERP2_TRUSTED_PROXY_HEADERS === 'true'/,
  'IP forwarding headers must be trusted only behind Vercel or an explicitly configured reverse proxy')
assert.match(login, /isIP\(candidate\)/,
  'Trusted proxy IP must be validated as an IP address')
assert.doesNotMatch(login, /x-forwarded-for/,
  'Do not trust a caller-controlled forwarded-for chain')
assert.match(login, /staff-company-lookup-email:/,
  'Company lookup must have a durable identity-based rate-limit key')
assert.match(login, /const rateKeys = \[identityKey\]/,
  'Staff login must always rate-limit the company+username identity')
assert.match(login, /rpc_reset_staff_login_rate_limit', \{ p_keys: \[identityKey\] \}/,
  'Successful login may reset only its own identity counter')
assert.doesNotMatch(login, /rpc_reset_staff_login_rate_limit', \{ p_keys: rateKeys \}/,
  'Successful login must not clear the shared IP counter for other users')
assert.match(login, /p_company_id: verified\.company_id/,
  'PIN hash upgrade must remain bound to the company returned by credential verification')
assert.match(pinMigration, /p\.company_id = p_company_id/,
  'PIN hash upgrade must verify the exact company as well as profile identity')
assert.match(login, /rpc_upgrade_staff_pin_hash/,
  'Successful staff login must upgrade legacy plaintext PINs')
assert.ok(
  login.indexOf('rpc_upgrade_staff_pin_hash') < login.indexOf(".from('profiles')"),
  'PIN hash upgrade must occur before session issuance and profile response',
)

assert.match(session, /verifyOtp\(/,
  'Session cookie must be issued only after server-side one-time token verification')
assert.match(session, /response\.cookies\.set/,
  'Supabase Auth cookies must be written by the server response')
assert.doesNotMatch(session, /company_id/,
  'Session endpoint must not accept or select a company from browser input')

assert.doesNotMatch(browserClient, /staff_session|set_staff_company/,
  'Browser localStorage or a client-selected company must not establish tenant context')
assert.equal(existsSync('src/app/api/rate-limit/route.ts'), false,
  'The obsolete process-local rate-limit endpoint must be removed')

assert.match(pinMigration, /for update/i,
  'Legacy PIN upgrade must lock the profile row')
assert.match(pinMigration, /extensions\.crypt\(p_pin, extensions\.gen_salt\('bf'\)\)/,
  'Legacy PIN upgrade must use bcrypt')
assert.match(pinMigration, /grant execute[\s\S]*to service_role/i,
  'PIN hash upgrade must be service-role only')
assert.match(pinMigration, /revoke all[\s\S]*from public, anon, authenticated/i,
  'PIN hash upgrade must revoke browser and public execution')

console.log('Staff session security source contract: PASS')
