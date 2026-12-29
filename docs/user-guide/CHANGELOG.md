# Stailla User Guide Changelog

## 2026-12-24
- Reviewed current main source and RetailERP Production Supabase metadata using read-only inspection.
- Recorded route/module inventory and the Purchase UI-to-Production-DB RPC parity blocker.
- Marked authenticated Production UI and end-to-end workflows as unverified because live app access was unavailable.
- Updated the main user-guide index and verification checkpoint.

## 2026-12-25
- Re-inspected the current main tree and latest source checkpoint.
- Re-checked RetailERP Production project status, migration history, public tables, and relevant Purchase/GRN/Product/Audit/Reconciliation routines using read-only database access.
- Corrected the previous checkpoint: rpc_purchase_lookup_v1 is present in Production DB. The unresolved Purchase save mismatch was recorded as source call rpc_save_purchase_draft_currency_v1 versus DB routine rpc_save_purchase_draft_v2.
- Added GRN and Purchase Reconciliation source/DB evidence. Authenticated UI remained unavailable.
- No procedural workflow was promoted to verified; no PDF was generated.

## 2026-12-26
- Re-read current GitHub main and existing User Guide pages.
- Re-inspected RetailERP Supabase project status, migration history, table/RLS inventory, and routine inventory.
- Found Production migrations for controlled bank-account creation, server-side bank reconciliation aggregate, and shipment-cost legacy-source foundation.
- Inspected Bank Accounts and Shipment source. These remained source-level evidence only.
- Recorded Purchase currency classification source path and the then-current migration/RPC parity uncertainty.
- Live Production UI and end-to-end effects remained unverified.

## 2026-12-29
- Started from current GitHub main and re-read all three existing User Guide files.
- Queried Vercel linked project context and recent Production deployment records. Confirmed deployment dpl_3jPXzADr1sJqHM7xPWTtK1k8hySS is READY and built from commit 1c0b9f886015f9612b077a83fdedc4f529b9cd26.
- Compared deployed commit with current main: main is 25 commits ahead. Main-only changes are not described as Production features.
- Read Product Master, Purchase, GRN, POS, and Inventory source at the exact deployed commit.
- Rechecked RetailERP Production project: ACTIVE_HEALTHY, PostgreSQL 17.11.0.003. Migration history contains 121 entries, latest version 20261228094514.
- Rechecked exact Product, Opening Stock, Inventory Adjustment, Purchase, GRN, POS, and Audit RPC signatures and authenticated EXECUTE privileges.
- Corrected stale Purchase Save blocker: rpc_save_purchase_draft_currency_v1 is present in Production DB with authenticated EXECUTE privilege. Successful transaction and accounting effects remain untested.
- Re-attempted public browser access to Production login and feature routes; access remained unavailable. Did not create a temporary Vercel share link because it would grant time-limited access beyond this session.
- Updated README, verification status, and changelog on a fresh documentation-only branch created from current main. Main direct commit is restricted; no PR was created.
- No Production writes, schema changes, migrations, application changes, deployments, or GitHub Actions schedule changes were made. No PDF was generated because no end-to-end procedure is yet verified.
