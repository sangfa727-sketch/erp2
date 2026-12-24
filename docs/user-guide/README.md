# Stailla Accounting Control — Beginner User Guide

ဤနေရာသည် Stailla ကို လုပ်ငန်းရှင်၊ စာရင်းကိုင်နှင့် ဝန်ထမ်းများ ကိုယ်တိုင်အသုံးပြုနိုင်ရန် မြန်မာဘာသာဖြင့် လမ်းညွှန်ပေးမည့် အဓိက documentation ဖြစ်သည်။

> **အရေးကြီး:** Production Application ထဲတွင် အမှန်တကယ်ဝင်ရောက်နိုင်ပြီး၊ workflow ကို သက်သေအထောက်အထားဖြင့် စမ်းသပ်အတည်ပြုထားသော လုပ်ဆောင်ချက်များကိုသာ အသုံးပြုနည်းအဖြစ် ထည့်သွင်းမည်။ Menu/Page source ရှိရုံ၊ Database routine ရှိရုံ၊ CI Green ဖြစ်ရုံဖြင့် Production feature အဖြစ် မသတ်မှတ်ပါ။

## Guide ရေးသားခြင်းနှင့် အတည်ပြုခြင်း

Guide တစ်ခုစီတွင် အောက်ပါ metadata ကို ထည့်ပါ။

```md
<!-- covers: /pos, /sales -->
<!-- guide-status: partial -->
<!-- verified-commit: <commit-sha> -->
```

- `verified`: Production UI၊ role/permission၊ data persistence နှင့် သက်ဆိုင်ရာ business workflow ကို စမ်းသပ်ပြီး stock/ledger effect အပါအဝင် အတည်ပြုထားသည်။
- `partial`: အချို့အဆင့်သာ အလုပ်လုပ်သည်။ အတည်ပြုထားသည့် scope နှင့် ကန့်သတ်ချက်ကို ရှင်းလင်းစွာ ဖော်ပြရမည်။
- `unavailable`: UI ရှိသော်လည်း လုပ်ဆောင်ချက်ကို အသုံးမပြုနိုင်သေးပါ။ အသုံးပြုနည်းအဖြစ် မရေးရ။
- Metadata မရှိပါက `unverified` ဟု သတ်မှတ်သည်။

## ကဏ္ဍအလိုက် Guide အညွှန်း

အောက်ပါအချက်များသည် စစ်ဆေးရမည့် candidate များဖြစ်ပြီး Production အသုံးပြုနိုင်ကြောင်း အတည်ပြုချက် မဟုတ်ပါ။

| ကဏ္ဍ | လက်ရှိအခြေအနေ |
|---|---|
| Login / Signup / Staff Login | Source တွင် UI flow တွေ့ရှိ; Production UI စမ်းသပ်မှု မပြီးသေး |
| Dashboard | Source တွင် dashboard data loading နှင့် KPI UI တွေ့ရှိ; runtime result မစစ်ရသေး |
| Product Master / Category | Source နှင့် DB routine အမည်တချို့ ကိုက်ညီ; Production UI/E2E မစစ်ရသေး |
| Opening Stock | Source နှင့် DB post/reverse routine တွေ့ရှိ; posting result မစမ်းသပ်ရသေး |
| Inventory Adjustment | Source နှင့် DB post/reverse routine တွေ့ရှိ; posting result မစမ်းသပ်ရသေး |
| Purchase / GRN | Source တွင် UI/RPC calls တွေ့ရှိ; Production DB parity ကို အပြည့်အဝ မအတည်ပြုနိုင်သေး |
| POS Sales | Source နှင့် DB posting routine တွေ့ရှိ; Production UI/posting မစမ်းသပ်ရသေး |
| AR / AP / Expenses / Money Flow | Source routes တွေ့ရှိ; Production UI နှင့် ledger reconciliation မပြီးသေး |
| Reports / Audit / Settings | Source routes/navigation တွေ့ရှိ; role-specific Production access မစစ်ရသေး |

### Guide တစ်ခု၏ ပုံစံ

1. **ရည်ရွယ်ချက်** — ဒီအပိုင်းကို ဘာအတွက်သုံးသလဲ။
2. **မစတင်မီ** — လိုအပ်သော Role၊ Permission နှင့် အချက်အလက်များ။
3. **အဆင့်လိုက်လုပ်ဆောင်ပုံ** — Production UI မှ အတည်ပြုထားသော Menu၊ Button၊ Field များကိုသာ အသုံးပြုရန်။
4. **စာရင်းထည့်သွင်းပုံ** — Field တစ်ခုချင်းနှင့် မှန်ကန်သော ဥပမာ။
5. **အောင်မြင်ကြောင်းစစ်ဆေးပုံ** — သိမ်းဆည်းမှု၊ လက်ကျန်နှင့် ဆက်စပ်စာရင်းများ။
6. **မှားယွင်းမှုဖြေရှင်းပုံ** — Error message နှင့် လုံခြုံသော ပြန်လည်ပြင်ဆင်နည်း။
7. **စာရင်းကိုင်ဆိုင်ရာ သတိပြုရန်** — Duplicate၊ Return၊ Partial payment၊ Period lock စသည်။
8. **ကန့်သတ်ချက်** — မရသေးသော၊ မစစ်ရသေးသော၊ Permission ပိတ်ထားသောအပိုင်း။

## ဆက်စပ်မှတ်တမ်းများ

- [Production Verification Status](./verification-status.md)
- [Changelog](./CHANGELOG.md)

## 2026-12-24 စစ်ဆေးမှုရလဒ်

### Repository / Source

- Repository: [sangfa727-sketch/erp2](https://github.com/sangfa727-sketch/erp2)
- စစ်ဆေးခဲ့သော main source commit: `82d5aa88801c9338409da697d04df7f13f4fb5c6`
- Stack: Next.js App Router, React, TypeScript, Supabase။
- Sidebar source တွင် Dashboard, POS, Products, Inventory, GRN, Customers, Suppliers, Employees, Purchases, Shipments, Damaged Stock, Bank Accounts, Money Flow, AR, AP, Expenses, Sales Return, Sales Reports, Audit နှင့် Settings navigation entries တွေ့ရှိသည်။ Permission နှင့် hidden-menu filtering ရှိသဖြင့် user တိုင်းမြင်ရမည်ဟု မဆိုနိုင်ပါ။
- Product, Inventory Adjustment, Opening Stock, Purchase, GRN, POS, AR/AP, Expenses နှင့် Money Flow page source များကို ဖတ်ရှုစစ်ဆေးခဲ့သည်။

### Production Database — Read-only

- Supabase project: `RetailERP` (`cyxunjciqhwifogxvehy`), status `ACTIVE_HEALTHY`။
- Migration history ထိပ်ဆုံး version များတွင် `20261224042222`, `20261224042131`, `20261223100000` ပါဝင်သည်။
- စစ်ဆေးခဲ့သော table များထဲတွင် `companies`, `products`, `purchases`, `purchase_items`, `contacts`, `transactions`, `bank_accounts`, `inventory_adjustment_entries` တို့ကို တွေ့ရှိသည်။
- တွေ့ရှိသော routine များ: `rpc_create_product_manual`, `rpc_update_product_manual`, `rpc_post_opening_stock`, `rpc_reverse_opening_stock`, `rpc_post_inventory_adjustment`, `rpc_reverse_inventory_adjustment`, `rpc_post_pos_sale_from_draft_v2`။
- ထို query တွင် မတွေ့ရှိသော routine များ: `rpc_save_purchase_draft_currency_v1`, `rpc_purchase_lookup_v1`။ သို့သော် Purchase page source က အဆိုပါ RPC များကို ခေါ်ဆိုထားသည်။ ထို့ကြောင့် Purchase workflow ကို Production အတွက် အသုံးပြုနိုင်သည်ဟု မကြေညာသေးပါ။ ဤအချက်သည် schema parity စစ်ဆေးမှုလိုအပ်သည့် blocker ဖြစ်သည်။

### Production UI access အကန့်အသတ်

ယခု run တွင် လက်ရှိ Production application ၏ အတည်ပြုထားသော URL ကို မရရှိခဲ့ပါ။ ယခင်သိရှိထားသော `https://erp2-seven.vercel.app` ကို web access ဖြင့် မဖွင့်နိုင်ခဲ့ပြီး ချိတ်ဆက်ထားသော Vercel account ၏ repository-filtered project list တွင်လည်း project မတွေ့ရှိခဲ့ပါ။ Authorized test account/session မရှိသဖြင့် authenticated UI၊ role-specific menu နှင့် end-to-end workflow ကို မစမ်းသပ်နိုင်ခဲ့ပါ။

**ထို့ကြောင့် ယခု README သည် verification checkpoint သာဖြစ်ပြီး၊ Product/Purchase/GRN/POS အတွက် လက်တွေ့အသုံးပြုနည်းအဆင့်ဆင့်ကို အတည်ပြုပြီးဟု မဆိုပါ။** Production UI ကို စစ်ဆေးနိုင်သည့်အခါ feature တစ်ခုချင်းစီအတွက် သက်သေပြပြီးမှ သီးခြား guide page များ ထည့်သွင်းမည်။

## AI-assisted Guide Update နှင့် Nightly Audit

Workflow: `.github/workflows/stailla-user-guide-audit.yml`

Schedule: `30 15 * * *` UTC = **22:00 Myanmar Time (UTC+06:30)**။

ဤ GitHub Actions workflow သည် route inventory နှင့် guide coverage ကို static source inspection ဖြင့် စစ်ဆေးပြီး report artifact ထုတ်ပေးခြင်းသာ လုပ်သည်။ **LLM က Guide ကို ကိုယ်တိုင်ရေးသားခြင်း၊ Production UI စမ်းသပ်ခြင်း သို့မဟုတ် Production workflow အလုပ်လုပ်ကြောင်း အတည်ပြုခြင်း မဟုတ်ပါ။** GitHub scheduled run သည် load အလိုက် နောက်ကျနိုင်သည်။ Report ကို artifact အဖြစ် 30 ရက် ထိန်းသိမ်းသည်။

## လုံခြုံရေးနှင့် Documentation-only စည်းမျဉ်း

- Production customer data၊ password၊ token၊ API key သို့မဟုတ် personal data ကို Guide ထဲ မထည့်ရ။
- ဤ Guide maintenance run တွင် Production DB ကို read-only ဖြင့်သာ စစ်ဆေးရန်။ CRUD test မလုပ်ရ။
- Schema၊ data၊ migration၊ RPC၊ RLS၊ production settings၊ deployment နှင့် GitHub Actions schedule မပြောင်းရ။
- ငွေစာရင်း၊ Stock၊ AR/AP နှင့် Bank/Cash အတွက် happy path သာမက failure၊ duplicate၊ partial၊ reversal/return နှင့် period-lock behavior ကိုပါ စစ်ဆေးပြီးမှ workflow verified ဟု သတ်မှတ်ရမည်။
- CI Green တစ်ခုတည်းဖြင့် Production workflow verified မသတ်မှတ်ရ။
- Documentation-only ပြောင်းလဲမှုကို repository permission နှင့် branch protection ခွင့်ပြုပါက တိုက်ရိုက် commit လုပ်ရန်။ PR မဖန်တီးရ၊ merge approval မတောင်းရ။ Direct commit ပိတ်ထားပါက blocker ကို report လုပ်ပြီး draft ကိုသာ ပြင်ဆင်ထားရန်။

## Changelog

### 2026-12-24
- လက်ရှိ main source နှင့် RetailERP Production Supabase metadata ကို read-only စစ်ဆေးခဲ့သည်။
- Navigation နှင့် အဓိက module source files များကို inventory လုပ်ခဲ့သည်။
- Purchase source/Production DB RPC parity မကိုက်ညီနိုင်သည့်အချက်ကို မှတ်တမ်းတင်ခဲ့သည်။
- Production UI access မရသေးသောကြောင့် workflow guides ကို verified ဟု မထုတ်ပြန်ခဲ့ပါ။
