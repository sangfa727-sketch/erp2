# Stailla User Guide Changelog

## 2026-12-24
- Reviewed current main source and RetailERP Production Supabase metadata using read-only inspection.
- Recorded route/module inventory and the Purchase UI-to-Production-DB RPC parity blocker.
- Marked authenticated Production UI and end-to-end workflows as unverified because live app access was unavailable.
- Updated the main user-guide index and verification checkpoint.

## 2026-12-25
- Re-inspected the current main tree and latest commit c95483f7a26ce3d784a11eeb527eac09bdfc471e.
- Re-checked RetailERP Production project status, migration history, public tables, and relevant Purchase/GRN/Product/Audit/Reconciliation routines using read-only database access.
- Corrected the previous checkpoint: rpc_purchase_lookup_v1 is present in Production DB. The unresolved Purchase save mismatch is specifically source call rpc_save_purchase_draft_currency_v1 versus DB routine rpc_save_purchase_draft_v2; no equivalence is assumed.
- Added current source/DB evidence for GRN bounded read routines and the Purchase Reconciliation page, permissions, and prepare/review/list routines. These remain unverified as Production user workflows because authenticated UI access is unavailable.
- Attempted to open https://erp2-seven.vercel.app; web access returned an internal access error. No authenticated Production test session was available.
- Updated the index and verification matrix. No procedural workflow was promoted to verified; no PDF was generated.
- No Production writes, schema changes, migrations, application changes, deployments, or Actions schedule changes were made.

## 2026-12-26
- Re-read current GitHub main HEAD `93d272a9399703b499d1e6da036348ebb94ca685` and the existing User Guide pages before editing.
- Re-inspected RetailERP Supabase project status, migration history, public table/RLS inventory, and read-only routine inventory.
- Found newer Production migrations for controlled bank-account creation, server-side bank reconciliation aggregate, and shipment-cost legacy-source foundation (2026-12-25).
- Inspected current Bank Accounts page source and Shipment page source. These remain source-level evidence only; no authenticated Production UI session was available.
- Confirmed current main Purchase page source now includes a controlled legacy-currency classification UI/RPC path. The required Purchase Currency Foundation and classification migrations are absent from Production migration history, so this workflow must not be documented as Production-available.
- Reconfirmed Purchase draft save mismatch: Production has `rpc_save_purchase_draft_v2`, but not the exact `rpc_save_purchase_draft_currency_v1` called by the page source.
- Attempted live app access at https://erp2-seven.vercel.app; web access returned an internal access error. Production UI labels, role-specific availability, and end-to-end effects remain unverified.
- Updated README index and verification status to reflect the newer evidence and blockers. No new procedural guide or PDF was published.
- No Production writes, schema changes, migrations, app changes, deployments, or Actions schedule changes were made.


## 2026-12-30
- Re-inspected GitHub main at `44487ad74955ae274ef5ccbbf3d6bd96eccf66bb` and compared it with the current Vercel Production deployment commit `1c0b9f886015f9612b077a83fdedc4f529b9cd26`. Main is 38 commits ahead.
- Confirmed Vercel Production deployment `dpl_3jPXzADr1sJqHM7xPWTtK1k8hySS` remains READY; no newer Production deployment was listed.
- Read the deployed Product Master, Purchase, GRN, POS, Inventory, Customer directory, and PaymentModal source at the exact Production commit.
- Ran/reviewed Production Cashier read-only browser workflow run 52723147701: 8 passed, 1 failed. Login, two cashier permission profiles, POS product/customer search, GRN/Expenses/Sales Return/Sales Report filters, cart interactions, and payment modal interactions were covered. No business-data writes or payment confirmation were performed.
- Recorded the single failed empty-bank-state test: mocked bank read interception count was zero. This does not establish a Production bank-account defect; the state remains unverified.
- Rechecked RetailERP Production Supabase: ACTIVE_HEALTHY, PostgreSQL 17.11, 121 applied migrations, latest 20261228094514.
- Confirmed `rpc_save_purchase_draft_currency_v1` exists with authenticated EXECUTE privilege; removed the stale Purchase RPC-missing blocker, while keeping Purchase save E2E unverified.
- Found a critical current Production gap: Customer directory RPC returns balance/credit/blacklist fields without AR permission gating. The POS customer picker query itself selects only id/name/phone.
- Found current Production `rpc_post_pos_sale_from_draft_v2` lacks the new server-side credit-limit/blacklist checks. Main-only migrations 20261229130000, 20261230170000, and 20261230180000 are not in Production migration history.
- Updated the User Guide index, verification status, and added a limited read-only Cashier guide. No full POS posting procedure or PDF was published.
- Attempted direct main documentation update; GitHub rejected it with HTTP 409: “Changes must be made through a pull request. Required status check ‘build’ is expected.” Per instruction, no PR was created. Draft updates were committed to a branch from current main.
- No Production writes, schema changes, migrations, app changes, deployments, or Actions schedule changes were made.
