import { readFileSync } from 'node:fs';

const workflow = readFileSync('.github/workflows/supabase-production-migrate.yml', 'utf8');
const ledgerWorkflow = readFileSync('.github/workflows/ledger-insert-guard-postgres17.yml', 'utf8');
const count = (value) => workflow.split(value).length - 1;

if (count('SUPABASE_DB_URL: ${{ secrets.SUPABASE_DB_URL }}') !== 2) throw new Error('Both jobs must receive SUPABASE_DB_URL from GitHub Actions secrets.');
if (count('SUPABASE_ACCESS_TOKEN: ${{ secrets.SUPABASE_ACCESS_TOKEN }}') !== 2) throw new Error('Both jobs must retain the Supabase Management API access token.');
if (count('SUPABASE_DB_PASSWORD: ${{ secrets.SUPABASE_DB_PASSWORD }}') !== 2) throw new Error('Both jobs must retain the database password for the Supabase project-link step.');
if (count('migration list --remote="$SUPABASE_DB_URL"') !== 5) throw new Error('All migration-history reads must use the explicit Session Pooler URL.');
if (count('db push --dry-run --include-all --remote="$SUPABASE_DB_URL"') !== 2) throw new Error('Only the two isolated approved-migration workspaces may receive an out-of-order db push dry-run.');
const applyJob = workflow.slice(workflow.indexOf('  apply:\n'));
if (!applyJob.includes('supabase --workdir "$TARGETED_WORKDIR" db push --dry-run --include-all --remote="$SUPABASE_DB_URL"')) throw new Error('APPLY must dry-run only the isolated workspace containing the approved migration.');
if (applyJob.includes('db push --remote="$SUPABASE_DB_URL" --yes')) throw new Error('APPLY must never execute db push against Production.');
if (count('--include-all') !== 3) throw new Error('Only two isolated dry-runs and one isolated single-migration apply may use --include-all.');
if (!workflow.includes('supabase --workdir "$PREFLIGHT_WORKDIR" db push --dry-run --include-all --remote="$SUPABASE_DB_URL"')) throw new Error('PREFLIGHT --include-all must be confined to its isolated workspace.');
if (!applyJob.includes('supabase --workdir "$TARGETED_WORKDIR" db push --dry-run --include-all --remote="$SUPABASE_DB_URL"')) throw new Error('APPLY dry-run --include-all must be confined to its isolated workspace.');
if (!applyJob.includes('migration up --include-all --remote="$SUPABASE_DB_URL" --yes')) throw new Error('APPLY must support the single selected out-of-order migration.');
if (workflow.includes('supabase db push --dry-run --include-all --remote="$SUPABASE_DB_URL"')) throw new Error('The canonical repository workspace must never use --include-all.');
if (!applyJob.includes('migration fetch --remote="$SUPABASE_DB_URL"')) throw new Error('APPLY must fetch the complete remote-applied history into the disposable workspace first.');
if (count('migration fetch --remote="$SUPABASE_DB_URL" --yes') !== 2) throw new Error('Both isolated migration fetches must be non-interactive and confined to disposable workspaces.');
if (!applyJob.includes('[[ ! "$EXPECTED_PENDING_MIGRATIONS" =~ ^[0-9]{14}$ ]]')) throw new Error('APPLY must accept exactly one explicit 14-digit migration version.');
if (!applyJob.includes('find supabase/migrations -maxdepth 1 -type f -name "${EXPECTED_PENDING_MIGRATIONS}_*.sql" -print')) throw new Error('APPLY must resolve exactly one migration file from the approved version.');
if (!applyJob.includes('cp "$TARGET_FILE" "$TARGETED_WORKDIR/supabase/migrations/$TARGET_NAME"')) throw new Error('APPLY must copy only the resolved migration into its isolated workspace.');
if (!applyJob.includes('migration up --include-all --remote="$SUPABASE_DB_URL" --yes')) throw new Error('APPLY must use migration up --include-all against the isolated workspace, not db push.');
if (!applyJob.includes('targeted-post-apply-history.txt')) throw new Error('APPLY must verify the isolated migration history is fully reconciled after execution.');
if (workflow.includes('echo "$SUPABASE_DB_URL"')) throw new Error('Do not print the database connection URL.');
if (count('[[ "$SUPABASE_DB_URL" =~ ^postgres(ql)?://[^[:space:]]+:5432/postgres$ ]]') !== 2) throw new Error('Both jobs must validate a PostgreSQL Session Pooler URI on port 5432.');
if (!workflow.includes('- PREFLIGHT')) throw new Error('The workflow must expose a separate PREFLIGHT-only mode.');
if (!workflow.includes("if: github.ref == 'refs/heads/main' && (inputs.confirm_production == 'PREFLIGHT' || inputs.confirm_production == 'APPLY')")) throw new Error('Preflight must run for PREFLIGHT and APPLY selections.');
if (!workflow.includes("if: github.ref == 'refs/heads/main' && inputs.confirm_production == 'APPLY'")) throw new Error('The apply job must run only after an explicit APPLY selection.');
if (!workflow.includes('  apply:\n    needs: preflight')) throw new Error('Apply must remain dependent on successful preflight.');
if (!workflow.includes('default: "auto"')) throw new Error('PREFLIGHT must auto-discover the current local-only migration set by default.');
if (!workflow.includes('node scripts/verify-production-migration-history.mjs "$RUNNER_TEMP/migration-history.txt" auto')) throw new Error('PREFLIGHT must auto-discover even when the APPLY input contains a single migration version.');
if (!workflow.includes('PREFLIGHT_WORKDIR="$RUNNER_TEMP/preflight-approved-migration-workdir"')) throw new Error('PREFLIGHT must use a disposable workspace for the individually approved migration.');
if (!workflow.includes('preflight-targeted-migration-history.txt')) throw new Error('PREFLIGHT must verify the approved migration is the only pending migration in its isolated workspace.');
if (!workflow.includes('supabase --workdir "$PREFLIGHT_WORKDIR" db push --dry-run --include-all --remote="$SUPABASE_DB_URL"')) throw new Error('Targeted PREFLIGHT must dry-run only the selected out-of-order migration in its isolated workspace.');
if (!workflow.includes('TARGET_NAME="${TARGET_FILE##*/}"')) throw new Error('Targeted PREFLIGHT must derive the exact migration filename safely.');
if (!workflow.includes('expected_pending_migrations:') || !workflow.includes('required: true')) throw new Error('The expected-pending input must remain explicit and required.');
if (!workflow.includes('APPLY requires exactly one 14-digit migration version; bulk or auto apply is forbidden.')) throw new Error('APPLY must fail closed unless exactly one migration version is selected.');
if (!workflow.includes('Use auto for inventory-only PREFLIGHT')) throw new Error('The input must distinguish inventory-only PREFLIGHT from one-migration targeted PREFLIGHT/APPLY.');
if (!workflow.includes('Inventory-only PREFLIGHT complete; no individual migration was dry-run.')) throw new Error('Auto PREFLIGHT must not claim an individual migration dry-run.');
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
  'FX Conversion Snapshot PostgreSQL 17 Runtime',
  'Shipment Cost Approval PostgreSQL 17 Runtime',
  'Voice parse route security contract',
  'AI POS route security contract',
];
for (const name of requiredChecks) {
  if (!workflow.includes('"'+name+'"')) throw new Error('Production preflight is missing required exact-main CI check: '+name);
}
process.stdout.write('Production migration workflow Session Pooler contract passed.\n');
