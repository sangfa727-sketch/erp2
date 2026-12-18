import { readFileSync } from 'node:fs'

const migration = readFileSync('supabase/migrations/20261218230000_ar_payment_accounting_period_guard.sql', 'utf8')
const runtime = readFileSync('supabase/tests/ar_payment_period_runtime.sql', 'utf8')

const fnStart = migration.indexOf('create or replace function public.rpc_record_ar_payment_v2(')
const fnEnd = migration.indexOf('$function$;', fnStart)
const paymentRpc = migration.slice(fnStart, fnEnd)

const checks = [
  ['migration preflights AR source, company-local date helper, period helper and canonical RPC',
    migration.includes("to_regclass('public.ar_payments')") &&
    migration.includes("to_regprocedure('public.fn_company_accounting_date(uuid,timestamptz)')") &&
    migration.includes("to_regprocedure('public.fn_assert_accounting_period_open_date(uuid,date)')") &&
    migration.includes("to_regprocedure('public.rpc_record_ar_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text)')")],
  ['omitted payment date uses company-local accounting date',
    paymentRpc.includes('v_date date := coalesce(p_payment_date, public.fn_company_accounting_date(v_company_id, NULL));')],
  ['legacy request-hash semantics remain unchanged for idempotent retry compatibility',
    paymentRpc.includes("'payment_date',coalesce(p_payment_date,current_date)")],
  ['exact idempotent replay returns before the period-lock assertion',
    paymentRpc.indexOf('if found then') < paymentRpc.indexOf('fn_assert_accounting_period_open_date(v_company_id, v_date)') &&
    paymentRpc.includes('idempotent_replay', paymentRpc.indexOf('if found then'))],
  ['new posting is period-guarded before source or ledger mutations',
    paymentRpc.includes('perform public.fn_assert_accounting_period_open_date(v_company_id, v_date)') &&
    paymentRpc.indexOf('fn_assert_accounting_period_open_date(v_company_id, v_date)') < paymentRpc.indexOf('insert into public.ar_payments')],
  ['trigger is SECURITY DEFINER, hardened and not directly executable by API roles',
    migration.includes('CREATE OR REPLACE FUNCTION public.fn_guard_ar_payment_period()') &&
    migration.includes('SECURITY DEFINER') &&
    migration.includes('SET search_path = pg_catalog, public, pg_temp') &&
    migration.includes('FROM PUBLIC, anon, authenticated, service_role')],
  ['trigger covers inserts and accounting-date/company updates; NULL dates use company-local fallback and company reassignment is blocked',
    migration.includes('BEFORE INSERT OR UPDATE OF company_id, payment_date ON public.ar_payments') &&
    migration.includes('coalesce(NEW.payment_date, public.fn_company_accounting_date(NEW.company_id, NULL))') &&
    migration.includes("NEW.company_id IS DISTINCT FROM OLD.company_id") &&
    runtime.includes('NULL-date AR payment bypassed') &&
    runtime.includes('date update into a locked period unexpectedly succeeded') &&
    runtime.includes('company reassignment unexpectedly succeeded')],
  ['runtime covers locked period rejection, tenant isolation, unlock and ACL preservation',
    runtime.includes('Locked-period AR payment unexpectedly succeeded') &&
    runtime.includes('Rejected AR payment inserted a source row') &&
    runtime.includes('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb') &&
    runtime.includes('AR payment trigger function is directly executable') &&
    runtime.includes('Existing AR payment RPC ACL changed')],
]
for (const [name, ok] of checks) process.stdout.write(`${ok ? 'PASS' : 'FAIL'} ${name}\n`)
if (checks.some(([, ok]) => !ok)) process.exit(1)
