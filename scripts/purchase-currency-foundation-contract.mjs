import { readFileSync } from 'node:fs'

const migration = readFileSync('supabase/migrations/20261220235900_purchase_currency_foundation.sql', 'utf8')
const classification = readFileSync('supabase/migrations/20261224130000_controlled_legacy_purchase_currency_classification.sql', 'utf8')
const page = readFileSync('src/app/purchases/page.tsx', 'utf8')
const grnPage = readFileSync('src/app/grn/page.tsx', 'utf8')
const runtime = readFileSync('supabase/tests/purchase_grn_runtime.sql', 'utf8')
const browserE2E = readFileSync('tests/e2e/purchase-currency-classification.spec.ts', 'utf8')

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
  ['functional-currency prerequisite DB error is shown as actionable guidance', /errorCode === '55000'[\s\S]*?functional currency must be configured/i.test(page) && page.includes('Functional Currency ကို တစ်ကြိမ်သတ်မှတ်ပေးရပါမည်')],
  ['legacy GRN page excludes unclassified and foreign Purchase rows', grnPage.includes("p.purchase_currency_code === 'MMK'") && page.includes('Legacy Currency မသတ်မှတ်ရသေး')],
  ['database blocks unclassified legacy Purchase posting', migration.includes('Legacy Purchase currency is unclassified; confirm its source currency before GRN') && migration.includes('Legacy Purchase currency is unclassified; AP settlement is blocked pending explicit review')],
  ['runtime verifies unknown legacy currency and foreign fail-closed paths', runtime.includes('Unknown legacy Purchase currency was silently classified') && runtime.includes('Foreign-currency GRN was not blocked atomically') && runtime.includes('Foreign-currency AP settlement was not blocked') && runtime.includes('Existing MMK prepayment was lost during currency reclassification')],
  ['ordinary Purchase save RPC cannot classify legacy NULL currency or change assigned currency', classification.includes('Legacy Purchase currency must use the controlled classification workflow') && classification.includes('Purchase currency is immutable after initial assignment') && classification.includes('purchase_currency_write_authorizations') && classification.includes('txid_current()') && classification.includes('pg_backend_pid()')],
  ['classification is a separate one-Purchase SECURITY DEFINER action', /rpc_classify_legacy_purchase_currency_v1[\s\S]*?LANGUAGE plpgsql SECURITY DEFINER[\s\S]*?SET search_path=pg_catalog,extensions,public,pg_temp/i.test(classification) && classification.includes("fn_assert_manual_permission(ARRAY['purchase_currency_classify']::text[])")],
  ['classification requires reason and source evidence', classification.includes('Classification reason must contain 1 to 500 characters') && classification.includes('Source evidence reference must contain 1 to 1000 characters')],
  ['classification rejects any prior receipt/payment/ledger activity', classification.includes('Purchase has receipt or historical accounting activity') && classification.includes('public.purchase_items pi WHERE pi.purchase_id=v_purchase.id AND coalesce(pi.received_qty,0)>0') && classification.includes('Purchase has paid or prepaid value')],
  ['classification migration preflights every referenced schema dependency', classification.includes("attname='ref_id'") && classification.includes("attname='entry_group_id'") && classification.includes("attname='functional_currency_code'") && classification.includes("attname='request_id'") && classification.includes("attname='auth_user_id'") && classification.includes("attname='role_id'") && classification.includes("public.roles") && classification.includes("attrelid='public.purchase_items'::regclass AND attname='purchase_id'")],
  ['classification requires both Purchase module and dedicated action permissions', classification.includes("fn_assert_manual_permission(ARRAY['purchases']::text[])") && classification.includes("fn_assert_manual_permission(ARRAY['purchase_currency_classify']::text[])") && runtime.includes('Classification action permission bypassed missing Purchases module permission')],
  ['classification honors direct Staff and Role Template action grants', classification.includes('v_actor_role_permissions') && runtime.includes('Role Template classification permission was not honored')],
  ['runtime fixtures preserve legacy NULL currency instead of applying new-purchase defaults', runtime.includes('DISABLE TRIGGER purchase_currency_insert_guard') && runtime.includes('purchase_currency_code IS NOT NULL') && runtime.includes('Legacy Purchase fixture unexpectedly received a currency default')],
  ['classification migration requires the trusted postgres owner for its trigger boundary', classification.includes("current_user <> 'postgres'")],
  ['classification requires functional currency for non-MMK and blocks scalar freight', classification.includes('functional currency must be configured before foreign Purchase classification') && classification.includes('legacy scalar transport fee requires reconciliation')],
  ['classification idempotency validates payload hash and serializes duplicate keys', classification.includes('extensions.digest') && classification.includes('pg_advisory_xact_lock') && classification.includes('idempotency key reused with different payload') && classification.includes('idempotent_replay')],
  ['classification audit and request record are atomic and immutable', classification.includes("'purchase_currency_classified'") && classification.includes('purchase_currency_classification_requests_immutable') && classification.includes('INSERT INTO public.audit_events(company_id,user_id,request_id,event_name,payload_json)')],
  ['immutable classification history does not block Owner company deletion', classification.includes('created_by uuid NOT NULL,') && !classification.includes('created_by uuid NOT NULL REFERENCES public.profiles') && classification.includes('NOT EXISTS(SELECT 1 FROM public.companies c WHERE c.id=OLD.company_id)') && runtime.includes('Company deletion cascade left orphaned classification requests')],
  ['authenticated Purchase table writes are revoked while controlled RPCs remain available', classification.includes('REVOKE INSERT, UPDATE, DELETE ON public.purchases FROM PUBLIC,anon,authenticated') && runtime.includes('Authenticated role retains direct Purchase table or column write privileges') && runtime.includes('Controlled Purchase save RPCs are not executable by authenticated users')],
  ['direct Purchase currency updates are blocked outside the classification RPC', classification.includes('purchase_currency_classification_write_guard') && classification.includes('REVOKE UPDATE(purchase_currency_code) ON public.purchases FROM authenticated')],
  ['authenticated callers cannot spoof the classification GUC to bypass the trigger', classification.includes('purchase_currency_write_authorizations') && runtime.includes('Authenticated caller spoofed the currency classification GUC and bypassed the write guard')],
  ['Purchase UI exposes one-row classification with evidence and retry guard', page.includes('rpc_classify_legacy_purchase_currency_v1') && page.includes('classificationInFlightRef') && page.includes('classificationEvidence') && page.includes('Currency သတ်မှတ်')],
  ['Purchase UI hides classification action without the dedicated permission', page.includes("fn_has_manual_permission") && page.includes('canClassifyCurrency &&') && page.includes('if (!canClassifyCurrency')],
  ['Purchase browser E2E covers evidence validation, no conversion, and permission gating', browserE2E.includes('Verified supplier invoice') && browserE2E.includes('Supplier invoice INV-E2E-001') && browserE2E.includes('Staff with Purchase permission but without classification permission') && browserE2E.includes('classificationCalls[1].p_request_id') && browserE2E.includes('classificationCalls[1].p_idempotency_key') && browserE2E.includes('grand_total).toBe(100)')],
  ['Purchase UI distinguishes committed classification from a later list-refresh failure', page.includes('classification succeeded but list refresh failed') && page.includes('Currency ကို အတည်ပြုပြီး သတ်မှတ်ပြီးပါပြီ')],

]

let failed = 0
for (const [label, passed] of checks) {
  console.log(`${passed ? 'PASS' : 'FAIL'} ${label}`)
  if (!passed) failed += 1
}
if (failed) process.exitCode = 1
