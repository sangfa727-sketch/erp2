# Production Verification Status

နောက်ဆုံးစစ်ဆေးမှု: **2026-12-25**

## အကျဉ်းချုပ်

GitHub main source နှင့် RetailERP Supabase Production project ကို read-only ဖြင့် စစ်ဆေးနိုင်ခဲ့သည်။ Production application URL ကို ယနေ့ web access ဖြင့် မဖွင့်နိုင်သေးသဖြင့် authenticated UI၊ role-based menu၊ actual save/post behavior နှင့် end-to-end accounting result ကို မစမ်းသပ်နိုင်ခဲ့ပါ။

**ယခုအချိန်တွင် Production workflow verified ဟု သတ်မှတ်နိုင်သော User Guide procedure မရှိသေးပါ။**

## Repository

- Repository: sangfa727-sketch/erp2
- Main commit: c95483f7a26ce3d784a11eeb527eac09bdfc471e
- Stack source inventory: Next.js App Router, React, TypeScript, Supabase။
- ယနေ့ဖတ်ရှုစစ်ဆေးခဲ့သော source များတွင် Product Master၊ Purchase၊ GRN၊ Purchase Reconciliation၊ Audit Trail နှင့် Sidebar ပါဝင်သည်။
- Purchase page source တွင် UI label များအဖြစ် ဝယ်ယူမှု၊ GRN ဖြင့်လက်ခံ၊ ပြင်၊ ဖျက်၊ Currency သတ်မှတ် နှင့် Purchase Currency field ကို တွေ့ရှိသည်။ ဤအမည်များသည် repository source ထဲက label များသာဖြစ်ပြီး လက်ရှိ Production UI မှ အတည်ပြုထားခြင်း မဟုတ်ပါ။
- Product page source တွင် Product List၊ Opening Stock၊ Reverse နှင့် product create/update/archive handlers တွေ့ရှိသည်။
- GRN page source တွင် Purchase Order ရွေးချယ်မှု၊ ရောင်းချနိုင် Qty နှင့် ပျက်စီး Qty field များ တွေ့ရှိသည်။

## RetailERP Production Supabase — Read-only

- Project: RetailERP
- Project ID: cyxunjciqhwifogxvehy
- Status: ACTIVE_HEALTHY
- Database engine: PostgreSQL 17
- Production migration history တွင် အောက်ပါ migration များ ပါဝင်ကြောင်း ယနေ့စစ်ဆေးခဲ့သည်။
  - 20261224212152_purchase_reconciliation_annotation_foundation
  - 20261224212250_purchase_reconciliation_permissions
  - 20261224222225_purchase_reconciliation_read_rpc
  - 20261225054038_enforce_purchase_grn_read_permissions

### Purchase RPC parity — အရေးကြီး blocker

Purchase page source မှ အောက်ပါ RPC များကို ခေါ်သည်။
- rpc_purchases_page_v1
- rpc_purchase_lookup_v1
- rpc_delete_purchase_draft_v2
- rpc_classify_legacy_purchase_currency_v1
- rpc_save_purchase_draft_currency_v1

Production DB routine inventory တွင် rpc_purchases_page_v1, rpc_purchase_lookup_v1, rpc_delete_purchase_draft_v2, rpc_classify_legacy_purchase_currency_v1 နှင့် rpc_save_purchase_draft_v2 တို့ကို တွေ့ရှိခဲ့သည်။ သို့သော် **source ကခေါ်သော rpc_save_purchase_draft_currency_v1 ကို မတွေ့ရှိခဲ့ပါ**။

ယခင် 2026-12-24 checkpoint တွင် rpc_purchase_lookup_v1 မတွေ့ဟု မှတ်တမ်းတင်ထားခြင်းသည် ယနေ့ Production DB စစ်ဆေးမှုနှင့် မကိုက်ညီတော့သဖြင့် ပြင်ဆင်ထားသည်။ rpc_save_purchase_draft_v2 ရှိခြင်းသည် currency_v1 ကို အစားထိုးနိုင်သည်ဟု မဆိုလိုပါ။ Signature၊ payload နှင့် behavior မတူနိုင်သောကြောင့် Purchase save ကို အလုပ်လုပ်နေသည်ဟု မကြေညာရ။

### GRN

Production DB တွင် rpc_grn_page_v1, rpc_grn_pending_purchases_v1, rpc_grn_purchase_detail_v1, rpc_create_grn_v2 နှင့် rpc_delete_grn_v2 တို့ကို တွေ့ရှိခဲ့သည်။ GRN page source က အဆိုပါ read/create/delete RPC များကို ခေါ်သည်။ Purchase page source တွင် Foreign Currency Purchase အတွက် Foreign Currency GRN ပိတ်ထားသည် ဟုဖော်ပြထားပြီး GRN link ကို MMK Purchase များအတွက်သာ ပြသထားသည်။ Runtime posting ကို မစမ်းသပ်ရသေးပါ။

### Purchase Reconciliation

- /purchase-reconciliation page source ရှိသည်။
- Production DB တွင် rpc_prepare_purchase_reconciliation_v1, rpc_review_purchase_reconciliation_v1, rpc_list_purchase_reconciliations_v1 ရှိသည်။
- Page source တွင် purchase_reconciliation_prepare နှင့် purchase_reconciliation_review permission ကို စစ်ဆေးထားသည်။
- Page က annotation/review သည် Ledger၊ Stock၊ Payment ကို မပြင်ဆင်ကြောင်း ဖော်ပြထားသည်။
- UI route ကို authenticated user တစ်ဦးအဖြစ် ဝင်ရောက်စစ်ဆေး၍ မရသေးပါ။ Sidebar မှ user-facing link/visibility ကိုလည်း Production တွင် မအတည်ပြုရသေးပါ။

### Product / Audit

Production DB routine inventory တွင် rpc_create_product_manual, rpc_update_product_manual, rpc_archive_product_manual, rpc_post_opening_stock, rpc_reverse_opening_stock, rpc_post_inventory_adjustment, rpc_reverse_inventory_adjustment နှင့် rpc_list_audit_trail တို့ကို တွေ့ရှိခဲ့သည်။ Routine ရှိခြင်းသည် UI permission၊ successful posting သို့မဟုတ် accounting effect ကို သက်သေမပြုပါ။

## Production UI access

- စစ်ဆေးရန် အသုံးပြုခဲ့သော URL: https://erp2-seven.vercel.app
- ယနေ့ web access ဖြင့် URL ကို ဖွင့်မရခဲ့ပါ။
- Authorized Production test account/session ကို ယခု run တွင် မရရှိပါ။
- ထို့ကြောင့် actual UI labels၊ role-specific access၊ save/post result၊ ledger balance နှင့် stock movement ကို မစမ်းသပ်နိုင်ခဲ့ပါ။

## Feature Matrix

| Feature | Source | Production DB | Production UI / E2E |
|---|---|---|---|
| Product Master | Create/update/archive UI | Related routines ရှိ | မစစ်ဆေးနိုင် |
| Opening Stock | UI handlers | Post/reverse routines ရှိ | မစစ်ဆေးနိုင် |
| Inventory Adjustment | Source inventory တွင်တွေ့ | Post/reverse routines ရှိ | မစစ်ဆေးနိုင် |
| Purchase list/lookup | RPC calls ရှိ | Read RPC ရှိ | မစစ်ဆေးနိုင် |
| Purchase save | Currency draft RPC call ရှိ | Exact matching RPC မတွေ့ | Blocker |
| GRN | Read/create/delete calls ရှိ | Related routines ရှိ | မစစ်ဆေးနိုင် |
| POS Sales | UI source ရှိ | Posting routine ရှိ | မစစ်ဆေးနိုင် |
| Purchase Reconciliation | Page/permission logic ရှိ | Prepare/review/list routines ရှိ | မစစ်ဆေးနိုင် |
| Audit Trail | Page source ရှိ | List routine ရှိ | မစစ်ဆေးနိုင် |
| AR/AP/Expenses/Money Flow | Source routes ရှိ | ယနေ့ full parity မစစ် | မစစ်ဆေးနိုင် |

## မပြုလုပ်ခဲ့သောအရာများ

- Production DB တွင် INSERT/UPDATE/DELETE/DDL မလုပ်ခဲ့ပါ။
- Migration apply၊ RPC ပြင်ဆင်ခြင်း၊ RLS ပြင်ဆင်ခြင်း မလုပ်ခဲ့ပါ။
- Application code၊ settings၊ deployment နှင့် GitHub Actions schedule မပြောင်းခဲ့ပါ။
- UI login သို့မဟုတ် CRUD test မလုပ်ခဲ့ပါ။
- PDF မထုတ်ခဲ့ပါ။ Verified procedural content မရှိသေးသောကြောင့်ဖြစ်သည်။

## နောက်တစ်ဆင့်

1. လက်ရှိ Production application ၏ အတည်ပြုထားသော URL နှင့် authorized test access ဖြင့် UI ကို စစ်ဆေးရန်။
2. Purchase save RPC source/Production DB name mismatch ကို သီးခြား engineering investigation လုပ်ရန်။ ဤ Guide task အတွင်း migration apply မလုပ်ရန်။
3. Product Master နှင့် Opening Stock ကို role/permission၊ persistence၊ stock ledger၊ reverse နှင့် accounting-period behavior အထိ အတည်ပြုပြီးမှ ပထမဆုံး beginner procedure ရေးရန်။
4. GRN/Purchase/POS workflow များကို partial receipt၊ damaged/good split၊ duplicate၊ reversal နှင့် ledger effects အထိ စမ်းသပ်ရန်။

## 2026-12-26 ပြန်လည်စစ်ဆေးမှု — လက်ရှိ main နှင့် Production

### GitHub main

- Main HEAD: `93d272a9399703b499d1e6da036348ebb94ca685` (2026-12-26 09:29:11 UTC)။
- နောက်ဆုံး main commit သည် controlled legacy Purchase currency classification ၏ design contract၊ security boundary နှင့် documentation ကို ထည့်သွင်းထားသည်။ Design contract ကို Production feature ဟု မယူဆရ။
- Purchase page source တွင် `rpc_classify_legacy_purchase_currency_v1` ကိုခေါ်သည့် per-Purchase classification UI path ပါဝင်သည်။ သို့သော် UI source ရှိခြင်းတစ်ခုတည်းဖြင့် Production တွင် လုပ်ဆောင်နိုင်သည်ဟု မဆိုနိုင်။
- Bank Accounts page source တွင် account list၊ add/edit၊ account type management နှင့် soft-delete UI path တွေ့ရှိသည်။ New account creation သည် `rpc_create_bank_account_v1` ကိုခေါ်သည်။ Source contract စစ်ဆေးချက်အရ controlled creation သည် opening/current balance ကို zero ဖြင့် စတင်စေပြီး creation form တွင် opening-balance input မပြသရန် သတ်မှတ်ထားသည်။ လက်ရှိ Production UI ကို မစမ်းသပ်နိုင်သေးပါ။
- Shipment page source ရှိပြီး Production DB တွင် shipment/trip/cost lifecycle routines များစွာရှိသည်။ User workflow၊ permission၊ posting နှင့် balance effects များကို မစမ်းသပ်ရသေးပါ။

### RetailERP Production Supabase — read-only

- Project ID: `cyxunjciqhwifogxvehy`; status `ACTIVE_HEALTHY`; PostgreSQL 17.11.0.003။
- Migration history တွင် 2026-12-25 ရက် migration အသစ်များအဖြစ် `20261225154827_controlled_bank_account_creation`, `20261225155437_bank_reconciliation_server_aggregate`, `20261225160525_shipment_cost_legacy_source_foundation` ပါဝင်သည်။
- Routine inventory တွင် `rpc_create_bank_account_v1`, `rpc_get_bank_reconciliation_v1`, shipment/trip cost routines၊ `rpc_purchase_lookup_v1`, `rpc_save_purchase_draft_v2` နှင့် `rpc_classify_legacy_purchase_currency_v1` များကို တွေ့ရှိသည်။ Routine ရှိခြင်းသည် role အလိုက် အသုံးပြုနိုင်မှု၊ UI exposure သို့မဟုတ် E2E success ကို သက်သေမပြုပါ။
- Production migration history တွင် `20261220235900_purchase_currency_foundation` နှင့် `20261224130000_controlled_legacy_purchase_currency_classification` မတွေ့ရှိပါ။ Main source တွင် classification flow ပါသော်လည်း Production DB rollout မရှိသေးသဖြင့် **Legacy Purchase Currency Classification ကို Production unavailable/unverified** ဟု သတ်မှတ်ပါ။
- Production DB တွင် `rpc_save_purchase_draft_currency_v1` ကို မတွေ့ရှိပါ။ `rpc_save_purchase_draft_v2` ရှိနေခြင်းသည် အစားထိုးနိုင်ကြောင်း မသက်သေပြပါ။ Purchase save parity blocker ဆက်ရှိသည်။
- Table inventory တွင် လုပ်ငန်းဆိုင်ရာ tables များ RLS enabled ဖြစ်ကြောင်း တွေ့ရှိသည်။ Row counts ကို guide ထဲ မထည့်ထားပါ။ RLS enabled ဖြစ်ခြင်းတစ်ခုတည်းသည် tenant isolation အပြည့်အဝမှန်ကန်ကြောင်း မဆိုလိုပါ။

### Live Production UI

- `https://erp2-seven.vercel.app` ကို ယခု run တွင် web access ဖြင့်ဖွင့်ရာ internal access error ပြန်လာသည်။ Authenticated Production session မရရှိပါ။
- ထို့ကြောင့် လက်ရှိ Production UI label၊ sidebar/menu visibility၊ role permission၊ form validation၊ successful save/post၊ stock/cash/bank/AR/AP/ledger effect တို့ကို မအတည်ပြုနိုင်ပါ။ လုပ်ငန်းစဉ်ဆိုင်ရာ User Guide procedure အသစ် မထုတ်ပြန်ပါ။

### မပြုလုပ်ခဲ့သောအရာများ

- Supabase စစ်ဆေးမှုအားလုံး read-only SELECT/catalog inspection သာဖြစ်သည်။ INSERT/UPDATE/DELETE/DDL၊ migration apply မလုပ်ခဲ့ပါ။
- App code၊ production settings၊ deployment နှင့် GitHub Actions schedule မပြောင်းခဲ့ပါ။
- PR မဖန်တီးခဲ့ပါ။ Documentation update များသာ main သို့ တိုက်ရိုက် commit လုပ်မည်။

### နောက်တစ်ဆင့်

1. Authenticated Production UI access ဖြင့် Bank Accounts၊ Bank Reconciliation၊ Product Master၊ Purchase၊ GRN နှင့် POS ကို role တစ်ခုချင်းစီ စစ်ဆေးရန်။
2. Purchase Currency Foundation/Classification migrations များကို Guide task မှ apply မလုပ်ရ။ သီးခြား migration preflight နှင့် explicit approval လိုအပ်သည်။
3. Purchase save RPC mismatch ကို engineering blocker အဖြစ် သီးခြားဖြေရှင်းရန်။
4. Shipment cost၊ trip၊ payable နှင့် settlement workflows ကို source/DB/Production UI တစ်ပြိုင်နက်စစ်ပြီးမှ procedure ရေးရန်။


## 2027-01-01 ပြန်လည်စစ်ဆေးမှု — Production DB security update

- GitHub main HEAD: `0b8c8df3bf3711653b02059e52c8608600b41190` (2026-12-31 20:44:52 UTC)။
- Vercel Production deployment သည် `READY` ဖြစ်ပြီး commit `1c0b9f886015f9612b077a83fdedc4f529b9cd26` ကို 2026-12-26 22:44:15 UTC တွင် deploy လုပ်ထားသည်။ Main သည် Production deployment ထက် 51 commits ရှေ့ရောက်နေကြောင်း compare API ဖြင့် အတည်ပြုထားသည်။ Product၊ Customer၊ Purchase၊ GRN၊ POS နှင့် Inventory page source blob SHA များ မတူပါ။
- Production app URL နှင့် immutable deployment URL နှစ်ခုစလုံးကို web access ဖြင့် ဖွင့်ရာ internal access error ပြန်လာသည်။ Authenticated browser session မရှိသဖြင့် UI labels၊ role-specific access နှင့် end-to-end transaction result များကို မစစ်နိုင်ပါ။
- RetailERP Supabase project `cyxunjciqhwifogxvehy` သည် `ACTIVE_HEALTHY`၊ PostgreSQL 17.11.0.003 ဖြစ်သည်။
- Production migration history တွင် အောက်ပါ security migrations များ Apply ဖြစ်ကြောင်း တွေ့ရှိသည်။
  - `20261231181103` — `pos_credit_control_guard`
  - `20261231182712` — `customer_only_profile_crud`
  - `20261231183349` — `customer_directory_financial_redaction`
  - `20261231183859` — `contacts_finance_column_access_guard`
  - `20261231193611` — `damaged_resale_single_source_invariant`
  - `20261231193900` — `sales_return_zero_cogs_ledger_guard`
  - `20261231204921` — `shipment_cost_auth_profile_actor_guard`
- `rpc_contacts_page_v1` definition now checks Customer `ar` permission / Supplier `ap` permission. Without the matching finance permission, finance fields (`current_balance`, `credit_limit`, `credit_days`, `is_blacklisted`) and aggregate finance values are returned as NULL. Blacklist-only filtering is denied without AR permission.
- `rpc_post_pos_sale_from_draft_v2` definition now reads customer blacklist and credit values under row lock and rejects unsupported Both-type credit, blacklisted customers, invalid credit values and credit-limit excess. The function also requires an active staff profile and retains idempotency checks. This is database-function evidence, not a successful POS posting E2E test.
- Production DB contains exact `rpc_save_purchase_draft_currency_v1` signature `(uuid, uuid, jsonb, numeric, text)` and authenticated EXECUTE privilege. This supersedes older checkpoints claiming the exact routine was absent. Purchase Save itself remains unverified until authenticated UI and end-to-end save/stock/AP effects are tested.
- Production DB also reports authenticated EXECUTE on `rpc_create_product_manual`, `rpc_post_opening_stock`, `rpc_purchase_lookup_v1`, and `rpc_create_grn_v2`. These privileges do not prove the complete UI workflow or accounting outcome.
- The previous security-gap status is now narrowed: DB-level finance redaction and POS credit guard are present; frontend deployment parity and end-to-end behavior remain unverified. Do not state that the full customer/POS security workflow is complete.
- No production writes, DDL, migrations, data changes, app changes, deployments, or Actions schedule changes were performed during this guide run.

- Repository ruleset `ERP2 Main Branch Protection` is active. It requires a pull request and `build` status check; direct main commit is not permitted by the active rule. No PR was created for this documentation-only run.
