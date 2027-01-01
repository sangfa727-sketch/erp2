# Stailla Accounting Control — Beginner User Guide

ဤစာတမ်းသည် Stailla Accounting Control ကို လုပ်ငန်းရှင်၊ စာရင်းကိုင်နှင့် ဝန်ထမ်းများ အသုံးပြုရာတွင် အထောက်အကူပြုရန် မြန်မာဘာသာဖြင့် ပြုစုထားသော User Guide ၏ အညွှန်းဖြစ်သည်။

> **အရေးကြီး:** Repository source၊ Database routine သို့မဟုတ် migration ရှိရုံဖြင့် Production အသုံးပြုနိုင်သော feature ဟု မသတ်မှတ်ပါ။ Production UI ကို ဝင်ရောက်စစ်ဆေးပြီး UI label၊ role/permission၊ persistence၊ stock/ledger effect နှင့် error path ကို အတည်ပြုပြီးမှ လုပ်ဆောင်နည်းအဆင့်ဆင့်ကို ထုတ်ပြန်မည်။

## လက်ရှိအခြေအနေ — 2027-01-01

**နောက်ဆုံးပြန်လည်စစ်ဆေးမှုအရ Production Database တွင် Customer Finance Redaction နှင့် POS Credit Guard migrations များ Apply ဖြစ်ပြီး သက်ဆိုင်ရာ RPC definitions တွင် guard logic ကို တွေ့ရှိသည်။ သို့သော် Production Frontend Deployment သည် GitHub main ထက် **51 commits နောက်ကျနေပြီး** Authenticated Production UI/E2E ကို ယခု run တွင် မရရှိသေးပါ။ ထို့ကြောင့် end-to-end user workflow များကို verified ဟု မသတ်မှတ်ပါ။**



**Production end-to-end workflow အဖြစ် အတည်ပြုပြီးသော guide မရှိသေးပါ။** ယနေ့ repository နှင့် RetailERP Supabase Production project ကို read-only စစ်ဆေးနိုင်ခဲ့သော်လည်း authenticated Production UI ကို မဖွင့်နိုင်သေးပါ။ အောက်ပါအချက်များသည် source/database evidence သာဖြစ်ပြီး user လက်တွေ့လုပ်ဆောင်နည်း မဟုတ်ပါ။

| Module | လက်ရှိတွေ့ရှိချက် | Guide အခြေအနေ |
|---|---|---|
| Product Master | UI source တွင် create/update/archive နှင့် Opening Stock UI ပါရှိသည်။ DB တွင် manual product၊ opening-stock routines ရှိသည်။ | UI/E2E မစစ်ရသေး |
| Inventory Adjustment | UI/DB routines ရှိကြောင်း ယခင် source inventory တွင်တွေ့ရှိထားသည်။ ယနေ့ runtime workflow မစစ်ရသေး။ | မအတည်ပြုရသေး |
| Purchase | UI သည် page/lookup/delete/classification နှင့် save အတွက် RPC များခေါ်သည်။ Source က rpc_save_purchase_draft_currency_v1 ကိုခေါ်သော်လည်း Production DB တွင် အမည်တူ routine မတွေ့ပါ။ DB တွင် rpc_save_purchase_draft_v2 ရှိခြင်းက အစားထိုးအသုံးပြုနိုင်ကြောင်း မသက်သေပြပါ။ | Save workflow blocker; မရေးရသေး |
| GRN | UI သည် bounded read RPC များနှင့် rpc_create_grn_v2 ကိုခေါ်သည်။ Production DB တွင် ဆက်စပ် routine များရှိသည်။ Foreign-currency Purchase အတွက် GRN ကို UI source က ပိတ်ထားသည်။ | UI/E2E မစစ်ရသေး |
| POS Sales | POS UI နှင့် posting routine ရှိသည်။ | Runtime/ledger မစစ်ရသေး |
| Purchase Reconciliation | /purchase-reconciliation page source နှင့် DB prepare/review/list routines ရှိသည်။ သီးခြား permission လိုအပ်ပြီး annotation/review သည် Ledger၊ Stock၊ Payment ကို မပြင်ဆင်ကြောင်း page က ဖော်ပြသည်။ | Production route visibility/access မစစ်ရသေး |
| AR / AP / Expenses / Money Flow | Source routes နှင့် အချို့ DB routines ရှိသည်။ | End-to-end မစစ်ရသေး |
| Audit Trail | Page source နှင့် rpc_list_audit_trail ရှိသည်။ | Role/access နှင့် data presentation မစစ်ရသေး |

## 2027-01-01 အခြေအနေ ပြင်ဆင်ချက်

| အပိုင်း | လက်ရှိအထောက်အထား | အဓိပ္ပာယ် |
|---|---|---|
| Vercel Production | READY, commit `1c0b9f8` (2026-12-26 22:44 UTC) | Deployment healthy; UI session မရ |
| GitHub main | `0b8c8df3` | Production deployment ထက် 51 commits ရှေ့ |
| Customer finance redaction | Production RPC definition နှင့် migration ရှိ | DB-level permission redaction အတည်ပြု; UI/E2E မအတည်ပြု |
| POS credit guard | Production RPC definition နှင့် migration ရှိ | Server-side blacklist/credit-limit guard အတည်ပြု; sale posting E2E မအတည်ပြု |
| Purchase Save RPC | Exact routine ရှိ၊ authenticated EXECUTE ရှိ | Save workflow နှင့် Stock/AP effects မအတည်ပြု |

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
