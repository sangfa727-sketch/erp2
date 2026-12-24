# Production Verification Status

နောက်ဆုံးစစ်ဆေးမှု: 2026-12-24

## အဓိကရလဒ်

GitHub source နှင့် RetailERP Production Supabase metadata ကို read-only စစ်ဆေးနိုင်ခဲ့သည်။ သို့သော် Production user-facing application ကို ဝင်ရောက်၍ UI labels၊ role-based visibility၊ data persistence နှင့် end-to-end workflows ကို အတည်မပြုနိုင်ခဲ့ပါ။ ထို့ကြောင့် ယခုအချိန်တွင် မည်သည့် workflow ကိုမျှ **Production workflow verified** ဟု မသတ်မှတ်ပါ။

## Repository / Source

- Repository: `sangfa727-sketch/erp2`
- စစ်ဆေးခဲ့သော main commit: `82d5aa88801c9338409da697d04df7f13f4fb5c6`
- Stack: Next.js App Router, React, TypeScript, Supabase။
- Sidebar source တွင် Dashboard, POS, Products, Inventory, GRN, Customers, Suppliers, Employees, Purchases, Shipments, Damaged Stock, Bank Accounts, Money Flow, AR, AP, Expenses, Sales Return, Sales Reports, Audit နှင့် Settings navigation entries တွေ့ရှိသည်။ Permission နှင့် hidden-menu filtering ရှိသောကြောင့် user တိုင်းမြင်ရမည်ဟု မဆိုနိုင်ပါ။
- Product, Inventory, Purchase, GRN, POS, AR/AP, Expenses, Money Flow, Login နှင့် Signup source files များကို ဖတ်ရှုစစ်ဆေးခဲ့သည်။

## Production Database — Read-only

- Supabase project: `RetailERP` (`cyxunjciqhwifogxvehy`), status `ACTIVE_HEALTHY`။
- Migration history ထိပ်ဆုံး version များ: `20261224042222`, `20261224042131`, `20261223100000`။
- စစ်ဆေးခဲ့သော tables ထဲမှ တွေ့ရှိသည့်အရာများ: `bank_accounts`, `companies`, `contacts`, `inventory_adjustment_entries`, `products`, `purchase_items`, `purchases`, `transactions`။
- တွေ့ရှိသော routines: `rpc_create_product_manual`, `rpc_update_product_manual`, `rpc_post_opening_stock`, `rpc_reverse_opening_stock`, `rpc_post_inventory_adjustment`, `rpc_reverse_inventory_adjustment`, `rpc_post_pos_sale_from_draft_v2`။
- Routine query တွင် မတွေ့ရှိသောအရာများ: `rpc_save_purchase_draft_currency_v1`, `rpc_purchase_lookup_v1`။ သို့သော် Purchase page source က အဆိုပါ RPC များကို ခေါ်ဆိုထားသည်။ ထို့ကြောင့် Purchase workflow ကို Production အတွက် အသုံးပြုနိုင်သည်ဟု မကြေညာသေးပါ။ Schema parity ကို သီးခြားစစ်ဆေးရန်လိုသည်။

## Feature Matrix

| Feature | Source inspection | Production DB evidence | Production UI / E2E |
|---|---|---|---|
| Login / Signup | UI source တွေ့ရှိ | Auth runtime မစမ်းသပ်ရသေး | မစစ်ဆေးနိုင် |
| Product Master | Create/update/archive/opening stock handlers တွေ့ရှိ | Create/update/opening stock routines တွေ့ရှိ | မစစ်ဆေးနိုင် |
| Opening Stock | Post/reverse handlers တွေ့ရှိ | Post/reverse routines တွေ့ရှိ | မစစ်ဆေးနိုင် |
| Inventory Adjustment | Post/reverse handlers တွေ့ရှိ | Post/reverse routines တွေ့ရှိ | မစစ်ဆေးနိုင် |
| Purchase Draft | Save/lookup handlers တွေ့ရှိ | သက်ဆိုင်ရာ routine နှစ်ခု query တွင် မတွေ့ရှိ | မစစ်ဆေးနိုင်; blocker |
| GRN | UI route နှင့် RPC calls တွေ့ရှိ | Posting parity မအတည်ပြုရသေး | မစစ်ဆေးနိုင် |
| POS Sales | POS UI နှင့် posting call တွေ့ရှိ | POS posting routine တွေ့ရှိ | မစစ်ဆေးနိုင် |
| AR / AP | Pages နှင့် payment logic တွေ့ရှိ | Full ledger parity မစစ်ဆေးရသေး | မစစ်ဆေးနိုင် |
| Expenses / Money Flow | Source routes တွေ့ရှိ | End-to-end parity မစစ်ဆေးရသေး | မစစ်ဆေးနိုင် |
| Sales Reports / Audit / Settings | Source routes တွေ့ရှိ | Report correctness/role access မစစ်ဆေးရသေး | မစစ်ဆေးနိုင် |

## Production UI access blocker

- ယခင်သိရှိထားသော URL `https://erp2-seven.vercel.app` ကို web access ဖြင့် မဖွင့်နိုင်ခဲ့ပါ။
- ချိတ်ဆက်ထားသော Vercel account ၏ `sangfa727-sketch/erp2` repository-filtered project listing တွင် project မတွေ့ရှိခဲ့ပါ။
- လက်ရှိ Production application ၏ အတည်ပြုထားသော URL နှင့် authorized test account/session မရှိသဖြင့် authenticated screens များကို စမ်းသပ်၍မရပါ။

## မပြုလုပ်ခဲ့သောအရာများ

- Production DB write/CRUD မလုပ်ခဲ့ပါ။
- Schema၊ business data၊ migration၊ RPC၊ RLS မပြောင်းခဲ့ပါ။
- Application source code၊ production settings နှင့် deployment မပြောင်းခဲ့ပါ။
- GitHub Actions workflow/schedule မပြောင်းခဲ့ပါ။
- PDF မထုတ်ခဲ့ပါ။ ယခု run တွင် verified procedural content မရှိသေးသဖြင့် PDF ထုတ်ခြင်းသည် အတည်မပြုရသေးသော အသုံးပြုနည်းကို တရားဝင်လမ်းညွှန်ကဲ့သို့ ထင်မြင်စေနိုင်သည်။

## နောက်တစ်ဆင့်

1. လက်ရှိ Production app ၏ မှန်ကန်သော URL နှင့် authorized test access ကို ရယူရန်။
2. Production UI မှ actual navigation, labels, visibility/permission ကို စစ်ရန်။
3. Purchase UI ↔ Production DB RPC parity mismatch ကို engineering task အဖြစ် သီးခြားစစ်ဆေးရန်။ ဤ documentation task အတွင်း migration apply မလုပ်ရန်။
4. Feature တစ်ခုချင်းစီအတွက် safe test record သုံး၍ E2E result၊ stock/ledger effect နှင့် permission boundary ကို အတည်ပြုပြီးမှ မြန်မာ User Guide procedure ရေးရန်။
