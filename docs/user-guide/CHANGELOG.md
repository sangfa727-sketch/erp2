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