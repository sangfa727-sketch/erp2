# Stailla Accounting Control — Beginner User Guide

ဤနေရာသည် Stailla ကို စာရင်းကိုင်နည်းပညာ မကျွမ်းကျင်သေးသော လုပ်ငန်းရှင်၊ စာရင်းကိုင်နှင့် ဝန်ထမ်းများ ကိုယ်တိုင်အသုံးပြုနိုင်ရန် ရည်ရွယ်သည့် User Guide ၏ အရင်းအမြစ်ဖြစ်သည်။

**အရေးကြီးသော စည်းမျဉ်း:** လက်ရှိ Application ထဲတွင် အမှန်တကယ်ရှိပြီး၊ လုပ်ငန်းစဉ်တစ်ခုလုံးကို သက်သေအထောက်အထားဖြင့် စမ်းသပ်အတည်ပြုထားသော လုပ်ဆောင်ချက်များကိုသာ အသုံးပြုနည်းအဖြစ် ထည့်သွင်းရမည်။ Menu သို့မဟုတ် Page ရှိရုံဖြင့် Feature ကို အသုံးပြုနိုင်သည်ဟု မဆိုရ။

## Guide ရေးသားခြင်းနှင့် အတည်ပြုခြင်း

Guide တစ်ခုစီတွင် အောက်ပါ metadata ကို ထည့်ပါ။

```md
<!-- covers: /pos, /sales -->
<!-- guide-status: partial -->
<!-- verified-commit: <commit-sha> -->
```

- `verified`: UI၊ permission၊ data persistence နှင့် သက်ဆိုင်ရာ business workflow ကို စမ်းသပ်ပြီး အတည်ပြုထားသည်။
- `partial`: အချို့အဆင့်သာ အလုပ်လုပ်သည်။ အသုံးပြုနိုင်သည့် scope နှင့် ကန့်သတ်ချက်ကို ရှင်းလင်းစွာ ဖော်ပြရမည်။
- `unavailable`: UI ရှိသော်လည်း လုပ်ဆောင်ချက်ကို အသုံးမပြုနိုင်သေးပါ။ လက်တွေ့အသုံးပြုနည်းအဖြစ် မရေးရ။
- Metadata မရှိပါက `unverified` ဟု သတ်မှတ်သည်။

## ကဏ္ဍအလိုက် Guide ဖန်တီးရန် အစီအစဉ်

အောက်ပါစာရင်းသည် စစ်ဆေးရမည့် candidate များသာဖြစ်ပြီး လက်ရှိအသုံးပြုနိုင်ကြောင်း အတည်ပြုချက် မဟုတ်ပါ။

1. စတင်အသုံးပြုခြင်း၊ Login နှင့် လုပ်ငန်းအကောင့်
2. Dashboard နှင့် နေ့စဉ်လုပ်ငန်းအခြေအနေ
3. ကုန်ပစ္စည်း၊ အမျိုးအစားနှင့် ဈေးနှုန်း
4. Supplier နှင့် အဝယ်စာရင်း (Purchase)
5. ကုန်ပစ္စည်းလက်ခံခြင်း (GRN) နှင့် Stock ဝင်ခြင်း
6. POS နှင့် အရောင်းစာရင်း (Sales)
7. Customer နှင့် အကြွေးရရန်စာရင်း (AR)
8. Supplier ပေးရန်စာရင်း (AP) နှင့် ငွေပေးချေမှု
9. Cash / Bank နှင့် ငွေစာရင်းညှိနှိုင်းခြင်း
10. ကုန်ပစ္စည်းပျက်စီးမှု၊ အပြန်အလှန်ပြန်အပ်မှု
11. Shipment နှင့် သယ်ယူပို့ဆောင်ရေးကုန်ကျစရိတ်
12. အသုံးစရိတ် (Expenses)
13. Reports နှင့် စာရင်းစစ်ဆေးခြင်း
14. ဝန်ထမ်း၊ Role နှင့် Permission
15. Company Settings နှင့် Currency

ကဏ္ဍတစ်ခုချင်းစီကို လက်ရှိ route၊ component၊ server-side action/API၊ database schema/migration၊ RLS/RPC၊ automated test နှင့် အတည်ပြုနိုင်သော manual test တို့ဖြင့် စစ်ဆေးပြီးမှ Guide အဖြစ် ထုတ်ဝေရမည်။

## Beginner Guide တစ်ခု၏ ပုံစံ

1. **ရည်ရွယ်ချက်** — ဒီအပိုင်းကို ဘာအတွက်သုံးသလဲ။
2. **မစတင်မီ** — လိုအပ်သော Role၊ Permission နှင့် အချက်အလက်များ။
3. **အဆင့်လိုက်လုပ်ဆောင်ပုံ** — ဘယ် Menu၊ ဘယ်ခလုတ်၊ ဘယ် Field ကို ဖြည့်ရမလဲ။
4. **စာရင်းထည့်သွင်းပုံ** — ဥပမာနှင့်အတူ Field တစ်ခုချင်း ရှင်းပြရန်။
5. **အောင်မြင်ကြောင်းစစ်ဆေးပုံ** — သိမ်းဆည်းမှု၊ လက်ကျန်နှင့် ဆက်စပ်စာရင်းများ။
6. **မှားယွင်းမှုဖြေရှင်းပုံ** — Error message နှင့် လုံခြုံသော ပြန်လည်ပြင်ဆင်နည်း။
7. **စာရင်းကိုင်ဆိုင်ရာ သတိပြုရန်** — Duplicate၊ Return၊ Partial payment၊ Period lock စသည်။
8. **ကန့်သတ်ချက်** — လက်ရှိမရသေးသော အပိုင်းကို တိတိကျကျ ဖော်ပြရန်။

## AI-assisted Guide Update — လက်တွေ့ကျသော လုပ်ငန်းစဉ်

GitHub Actions သည် ညစဉ် 22:00 MMT တွင် route inventory နှင့် guide coverage report ကို အလိုအလျောက်ထုတ်ပေးမည်။ ထို report သည် static evidence သာဖြစ်ပြီး runtime verification မဟုတ်ပါ။

AI-assisted update ကို အောက်ပါအဆင့်များဖြင့် ဆောင်ရွက်ရန် ဒီဇိုင်းချထားသည်။

1. Nightly report နှင့် commit diff ကို ဖတ်ရှု၍ ပြောင်းလဲသွားသော feature များကို ရှာဖွေမည်။
2. သက်ဆိုင်ရာ UI၊ server logic၊ database migration/RPC/RLS နှင့် test evidence ကို ပြန်စစ်မည်။
3. မပြည့်စုံသော evidence ရှိလျှင် Guide ကို မတိုးချဲ့ဘဲ `partial` သို့မဟုတ် `unverified` အဖြစ်ထားမည်။
4. အတည်ပြုထားသော လုပ်ဆောင်ချက်များအတွက်သာ Beginner Burmese draft ပြုလုပ်မည်။
5. Guide ပြောင်းလဲမှုကို သီးခြား PR အဖြစ်တင်ပြီး CI Green၊ diff audit နှင့် လူ၏ approval ရပြီးမှ merge လုပ်မည်။

**AI automation boundary:** လက်ရှိ workflow တွင် LLM API သို့မဟုတ် AI secret မသုံးပါ။ ထို့ကြောင့် ၎င်းသည် AI ကိုယ်တိုင် Guide ရေးသား/commit လုပ်သည်ဟု မဆိုပါ။ Nightly report ကို AI-assisted review အတွက် evidence အဖြစ် ထုတ်ပေးခြင်းသာ အလိုအလျောက်လုပ်သည်။ နောက်ပိုင်း LLM ချိတ်ဆက်မည်ဆိုပါက read-only source access၊ secret protection၊ draft-only PR နှင့် human approval ကို မဖြစ်မနေထားရမည်။

## လုံခြုံရေးနှင့် ထုတ်ဝေမှုစည်းမျဉ်း

- Production customer data၊ password၊ token၊ API key သို့မဟုတ် personal data ကို report/Guide ထဲ မထည့်ရ။
- Production တွင် destructive test မလုပ်ရ။ Approved test environment နှင့် သီးသန့် test records ကိုသာ အသုံးပြုရ။
- ငွေစာရင်း၊ Stock၊ AR/AP နှင့် Bank/Cash အတွက် happy path သာမက failure၊ duplicate၊ partial၊ reversal/return နှင့် period-lock behavior ကိုပါ စစ်ရမည်။
- CI Green တစ်ခုတည်းဖြင့် Feature ကို Verified မသတ်မှတ်ရ။
- Guide PR ကို application code PR နှင့် သီးခြားထားနိုင်သမျှ သီးခြားထားပြီး scope ကို ကျဉ်းမြောင်းစေရမည်။

## Nightly Audit

Workflow: `.github/workflows/stailla-user-guide-audit.yml`

Schedule: `30 15 * * *` UTC = **22:00 Myanmar Time (UTC+06:30)**.

GitHub scheduled events သည် load အလိုက် မိနစ်အနည်းငယ် နောက်ကျနိုင်သည်။ Report ကို Actions artifact အဖြစ် 30 ရက် သိမ်းဆည်းမည်။ Workflow သည် repository ကို read-only ဖြင့် စစ်ဆေးသည်။
