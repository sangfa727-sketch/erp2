import { readFileSync } from 'node:fs';

const workflow = readFileSync('.github/workflows/supabase-production-migrate.yml', 'utf8');
const ledgerWorkflow = readFileSync('.github/workflows/ledger-insert-guard-postgres17.yml', 'utf8');
const count = (value) => workflow.split(value).length - 1;

if (count('SUPABASE_DB_URL: ${{ secrets.SUPABASE_DB_URL }}') !== 2) throw new Error('Both jobs must receive SUPABASE_DB_URL from GitHub Actions secrets.');
if (count('SUPABASE_ACCESS_TOKEN: ${{ secrets.SUPABASE_ACCESS_TOKEN }}') !== 2) throw new Error('Both jobs must retain the Supabase Management API access token.');
if (count('SUPABASE_DB_PASSWORD: ${{ secrets.SUPABASE_DB_PASSWORD }}') !== 2) throw new Error('Both jobs must retain the database password for the Supabase project-link step.');
if (count('supabase migration list --remote="$SUPABASE_DB_URL"') !== 3) throw new Error('All migration-history reads must use the explicit Session Pooler URL.');
if (count('supabase db push --dry-run --remote="$SUPABASE_DB_URL"') !== 2) throw new Error('Both migration dry-runs must use the explicit Session Pooler URL.');
if (count('supabase db push --remote="$SUPABASE_DB_URL" --yes') !== 1) throw new Error('The apply command must use the explicit Session Pooler URL and confirmation flag.');
if (workflow.includes('echo "$SUPABASE_DB_URL"')) throw new Error('Do not print the database connection URL.');
if (count('[[ "$SUPABASE_DB_URL" =~ ^postgres(ql)?://[^[:space:]]+:5432/postgres$ ]]') !== 2) throw new Error('Both jobs must validate a PostgreSQL Session Pooler URI on port 5432.');
if (!workflow.includes('- PREFLIGHT')) throw new Error('The workflow must expose a separate PREFLIGHT-only mode.');
if (!workflow.includes("if: github.ref == 'refs/heads/main' && (inputs.confirm_production == 'PREFLIGHT' || inputs.confirm_production == 'APPLY')")) throw new Error('Preflight must run for PREFLIGHT and APPLY selections.');
if (!workflow.includes("if: github.ref == 'refs/heads/main' && inputs.confirm_production == 'APPLY'")) throw new Error('The apply job must run only after an explicit APPLY selection.');
if (!workflow.includes('  apply:\n    needs: preflight')) throw new Error('Apply must remain dependent on successful preflight.');
if (!workflow.includes('default: "auto"')) throw new Error('PREFLIGHT must auto-discover the current local-only migration set by default.');
if (!workflow.includes('expected_pending_migrations:') || !workflow.includes('required: true')) throw new Error('The expected-pending input must remain explicit and required.');
if (!workflow.includes('APPLY is restricted to the explicitly approved contact-creation migration 20261223100000')) throw new Error('APPLY must fail closed unless only the explicitly approved contact-creation migration is selected.');
if (!ledgerWorkflow.includes('  push:\n    branches: [main]\n')) throw new Error('Ledger guard PostgreSQL 17 must run on every main revision so preflight can verify the exact migration SHA.');
if (!workflow.includes('def successful($runs; $sha; $name)')) throw new Error('Production preflight must validate the latest exact-SHA attempt for every required check.');
const requiredChecks = [
  'build',
  'POS total mismatch forward-migration contract',
  'Product stock insert ACL regression contract',
  'GRN forward-migration regression contract',
  'Shipment and Expense PostgreSQL 17 runtime',
  'API role privilege hardening PostgreSQL 17',
  'Ledger insert guard PostgreSQL 17',
  'COA seed PostgreSQL 17',
  'Opening stock PostgreSQL 17 runtime',
  'AR payment accounting-period PostgreSQL 17',
  'AP payment accounting-period PostgreSQL 17',
  'Expense accounting-period PostgreSQL 17',
  'Damaged Stock accounting-period PostgreSQL 17',
  'Sales accounting-period PostgreSQL 17',
  'Shipment accounting-period PostgreSQL 17',
  'Purchase to GRN PostgreSQL 17 runtime',
  'Staff PIN hash upgrade PostgreSQL 17 runtime',
  'Company A/B tenant isolation PostgreSQL 17 runtime',
  'Voice parse route security contract',
  'AI POS route security contract',
];
for (const name of requiredChecks) {
  if (!workflow.includes('"'+name+'"')) throw new Error('Production preflight is missing required exact-main CI check: '+name);
}
process.stdout.write('Production migration workflow Session Pooler contract passed.\n');
