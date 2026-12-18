import { readFileSync } from 'node:fs'

const migration = readFileSync('supabase/migrations/20261219010000_ap_payment_accounting_period_guard.sql', 'utf8')
const source = readFileSync('supabase/migrations/20261216162900_secure_ap_ledger_reconciliation.sql', 'utf8')
const runtime = readFileSync('supabase/tests/ap_payment_period_runtime.sql', 'utf8')

const fnStart = migration.indexOf('CREATE OR REPLACE FUNCTION public.rpc_record_ap_payment_v2(')
const fnEnd = migration.indexOf('$function$;', fnStart)
const paymentRpc = migration.slice(fnStart, fnEnd)
const sourceStart = source.indexOf('CREATE OR REPLACE FUNCTION public.rpc_record_ap_payment_v2(')
const sourceEnd = source.indexOf('$function$;', sourceStart)
const sourceRpc = source.slice(sourceStart, sourceEnd)

const checks = [
  ['migration preflights AP table, company-local date helper, period helper and canonical RPC',
    migration.includes("to_regclass('public.ap_payments')") &&
    migration.includes("to_regprocedure('public.fn_company_accounting_date(uuid,timestamptz)')") &&
    migration.includes("to_regprocedure('public.fn_assert_accounting_period_open_date(uuid,date)')") &&
    migration.includes("to_regprocedure('public.rpc_record_ap_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text)')")],
  ['omitted AP payment date uses company-local accounting date',
    paymentRpc.includes('v_date date := coalesce(p_payment_date, public.fn_company_accounting_date(v_company_id, NULL));')],
  ['legacy idempotency request hash remains byte-for-byte compatible',
    paymentRpc.includes("'payment_date', coalesce(p_payment_date,current_date)")],
  ['exact idempotent replay returns before period assertion',
    paymentRpc.indexOf('IF FOUND THEN') < paymentRpc.indexOf('fn_assert_accounting_period_open_date(v_company_id, v_date)') &&
    paymentRpc.includes('idempotent_replay', paymentRpc.indexOf('IF FOUND THEN'))],
  ['new AP payment is period-guarded before Purchase/Supplier/Bank/source/ledger mutations',
    paymentRpc.includes('PERFORM public.fn_assert_accounting_period_open_date(v_company_id, v_date)') &&
    paymentRpc.indexOf('fn_assert_accounting_period_open_date(v_company_id, v_date)') < paymentRpc.indexOf('FOR UPDATE') &&
    paymentRpc.indexOf('fn_assert_accounting_period_open_date(v_company_id, v_date)') < paymentRpc.indexOf('INSERT INTO public.ap_payments')],
  ['Purchase -> Supplier -> Bank lock order is preserved',
    paymentRpc.indexOf('FROM public.purchases') < paymentRpc.indexOf('FROM public.contacts') &&
    paymentRpc.indexOf('FROM public.contacts') < paymentRpc.indexOf('FROM public.bank_accounts')],
  ['canonical AP payment integrity checks and balanced ledger posting remain present',
    paymentRpc.includes('Purchase AP payment ledger does not reconcile') &&
    paymentRpc.includes('Purchase has no verified receipt ledger') &&
    paymentRpc.includes('Payment exceeds verified purchase AP balance') &&
    paymentRpc.includes("VALUES\n    (v_company_id,'2100',p_amount,0") &&
    paymentRpc.includes("(v_company_id,'1001',0,p_amount")],
  ['trigger is SECURITY DEFINER with hardened search_path and no API execute grants',
    migration.includes('CREATE OR REPLACE FUNCTION public.fn_guard_ap_payment_period()') &&
    migration.includes('SECURITY DEFINER') &&
    migration.includes('SET search_path = pg_catalog, public, pg_temp') &&
    migration.includes('FROM PUBLIC, anon, authenticated, service_role')],
  ['trigger covers insert/date updates, blocks company reassignment and handles NULL date',
    migration.includes('BEFORE INSERT OR UPDATE OF company_id, payment_date ON public.ap_payments') &&
    migration.includes('coalesce(NEW.payment_date, public.fn_company_accounting_date(NEW.company_id, NULL))') &&
    migration.includes('NEW.company_id IS DISTINCT FROM OLD.company_id') &&
    runtime.includes('NULL-date AP payment bypassed') &&
    runtime.includes('date update into a locked period unexpectedly succeeded') &&
    runtime.includes('company reassignment unexpectedly succeeded')],
  ['runtime covers locked-period rejection, rollback, tenant isolation, unlock and ACL preservation',
    runtime.includes('Locked-period AP payment unexpectedly succeeded') &&
    runtime.includes('Rejected AP payment inserted a source row') &&
    runtime.includes('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb') &&
    runtime.includes('AP payment trigger function is directly executable') &&
    runtime.includes('Existing AP payment RPC ACL changed')],
  ['source RPC retains idempotency, purchase reconciliation, balance checks and mutation sequence',
    sourceRpc.includes("hashtextextended(v_company_id::text || ':ap:' || p_idempotency_key, 0)") &&
    paymentRpc.includes("hashtextextended(v_company_id::text || ':ap:' || p_idempotency_key, 0)") &&
    sourceRpc.includes('Purchase has no verified receipt ledger') &&
    sourceRpc.includes('Purchase AP payment ledger does not reconcile') &&
    sourceRpc.includes('Unallocated supplier-level AP payments must be reconciled') &&
    sourceRpc.includes('Payment exceeds supplier balance') &&
    sourceRpc.includes('update contacts set current_balance=coalesce(current_balance,0)-p_amount')],
]

for (const [name, ok] of checks) process.stdout.write(`${ok ? 'PASS' : 'FAIL'} ${name}\\n`)
if (checks.some(([, ok]) => !ok)) process.exit(1)
