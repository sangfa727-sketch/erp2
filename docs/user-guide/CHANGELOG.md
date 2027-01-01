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


## 2027-01-01
- Re-inspected the current GitHub main tree and HEAD `0b8c8df3bf3711653b02059e52c8608600b41190`, the user-guide files, current Vercel Production deployment metadata, and the repository's active main-branch ruleset.
- Confirmed Vercel Production is still READY on commit `1c0b9f886015f9612b077a83fdedc4f529b9cd26` (deployed 2026-12-26 22:44:15 UTC). The current main and Production source versions differ in Product, Customer, Purchase, GRN, POS, and Inventory page files.
- Attempted to open both the Production domain and immutable deployment URL; both returned an internal access error. No authenticated Production session was available, so no UI workflow was promoted to verified.
- Re-checked RetailERP Supabase Production project status and migration history using read-only SQL. Confirmed Customer finance redaction, POS credit guard, damaged-resale invariant, sales-return zero-COGS guard, and Shipment Cost actor-identity guard migrations are now present through migration version `20261231204921`.
- Inspected deployed database function definitions: `rpc_contacts_page_v1` now masks customer/supplier finance values without AR/AP permission; `rpc_post_pos_sale_from_draft_v2` now enforces blacklist and credit-limit guards. These are database-level checks only, not E2E success evidence.
- Corrected earlier documentation: exact `rpc_save_purchase_draft_currency_v1` now exists in Production with authenticated EXECUTE privilege. Purchase Save UI/E2E and stock/AP effects remain unverified.
- Confirmed the repository ruleset `ERP2 Main Branch Protection` is active and requires a pull request plus the `build` status check; no PR was created. Documentation-only changes were committed to a branch based on current main.
- No Production DB writes/schema changes, migrations, app code changes, deployments, settings changes, or GitHub Actions schedule changes were made.
