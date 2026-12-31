# Production Security Notes — 2026-12-31

ဤစာမျက်နှာသည် User Guide အသုံးပြုသူများအတွက် လက်ရှိ Production ကန့်သတ်ချက်ကို ရှင်းပြရန်ဖြစ်သည်။ Engineering fix သို့မဟုတ် migration ကို ဤစာမျက်နှာမှ လုပ်ဆောင်ရန် မညွှန်ကြားပါ။

## Customer Directory Finance Data

2026-12-31 read-only Production DB inspection အရ `rpc_contacts_page_v1` သည် Customer directory data ပြန်ပေးရာတွင် `current_balance`, `credit_limit`, `credit_days`, `is_blacklisted` fields များကို AR permission gate မပါဘဲ JSON result ထဲ ထည့်ပေးနေသည်။

**အသုံးပြုသူသတိပြုရန်:** Customer page access ရှိခြင်းသည် Customer finance information ကို မည်သည့် role မဆို ကြည့်သင့်သည်ဟု မဆိုလိုပါ။ Finance data ကို အခြားသူများနှင့် မမျှဝေပါနှင့်။ ဤပြဿနာကို Production မှာ ဖြေရှင်းပြီးကြောင်း မအတည်ပြုရသေးပါ။

## POS Credit / Blacklist

လက်ရှိ Production `rpc_post_pos_sale_from_draft_v2` သည် customer/company validation နှင့် payment amount validation များကို လုပ်ဆောင်သော်လည်း customer credit limit သို့မဟုတ် blacklist အပေါ် server-side rejection မလုပ်ပါ။

**Credit Sale ကို credit limit/blacklist အရ လုံခြုံစွာကာကွယ်ထားသည်ဟု မယူဆပါနှင့်။** ဤ Guide သည် Credit mode ကို စမ်းသပ်ထားသော UI option အဖြစ်သာ ဖော်ပြသည်။ Confirm/Post လုပ်ရန် လုပ်ငန်းစဉ် မညွှန်ကြားပါ။

## Main နှင့် Production မတူညီမှု

GitHub main တွင် credit-control၊ customer directory redaction နှင့် finance-column access guard migrations အသစ်များ ရှိသည်။ Production DB migration history တွင် မပါသေးသဖြင့် Production တွင် အသက်ဝင်နေပြီဟု မယူဆရ။

## ပြန်လည်အတည်ပြုရန် လိုအပ်ချက်

1. Production deployment commit သည် security fixes ပါဝင်သော main commit သို့မဟုတ် သင့်လျော်သော release commit ဖြစ်ကြောင်း အတည်ပြုရန်။
2. သက်ဆိုင်ရာ Production migrations များ အတည်ပြုလုပ်ငန်းစဉ်အတိုင်း apply ပြီးကြောင်း migration history ဖြင့် စစ်ရန်။
3. AR permission မရှိသော account ဖြင့် Customer finance fields မရရှိကြောင်း authenticated Production E2E ဖြင့် စစ်ရန်။
4. Credit limit ကျော်ခြင်း၊ blacklist customer နှင့် concurrent credit sale တို့ကို authorized controlled tests ဖြင့် server-side reject ဖြစ်ကြောင်း စစ်ရန်။
5. အားလုံးအောင်မြင်မှသာ ဤ security warning ကို resolved ဟု ပြောင်းရန်။

ဤ documentation run တွင် Production DB write၊ migration apply၊ app deployment သို့မဟုတ် transaction posting မလုပ်ခဲ့ပါ။
