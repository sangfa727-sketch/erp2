import { readFileSync } from 'node:fs'

const settingsPage = readFileSync('src/app/settings/page.tsx', 'utf8')
const migration = readFileSync('supabase/migrations/20261227050000_seed_global_default_role_templates.sql', 'utf8')
const runtime = readFileSync('supabase/tests/global_default_role_templates_runtime.sql', 'utf8')

const checks = [
  ['Settings loads only global and active-company roles', settingsPage.includes(".or(`company_id.is.null,company_id.eq.${cid}`)")],
  ['global role templates are read-only', settingsPage.includes('Global Template · Read-only') && settingsPage.includes('r.company_id === company?.id')],
  ['Admin remains a reserved system role', settingsPage.includes("String(role.name || '').trim().toLowerCase() !== 'admin'") && migration.toLowerCase().includes("('admin'") === false],
  ['global Accountant, Cashier, and Stock templates are seeded idempotently', ['Accountant','Cashier','Stock'].every(name => migration.includes(`'${name}'`)) && migration.includes('where not exists')],
  ['migration never changes company-owned roles or RLS policies', !/update\s+public\.roles|delete\s+from\s+public\.roles|create\s+policy|drop\s+policy/i.test(migration)],
  ['runtime verifies existing tenant roles remain intact', runtime.includes('v_tenant_count <> 2')],
  ['runtime verifies exact shared template permissions', runtime.includes('Global Stock template permissions are incorrect') && runtime.includes('Global Accountant template permissions are incorrect')],
]

const failed = checks.filter(([, ok]) => !ok)
for (const [name, ok] of checks) process.stdout.write(`${ok ? 'PASS' : 'FAIL'} ${name}\n`)
if (failed.length) process.exit(1)
