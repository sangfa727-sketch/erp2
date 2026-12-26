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
