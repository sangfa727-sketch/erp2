# Stailla User Guide Changelog

## 2026-12-31
- Re-inspected GitHub main HEAD `a80a6af22606fa06ce93b303ef9a5c8a027ce86f`, the current Production Vercel deployment, Production Supabase migration history, and existing guide pages before updating documentation.
- Confirmed Production deployment `dpl_3jPXzADr1sJqHM7xPWTtK1k8hySS` is READY at commit `1c0b9f886015f9612b077a83fdedc4f529b9cd26`; main is 47 commits ahead.
- Confirmed RetailERP Production Supabase is ACTIVE_HEALTHY (PostgreSQL 17.11) and latest applied migration is `20261228094514`.
- Queried current Production definitions of `rpc_contacts_page_v1` and `rpc_post_pos_sale_from_draft_v2` using read-only SQL. Customer finance fields remain returned without AR gating, and the POS posting function lacks server-side credit-limit/blacklist enforcement.
- Confirmed main-only security migrations through `20261231150000_contacts_finance_column_access_guard` are absent from Production migration history; no migration was applied.
- Re-read Production Cashier E2E run `52723147701` and its job logs. Exact result: 8 passed / 1 failed. Failure: empty-bank mocked read interception count was zero. This is not evidence that the Production bank-account feature is broken.
- Confirmed the run performed read-only interactions and did not confirm a sale or post a payment.
- Updated README, Production verification status and changelog; added a separate security note and preserved the limited Cashier read-only guide.
- Public web access to `https://erp2-seven.vercel.app/login` returned an internal access error. No fresh authenticated interactive UI session was available in this run.
- No Production DB writes, schema changes, migrations, app changes, deployments or Actions schedule changes were made. No PR was created.

## 2026-12-30
- Re-inspected GitHub main at `44487ad74955ae274ef5ccbbf3d6bd96eccf66bb` and compared it with the current Vercel Production deployment commit `1c0b9f886015f9612b077a83fdedc4f529b9cd26`. Main is 38 commits ahead.
- Confirmed Vercel Production deployment `dpl_3jPXzADr1sJqHM7xPWTtK1k8hySS` remains READY; no newer Production deployment was listed.
- Read the deployed Product Master, Purchase, GRN, POS, Inventory, Customer directory, and PaymentModal source at the exact Production commit.
- Reviewed Production Cashier read-only browser workflow run 52723147701: 8 passed, 1 failed. No business-data writes or payment confirmation were performed.
- Rechecked RetailERP Production Supabase: ACTIVE_HEALTHY, PostgreSQL 17.11, latest migration `20261228094514`.
- Confirmed `rpc_save_purchase_draft_currency_v1` exists with authenticated EXECUTE privilege; Purchase save E2E remains unverified.
- Recorded the Production Customer directory finance-field access gap and missing server-side POS credit-limit/blacklist guards.
- Updated the User Guide index, verification status, and limited read-only Cashier guide. No full POS posting procedure or PDF was published.
- No Production writes, schema changes, migrations, app changes, deployments, or Actions schedule changes were made.
