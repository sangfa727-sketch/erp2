# Stailla Accounting Control — Beginner User Guide

ဤ User Guide သည် Stailla Accounting Control ကို မြန်မာဘာသာဖြင့် အသုံးပြုရန် ပြုစုထားသည်။ Production တွင် လက်တွေ့စမ်းသပ်အတည်ပြုထားသည့်အပိုင်းကိုသာ လုပ်ဆောင်နည်းအဖြစ် ဖော်ပြမည်။

> **အရေးကြီး:** GitHub main source၊ migration သို့မဟုတ် database routine ရှိရုံဖြင့် Production feature ဟု မသတ်မှတ်ပါ။ Production deployment၊ applied migration၊ authenticated UI၊ role permission နှင့် လုပ်ဆောင်ချက်၏ persistence/ledger effect ကို သီးခြားအတည်ပြုရမည်။

## နောက်ဆုံးစစ်ဆေးမှု — 2026-12-31

- GitHub main HEAD: `a80a6af22606fa06ce93b303ef9a5c8a027ce86f`။
- Vercel Production deployment: `dpl_3jPXzADr1sJqHM7xPWTtK1k8hySS`, READY, deployed commit `1c0b9f886015f9612b077a83fdedc4f529b9cd26`။
- Main သည် Production deployment ထက် **47 commits ahead** ဖြစ်သည်။
- RetailERP Supabase (`cyxunjciqhwifogxvehy`) သည် `ACTIVE_HEALTHY`, PostgreSQL 17.11 ဖြစ်သည်။ Applied migration history ၏ နောက်ဆုံး version သည် `20261228094514` ဖြစ်သည်။
- Production Cashier read-only E2E run `52723147701` သည် **8 passed / 1 failed** ဖြစ်သည်။ Failure သည် empty bank-account mocked response ကို browser request အဖြစ် မဖမ်းမိခြင်းဖြစ်သည်။
- Cashier read-only interaction guide ကိုသာ partial အဆင့်ဖြင့် ထုတ်ပြန်ထားသည်။ Sale confirm/post၊ payment settlement၊ stock movement နှင့် ledger result မပါဝင်ပါ။

## Guide စာမျက်နှာများ

- [Cashier — Production Read-only အသုံးပြုမှု](./cashier-read-only.md)
- [Production Security Notes](./production-security-notes.md)
- [Production Verification Status](./verification-status.md)
- [Changelog](./CHANGELOG.md)

## Feature အခြေအနေ အဓိပ္ပာယ်

- **Partial:** Production UI/read-only interaction အချို့ကို စမ်းသပ်ထားသော်လည်း transaction posting သို့မဟုတ် accounting reconciliation မပြီးသေး။
- **Verified:** UI၊ permission၊ persistence၊ stock/cash/AR/AP/ledger effect နှင့် သက်ဆိုင်ရာ failure/reversal paths ကို အတည်ပြုပြီး။
- **Unverified:** လက်ရှိ Production runtime evidence မလုံလောက်။
- **Not deployed:** ပြင်ဆင်ချက်သည် GitHub main တွင်သာရှိပြီး Production deployment/DB တွင် မရောက်သေး။

## Documentation စံနှုန်း

1. Production UI မှ အတည်ပြုထားသော label များကိုသာ အသုံးပြုရန်။
2. စမ်းသပ်မှုတွင် မလုပ်ခဲ့သော button/action ကို user လုပ်ဆောင်ရန် မညွှန်ကြားရန်။
3. Browser-only interaction ကို persisted business transaction ဟု မယူဆရန်။
4. Expected result တွင် UI response နှင့် database/accounting effect ကို သီးခြားခွဲရန်။
5. Error နှင့် troubleshooting ကို evidence ရှိမှ ရေးရန်။
6. Markdown ကို editable source အဖြစ်ထားရန်။ Verified full workflow မရှိသေးလျှင် PDF မထုတ်ရန်။

## Documentation-only လုံခြုံရေးစည်းမျဉ်း

- Production DB ကို SELECT/catalog inspection သာပြုလုပ်ရန်။
- Production transaction၊ CRUD mutation၊ migration apply၊ schema/data ပြင်ဆင်ခြင်း မလုပ်ရန်။
- Application code၊ production settings၊ deployment နှင့် GitHub Actions schedule မပြောင်းရန်။
- Password၊ PIN၊ token၊ API key သို့မဟုတ် customer personal data မထည့်ရန်။
- Direct main commit ကို branch protection က ပိတ်ထားလျှင် PR မဖန်တီးဘဲ documentation branch တွင်သာ သိမ်းဆည်းရန်.
