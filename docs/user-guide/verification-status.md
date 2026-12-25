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