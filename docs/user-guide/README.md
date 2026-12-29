# Stailla Accounting Control — Beginner User Guide

ဤစာတမ်းသည် Stailla Accounting Control ကို မြန်မာဘာသာဖြင့် လေ့လာအသုံးပြုနိုင်ရန် ပြုစုထားသော User Guide အညွှန်းဖြစ်သည်။

> **အရေးကြီး:** Production deployment နှင့် ချိတ်ဆက်ထားသော source နှင့် Database ကို စစ်ဆေးထားသော်လည်း authenticated Production UI ကို ယခု run တွင် ဝင်ရောက်စစ်ဆေးနိုင်ခြင်း မရှိပါ။ Source၊ DB routine နှင့် migration ရှိရုံဖြင့် user workflow အောင်မြင်သည်ဟု မသတ်မှတ်ပါ။

## လက်ရှိအခြေအနေ — 2026-12-29

**Production end-to-end workflow အဖြစ် အတည်ပြုပြီးသော procedure မရှိသေးပါ။**

စစ်ဆေးခဲ့သည့်အရာများ —
- Vercel Production deployment record နှင့် exact Git commit။
- ထို deployment commit အောက်ရှိ Product Master၊ Purchase၊ GRN၊ POS နှင့် Inventory page source။
- လက်ရှိ GitHub main source နှင့် Production deployment source ကွာဟချက်။
- RetailERP Supabase Production project status၊ migration history၊ RPC signature နှင့် authenticated EXECUTE privilege။
- Production URL ကို public browser ဖြင့် ဖွင့်စစ်ခြင်း။ Authenticated UI ကို မရရှိခဲ့ပါ။

### Feature matrix

| Module | Deployed source | Production DB evidence | UI / E2E |
|---|---|---|---|
| Product Master | Create/update/archive path ရှိ | Manual product routines ရှိ၊ authenticated EXECUTE ရှိ | မစစ်ရသေး |
| Opening Stock | Product page တွင် Opening action၊ post/reverse path ရှိ | Post/reverse routines ရှိ | မစစ်ရသေး |
| Inventory Adjustment | Adjustment/reversal path ရှိ | Post/reverse routines ရှိ | မစစ်ရသေး |
| Purchase | List/lookup/save/delete/currency classification source path ရှိ | Exact routines ရှိ၊ authenticated EXECUTE ရှိ | မစစ်ရသေး |
| GRN | MMK PO selection guard၊ received/good/damaged validation ရှိ | Read/create/delete routines ရှိ | မစစ်ရသေး |
| POS Sales | Cart/payment/checkout source path ရှိ | Post/receipt/reversal routines ရှိ | မစစ်ရသေး |
| Bank Accounts | Current main source တွင် account UI path ရှိ | Bank/reconciliation routines ရှိ | Deployed UI မစစ်ရသေး |
| Shipment / AP | Current main source တွင် shipment/AP paths ရှိ | Shipment/AP routines ရှိ | Deployed UI မစစ်ရသေး |
| Audit Trail | Source route ရှိ | List routine ရှိ | မစစ်ရသေး |

ဤဇယားသည် အသုံးပြုခွင့်အတည်ပြုချက် မဟုတ်ပါ။ Role visibility၊ live Save/Post၊ stock balance၊ cash/bank၊ AR/AP နှင့် ledger effects များကို မစမ်းသပ်ရသေးပါ။

## Guide စာမျက်နှာများ

- [Production Verification Status](./verification-status.md) — Production deployment၊ main/deployment ကွာဟချက်၊ DB evidence နှင့် blocker။
- [Changelog](./CHANGELOG.md) — စစ်ဆေးမှုတစ်ကြိမ်ချင်း ပြောင်းလဲမှုမှတ်တမ်း။

Production UI နှင့် E2E အတည်ပြုမှုမရမချင်း Product setup၊ Purchase၊ GRN၊ POS၊ Bank နှင့် Accounting အတွက် ခန့်မှန်း click-by-click လမ်းညွှန် မထည့်ပါ။

## အတည်ပြုမှုအဆင့်

- **verified:** Production UI၊ role/permission၊ persistence၊ stock/ledger impact၊ duplicate/partial/reversal နှင့် failure paths အားလုံး စမ်းသပ်အတည်ပြုပြီး။
- **partial:** သတ်မှတ်ထားသော အပိုင်းတချို့သာ အတည်ပြုပြီး။
- **unavailable:** UI ရှိသော်လည်း အသုံးပြု၍မရကြောင်း အထောက်အထားရှိ။
- **unverified:** Production runtime evidence မလုံလောက်သေး။

## Guide တစ်ခုစီတွင် ပါဝင်ရမည့်အချက်များ

1. ရည်ရွယ်ချက်၊ အသုံးပြုခွင့်နှင့် prerequisites။
2. Production UI မှ အတည်ပြုထားသော menu/button/field အမည်များဖြင့် အဆင့်လိုက်လုပ်ဆောင်ပုံ။
3. Expected result နှင့် အောင်မြင်မှုစစ်ဆေးနည်း။
4. Error၊ ဖြစ်နိုင်သည့်အကြောင်းရင်းနှင့် လုံခြုံသော troubleshooting။
5. Stock၊ Cash/Bank၊ AR/AP၊ Ledger နှင့် Accounting Period သက်ရောက်မှု။
6. မရရှိသေးသော၊ မစစ်ရသေးသော သို့မဟုတ် permission ကန့်သတ်ချက်များ။

## Documentation-only လုံခြုံရေးစည်းမျဉ်း

- Production DB ကို read-only စစ်ဆေးရန်။ Customer data၊ password၊ token၊ API key သို့မဟုတ် personal data ကို Guide ထဲ မထည့်ရ။
- Application code၊ DB schema/data၊ migrations၊ RPC၊ RLS၊ production settings၊ deployment နှင့် GitHub Actions schedule မပြောင်းရ။
- CI Green သို့မဟုတ် source inspection တစ်ခုတည်းဖြင့် Production workflow verified မသတ်မှတ်ရ။
- Markdown သည် editable source of truth ဖြစ်သည်။ Verified procedural content မရှိသေးလျှင် PDF ကို အတည်ပြုပြီးသား guide ကဲ့သို့ မထုတ်ရ။
- Main branch direct commit ကို repository rules က ပိတ်ထားလျှင် PR မဖန်တီးဘဲ documentation-only branch တွင် draft ထားရန်။
