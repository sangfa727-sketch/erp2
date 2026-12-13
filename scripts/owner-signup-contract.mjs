import { readFileSync } from 'node:fs'

const signupRoute = readFileSync('src/app/api/signup/route.ts', 'utf8')
const signupMigration = readFileSync('supabase/migrations/20261213150000_restore_owner_signup_and_retire_recovery.sql', 'utf8')

const checks = [
  ['new company signup profile is assigned the Owner system role', /role:\s*'Owner'/.test(signupRoute)],
  ['new company owner display name is not mislabeled as Admin', /full_name:\s*companyName\s*\+\s*' Owner'/.test(signupRoute)],
  ['Owner receives the full system permission marker', /permissions:\s*\['all'\]/.test(signupRoute)],
  ['Owner signup never assigns a shared/default PIN', /login_pin:\s*null/.test(signupRoute)],
  ['signup validates request Origin', /req\.headers\.get\('origin'\)/.test(signupRoute)],
  ['signup bounds the request body before JSON parsing', /readBoundedRequestBody\(req,\s*4096\)/.test(signupRoute)],
  ['signup is protected by persistent database rate limiting', /rpc\('rpc_staff_login_rate_limit'/.test(signupRoute)],
  ['signup does not enumerate the entire Auth user list', !/auth\.admin\.listUsers\(/.test(signupRoute)],
  ['API signup uses a trusted app-metadata marker', /app_metadata:\s*\{\s*erp2_signup_flow:\s*'api'\s*\}/.test(signupRoute)],
  ['future Auth trigger skips API-provisioned identities', /new\.raw_app_meta_data->>'erp2_signup_flow'/.test(signupMigration)],
  ['signup route does not create a new company profile as Admin', !/role:\s*'Admin'/.test(signupRoute)],
]

const failed = checks.filter(([, ok]) => !ok)
for (const [name, ok] of checks) process.stdout.write(`${ok ? 'PASS' : 'FAIL'} ${name}\n`)
if (failed.length) process.exit(1)
