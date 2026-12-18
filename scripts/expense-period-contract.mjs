import { readFileSync } from 'node:fs'

const migration = readFileSync('supabase/migrations/20261219020000_expense_accounting_period_guard.sql', 'utf8')
const runtime = readFileSync('supabase/tests/expense_period_runtime.sql', 'utf8')
const ui = readFileSync('src/app/expenses/page.tsx', 'utf8')

const checks = [
  ['migration preflights active idempotent Expense RPC and period helpers',
    migration.includes("to_regprocedure('public.rpc_record_expense_v2(text,date,text,text,numeric,text,uuid,text,uuid)')") &&
    migration.includes("to_regprocedure('public.fn_company_accounting_date(uuid,timestamptz)')") &&
    migration.includes("to_regprocedure('public.fn_assert_accounting_period_open_date(uuid,date)')")],
  ['active RPC signature and authenticated-only ACL are preserved',
    migration.includes('p_idempotency_key text') &&
    migration.includes('GRANT EXECUTE ON FUNCTION public.rpc_record_expense_v2(text,date,text,text,numeric,text,uuid,text,uuid)') &&
    migration.includes('TO authenticated')],
  ['idempotent replay remains before period assertion and stays read-only',
    migration.indexOf('IF FOUND THEN') < migration.indexOf('PERFORM public.fn_assert_accounting_period_open_date(v_company_id, v_effective_date)') &&
    migration.includes("'idempotent_replay', true")],
  ['request hash semantics remain compatible with existing persisted requests',
    migration.includes("'expense_date', coalesce(p_expense_date, current_date)")],
  ['omitted Expense date uses company-local accounting date',
    migration.includes('v_effective_date := coalesce(') &&
    migration.includes('public.fn_company_accounting_date(v_company_id, NULL)') &&
    migration.includes('v_effective_date, coalesce(p_category')],
  ['period check precedes Bank, Expense and Ledger mutation',
    migration.indexOf('fn_assert_accounting_period_open_date(v_company_id, v_effective_date)') <
    migration.indexOf('FOR UPDATE') &&
    migration.indexOf('fn_assert_accounting_period_open_date(v_company_id, v_effective_date)') <
    migration.indexOf('INSERT INTO public.expenses')],
  ['database trigger guards insert, date/company update and delete',
    migration.includes('BEFORE INSERT OR UPDATE OR DELETE') &&
    migration.includes('Expense company cannot be changed') &&
    migration.includes('OLD.expense_date') && migration.includes('Posted Expense is immutable') && migration.includes('Posted Expense cannot be deleted')],
  ['trigger function is SECURITY DEFINER with fixed search_path and no API execution',
    migration.includes('SECURITY DEFINER') &&
    migration.includes('SET search_path = pg_catalog, public, pg_temp') &&
    migration.includes('FROM PUBLIC, anon, authenticated, service_role')],
  ['existing Expense UI posting, draft edit and delete paths remain intact',
    ui.includes("supabase.rpc('rpc_record_expense_v2'") &&
    ui.includes("supabase.from('expenses').update(payload)") &&
    ui.includes("supabase.from('expenses').delete()")],
  ['runtime covers locked insert/update/delete, tenant isolation, replay, local date and balanced ledger',
    runtime.includes('Direct Expense insert bypassed') &&
    runtime.includes('Expense moved out of its locked original period') &&
    runtime.includes('Expense delete in locked period succeeded') &&\n    runtime.includes('Posted Expense amount mutation was accepted') &&\n    runtime.includes('Posted Expense delete was accepted') &&
    runtime.includes('Exact Expense idempotent replay was not read-only') &&
    runtime.includes('Tenant B Expense incorrectly inherited Tenant A period lock') &&\n    migration.includes('to_regprocedure(\'public.rpc_record_expense_v2(date,text,text,numeric,text,uuid,text,uuid)\') IS NOT NULL') &&
    runtime.includes('Expense RPC did not post company-local date and balanced ledger atomically')],
]
for (const [name, ok] of checks) process.stdout.write(`${ok ? 'PASS' : 'FAIL'} ${name}\n`)
if (checks.some(([, ok]) => !ok)) process.exit(1)
console.log(`Expense accounting-period source contract passed (${checks.length} checks).`)
