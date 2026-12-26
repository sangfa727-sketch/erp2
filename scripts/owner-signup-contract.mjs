import { readFileSync } from 'node:fs'

const signupPage = readFileSync('src/app/signup/page.tsx', 'utf8')
const signupRoute = readFileSync('src/app/api/signup/route.ts', 'utf8')
const signupMigration = readFileSync('supabase/migrations/20261214164830_owner_pin_signup_credentials.sql', 'utf8')
const pinChangeMigration = readFileSync('supabase/migrations/20261214164832_require_initial_owner_pin_change.sql', 'utf8')
const signupProvisioningMigration = readFileSync('supabase/migrations/20261213211917_restore_owner_signup_and_retire_recovery.sql', 'utf8')
const staffLoginRoute = readFileSync('src/app/api/staff-login/route.ts', 'utf8')
const settingsPage = readFileSync('src/app/settings/page.tsx', 'utf8')

const checks = [
  ['signup requires an Owner username', /ownerUsername\.trim\(\)\.toLowerCase\(\)/.test(signupPage) && /ownerUsername: normalizedOwnerUsername/.test(signupPage)],
  ['signup page validates email format before sending', /isValidSignupEmail\(normalizedEmail\)/.test(signupPage)],
  ['signup page requires a non-empty company name with minimum length', /normalizedCompanyName\.length < 2/.test(signupPage)],
  ['signup email input provides email keyboard and autocomplete', /inputMode="email"/.test(signupPage) && /autoComplete="email"/.test(signupPage)],
  ['signup page only shows success after complete provisioning response', /result\.success !== true \|\| !result\.company_id \|\| !result\.user_id/.test(signupPage)],
  ['API validates email local part and domain labels', /function isValidEmail/.test(signupRoute) && /domain\.split\('\.'\)/.test(signupRoute)],
  ['API rejects malformed email domains', /labels\.length < 2/.test(signupRoute) && /labels\[labels\.length - 1\]\.length >= 2/.test(signupRoute)],
  ['API requires a company name of at least two characters', /companyName\.length < 2/.test(signupRoute)],
  ['API bounds password length', /password\.length > 128/.test(signupRoute)],
  ['signup validates request Origin', /req\.headers\.get\('origin'\)/.test(signupRoute)],
  ['signup bounds the request body before JSON parsing', /readBoundedRequestBody\(req,\s*4096\)/.test(signupRoute)],
  ['signup is protected by persistent database rate limiting', /rpc\('rpc_staff_login_rate_limit'/.test(signupRoute)],
  ['signup trusts client IP only behind an explicitly trusted proxy', /process\.env\.VERCEL === '1' \|\| process\.env\.ERP2_TRUSTED_PROXY_HEADERS === 'true'/.test(signupRoute) && /req\.headers\.get\('x-real-ip'\)/.test(signupRoute) && !/x-forwarded-for/.test(signupRoute) && /return isIP\(candidate\) \? candidate : null/.test(signupRoute)],
  ['production signup fails closed without a verified proxy IP', /process\.env\.NODE_ENV === 'production' && !ip/.test(signupRoute) && /refusing public signup/.test(signupRoute)],
  ['signup does not enumerate the entire Auth user list', !/auth\.admin\.listUsers\(/.test(signupRoute)],
  ['API signup uses a trusted app-metadata marker', /app_metadata:\s*\{\s*erp2_signup_flow:\s*'api'\s*\}/.test(signupRoute)],
  ['API signup atomically provisions Company and Owner through RPC', /rpc\('fn_signup_create_company'/.test(signupRoute) && /p_owner_username: ownerUsername/.test(signupRoute)],
  ['Owner signup stores company-scoped username and bcrypt PIN hash', /p_owner_username text/.test(signupMigration) && /username, role, role_id/.test(signupMigration) && /crypt\('0000', extensions\.gen_salt\('bf'\)\)/.test(signupMigration)],
  ['first Owner credential migration creates and sets the mandatory PIN gate atomically', /add column if not exists pin_change_required boolean not null default false/i.test(signupMigration) && /pin_change_required\s*\n\s*\)/i.test(signupMigration) && /true, false, true\s*\n\s*\);/i.test(signupMigration)],
  ['new Owner signup sets mandatory first-PIN-change flag while preserving existing-account default', /pin_change_required boolean not null default false/i.test(pinChangeMigration) && /pin_change_required\s*\n\s*\)/i.test(pinChangeMigration) && /true\s*\n\s*\);/i.test(pinChangeMigration)],
  ['Owner can use the existing Staff PIN login flow', /Owner, Admin, and Staff share the company-email \+ username \+ PIN flow/.test(staffLoginRoute) && !/Owner အကောင့်သည် Company Email နှင့် Password/.test(staffLoginRoute)],
  ['Owner login receives full permission marker', /normalizedRole === 'owner'\s*\? \['all'\]/.test(staffLoginRoute)],
  ['Staff management requires and edits Owner username', /const requiresUsername = true/.test(settingsPage) && /Login ဝင်ရန် Username \*/.test(settingsPage) && /Owner PIN Login/.test(settingsPage)],
  ['Staff Management loads company and global role templates', settingsPage.includes(".or(`company_id.is.null,company_id.eq.${cid}`)")],
  ['Global role templates are read-only in Role Management', settingsPage.includes('r.company_id === company?.id') && settingsPage.includes('Global Template · Read-only')],
  ['future Auth trigger skips API-provisioned identities', signupProvisioningMigration.includes("new.raw_app_meta_data->>'erp2_signup_flow'")],
  ['signup route does not create a new company profile as Admin', !/role:\s*'Admin'/.test(signupRoute)],
]

const failed = checks.filter(([, ok]) => !ok)
for (const [name, ok] of checks) process.stdout.write(`${ok ? 'PASS' : 'FAIL'} ${name}\n`)
if (failed.length) process.exit(1)
