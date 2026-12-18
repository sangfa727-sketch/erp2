import { readFileSync } from 'node:fs'

const migration = readFileSync('supabase/migrations/20261218220000_sales_accounting_period_guard.sql', 'utf8')
const runtime = readFileSync('supabase/tests/sales_period_lock_runtime.sql', 'utf8')

const checks = [
  ['migration preflights source tables and both accounting-date helpers',
    migration.includes("to_regclass('public.transactions')") &&
    migration.includes("to_regclass('public.sales_returns')") &&
    migration.includes("to_regprocedure('public.fn_company_accounting_date(uuid,timestamptz)')") &&
    migration.includes("to_regprocedure('public.fn_assert_accounting_period_open_date(uuid,date)')") &&
    migration.includes("to_regprocedure('public.rpc_post_pos_sale_from_draft(uuid,text,jsonb)')") &&
    migration.includes("to_regprocedure('public.rpc_post_pos_sale_from_draft_v2(uuid,text,jsonb)')") &&
    migration.includes("to_regprocedure('public.rpc_reverse_pos_sale(uuid,uuid,text)')") &&
    migration.includes("to_regprocedure('public.rpc_record_sales_return_v2(text,uuid,uuid,jsonb,numeric,text,uuid,text)')")],
  ['POS posted insert and draft-to-posted transition use transaction business instant',
    migration.includes("IF TG_OP = 'INSERT'") &&
    migration.includes('NOT coalesce(OLD.is_posted,false) AND coalesce(NEW.is_posted,false)') &&
    migration.includes('fn_company_accounting_date(NEW.company_id, NEW.created_at)')],
  ['POS reversal uses current company-local accounting date',
    migration.includes('NOT coalesce(OLD.is_reversed,false) AND coalesce(NEW.is_reversed,false)') &&
    migration.includes('fn_company_accounting_date(NEW.company_id, NULL)')],
  ['Sales Return uses its own return instant and tenant company',
    migration.includes('coalesce(NEW.return_date, NEW.created_at)') &&
    migration.includes('fn_assert_accounting_period_open_date(NEW.company_id, v_effective_date)')],
  ['trigger functions are SECURITY DEFINER with hardened search_path and API execute revoked',
    (migration.match(/SECURITY DEFINER/g) || []).length === 2 &&
    (migration.match(/SET search_path = pg_catalog, public, pg_temp/g) || []).length === 2 &&
    migration.includes('FROM PUBLIC, anon, authenticated, service_role')],
  ['guards attach to insert, posting/reversal updates and Sales Return inserts',
    migration.includes('BEFORE INSERT ON public.transactions') &&
    migration.includes('BEFORE UPDATE OF is_posted, is_reversed') &&
    migration.includes('BEFORE INSERT OR UPDATE OF is_voided ON public.sales_returns')],
  ['runtime covers locked posting, direct insert, reversal, returns, timezone and tenant isolation',
    runtime.includes('Locked-period POS posting unexpectedly succeeded') &&
    runtime.includes('Locked-period posted transaction insert unexpectedly succeeded') &&
    runtime.includes('Locked-period POS reversal unexpectedly succeeded') &&
    runtime.includes('Locked-period Sales Return unexpectedly succeeded') &&
    runtime.includes('Locked-period Sales Return void unexpectedly succeeded') &&
    runtime.includes('Rejected Sales Return void did not roll back earlier stock mutation') &&
    runtime.includes('Rejected Sales Return did not roll back earlier stock mutation') &&
    runtime.includes('Rejected POS reversal did not roll back earlier stock mutation') &&
    runtime.includes('2027-01-01 01:00:00+00') &&
    runtime.includes('2027-01-01 10:00:00+00') &&
    runtime.includes('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb')],
  ['runtime verifies API function ACLs and existing sequence trigger remains',
    runtime.includes('fn_guard_sales_transaction_period()') &&
    runtime.includes('fn_guard_sales_return_period()') &&
    runtime.includes('trg_seq_sales') &&
    runtime.includes('PUBLIC execute privilege unexpectedly exists')],
]
for (const [name, ok] of checks) process.stdout.write(`${ok ? 'PASS' : 'FAIL'} ${name}\n`)
if (checks.some(([, ok]) => !ok)) process.exit(1)
