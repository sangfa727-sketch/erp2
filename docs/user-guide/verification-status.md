# Production Verification Status

နောက်ဆုံးစစ်ဆေးမှု: **2026-12-30**

## အကျဉ်းချုပ်

ဒီနေ့မှာ ပထမဆုံးအကြိမ် Authorized Production Cashier browser test ကို GitHub Actions မှတစ်ဆင့် အမှန်တကယ် run လုပ်နိုင်ခဲ့သည်။ Run 52723147701 တွင် read-only test ၉ ခုအနက် ၈ ခု PASS၊ ၁ ခု FAIL ဖြစ်သည်။ Login၊ route permission၊ search/filter၊ POS cart နှင့် payment modal interaction အချို့ကို အတည်ပြုနိုင်သည်။ **အရောင်း confirm/post သို့မဟုတ် financial transaction တစ်ခုမျှ မလုပ်ခဲ့ပါ။**

Production deployment သည် GitHub main ထက် ၃၈ commits နောက်ကျနေပြီး Customer finance redaction နှင့် POS credit-control changes များသည် main တွင်သာ ရှိသေးသည်။ Production DB ထဲတွင် သက်ဆိုင်ရာ migration များ မတွေ့ရသေးပါ။

## Repository နှင့် Deployment

- Repository: `sangfa727-sketch/erp2`
- Current main commit: `44487ad74955ae274ef5ccbbf3d6bd96eccf66bb` (2026-12-30 09:39:50 UTC)
- Current Production deployment: `dpl_3jPXzADr1sJqHM7xPWTtK1k8hySS`
- Deployment state: `READY`
- Deployment commit: `1c0b9f886015f9612b077a83fdedc4f529b9cd26`
- Deployment alias: https://erp2-seven.vercel.app
- Compare result: main is **38 commits ahead**, 0 behind the deployed commit.
- Deployment was created on 2026-12-26 22:44 UTC. No newer Production deployment appeared in the latest Vercel production deployment list.

Main-only changes must not be described as Production features until a new Production deployment and relevant Production DB migrations are confirmed.

## Production Browser Test — 2026-12-30

GitHub Actions run: https://github.com/sangfa727-sketch/erp2/actions/runs/52723147701

Workflow: Contact Creation Browser E2E  
Job: `production-cashier-permission-e2e`  
Result: **8 passed / 1 failed**. The workflow is not fully green.

### အောင်မြင်ခဲ့သော read-only checks

- Cashier login: company email ဖြင့် ပထမအဆင့်၊ company identity အလိုအလျောက်ပြပြီး staff username နှင့် PIN ဖြင့် ဒုတိယအဆင့် login။
- Cashier profile A: Dashboard, POS, Admin Products, Customers access; Inventory, Shipments, Employees, GRN, Expenses, Sales Return, Sales Report denied။
- Cashier profile B: Dashboard, POS, GRN, Customers, Expenses, Sales Return, Sales Report access; Admin Products, Inventory, Shipments, Employees denied။
- POS product search နှင့် Customer search။
- GRN search, Expenses month filter, Sales Return search, Sales Report date filter။
- POS cart မှ product add၊ quantity တိုး၊ remove — business-data write မဖြစ်ကြောင်း audit လုပ်ထားသည်။
- Customer selection နှင့် Cash/Credit/Split payment modal ကို read-only interaction ဖြင့် စစ်ဆေးထားသည်။
- Invalid payment inputs ကို local validation ဖြင့် ပယ်ချကြောင်း စစ်ဆေးထားသည်။

ဤ permission matrix သည် စမ်းသပ်ထားသော Cashier profile ၂ ခုအတွက်သာဖြစ်သည်။ Cashier အားလုံး၏ permission template ဟု မယူဆရ။

### Failed check

`empty bank account state is handled without Production data changes` test သည် browser က mocked empty-bank response ကို မရရှိခဲ့သောကြောင့် FAIL ဖြစ်သည်။ `interceptedBankReads = 0` ဖြစ်သည်။ ၎င်းသည် test interception/mock mismatch ဖြစ်နိုင်ပြီး Production bank-account state မှားနေကြောင်း သက်သေမပြပါ။ ထိုအပိုင်းကို unverified ထားသည်။

### မစမ်းသပ်ခဲ့သောအရာများ

- Payment modal မှ Confirm/checkout မနှိပ်ခဲ့ပါ။
- POS sale posting၊ receipt persistence၊ stock movement၊ Cash/Bank balance၊ AR balance နှင့် ledger ကို မစမ်းသပ်ခဲ့ပါ။
- Product create/update/archive၊ Opening Stock၊ Purchase save နှင့် GRN save မလုပ်ခဲ့ပါ။
- Customer create/edit/blacklist mutation မလုပ်ခဲ့ပါ။

## Production Database — Read-only

- Supabase project: RetailERP
- Project ID: `cyxunjciqhwifogxvehy`
- Status: `ACTIVE_HEALTHY`
- PostgreSQL: 17.11
- Applied migration count: 121
- Latest applied migration: `20261228094514`

### Purchase

Production DB တွင် `rpc_save_purchase_draft_currency_v1` ရှိပြီး authenticated EXECUTE privilege ရှိသည်။ Exact signature:

`p_purchase_id uuid, p_supplier_id uuid, p_items jsonb, p_amount_paid numeric, p_currency_code text`

Purchase Save RPC မရှိဟု ယခင် checkpoint များတွင် ရေးထားခြင်းကို ပယ်ဖျက်ရမည်။ သို့သော် Purchase UI Save/E2E ကို မစမ်းသပ်ရသေးပါ။

### POS customer picker နှင့် Customer directory — အရေးကြီးကွာခြားချက်

**POS customer picker:** Production deployment ၏ PaymentModal source သည် Customer list အတွက် `id,contact_name,phone` သာ select လုပ်သည်။ `credit_limit`, `current_balance`, `is_blacklisted` ကို POS customer picker client query တွင် မဖတ်ပါ။ ထို့ကြောင့် “POS Customer ရွေးချယ်ချိန်မှာ Client က Credit Limit/လက်ကျန်ကြွေး/Blacklist ကို မဖတ်တော့” ဆိုသည့် အချက်သည် customer-picker query အတွက် မှန်သည်။

**Customer directory:** Production deployment ၏ `src/app/customers/page.tsx` သည် `rpc_contacts_page_v1` ကို ခေါ်ပြီး Customer row တွင် current balance, credit limit, credit days နှင့် blacklist state ကို အသုံးပြု/ပြသသည်။ Production DB ၏ လက်ရှိ `rpc_contacts_page_v1` definition သည် AR permission ကို မစစ်ဘဲ အဆိုပါ finance fields များကို response ထဲ ထည့်ပေးနေသည်။ ထို့ကြောင့် Customer directory ၏ finance-field redaction ကို Production မှာ မအတည်ပြုနိုင်ဘဲ **အရေးကြီးသော permission/privacy gap** အဖြစ် မှတ်တမ်းတင်ထားသည်။

### POS credit control

Production DB ၏ လက်ရှိ `rpc_post_pos_sale_from_draft_v2` definition သည် Customer company/type validation နှင့် row lock လုပ်သော်လည်း `credit_limit`, `current_balance`, `is_blacklisted` ကို စစ်ဆေးသည့် guard မပါရှိပါ။

GitHub main တွင် `20261229130000_pos_credit_control_guard` migration နှင့် server-authoritative credit checks ပါဝင်လာသော်လည်း Production migration history တွင် ထို migration မရှိသေးပါ။ ထို့ကြောင့် Production credit-sale limit/blacklist enforcement ကို **မရှိသေး/မအတည်ပြုရသေး** ဟု သတ်မှတ်ပါ။ Production မှာ Credit sale လုပ်ငန်းစဉ်ကို လုံခြုံပြီးဖြစ်သည်ဟု မရေးရ။

### Main-only customer security updates

GitHub main တွင် အောက်ပါ migrations ရှိသော်လည်း Production DB migration list တွင် မတွေ့ရသေးပါ။

- `20261229130000_pos_credit_control_guard`
- `20261230170000_customer_only_profile_crud`
- `20261230180000_customer_directory_financial_redaction`

Main branch customer page သည် AR permission မရှိလျှင် finance fields ကို hide/redact လုပ်သည့် code ပါဝင်လာသည်။ ယင်းသည် Production deployment ထဲ မပါသေးပါ။ Guide task မှ migration apply မလုပ်ရ။

## Feature Matrix

| Feature | Production UI evidence | Production DB evidence | Guide အဆင့် |
|---|---|---|---|
| Staff Login | Browser test PASS | Auth path အသုံးပြု | Partial |
| Cashier route permission | Profile ၂ ခုအတွက် read-only PASS | Module permission routines | Partial |
| POS product/customer search | Browser test PASS | Read RPCs | Partial |
| POS cart add/change/remove | Browser test PASS, no business writes | No posting | Partial |
| Payment modal Cash/Credit/Split | Read-only UI interaction PASS | Posting RPC exists | Partial |
| Empty bank account UI | Test FAIL at mocked-response interception | Bank routines exist | Unverified |
| POS credit limit/blacklist enforcement | No transaction test | Current deployed RPC definition lacks these guards | Security blocker |
| Customer directory finance redaction | Deployed UI uses finance fields | Current RPC returns finance fields without AR gate | Security blocker |
| Product / Opening Stock | Not E2E tested | Related RPCs exist | Unverified |
| Purchase Save | Not E2E tested | Exact RPC exists | Unverified |
| GRN Save | Not E2E tested | Related RPCs exist | Unverified |
| Stock/Cash/Bank/AR/AP/Ledger result | Not tested | Routines exist | Unverified |

## မပြုလုပ်ခဲ့သောအရာများ

- Production DB တွင် SELECT/catalog inspection သာပြုလုပ်ခဲ့သည်။ INSERT/UPDATE/DELETE/DDL မလုပ်ခဲ့ပါ။
- Migration apply၊ RPC/RLS ပြင်ဆင်ခြင်း မလုပ်ခဲ့ပါ။
- App code၊ production settings၊ deployment နှင့် GitHub Actions schedule မပြောင်းခဲ့ပါ။
- Production transaction၊ CRUD mutation၊ payment confirm မလုပ်ခဲ့ပါ။
- PDF မထုတ်ခဲ့ပါ။ Full end-to-end business procedure မအတည်ပြုရသေးသောကြောင့်ဖြစ်သည်။

## နောက်တစ်ဆင့်

1. Customer directory finance redaction နှင့် POS server-side credit control ကို Production တွင် အမှန်တကယ်ရရှိပြီးကြောင်း deployment + migration + authenticated test ဖြင့် အတည်ပြုရန်။ Guide task မှ migration apply မလုပ်ရ။
2. Failed empty-bank read-only test ကို mock/route interception အကြောင်းရင်းရှာပြီး ပြန်စမ်းရန်။
3. Product Master / Opening Stock ကို controlled test ဖြင့် စစ်ရန်။
4. Purchase → GRN → stock → AP/ledger ကို E2E စစ်ရန်။
5. POS checkout ကို သီးခြားခွင့်ပြုထားသော test account/data ဖြင့်သာ စမ်းပြီး receipt၊ stock၊ cash/bank၊ AR နှင့် ledger ကို reconcile လုပ်ရန်။
6. အတည်ပြုထားသော procedure များကိုသာ PDF ထုတ်ရန်။
