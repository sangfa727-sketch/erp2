import { readFileSync } from 'node:fs'

const migration = readFileSync('supabase/migrations/20261220235900_purchase_currency_foundation.sql', 'utf8')
const page = readFileSync('src/app/purchases/page.tsx', 'utf8')
const grnPage = readFileSync('src/app/grn/page.tsx', 'utf8')
const runtime = readFileSync('supabase/tests/purchase_grn_runtime.sql', 'utf8')

const checks = [
  ['legacy currency remains nullable and is not backfilled', /ADD COLUMN IF NOT EXISTS purchase_currency_code text;[\s\S]*ALTER COLUMN purchase_currency_code SET DEFAULT 'MMK'/.test(migration) && !/UPDATE public\.purchases[\s\S]{0,300}purchase_currency_code\s*=\s*'MMK'/i.test(migration)],
  ['currency RPC is security definer with fixed search path', /rpc_save_purchase_draft_currency_v1[\s\S]*?LANGUAGE plpgsql SECURITY DEFINER[\s\S]*?SET search_path=pg_catalog,extensions,public,pg_temp/i.test(migration)],
  ['currency RPC derives tenant and requires Purchase permission', /current_company_id\(\)/.test(migration) && /fn_assert_manual_permission\(ARRAY\['purchases'\]\)/.test(migration)],
  ['currency assignment is audit logged', migration.includes("'purchase_currency_saved'") && runtime.includes('Purchase currency assignment audit event is missing')],
  ['only active supported currencies are accepted', /currency_master c[\s\S]*?c\.currency_code=v_currency AND c\.is_active/.test(migration)],
  ['foreign prepayments are rejected', /Foreign-currency Purchase prepayment is disabled/.test(migration)],
  ['foreign Purchase cannot create Products with transaction-currency base cost', migration.includes('Inline Product creation is disabled for foreign-currency Purchase') && runtime.includes('Foreign-currency inline Product creation contaminated functional-currency cost fields')],
  ['Purchase currency cannot change after receipt/payment activity', /Purchase currency and commercial terms are immutable after receipt, payment, shipment cost, or ledger activity/.test(migration)],
  ['direct Purchase updates enforce currency and prepayment invariants', migration.includes('CREATE TRIGGER purchase_currency_update_guard') && migration.includes('Foreign-currency Purchase cannot carry a legacy scalar prepayment')],
  ['foreign GRN posting fails closed at the database boundary', /CREATE TRIGGER purchase_currency_grn_guard[\s\S]*?fn_guard_purchase_currency_grn/.test(migration) && /Foreign-currency Purchase GRN is disabled/.test(migration)],
  ['foreign AP settlement fails closed at the database boundary', /CREATE TRIGGER purchase_currency_ap_payment_guard[\s\S]*?fn_guard_purchase_currency_ap_payment/.test(migration) && /Foreign-currency Purchase settlement is disabled/.test(migration)],
  ['foreign Purchase freight costs are blocked from scalar fields', migration.includes('CREATE TRIGGER purchase_currency_shipment_cost_guard') && migration.includes('Foreign-currency Purchase transport fee is disabled') && runtime.includes('Foreign-currency Purchase shipment cost was not blocked')],
  ['Purchase UI sends explicit transaction currency to the new RPC', page.includes("rpc_save_purchase_draft_currency_v1") && page.includes('p_currency_code:purchaseCurrencyCode')],
  ['foreign currency UI disables prepayment and GRN', page.includes("disabled={purchaseCurrencyCode!=='MMK'}") && page.includes('Foreign Currency GRN ပိတ်ထားသည်')],
  ['foreign Purchase explains Owner functional-currency prerequisite and links settings', page.includes('Company Owner က Settings → Currency Settings တွင် Functional Currency ကို တစ်ကြိမ်သတ်မှတ်ထားရပါမည်') && page.includes('href="/settings"')],
  ['functional-currency prerequisite DB error is shown as actionable guidance', /errorCode === '55000'[\\s\\S]*?functional currency must be configured/i.test(page) && page.includes('Functional Currency ကို တစ်ကြိမ်သတ်မှတ်ပေးရပါမည်')],
  ['legacy GRN page excludes unclassified and foreign Purchase rows', grnPage.includes("p.purchase_currency_code === 'MMK'") && page.includes('Legacy Currency မသတ်မှတ်ရသေး')],
  ['database blocks unclassified legacy Purchase posting', migration.includes('Legacy Purchase currency is unclassified; confirm its source currency before GRN') && migration.includes('Legacy Purchase currency is unclassified; AP settlement is blocked pending explicit review')],
  ['runtime verifies unknown legacy currency and foreign fail-closed paths', runtime.includes('Unknown legacy Purchase currency was silently classified') && runtime.includes('Foreign-currency GRN was not blocked atomically') && runtime.includes('Foreign-currency AP settlement was not blocked') && runtime.includes('Existing MMK prepayment was lost during currency reclassification')],
]

let failed = 0
for (const [label, passed] of checks) {
  console.log(`${passed ? 'PASS' : 'FAIL'} ${label}`)
  if (!passed) failed += 1
}
if (failed) process.exitCode = 1
