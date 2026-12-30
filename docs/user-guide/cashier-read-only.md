# Cashier — Production Read-only အသုံးပြုမှု

> **အခြေအနေ: Partial verification.** အောက်ပါအချက်များကို 2026-12-30 Production Cashier browser test ဖြင့် စစ်ဆေးထားသည်။ ဤလမ်းညွှန်သည် login၊ read-only search/filter၊ cart နှင့် payment modal ကိုသာ ဖော်ပြသည်။ **ငွေရှင်း Confirm၊ Sale Post၊ Receipt၊ Stock၊ Cash/Bank၊ AR သို့မဟုတ် Ledger result ကို အတည်မပြုထားပါ။**

## ၁။ Staff Login

စမ်းသပ်ထားသော Production Staff Login flow:

1. `/staff-login` ကိုဖွင့်ပါ။
2. ပထမအဆင့်တွင် `company name or owner@company.com` placeholder ပါသော input ထဲ Company Email ကိုထည့်ပါ။
3. `ဆက်လက်ဆောင်ရွက်မည်` ကိုနှိပ်ပါ။
4. ဒုတိယအဆင့်တွင် Company identity ကို system က အလိုအလျောက်ပြသသည်။
5. `ဝန်ထမ်း နာမည် / Username` input ထဲ Staff Username ထည့်ပါ။
6. မိမိ Staff PIN ကို numeric keypad ဖြင့် ထည့်ပါ။
7. Dashboard သို့ ရောက်ရှိခြင်းကို စစ်ဆေးပါ။

PIN၊ password သို့မဟုတ် account secret များကို ဤ Guide၊ screenshot သို့မဟုတ် shared document ထဲ မရေးပါနှင့်။

## ၂။ POS — Product Search နှင့် Cart

Production read-only test ဖြင့် အောက်ပါ interaction များကို အတည်ပြုထားသည်။

1. `/pos` ကိုဖွင့်ပါ။
2. Product search input ကို အသုံးပြုပြီး ကုန်ပစ္စည်းရှာပါ။
3. Product card ကိုနှိပ်၍ Cart ထဲထည့်ပါ။
4. Cart ထဲရှိ quantity တိုးရန် `တိုးမည်` ကိုနှိပ်ပါ။
5. မလိုသော item ကို `Remove` ဖြင့် ဖယ်ရှားပါ။

ဤ cart add/change/remove လုပ်ဆောင်ချက်များသည် browser state အတွင်းသာဖြစ်ပြီး စမ်းသပ်မှုတွင် business-data write request မရှိကြောင်း စစ်ဆေးထားသည်။ Cart ထဲထည့်ထားခြင်းသည် Sale တင်ပြီးပြီဟု မဆိုလိုပါ။

## ၃။ Customer Search

1. `/customers` ကိုဖွင့်ပါ။
2. Customer search input ကို အသုံးပြုပြီး ရှာဖွေပါ။

Production test သည် search request အောင်မြင်ကြောင်းသာ စစ်ဆေးထားသည်။ Customer အသစ်ဖန်တီးခြင်း၊ ပြင်ဆင်ခြင်း၊ Blacklist ပြောင်းခြင်းကို မစမ်းသပ်ထားပါ။

## ၄။ Payment Modal — Read-only စစ်ဆေးထားသောအပိုင်း

1. POS Cart ထဲတွင် Product ထည့်ပါ။
2. Checkout action မှ Payment modal ကိုဖွင့်ပါ။
3. Customer ရွေးချယ်ရန် `Customer ရွေးရန် နှိပ်ပါ` ကို အသုံးပြုနိုင်ကြောင်း စစ်ဆေးထားသည်။
4. Customer ရှာရန် `နာမည် / ဖုန်း ရှာပါ...` input ကို အသုံးပြုနိုင်ကြောင်း စစ်ဆေးထားသည်။
5. `Cash`, `Credit`, `Split` payment mode များအကြား ပြောင်းလဲနိုင်ကြောင်း စစ်ဆေးထားသည်။

**ဤနေရာတွင် ရပ်ပါ။** `Confirm` / ငွေရှင်းအတည်ပြု action ကို မနှိပ်ပါနှင့်။ ဤ run တွင် posting မလုပ်ထားသဖြင့် sale persistence၊ stock deduction၊ payment allocation၊ AR နှင့် ledger ကို မအတည်ပြုနိုင်ပါ။

### Customer finance data အတွက် အရေးကြီးသတိပေးချက်

- POS PaymentModal ၏ Customer picker query သည် `id,contact_name,phone` ကိုသာ ဖတ်သည်။ Credit Limit၊ လက်ကျန်ကြွေးနှင့် Blacklist fields များကို POS picker client query မှ မဖတ်ပါ။
- သို့သော် Customer directory (`/customers`) ၏ လက်ရှိ Production RPC သည် finance fields များကို AR permission မစစ်ဘဲ ပြန်ပေးနေသည်။ ထို့ကြောင့် POS picker အတွက် မှန်ကန်သောအချက်ကို Customer directory အတွက် အထွေထွေမချဲ့ဆိုရ။
- လက်ရှိ Production POS posting RPC တွင် server-side Credit Limit/Blacklist guard မပါရှိသေးကြောင်း DB function definition မှ တွေ့ရှိရသည်။ Credit sale ကို limit/blacklist အရ လုံခြုံစွာကာကွယ်ထားသည်ဟု မယူဆပါနှင့်။ Engineering fix သည် main branch တွင်သာရှိပြီး Production deployment/migration မရောက်သေးပါ။

## ၅။ GRN၊ Expenses၊ Sales Return နှင့် Sales Report — Filter Only

Production read-only browser test ဖြင့် အောက်ပါ filter/search interaction များကို စစ်ဆေးထားသည်။

- GRN: `GRN No / Supplier / PO` placeholder ပါသော search input။
- Expenses: date/month picker မှ month ရွေးချယ်ခြင်း။
- Sales Return: `Search Sales Returns` textbox။
- Sales Report: date picker မှ date ရွေးချယ်ခြင်း။

Filter ပြောင်းခြင်းဖြင့် data write မဖြစ်ကြောင်း test က စစ်ဆေးထားသည်။ GRN create၊ expense save၊ sales return posting သို့မဟုတ် report export ကို မစမ်းသပ်ထားပါ။

## ၆။ Permission သည် Staff အလိုက်ကွာခြားသည်

Production test တွင် Cashier profile ၂ မျိုးကို စစ်ဆေးရာ:

| Route | Cashier profile A | Cashier profile B |
|---|---|---|
| Dashboard | ခွင့်ပြု | ခွင့်ပြု |
| POS | ခွင့်ပြု | ခွင့်ပြု |
| Customers | ခွင့်ပြု | ခွင့်ပြု |
| Admin Products | ခွင့်ပြု | ပိတ်ထား |
| GRN | ပိတ်ထား | ခွင့်ပြု |
| Expenses | ပိတ်ထား | ခွင့်ပြု |
| Sales Return | ပိတ်ထား | ခွင့်ပြု |
| Sales Report | ပိတ်ထား | ခွင့်ပြု |
| Inventory | ပိတ်ထား | ပိတ်ထား |
| Shipments | ပိတ်ထား | ပိတ်ထား |
| Employees | ပိတ်ထား | ပိတ်ထား |

ဤဇယားသည် စမ်းသပ်ထားသော profile ၂ ခုအတွက်သာဖြစ်ပြီး Cashier role အားလုံး၏ default permission ဟု မယူဆရ။ Permission မရှိသော route သို့ဝင်ပါက `/unauthorized` နှင့် `လုပ်ပိုင်ခွင့် မရှိပါ` heading ကို ပြသကြောင်း စစ်ဆေးထားသည်။

## ၇။ စစ်ဆေးမှုရလဒ်နှင့် ကန့်သတ်ချက်

- Production Actions run 52723147701: 8 passed / 1 failed။
- Failed test သည် empty bank-account state ကို စမ်းသပ်ရာ mocked bank response ကို browser request အဖြစ် မဖမ်းမိခြင်း (`interceptedBankReads = 0`) ဖြစ်သည်။ Test harness issue ဖြစ်နိုင်ပြီး Production မှာ bank account မရှိကြောင်း သက်သေမဟုတ်ပါ။
- ဤ run သည် read-only ဖြစ်သည်။ No business writes, no payment confirmation, no CRUD mutation။
- POS credit-control server enforcement နှင့် Customer directory finance redaction ကို Production မှာ မအတည်ပြုနိုင်သေးပါ။

## ၈။ မစမ်းသပ်ရသေးသော လုပ်ငန်းစဉ်များ

- POS payment Confirm / sale posting / receipt persistence။
- Stock deduction၊ Cash/Bank balance၊ AR balance၊ journal/ledger။
- Customer create/edit/delete/blacklist mutation။
- Product create/update/archive၊ Opening Stock။
- Purchase Save၊ GRN Save၊ good/damaged stock accounting။
- Empty bank account display behavior။

ဤအပိုင်းများအတွက် Production test အောင်မြင်ပြီး accounting reconciliation မပြီးမချင်း click-by-click guide မထုတ်ပြန်ရ။
