# Cashier — Production Read-only အသုံးပြုမှု

> **အခြေအနေ: Partial verification.** 2026-12-30 Production Cashier browser E2E တွင် read-only UI interactions 8 ခု PASS၊ 1 ခု FAIL ဖြစ်ခဲ့သည်။ ဤလမ်းညွှန်သည် login၊ search/filter၊ cart interaction နှင့် payment modal ကိုသာ ဖော်ပြသည်။ **ငွေရှင်း Confirm၊ Sale Post၊ Receipt persistence၊ Stock၊ Cash/Bank၊ AR သို့မဟုတ် Ledger result ကို အတည်မပြုထားပါ။**

## ၁။ Staff Login

စမ်းသပ်ထားသော Production Staff Login flow:

1. `/staff-login` ကိုဖွင့်ပါ။
2. ပထမအဆင့်တွင် Company Email ကို ထည့်ပါ။
3. `ဆက်လက်ဆောင်ရွက်မည်` ကိုနှိပ်ပါ။
4. ဒုတိယအဆင့်တွင် system က Company identity ကို ပြသသည်။
5. `ဝန်ထမ်း နာမည် / Username` input ထဲ Staff Username ထည့်ပါ။
6. မိမိ Staff PIN ကို numeric keypad ဖြင့် ထည့်ပါ။
7. Dashboard သို့ ရောက်ရှိခြင်းကို စစ်ဆေးပါ။

PIN/password/account secret များကို Guide၊ screenshot သို့မဟုတ် shared document ထဲ မရေးပါနှင့်။

## ၂။ POS — Product Search နှင့် Cart

Production read-only test ဖြင့် အောက်ပါ interaction များကို စစ်ဆေးထားသည်။

1. `/pos` ကိုဖွင့်ပါ။
2. Product search input ဖြင့် ကုန်ပစ္စည်းရှာပါ။
3. Product card ကိုနှိပ်၍ Cart ထဲထည့်ပါ။
4. Quantity တိုးရန် `တိုးမည်` ကိုနှိပ်ပါ။
5. မလိုသော item ကို `Remove` ဖြင့် ဖယ်ရှားပါ။

Cart add/change/remove သည် စမ်းသပ်မှုအတွင်း client-side interaction ဖြစ်ပြီး business-data write မရှိကြောင်း E2E က စစ်ဆေးထားသည်။ Cart ထဲထည့်ထားခြင်းသည် Sale တင်ပြီးပြီဟု မဆိုလိုပါ။

## ၃။ Customer Search

1. `/customers` ကိုဖွင့်ပါ။
2. Customer search input ဖြင့် ရှာဖွေပါ။

Production test သည် search interaction အောင်မြင်ကြောင်းသာ စစ်ဆေးထားသည်။ Customer အသစ်ဖန်တီးခြင်း၊ ပြင်ဆင်ခြင်း၊ Blacklist ပြောင်းခြင်းကို မစမ်းသပ်ထားပါ။

## ၄။ Payment Modal — Read-only

1. POS Cart ထဲတွင် Product ထည့်ပါ။
2. Checkout action မှ Payment modal ကိုဖွင့်ပါ။
3. `Customer ရွေးရန် နှိပ်ပါ` ကို အသုံးပြုနိုင်ကြောင်း စစ်ဆေးထားသည်။
4. `နာမည် / ဖုန်း ရှာပါ...` input ကို အသုံးပြုနိုင်ကြောင်း စစ်ဆေးထားသည်။
5. `Cash`, `Credit`, `Split` payment mode များအကြား ပြောင်းလဲနိုင်ကြောင်း စစ်ဆေးထားသည်။

**ဤနေရာတွင် ရပ်ပါ။** Confirm/ငွေရှင်းအတည်ပြု action ကို မနှိပ်ပါနှင့်။ ဤ test တွင် posting မလုပ်ထားသဖြင့် sale persistence၊ stock deduction၊ payment allocation၊ AR နှင့် ledger ကို မအတည်ပြုနိုင်ပါ။

Credit mode ကို UI option အဖြစ်သာ စမ်းသပ်ထားသည်။ Production posting RPC တွင် server-side credit-limit/blacklist enforcement မရှိသေးကြောင်း 2026-12-31 read-only DB inspection တွင် တွေ့ရှိထားသည်။ အသေးစိတ်ကို [Production Security Notes](./production-security-notes.md) တွင်ကြည့်ပါ။

## ၅။ GRN၊ Expenses၊ Sales Return နှင့် Sales Report — Filter Only

Production read-only browser test ဖြင့် အောက်ပါ filter/search interaction များကို စစ်ဆေးထားသည်။

- GRN: `GRN No / Supplier / PO` placeholder ပါသော search input။
- Expenses: date/month picker မှ month ရွေးချယ်ခြင်း။
- Sales Return: `Search Sales Returns` textbox။
- Sales Report: date picker မှ date ရွေးချယ်ခြင်း။

Filter ပြောင်းခြင်းသည် data write မဖြစ်ကြောင်း test က စစ်ဆေးထားသည်။ GRN create၊ expense save၊ sales return posting သို့မဟုတ် report export ကို မစမ်းသပ်ထားပါ။

## ၆။ Permission သည် Staff အလိုက်ကွာခြားသည်

Production test တွင် Cashier profile ၂ ခုကို စမ်းသပ်ရာ အောက်ပါ route access ကွာခြားချက်ကို တွေ့ရှိခဲ့သည်။

| Route | Profile A | Profile B |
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

ဤဇယားသည် စမ်းသပ်ထားသော profile ၂ ခုအတွက်သာဖြစ်ပြီး Cashier role အားလုံး၏ default permission ဟု မယူဆရ။ Permission မရှိသော route တွင် `/unauthorized` နှင့် `လုပ်ပိုင်ခွင့် မရှိပါ` heading ပြသကြောင်း စစ်ဆေးထားသည်။

## ၇။ စမ်းသပ်မှုရလဒ်နှင့် ကန့်သတ်ချက်

- Workflow run: [52723147701](https://github.com/sangfa727-sketch/erp2/actions/runs/52723147701)
- 9 tests အနက် 8 passed၊ 1 failed။
- Failed test သည် empty bank-account state စမ်းသပ်ရာ mocked bank response ကို browser request အဖြစ် မဖမ်းမိခြင်း (`interceptedBankReads = 0`) ဖြစ်သည်။ ဤအချက်သည် Production တွင် bank account မရှိကြောင်း သက်သေမဟုတ်ပါ။
- Test သည် read-only ဖြစ်သည်။ No business writes, no payment confirmation, no CRUD mutation။

## ၈။ မစမ်းသပ်ရသေးသော လုပ်ငန်းစဉ်များ

- POS payment Confirm / sale posting / receipt persistence။
- Stock deduction၊ Cash/Bank balance၊ AR balance၊ journal/ledger။
- Customer create/edit/delete/blacklist mutation။
- Product create/update/archive၊ Opening Stock။
- Purchase Save၊ GRN Save၊ good/damaged stock accounting။
- Empty bank account display behavior။

ဤအပိုင်းများအတွက် Production test အောင်မြင်ပြီး accounting reconciliation မပြီးမချင်း click-by-click guide မထုတ်ပြန်ရ။
