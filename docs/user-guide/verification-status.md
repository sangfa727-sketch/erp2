# Production Verification Status

နောက်ဆုံးစစ်ဆေးမှု: **2026-12-29**

## အကျဉ်းချုပ်

Vercel မှ လက်ရှိ Production deployment record ကို ရယူပြီး deployment ၏ exact Git commit ကို အတည်ပြုခဲ့သည်။ ထို commit အောက်ရှိ Product Master၊ Purchase၊ GRN၊ POS နှင့် Inventory source ကို ဖတ်ရှုစစ်ဆေးခဲ့သည်။ RetailERP Supabase Production project ကိုလည်း read-only ဖြင့် စစ်ဆေးခဲ့သည်။

Production app URL ကို browser ဖြင့်ဖွင့်ရာ access error ပြန်လာပြီး authenticated session မရရှိခဲ့ပါ။ ထို့ကြောင့် UI labels၊ role-based access၊ အမှန်တကယ် Save/Post ရလဒ်နှင့် accounting/stock effect များကို မစမ်းသပ်နိုင်ခဲ့ပါ။

**ယခုအချိန်တွင် Production workflow verified ဟု သတ်မှတ်နိုင်သော User Guide procedure မရှိသေးပါ။**

## Vercel Production Deployment

- Vercel project: erp2
- Project ID: prj_sLiMSqTxb9YIUobQEZmPCENAeTSD
- Production deployment ID: dpl_3jPXzADr1sJqHM7xPWTtK1k8hySS
- State: READY
- Production alias: https://erp2-seven.vercel.app
- Deployment URL: https://erp2-8qen5uxqb-sangfan211-9702.vercel.app
- Deployment Git commit: 1c0b9f886015f9612b077a83fdedc4f529b9cd26
- Deployment branch: main
- Deployment created: 2026-12-26 (Vercel timestamp 1798325055248 ms UTC)

### Main နှင့် Production ကွာဟချက်

GitHub compare result အရ main သည် Production deployment commit ထက် **25 commits ahead** ဖြစ်သည်။

ထို့ကြောင့် လက်ရှိ main source ထဲက နောက်ပိုင်း feature/fix များကို Production တွင် ရရှိနေပြီဟု မယူဆရ။ ဥပမာ main တွင် ထပ်မံတွေ့ရှိသော page permission contracts၊ staff login provisioning changes၊ POS server product search updates၊ contacts/finance/operational permission contracts နှင့် pagination changes များကို Production deployment တွင် ပါဝင်သည်ဟု မကြေညာပါ။

## Production deployment commit မှ ဖတ်ရှုစစ်ဆေးသော source

အောက်ပါဖိုင်များကို deployment commit 1c0b9f886015f9612b077a83fdedc4f529b9cd26 မှ တိုက်ရိုက်ဖတ်ရှုခဲ့သည်။

- src/app/admin/products/page.tsx
- src/app/purchases/page.tsx
- src/app/grn/page.tsx
- src/app/pos/page.tsx
- src/app/inventory/page.tsx

Source အတွင်းတွေ့ရှိချက်များသည် UI runtime အတည်ပြုချက် မဟုတ်ပါ။

### Product Master / Opening Stock

- Product create/update/archive RPC calls ရှိသည်။
- Product page တွင် Opening action၊ quantity၊ landing unit cost၊ occurred date နှင့် notes ကိုင်တွယ်သည့် source path ရှိသည်။
- Opening Stock quantity နှင့် unit cost ကို သုညထက်ကြီးရန် စစ်ဆေးထားသည်။
- Purchase/GRN/Sales/Adjustment history ရှိပြီးသား product ကို Opening Stock ထပ်မတင်ရန် source guard ရှိသည်။
- Downstream transaction ရှိပါက Opening Stock ကို တိုက်ရိုက် reverse မလုပ်ရန် guard ရှိသည်။
- ဤ guard များ၏ Production runtime behavior ကို မစမ်းသပ်ရသေးပါ။

### Purchase

- Purchase page source တွင် list/lookup၊ draft save/delete နှင့် legacy currency classification path များရှိသည်။
- Currency classification action သည် purchase_currency_classify permission ကို စစ်ဆေးပြီး fail-closed လုပ်ထားသည်။
- Classification တွင် currency၊ reason နှင့် source evidence လိုအပ်သည့် source path ရှိသည်။
- Purchase save၊ edit၊ cash/credit calculation နှင့် currency-specific constraints များ၏ လက်တွေ့ရလဒ်ကို မစမ်းသပ်ရသေးပါ။

### GRN

- GRN page source တွင် Purchase Order ရွေးချယ်ခြင်း၊ received quantity၊ good quantity နှင့် damaged quantity ကို ကိုင်တွယ်သည့် path ရှိသည်။
- qty_good + qty_damaged = qty_received ဖြစ်ရန် validation ရှိသည်။
- GRN အတွက် MMK Purchase Order ကိုသာ ရွေးချယ်နိုင်ရန် source guard ရှိသည်။
- ဤ source guard နှင့် DB enforcement တို့၏ live behavior ကို မစမ်းသပ်ရသေးပါ။

### POS

- Cart၊ customer၊ payment modal နှင့် checkout path ရှိသည်။
- Cash၊ bank၊ credit နှင့် split payment အမျိုးအစားများကို source က ကိုင်တွယ်ထားသည်။
- Credit sale အတွက် customer လိုအပ်သည့် validation ရှိသည်။
- Checkout result မသေချာလျှင် အလားတူ request ကိုသာ ပြန်ကြိုးစားရန် warning source ရှိသည်။
- Receipt၊ stock movement၊ payment allocation နှင့် ledger result များကို Production တွင် မစမ်းသပ်ရသေးပါ။

### Inventory

- Inventory page source တွင် stock adjustment နှင့် reversal path၊ reason/date၊ request ID နှင့် idempotency key ကိုင်တွယ်မှုရှိသည်။
- Stock balance၊ journal entry နှင့် reversal consistency ကို live transaction ဖြင့် မစမ်းသပ်ရသေးပါ။

## RetailERP Supabase Production — Read-only

- Project: RetailERP
- Project ID: cyxunjciqhwifogxvehy
- Status: ACTIVE_HEALTHY
- PostgreSQL: 17.11.0.003
- Migration history: 121 entries
- နောက်ဆုံး migration version: 20261228094514 — admin products server pagination

### အရေးကြီး RPC inventory

အောက်ပါ routine များကို Production DB catalog တွင် တွေ့ရှိပြီး authenticated role အတွက် EXECUTE privilege ရှိကြောင်း စစ်ဆေးခဲ့သည်။

| Area | Production routines |
|---|---|
| Product | rpc_create_product_manual, rpc_update_product_manual, rpc_archive_product_manual |
| Opening Stock | rpc_post_opening_stock, rpc_reverse_opening_stock |
| Inventory | rpc_post_inventory_adjustment, rpc_reverse_inventory_adjustment |
| Purchase | rpc_purchases_page_v1, rpc_purchase_lookup_v1, rpc_save_purchase_draft_currency_v1, rpc_delete_purchase_draft_v2, rpc_classify_legacy_purchase_currency_v1 |
| GRN | rpc_grn_page_v1, rpc_grn_pending_purchases_v1, rpc_grn_purchase_detail_v1, rpc_create_grn_v2, rpc_delete_grn_v2 |
| POS | rpc_post_pos_sale_from_draft_v2, rpc_get_pos_receipt_v1, rpc_reverse_pos_sale |
| Audit | rpc_list_audit_trail |

**Purchase parity correction:** ယခင် checkpoint များတွင် rpc_save_purchase_draft_currency_v1 မတွေ့ဟု မှတ်တမ်းတင်ထားခြင်းသည် ယခု Production catalog result နှင့် မကိုက်ညီတော့ပါ။ ယခု routine ကို Production တွင် တွေ့ရှိပြီး signature သည် p_purchase_id, p_supplier_id, p_items, p_amount_paid, p_currency_code ဖြစ်သည်။ Authenticated EXECUTE privilege လည်း ရှိသည်။ ယခင် “Purchase Save RPC missing” blocker ကို ပယ်ဖျက်ရမည်။ သို့သော် RPC ရှိခြင်းက Purchase save အောင်မြင်မှု၊ stock posting၊ AP/payment နှင့် ledger correctness ကို မသက်သေပြပါ။

### Migration evidence

Production migration history တွင် အောက်ပါအုပ်စုများ ပါဝင်သည်။

- Purchase Reconciliation annotation foundation၊ permission နှင့် read RPC။
- Controlled bank-account creation နှင့် server-side bank reconciliation aggregate။
- Shipment cost legacy-source foundation။
- POS idempotent replay recovery၊ duplicate sale guard နှင့် posting integrity guard။
- Global default role templates နှင့် module read permission enforcement။
- POS server product search။
- Purchase currency foundation၊ classification permission နှင့် controlled legacy currency classification။
- POS idempotency actor ownership၊ contacts mutation permission နှင့် pagination။
- Inventory product၊ shipment နှင့် admin product pagination။

Migration ရှိခြင်းသည် သက်ဆိုင်ရာ UI ကို user တစ်ဦးက အသုံးပြုနိုင်ကြောင်း မဆိုလိုပါ။

## Production UI access

- Public Production alias: https://erp2-seven.vercel.app
- Browser checks: /login, /admin/products, /pos ကို စမ်းသပ်ဖွင့်ခဲ့သော်လည်း web access error ပြန်လာသည်။
- Authenticated Production session မရရှိပါ။
- Vercel protected deployment ကို temporary public share link ဖြင့် မဖွင့်ခဲ့ပါ။ ထိုသို့လုပ်ခြင်းသည် အချိန်ကန့်သတ် access ကို အခြားသူများထံ မျှဝေခြင်းဖြစ်နိုင်သဖြင့် ခွင့်ပြုချက်မရှိဘဲ မပြုလုပ်ခဲ့ပါ။
- ထို့ကြောင့် live UI label၊ role menu၊ actual save/post၊ stock၊ cash/bank၊ AR/AP နှင့် ledger effects များ unverified ဖြစ်နေဆဲဖြစ်သည်။

## Feature verification matrix

| Feature | Deployed source | Production DB | Authenticated UI / E2E |
|---|---|---|---|
| Product Master | Source path ရှိ | RPC/privilege ရှိ | Unverified |
| Opening Stock | Source path ရှိ | RPC/privilege ရှိ | Unverified |
| Inventory Adjustment | Source path ရှိ | RPC/privilege ရှိ | Unverified |
| Purchase Save | Source path ရှိ | Exact RPC/privilege ရှိ | Unverified |
| Purchase Currency Classification | Source path ရှိ | Exact RPC/privilege ရှိ | Unverified |
| GRN good/damaged split | Source validation ရှိ | Create/read/delete RPC ရှိ | Unverified |
| POS Sales | Checkout source path ရှိ | Post/receipt/reverse RPC ရှိ | Unverified |
| Bank Accounts / Reconciliation | Current main source evidence ရှိ | DB routines/migrations ရှိ | Deployed UI unverified |
| Shipment / AP | Current main source evidence ရှိ | DB routines ရှိ | Deployed UI unverified |
| Audit Trail | Source route evidence ရှိ | List RPC/privilege ရှိ | Unverified |

## မပြုလုပ်ခဲ့သောအရာများ

- Production DB တွင် INSERT/UPDATE/DELETE/DDL မလုပ်ခဲ့ပါ။
- Migration apply၊ RPC ပြင်ဆင်ခြင်း၊ RLS ပြင်ဆင်ခြင်း မလုပ်ခဲ့ပါ။
- Application code၊ settings၊ deployment နှင့် GitHub Actions schedule မပြောင်းခဲ့ပါ။
- Login၊ CRUD သို့မဟုတ် financial transaction test မလုပ်ခဲ့ပါ။
- Vercel temporary share access link မဖန်တီးခဲ့ပါ။
- PDF မထုတ်ခဲ့ပါ။ Verified procedural content မရှိသေးသောကြောင့်ဖြစ်သည်။

## နောက်တစ်ဆင့်

1. Authorized Production browser session ဖြင့် actual UI၊ role/menu visibility နှင့် labels ကို စစ်ဆေးရန်။
2. Product Master → Opening Stock ကို controlled test account ဖြင့် persistence၊ stock ledger၊ reversal နှင့် period lock အထိ အတည်ပြုရန်။
3. Purchase → GRN ကို MMK/foreign currency constraints၊ partial receipt၊ good/damaged split၊ duplicate/retry နှင့် stock/AP effect အထိ စစ်ရန်။
4. POS → cash/bank/credit/split payment → receipt → stock/ledger ကို စစ်ရန်။
5. Bank Reconciliation၊ Shipment Cost၊ AP settlement နှင့် Audit Trail ကို role-specific access ဖြင့် စစ်ရန်။
6. အတည်ပြုထားသော workflow များကိုသာ မြန်မာ step-by-step guide အဖြစ် ရေးပြီး PDF ထုတ်ရန်။
