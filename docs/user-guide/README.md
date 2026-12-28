# Stailla Accounting Control — Beginner User Guide

ဤစာတမ်းသည် Stailla Accounting Control ကို လုပ်ငန်းရှင်၊ စာရင်းကိုင်နှင့် ဝန်ထမ်းများ အသုံးပြုရာတွင် အထောက်အကူပြုရန် မြန်မာဘာသာဖြင့် ပြုစုထားသော User Guide ၏ အညွှန်းဖြစ်သည်။

> **အရေးကြီး:** Repository source၊ Database routine သို့မဟုတ် migration ရှိရုံဖြင့် Production အသုံးပြုနိုင်သော feature ဟု မသတ်မှတ်ပါ။ Production UI ကို ဝင်ရောက်စစ်ဆေးပြီး UI label၊ role/permission၊ persistence၊ stock/ledger effect နှင့် error path ကို အတည်ပြုပြီးမှ လုပ်ဆောင်နည်းအဆင့်ဆင့်ကို ထုတ်ပြန်မည်။

## လက်ရှိအခြေအနေ — 2026-12-28

**Production end-to-end workflow အဖြစ် အတည်ပြုပြီးသော guide မရှိသေးပါ။** ယနေ့ repository နှင့် RetailERP Supabase Production project ကို read-only စစ်ဆေးနိုင်ခဲ့သော်လည်း authenticated Production UI ကို မဖွင့်နိုင်သေးပါ။ အောက်ပါအချက်များသည် source/database evidence သာဖြစ်ပြီး user လက်တွေ့လုပ်ဆောင်နည်း မဟုတ်ပါ။

| Module | လက်ရှိတွေ့ရှိချက် | Guide အခြေအနေ |
|---|---|---|
| Product Master | UI source တွင် create/update/archive နှင့် Opening Stock UI ပါရှိသည်။ DB တွင် manual product၊ opening-stock routines ရှိသည်။ | UI/E2E မစစ်ရသေး |
| Inventory Adjustment | UI/DB routines ရှိကြောင်း ယခင် source inventory တွင်တွေ့ရှိထားသည်။ ယနေ့ runtime workflow မစစ်ရသေး။ | မအတည်ပြုရသေး |
| Purchase | Production deployment source နှင့် main source နှစ်ခုစလုံးတွင် currency save RPC call ပါရှိသည်။ 2026-12-27 Production DB တွင် rpc_save_purchase_draft_currency_v1 နှင့် classification RPC ကို တွေ့ရှိပြီး Purchase Currency migrations လည်း apply ဖြစ်နေသည်။ | RPC/migration parity ပြန်လည်အတည်ပြုပြီး; authenticated UI/E2E မစစ်ရသေး |
| GRN | Production deployment source တွင် GRN page ရှိသည်။ Current main တွင် GRN/Purchases/Products permission dependency ကို UI က ထပ်မံ enforce လုပ်ထားသော်လည်း ယင်းပြင်ဆင်ချက်သည် လက်ရှိ Production deployment ထဲ မပါသေးပါ။ | Production E2E မစစ်ရသေး; main/deployment ကွာဟချက်ရှိ |
| POS Sales | POS UI နှင့် posting routine ရှိသည်။ | Runtime/ledger မစစ်ရသေး |
| Purchase Reconciliation | /purchase-reconciliation page source နှင့် DB prepare/review/list routines ရှိသည်။ သီးခြား permission လိုအပ်ပြီး annotation/review သည် Ledger၊ Stock၊ Payment ကို မပြင်ဆင်ကြောင်း page က ဖော်ပြသည်။ | Production route visibility/access မစစ်ရသေး |
| AR / AP / Expenses / Money Flow | Source routes နှင့် အချို့ DB routines ရှိသည်။ | End-to-end မစစ်ရသေး |
| Audit Trail | Page source နှင့် rpc_list_audit_trail ရှိသည်။ | Role/access နှင့် data presentation မစစ်ရသေး |

## Guide စာမျက်နှာများ

ယခုအချိန်တွင် Production workflow ကို အတည်ပြုပြီးသော procedure များ မရှိသေးသဖြင့် မစစ်ရသေးသော screen များအတွက် ခန့်မှန်းလမ်းညွှန် မထည့်ထားပါ။

- [Production Verification Status](./verification-status.md) — လက်ရှိ source/DB စစ်ဆေးမှု၊ blocker နှင့် မသေချာမှုများ။
- [Changelog](./CHANGELOG.md) — စစ်ဆေးမှုတစ်ကြိမ်ချင်း ပြောင်းလဲမှုမှတ်တမ်း။

## အတည်ပြုမှုအဆင့် သတ်မှတ်ချက်

- **verified:** Production UI၊ role/permission၊ persistence၊ stock/ledger impact၊ duplicate/partial/reversal နှင့် သက်ဆိုင်ရာ failure paths ကို စမ်းသပ်အတည်ပြုပြီး။
- **partial:** သတ်မှတ်ထားသော အပိုင်းတချို့သာ အတည်ပြုပြီး၊ မအတည်ပြုရသေးသည့်အပိုင်းကို ထင်ရှားစွာဖော်ပြထား။
- **unavailable:** UI ရှိသော်လည်း အသုံးပြု၍မရကြောင်း အထောက်အထားရှိ။
- **unverified:** Production runtime evidence မလုံလောက်သေး။

## Guide တစ်ခုစီတွင် ပါဝင်ရမည့်အချက်များ

1. ရည်ရွယ်ချက်နှင့် အသုံးပြုခွင့်လိုအပ်ချက်။
2. မစတင်မီ ပြင်ဆင်ရန်အချက်များ။
3. Production UI မှ အတည်ပြုထားသော menu၊ button၊ field အမည်များဖြင့် အဆင့်လိုက်လုပ်ဆောင်ပုံ။
4. အောင်မြင်မှုကို စစ်ဆေးရန် expected result။
5. Error message၊ ဖြစ်နိုင်သည့်အကြောင်းရင်းနှင့် လုံခြုံသော troubleshooting။
6. Stock၊ Cash/Bank၊ AR/AP၊ Ledger နှင့် Accounting Period အပေါ် သက်ရောက်မှု။
7. မရရှိသေးသော၊ မစစ်ရသေးသော သို့မဟုတ် permission ကန့်သတ်ထားသောအပိုင်း။

## 2026-12-25 စစ်ဆေးမှုမှတ်တမ်း

- Main source commit: c95483f7a26ce3d784a11eeb527eac09bdfc471e။
- RetailERP Supabase project cyxunjciqhwifogxvehy သည် ACTIVE_HEALTHY ဖြစ်သည်။
- Production migration history တွင် Purchase Reconciliation annotation foundation၊ permission၊ read RPC နှင့် Purchase/GRN read permission enforcement migration များအထိ ရောက်ရှိနေသည်။
- Purchase lookup RPC သည် Production DB တွင် ရှိကြောင်း ယနေ့ပြန်စစ်ပြီး အတည်ပြုခဲ့သည်။ ယခင် checkpoint တွင် မတွေ့ဟု ရေးထားခြင်းကို ပြင်ဆင်ရမည်။ သို့သော် Purchase draft save အတွက် source ကခေါ်သော rpc_save_purchase_draft_currency_v1 နှင့် DB ရှိ rpc_save_purchase_draft_v2 သည် အမည်မတူသဖြင့် save parity blocker ဆက်ရှိသည်။
- Production app URL https://erp2-seven.vercel.app ကို ယနေ့ web access ဖြင့် မဖွင့်နိုင်ခဲ့ပါ။ Authenticated session မရှိသဖြင့် Production UI/role-specific workflows ကို မစမ်းသပ်နိုင်ခဲ့ပါ။

## Documentation-only လုံခြုံရေးစည်းမျဉ်း

- Production DB ကို read-only စစ်ဆေးရန်။ Customer data၊ password၊ token၊ API key သို့မဟုတ် personal data ကို Guide ထဲ မထည့်ရ။
- Application code၊ DB schema/data၊ migrations၊ RPC၊ RLS၊ production settings၊ deployment နှင့် GitHub Actions schedule မပြောင်းရ။
- CI Green သို့မဟုတ် source inspection တစ်ခုတည်းဖြင့် Production workflow verified မသတ်မှတ်ရ။
- Markdown သည် editable source of truth ဖြစ်သည်။ Verified procedural content မရှိသေးလျှင် PDF ကို အတည်ပြုပြီးသား guide ကဲ့သို့ မထုတ်ရ။
- Documentation-only ပြင်ဆင်ချက်ကို permission ခွင့်ပြုပါက main သို့ တိုက်ရိုက် commit လုပ်ရန်။ PR မဖန်တီးရ။

## နောက်ဆုံးပြန်လည်စစ်ဆေးမှု — 2026-12-26

လက်ရှိ main commit: `93d272a9399703b499d1e6da036348ebb94ca685`။ ဒီနေ့ RetailERP Production project ကို Supabase connector မှတစ်ဆင့် read-only စစ်ဆေးခဲ့သည်။ Project သည် `ACTIVE_HEALTHY` ဖြစ်ပြီး PostgreSQL 17.11 ကို အသုံးပြုနေသည်။ Migration history တွင် 2026-12-25 ရက် Bank Account creation၊ server-side Bank Reconciliation aggregate နှင့် Shipment legacy-source foundation migrations အသစ်များ ပါဝင်လာသည်။

- Bank Accounts page source နှင့် `rpc_create_bank_account_v1` Production routine ကို တွေ့ရှိသည်။ သို့သော် live UI/role access နှင့် လုပ်ဆောင်မှုကို မစမ်းသပ်ရသေးပါ။
- Shipment page source နှင့် shipment/trip/cost ဆိုင်ရာ Production routines များကို တွေ့ရှိသည်။ အသုံးပြုသူလုပ်ငန်းစဉ်အဖြစ် မအတည်ပြုရသေးပါ။
- Purchase legacy currency classification ကို main source တွင် UI/RPC integration ပါဝင်လာသော်လည်း သက်ဆိုင်ရာ Purchase Currency Foundation နှင့် classification migrations များကို Production migration history တွင် မတွေ့ရပါ။ ထို့ကြောင့် Production အသုံးပြုနိုင်သည်ဟု မရေးရ။
- Production UI URL ကို web access ဖြင့် မဖွင့်နိုင်ခဲ့သဖြင့် authenticated screen နှင့် workflow များအားလုံး unverified အဖြစ် ဆက်လက်ထားသည်။


## နောက်ဆုံး Production alignment checkpoint — 2026-12-27

ဤ checkpoint သည် အထက်ပါ 2026-12-25 နှင့် 2026-12-26 checkpoint များတွင် ဖော်ပြထားသော ယခင်အခြေအနေများကို လက်ရှိစစ်ဆေးချက်အရ အစားထိုးသည်။

- GitHub main HEAD: ea8c15abe2a5fd9dcc3371543561d46091f5aa79 (2026-12-27 11:18:40 UTC)။
- Vercel Production deployment: dpl_3jPXzADr1sJqHM7xPWTtK1k8hySS, READY, deployed commit 1c0b9f886015f9612b077a83fdedc4f529b9cd26 (2026-12-26 22:44:15 UTC)။
- GitHub compare အရ Production deployment သည် main ထက် 13 commits နောက်ကျနေသည်။ ကွာဟချက်တွင် GRN role/permission-aware UI gating၊ staff-login၊ POS product search နှင့် module read permission ဆိုင်ရာ ပြင်ဆင်ချက်များ ပါဝင်သည်။
- Production DB migration history တွင် Purchase Currency Foundation နှင့် classification permission migrations များ ပါဝင်သည်။ Read-only catalog query တွင် rpc_save_purchase_draft_currency_v1, rpc_purchase_lookup_v1 နှင့် rpc_classify_legacy_purchase_currency_v1 ရှိကြောင်း အတည်ပြုခဲ့သည်။ ယခင် Purchase Save RPC absence blocker ကို catalog-parity အဆင့်တွင် ပိတ်နိုင်သည်။ Runtime success နှင့် accounting/stock effect ကို E2E သက်သေမပြုပါ။
- Production deployment URL နှင့် erp2-seven.vercel.app တို့သည် HTTP 200 ပြန်ပေးသည်။ /login, /admin/products, /inventory, /pos routes များလည်း HTTP 200 ဖြစ်သော်လည်း response သည် client-rendered Next.js shell ဖြစ်သည်။ Authenticated browser session မရှိသဖြင့် form controls၊ menu visibility၊ live data နှင့် transaction behavior ကို မစမ်းသပ်နိုင်ခဲ့ပါ။
- ထို့ကြောင့် Production UI/E2E verified procedure မရှိသေးပါ။ PDF မထုတ်သေးပါ။
- DB SELECT/catalog inspection နှင့် Vercel deployment inspection သာပြုလုပ်ခဲ့သည်။ App code၊ DB data/schema၊ migration၊ deployment သို့မဟုတ် Actions schedule မပြောင်းခဲ့ပါ။


## 2026-12-28 ပြန်လည်စစ်ဆေးမှု — Production deployment, main နှင့် DB parity

- GitHub main HEAD: `131632baa982d0a0717b5a4b5447356b112d0dbd` (2026-12-28 07:14:04 UTC)။
- လက်ရှိ Vercel Production deployment: `dpl_3jPXzADr1sJqHM7xPWTtK1k8hySS`, READY; deployed commit `1c0b9f886015f9612b077a83fdedc4f529b9cd26`။
- GitHub compare တွင် Production deployed commit မှ main သို့ `ahead_by=21` ဖြစ်သည်။ 2026-12-27 မှတ်တမ်းရှိ 13-commit ကွာဟချက်သည် ယခု မမှန်တော့ပါ။
- Vercel project security metadata တွင် SSO protection enabled ဖြစ်ပြီး deployment type သည် `all_except_custom_domains` ဖြစ်သည်။ သို့သော် browser access မှာ authenticated session နှင့် hydrated UI ကို မရရှိသေးပါ။ ထို့ကြောင့် SSO setting တစ်ခုတည်းကြောင့်သာ မရဟု အတည်မပြုပါ။
- RetailERP Supabase project `cyxunjciqhwifogxvehy` သည် `ACTIVE_HEALTHY`, PostgreSQL 17.11.0.003 ဖြစ်သည်။
- Production migration history တွင် 2026-12-28 အထိ POS idempotency actor ownership၊ contact dual mutation permission၊ shipment transaction currency capture၊ HR salary confidentiality၊ inventory/shipment/product server pagination ဆိုင်ရာ migrations များ ပါဝင်သည်။
- Read-only `pg_proc` query တွင် `rpc_save_purchase_draft_currency_v1`, `rpc_purchase_lookup_v1`, `rpc_classify_legacy_purchase_currency_v1`, `rpc_create_product_manual`, `rpc_admin_products_page_v1`, `rpc_post_opening_stock`, `rpc_pos_products_search_v1` နှင့် `rpc_post_pos_sale_from_draft_v2` တို့ကို တွေ့ရှိပြီး `authenticated` role အတွက် EXECUTE privilege ရှိကြောင်း catalog check ပြသည်။ ယင်းသည် runtime success သို့မဟုတ် role-specific UI access ကို သက်သေမပြုပါ။
- အရေးကြီး: 2026-12-27 ရက်က မှတ်တမ်းတင်ခဲ့သော Purchase save RPC absence ကို ယခု catalog parity စစ်ဆေးမှုဖြင့် ဖြေရှင်းပြီးဖြစ်သည်။ Purchase E2E၊ stock effect၊ AP/ledger effect ကို မစမ်းသပ်ရသေးပါ။
- Current main source တွင် Product page သည် product create/update/archive၊ category lookup နှင့် Opening Stock post/reverse handlers ပါရှိသည်။ Purchase page သည် Purchase list/lookup နှင့် currency draft save RPC ကို ခေါ်သည်။ ဤအရာများသည် main source evidence သာဖြစ်ပြီး Production deployed UI label/behavior အဖြစ် မယူဆရ။
- Browser တွင် `https://erp2-seven.vercel.app/login` ဖွင့်စစ်ရာ web access error ဖြစ်သည်။ Login form submit၊ role-based navigation၊ transaction save/post နှင့် ledger/stock effects မစမ်းသပ်နိုင်ခဲ့ပါ။
- လက်ရှိအချိန်တွင် Production UI/E2E verified procedure မရှိသေးသဖြင့် လုပ်ငန်းစဉ်အဆင့်ဆင့်၊ screenshot-based guide နှင့် PDF မထုတ်ပြန်ပါ။
