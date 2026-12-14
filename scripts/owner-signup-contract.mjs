import { readFileSync } from 'node:fs'

const signupPage = readFileSync('src/app/signup/page.tsx', 'utf8')
const signupRoute = readFileSync('src/app/api/signup/route.ts', 'utf8')
const signupMigration = readFileSync('supabase/migrations/20261213150000_restore_owner_signup_and_retire_recovery.sql', 'utf8')

const checks = [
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
  ['signup does not enumerate the entire Auth user list', !/auth\.admin\.listUsers\(/.test(signupRoute)],
  ['API signup uses a trusted app-metadata marker', /app_metadata:\s*\{\s*erp2_signup_flow:\s*'api'\s*\}/.test(signupRoute)],
  ['API signup atomically provisions Company and Owner through RPC', /rpc\('fn_signup_create_company'/.test(signupRoute)],
  ['future Auth trigger skips API-provisioned identities', /new\.raw_app_meta_data->>'erp2_signup_flow'/.test(signupMigration)],
  ['Owner signup explicitly leaves the PIN unset', /permissions,\\s*admin_permission_template,\\s*login_pin,\\s*is_active/.test(signupMigration) && /array\\['all'\\]::text\\[\\],\\s*'custom',\\s*null,\\s*true/.test(signupMigration)],
  ['signup route does not create a new company profile as Admin', !/role:\s*'Admin'/.test(signupRoute)],
]

const failed = checks.filter(([, ok]) => !ok)
for (const [name, ok] of checks) process.stdout.write(`${ok ? 'PASS' : 'FAIL'} ${name}\\n`)
if (failed.length) process.exit(1)
