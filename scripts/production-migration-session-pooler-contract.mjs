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
if (!workflow.includes('default: "20261219030000"')) throw new Error('The expected pending list must include the reviewed Damaged Stock accounting-period migration.');
if (!workflow.includes('successful("Ledger insert guard PostgreSQL 17")')) throw new Error('Production preflight must require the Ledger insert and reversal integrity PostgreSQL 17 check to be green.');
if (!ledgerWorkflow.includes('  push:\n    branches: [main]\n')) throw new Error('Ledger guard PostgreSQL 17 must run on every main revision so preflight can verify the exact migration SHA.');
if (!workflow.includes('successful("API role privilege hardening PostgreSQL 17")')) throw new Error('Production preflight must require the API role privilege hardening PostgreSQL 17 check to be green.');
if (!workflow.includes('successful("COA seed PostgreSQL 17")')) throw new Error('Production preflight must require the COA seed PostgreSQL 17 check to be green.');
if (!workflow.includes('successful("Opening stock PostgreSQL 17 runtime")')) throw new Error('Production preflight must require the opening stock PostgreSQL 17 runtime to be green.');
if (!workflow.includes('successful("Expense accounting-period PostgreSQL 17")')) throw new Error('Production preflight must require the Expense accounting-period PostgreSQL 17 runtime to be green.');
if (!workflow.includes('successful("Damaged Stock accounting-period PostgreSQL 17")')) throw new Error('Production preflight must require the Damaged Stock accounting-period PostgreSQL 17 runtime to be green.');
process.stdout.write('Production migration workflow Session Pooler contract passed.\n');
