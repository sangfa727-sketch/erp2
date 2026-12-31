# Production Verification Status

နောက်ဆုံးစစ်ဆေးမှု: **2026-12-31**

## 1. အကျဉ်းချုပ်

Production deployment သည် လက်ရှိ Vercel deployment metadata အရ READY ဖြစ်သော်လည်း GitHub main နှင့် ကွာဟချက်ရှိနေသည်။ Production Cashier browser E2E ကို 2026-12-30 တွင် run လုပ်ခဲ့ပြီး 9 tests အနက် 8 passed၊ 1 failed ဖြစ်သည်။ စမ်းသပ်မှုအားလုံးသည် read-only ဖြစ်ပြီး business transaction မတင်ခဲ့ပါ။

**အတည်ပြုထားသော guide အတိုင်းအတာမှာ Cashier read-only interaction သာဖြစ်သည်။** Product create၊ Opening Stock၊ Purchase Save၊ GRN Save၊ POS sale confirm၊ payment posting နှင့် accounting reconciliation တို့ကို အတည်ပြုထားခြင်း မရှိသေးပါ။

## 2. GitHub နှင့် Production Deployment

- Repository: `sangfa727-sketch/erp2`
- Default branch: `main`
- Current main HEAD: `a80a6af22606fa06ce93b303ef9a5c8a027ce86f` (2026-12-31 09:02:16 UTC)
- Production deployment ID: `dpl_3jPXzADr1sJqHM7xPWTtK1k8hySS`
- Production state: `READY`
- Production commit: `1c0b9f886015f9612b077a83fdedc4f529b9cd26`
- Compare result: main is **47 commits ahead**, 0 behind the deployed commit.

Main-only source or migration changes must not be described as current Production functionality.

## 3. RetailERP Production Supabase — Read-only

- Project: RetailERP
- Project ID: `cyxunjciqhwifogxvehy`
- Status: `ACTIVE_HEALTHY`
- PostgreSQL: 17.11.0.003
- Latest applied migration version: `20261228094514`

Production DB function definition inspection (SELECT/catalog only) confirmed:

### Customer directory finance fields

Production `rpc_contacts_page_v1` is currently a STABLE, non-SECURITY-DEFINER function and returns `current_balance`, `credit_limit`, `credit_days`, and `is_blacklisted` in the contacts JSON without an AR permission gate. Authenticated EXECUTE is granted.

The deployed Customer page source at commit `1c0b9f8` uses this RPC and includes finance fields in its client data model. Main has later permission-aware UI work, but the deployed Production code and database do not include the new server-side protection.

### POS credit control

Production `rpc_post_pos_sale_from_draft_v2` validates customer/company ownership, payment type, amount and bank account. Its current deployed definition does **not** enforce customer credit limit or blacklist restrictions server-side.

Therefore the presence of the Credit payment option must not be interpreted as proof that credit limit/blacklist enforcement is active. Do not document Credit Sale as protected by those controls.

### Main-only security migrations not applied in Production

The current main contains these migrations, but the Production migration history ends at `20261228094514` and does not include them:

- `20261229130000_pos_credit_control_guard`
- `20261230170000_customer_only_profile_crud`
- `20261230180000_customer_directory_financial_redaction`
- `20261231120000_sales_return_zero_cogs_ledger_guard`
- `20261231150000_contacts_finance_column_access_guard`

These changes are not Production functionality yet. This documentation task did not apply any migration.

## 4. Production Cashier Browser E2E

Workflow run: [52723147701](https://github.com/sangfa727-sketch/erp2/actions/runs/52723147701)

The job log reports 9 tests: 8 passed and 1 failed. Passed coverage included:

- Two Cashier permission profiles and route access checks.
- POS product search and Customer search.
- GRN, Expenses, Sales Return and Sales Report filters.
- POS cart add, quantity change and remove.
- Customer selection and Cash/Credit/Split modal read-only interaction.
- Invalid bank-transfer/credit/split inputs rejected locally.

The failed test was the empty-bank-account mock case. Playwright expected an intercepted bank read but observed `interceptedBankReads = 0`. This is a test interception failure; it does not prove that Production has no bank accounts or that the bank feature itself is broken.

The workflow used the Production base URL and protected Cashier test secrets. Secret values were not included in this documentation. The test did not confirm a sale, post a payment, or mutate business data.

## 5. Production UI access

The public web fetch of `https://erp2-seven.vercel.app/login` returned an internal access error during this run. Vercel deployment metadata and the previous authenticated browser E2E provide deployment and limited runtime evidence, but no fresh interactive authenticated session was available in this run.

Use the separate Cashier guide only within its tested read-only boundaries.

## 6. Feature Matrix

| Feature | Evidence | Current guide status |
|---|---|---|
| Staff login | Production Cashier E2E passed for two test profiles | Partial |
| Cashier route permissions | Production E2E passed for tested profiles | Partial |
| POS product/customer search | Production read-only E2E passed | Partial |
| POS cart add/change/remove | Production read-only E2E passed; client-side only | Partial |
| Cash/Credit/Split modal | Read-only UI interaction passed | Partial; do not confirm |
| Empty bank account state | Mock interception test failed | Unverified |
| Customer directory finance redaction | Current Production DB returns finance columns without AR gate | Security gap |
| POS credit limit/blacklist enforcement | Current Production posting function lacks these guards | Security gap |
| Product create/update/archive | No current Production E2E evidence | Unverified |
| Opening Stock | No current Production E2E evidence | Unverified |
| Purchase Save | Matching RPC exists, but no Production save E2E | Unverified |
| GRN create/post | No current Production E2E evidence | Unverified |
| POS posting/receipt | No Production transaction test | Unverified |
| Stock, Cash/Bank, AR/AP and Ledger reconciliation | Not tested end-to-end | Unverified |

## 7. Main-only changes and source inspection

Main includes newer permission-aware Customer UI and server-side finance redaction/credit-control migrations. These are not deployed to the Production deployment or Production DB checked above. A source change or passing source-level contract test does not upgrade the Production status.

The latest main commit also adds a fail-closed guard for NaN POS credit data. This is main source evidence only and must not be represented as active Production behavior.

## 8. မပြုလုပ်ခဲ့သောအရာများ

- Supabase: SELECT/catalog inspection only; no INSERT/UPDATE/DELETE/DDL.
- No migration apply, RLS change, RPC change or Production data mutation.
- No app code, production setting, deployment or Actions schedule changes.
- No payment confirmation or sale posting.
- No PR created.

## 9. နောက်တစ်ဆင့်

1. Wait for the separately approved engineering deployment/migration process to deliver the Customer finance and POS credit-control fixes; then verify the exact Production deployment SHA and applied migration versions.
2. Re-run the read-only Cashier E2E after the empty-bank interception test is corrected; require a fully green run before expanding the guide.
3. Verify Product Master and Opening Stock with controlled test data and reconcile stock ledger.
4. Verify Purchase → GRN → inventory/AP/ledger with partial receipt and damaged/good cases.
5. Verify POS posting, receipt, stock, payment, AR and ledger using an explicitly approved test transaction.
6. Generate PDF only after complete procedures are verified.
