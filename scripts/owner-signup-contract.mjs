import { readFileSync } from 'node:fs'

const signupRoute = readFileSync('src/app/api/signup/route.ts', 'utf8')

const checks = [
  ['new company signup profile is assigned the Owner system role', /role:\s*'Owner'/.test(signupRoute)],
  ['new company owner display name is not mislabeled as Admin', /full_name:\s*companyName\.trim\(\)\s*\+\s*' Owner'/.test(signupRoute)],
  ['signup route does not create a new company profile as Admin', !/role:\s*'Admin'/.test(signupRoute)],
]

const failed = checks.filter(([, ok]) => !ok)
for (const [name, ok] of checks) process.stdout.write(`${ok ? 'PASS' : 'FAIL'} ${name}\n`)
if (failed.length) process.exit(1)
