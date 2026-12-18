import { readFileSync } from 'node:fs';

const migration = readFileSync('supabase/migrations/20261218180000_opening_stock_period_controls.sql', 'utf8');
const page = readFileSync('src/app/admin/products/page.tsx', 'utf8');
const workflow = readFileSync('.github/workflows/supabase-production-migrate.yml', 'utf8');
const ci = readFileSync('.github/workflows/erp2-ci.yml', 'utf8');

const checks = [
  ['opening stock has one active source per tenant product', migration.includes('opening_stock_entries_one_active_product_idx') && /ON public\.opening_stock_entries\(company_id,\s*product_id\)\s*WHERE reversed_at IS NULL/i.test(migration)],
  ['opening stock has idempotency claim', migration.includes("fn_claim_idempotency(v_company_id, 'OPENING_STOCK_POST'")],
  ['idempotency replay validates request id and exact payload', migration.includes('idempotency key was reused with a different request id') && migration.includes('idempotency key was reused with a different payload')],
  ['opening stock checks company period locks', migration.includes('fn_assert_accounting_period_open(v_company_id, p_occurred_at)')],
  ['opening stock rejects prior purchase, GRN, sales and adjustment history', migration.includes('public.purchase_items') && migration.includes('public.grn_items') && migration.includes('public.transaction_items') && migration.includes('manual_stock_adjustment')],
  ['opening stock posts inventory debit', /'1200',\s*v_total_cost,\s*0/i.test(migration)],
  ['opening stock posts opening equity credit', /'3000',\s*0,\s*v_total_cost/i.test(migration)],
  ['opening stock and audit are one RPC transaction', migration.includes("'opening_stock_posted'") && migration.includes('INSERT INTO public.ledger')],
  ['opening stock reversal has an authenticated RPC and immutable reversal metadata', migration.includes('rpc_reverse_opening_stock') && migration.includes('reversal_entry_group_id') && migration.includes('opening_stock_reversed')],
  ['opening stock reversal blocks downstream stock movement', migration.includes('cannot be reversed after downstream inventory activity') && migration.includes('ledger_reversal_claims')],
  ['migration preflight requires active Ledger insert and deferred reversal guards', migration.includes('trg_guard_ledger_insert_integrity') && migration.includes('trg_validate_ledger_reversal_group') && migration.includes('tginitdeferred')],
  ['reversal permits a corrected repost only after prior source is reversed', migration.includes('opening_stock_entries_one_active_product_idx') && migration.includes('WHERE reversed_at IS NULL')],
  ['manual product creation starts at zero and has no assumed landed cost', /coalesce\(p_base_cost,0\),NULL,0,coalesce\(p_reorder_level,5\)/i.test(migration)],
  ['legacy product creation remains server-role-only', migration.includes("auth.jwt() ->> 'role' IS DISTINCT FROM 'service_role'") && migration.includes('TO service_role;')],
  ['period lock, unlock and reversal require Settings permission', (migration.match(/fn_assert_manual_permission\(ARRAY\['settings'\]\)/g) || []).length === 3],
  ['opening source read is tenant scoped', migration.includes('company_id = public.current_company_id()')],
  ['Product UI uses manual create RPC', page.includes("rpc('rpc_create_product_manual'")],
  ['Product UI uses opening stock RPC', page.includes("rpc('rpc_post_opening_stock'")],
  ['Product UI uses safe opening stock reversal RPC', page.includes("rpc('rpc_reverse_opening_stock'") && page.includes('openReverseOpeningStock')],
  ['Product UI does not insert products directly', !page.includes("from('products').insert")],
  ['Product UI uses canonical integer categories table', page.includes("from('categories').select('id,name')") && page.includes("from('categories').insert")],
  ['Production migration preflight requires opening-stock PostgreSQL 17', workflow.includes('successful("Opening stock PostgreSQL 17 runtime")')],
  ['PostgreSQL 17 opening-stock CI job executes runtime tests', ci.includes('name: Opening stock PostgreSQL 17 runtime') && ci.includes('supabase/tests/opening_stock_runtime.sql')],
  ['Concurrent posting test uses exact manual permission context', ci.includes("set_config('test.permissions','products,inventory,grn,settings',false)")],
];

const failed = checks.filter(([, ok]) => !ok);
for (const [name, ok] of checks) process.stdout.write(`${ok ? 'PASS' : 'FAIL'} ${name}\n`);
if (failed.length) process.exit(1);
process.stdout.write('Opening stock source contract passed.\n');
