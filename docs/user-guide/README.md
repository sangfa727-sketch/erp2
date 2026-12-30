# Stailla Accounting Control — Beginner User Guide

ဤစာတမ်းသည် Stailla Accounting Control ကို မြန်မာဘာသာဖြင့် လေ့လာအသုံးပြုနိုင်ရန် ပြုစုထားသော User Guide ဖြစ်သည်။

> **အရေးကြီး:** Production deployment၊ live browser test နှင့် Production Database ကို သီးခြားစစ်ဆေးထားသည်။ Source code သို့မဟုတ် RPC ရှိရုံဖြင့် feature အလုပ်လုပ်သည်ဟု မသတ်မှတ်ပါ။ အတည်ပြုထားသောအပိုင်းနှင့် မစစ်ရသေးသောအပိုင်းကို ခွဲဖော်ပြထားသည်။

## နောက်ဆုံးစစ်ဆေးမှု — 2026-12-30

**Production မှာ Read-only Cashier UI interaction အချို့ကို အတည်ပြုနိုင်ခဲ့သည်။** သို့သော် Sale confirm/post၊ stock movement၊ cash/bank posting၊ AR/ledger outcome များကို မစမ်းသပ်ရသေးပါ။ ထို့ကြောင့် POS အရောင်းပြီးဆုံးလုပ်ငန်းစဉ်ကို verified ဟု မသတ်မှတ်ပါ။

### အတည်ပြုထားသော လမ်းညွှန်

- [Cashier — Read-only အသုံးပြုမှုနှင့် Permission](./cashier-read-only.md) — Production browser test ဖြင့် အတည်ပြုထားသော login၊ route access၊ search/filter၊ cart နှင့် payment modal ကိုသာ ဖော်ပြသည်။
- [Production Verification Status](./verification-status.md) — Deployment၊ DB၊ security gap နှင့် မသေချာမှုများ။
- [Changelog](./CHANGELOG.md) — စစ်ဆေးမှုနှင့် ပြင်ဆင်မှုမှတ်တမ်း။

### Feature အခြေအနေ

| Feature | လက်ရှိအထောက်အထား | Guide အဆင့် |
|---|---|---|
| Staff Login | Production browser test ဖြင့် login flow အောင်မြင် | Partial |
| Cashier role access | Cashier profile ၂ မျိုးအတွက် route permission စစ်ဆေးပြီး | Partial |
| POS product/customer search | Production read-only search အောင်မြင် | Partial |
| POS cart | Add / quantity change / remove ကို client-side အဖြစ် စစ်ဆေးပြီး | Partial |
| Cash / Credit / Split modal | Modal နှင့် customer selection ကို read-only စစ်ဆေးပြီး | Partial |
| GRN / Expenses / Sales Return / Sales Report filters | Read-only filter interaction စစ်ဆေးပြီး | Partial |
| POS sale confirm/post | မစမ်းသပ်ရသေး | Unverified |
| Product create / Opening Stock | မစမ်းသပ်ရသေး | Unverified |
| Purchase / GRN save | မစမ်းသပ်ရသေး | Unverified |
| Stock / Cash / Bank / AR / AP / Ledger effects | မစမ်းသပ်ရသေး | Unverified |
| Customer finance data redaction | Production DB routine တွင် finance fields များကို AR permission မစစ်ဘဲ ပြန်ပေးနေသည် | Security blocker |

## အတည်ပြုမှုအဆင့်

- **verified:** Production UI နှင့် သက်ဆိုင်ရာ persistence၊ accounting/stock effect၊ failure path ကို စမ်းသပ်ပြီး။
- **partial:** သတ်မှတ်ထားသော read-only/UI အပိုင်းသာ Production တွင် စမ်းသပ်ပြီး။
- **unavailable:** အသုံးမပြုနိုင်ကြောင်း အထောက်အထားရှိ။
- **unverified:** Production runtime evidence မလုံလောက်သေး။

## Documentation စည်းမျဉ်း

1. Production UI မှ အတည်ပြုထားသော label နှင့် step များကိုသာ အသုံးပြုရန်။
2. Read-only browser test ကို transaction posting test ဟု မယူဆရန်။
3. Production DB routine၊ migration၊ GitHub main source နှင့် deployed source ကို သီးခြားခွဲရန်။
4. မအတည်ပြုရသေးသောလုပ်ငန်းစဉ်များကို အသုံးပြုနည်းအဖြစ် မရေးရန်။
5. Markdown ကို editable source of truth အဖြစ်ထားရန်။ Verified procedure မလုံလောက်သေးလျှင် PDF မထုတ်ရန်။
6. User Guide အလုပ်အတွက် Production DB၊ app code၊ migrations၊ settings၊ deployments နှင့် Actions schedule မပြောင်းရန်။
