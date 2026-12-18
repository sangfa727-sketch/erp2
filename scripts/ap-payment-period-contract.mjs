import { readFileSync } from 'node:fs'

const migration = readFileSync('supabase/migrations/20261219010000_ap_payment_accounting_period_guard.sql', 'utf8')
const source = readFileSync('supabase/migrations/20261216162900_secure_ap_ledger_reconciliation.sql', 'utf8')
const runtime = readFileSync('supabase/tests/ap_payment_period_runtime.sql', 'utf8')
const lowerMigration = migration.toLowerCase()
const lowerSource = source.toLowerCase()
const fnStart = lowerMigration.indexOf('create or replace function public.rpc_record_ap_payment_v2(')
const fnEnd = lowerMigration.indexOf('$function$;', fnStart)
const paymentRpc = lowerMigration.slice(fnStart, fnEnd)
const sourceStart = lowerSource.indexOf('create or replace function public.rpc_record_ap_payment_v2(')
const sourceEnd = lowerSource.indexOf('$function$;', sourceStart)
const sourceRpc = lowerSource.slice(sourceStart, sourceEnd)
const lowerRuntime = runtime.toLowerCase()

const normalizeRpc = (value) => value
  .replace(/--[^\n]*/g, '')
  .replace(/\s+/g, '')
  .replace(/public\./g, '')
  .replace(/::(text|uuid|date)/g, '')
const expectedRpc = normalizeRpc(sourceRpc
  .replace('v_date date := coalesce(p_payment_date,current_date);', 'v_date date;')
  .replace(/end if;\s*end if;\s*select current_balance,contact_name into v_balance,v_name/,
    'end if; end if; v_date := coalesce(p_payment_date, public.fn_company_accounting_date(v_company_id, null)); perform public.fn_assert_accounting_period_open_date(v_company_id, v_date); select current_balance,contact_name into v_balance,v_name'))
const actualRpc = normalizeRpc(paymentRpc)

const checks = [
  ['migration preflights AP table, company-local date helper, period helper and canonical RPC',
    lowerMigration.includes("to_regclass('public.ap_payments')") &&
    lowerMigration.includes("to_regprocedure('public.fn_company_accounting_date(uuid,timestamptz)')") &&
    lowerMigration.includes("to_regprocedure('public.fn_assert_accounting_period_open_date(uuid,date)')") &&
    lowerMigration.includes("to_regprocedure('public.rpc_record_ap_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text)')")],
  ['omitted AP payment date uses company-local accounting date',
    paymentRpc.includes('v_date date;') &&
    paymentRpc.includes('v_date := coalesce(p_payment_date, public.fn_company_accounting_date(v_company_id, null));') &&
    paymentRpc.indexOf('from public.purchases') < paymentRpc.indexOf('v_date := coalesce(p_payment_date, public.fn_company_accounting_date(v_company_id, null));')],
  ['legacy idempotency request hash remains byte-for-byte compatible',
    paymentRpc.includes("'payment_date', coalesce(p_payment_date,current_date)")],
  ['exact idempotent replay returns before period assertion',
    paymentRpc.indexOf('if found then') < paymentRpc.indexOf('fn_assert_accounting_period_open_date(v_company_id, v_date)') &&
    paymentRpc.includes('idempotent_replay', paymentRpc.indexOf('if found then'))],
  ['period guard follows Purchase lock and precedes Supplier/Bank locks and all source/ledger mutations',
    paymentRpc.includes('perform public.fn_assert_accounting_period_open_date(v_company_id, v_date)') &&
    paymentRpc.indexOf('fn_assert_accounting_period_open_date(v_company_id, v_date)') > paymentRpc.indexOf('from public.purchases') &&
    paymentRpc.indexOf('fn_assert_accounting_period_open_date(v_company_id, v_date)') < paymentRpc.indexOf('from public.contacts') &&
    paymentRpc.indexOf('fn_assert_accounting_period_open_date(v_company_id, v_date)') < paymentRpc.indexOf('from public.bank_accounts') &&
    paymentRpc.indexOf('fn_assert_accounting_period_open_date(v_company_id, v_date)') < paymentRpc.indexOf('insert into public.ap_payments')],
  ['company-local date helper runs only after Purchase lock and before Company period assertion',
    paymentRpc.indexOf('from public.purchases') < paymentRpc.indexOf('fn_company_accounting_date(v_company_id, null)') &&
    paymentRpc.indexOf('fn_company_accounting_date(v_company_id, null)') < paymentRpc.indexOf('fn_assert_accounting_period_open_date(v_company_id, v_date)') &&
    paymentRpc.indexOf('fn_assert_accounting_period_open_date(v_company_id, v_date)') < paymentRpc.indexOf('from public.contacts')],
  ['Purchase -> Supplier -> Bank lock order is preserved',
    paymentRpc.indexOf('from public.purchases') < paymentRpc.indexOf('from public.contacts') &&
    paymentRpc.indexOf('from public.contacts') < paymentRpc.indexOf('from public.bank_accounts')],
  ['canonical AP payment integrity checks and balanced ledger posting remain present',
    paymentRpc.includes('purchase ap payment ledger does not reconcile') &&
    paymentRpc.includes('purchase has no verified receipt ledger') &&
    paymentRpc.includes('payment exceeds verified purchase ap balance') &&
    paymentRpc.includes("values\n    (v_company_id,'2100',p_amount,0") &&
    paymentRpc.includes("(v_company_id,'1001',0,p_amount")],
  ['trigger is SECURITY DEFINER with hardened search_path and no API execute grants',
    lowerMigration.includes('create or replace function public.fn_guard_ap_payment_period()') &&
    lowerMigration.includes('security definer') &&
    lowerMigration.includes('set search_path = pg_catalog, public, pg_temp') &&
    lowerMigration.includes('from public, anon, authenticated, service_role')],
  ['trigger covers insert/date updates, blocks company reassignment and handles NULL date',
    lowerMigration.includes('before insert or update of company_id, payment_date on public.ap_payments') &&
    lowerMigration.includes('coalesce(new.payment_date, public.fn_company_accounting_date(new.company_id, null))') &&
    lowerMigration.includes('new.company_id is distinct from old.company_id') &&
    lowerMigration.includes('new.payment_date is distinct from old.payment_date') &&
    lowerMigration.includes('coalesce(old.payment_date, public.fn_company_accounting_date(old.company_id, null))') &&
    lowerRuntime.includes('null-date ap payment bypassed') &&
    lowerRuntime.includes('moved out of its locked original period') &&
    lowerRuntime.includes('date update into a locked period unexpectedly succeeded') &&
    lowerRuntime.includes('company reassignment unexpectedly succeeded')],
  ['runtime covers locked-period rejection, rollback, tenant isolation, unlock and ACL preservation',
    lowerRuntime.includes('locked-period ap payment unexpectedly succeeded') &&
    lowerRuntime.includes('rejected ap payment inserted a source row') &&
    lowerRuntime.includes('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb') &&
    lowerRuntime.includes('ap payment trigger function is directly executable') &&
    lowerRuntime.includes('existing ap payment rpc acl changed')],
  ['AP RPC is otherwise token-equivalent to the existing production function',
    expectedRpc === actualRpc],
]
for (const [name, ok] of checks) process.stdout.write(`${ok ? 'PASS' : 'FAIL'} ${name}\\n`)
if (checks.some(([, ok]) => !ok)) process.exit(1)
