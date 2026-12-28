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


## 2026-12-27
- Re-read the current main user-guide pages and repository README.
- Confirmed main HEAD ea8c15abe2a5fd9dcc3371543561d46091f5aa79 and identified the READY Vercel Production deployment at commit 1c0b9f886015f9612b077a83fdedc4f529b9cd26.
- Compared deployed commit with main: main is 13 commits ahead; the newer GRN permission-aware UI and related auth/POS changes are not present in the deployed app.
- Fetched the Production deployment and /login, /admin/products, /inventory, /pos routes. All returned HTTP 200, but only client-rendered shell HTML was available; authenticated UI behavior remains unverified.
- Rechecked Production migration history and pg_proc catalog. Purchase Currency migrations and rpc_save_purchase_draft_currency_v1, rpc_purchase_lookup_v1, rpc_classify_legacy_purchase_currency_v1 now exist. Marked the former Purchase save RPC absence as resolved at catalog parity only.
- Updated README and verification status. No procedural guide or PDF was published because authenticated Production UI/E2E testing remains unavailable.
- Attempted direct main commit; GitHub rejected it with HTTP 409: “Changes must be made through a pull request. Required status check build is expected.” Per instruction, no PR was created. Prepared and committed the documentation-only changes on branch docs/stailla-guide-2026-12-27 instead.
- No Production data writes, DDL, migration apply, app code changes, deployment changes, or GitHub Actions schedule changes were made.


## 2026-12-28

- Re-inspected the current GitHub main branch, existing guide files, Product and Purchase page source, Vercel project/deployment metadata, and RetailERP Supabase Production migration/routine catalogs.
- Current main HEAD is `131632baa982d0a0717b5a4b5447356b112d0dbd`; READY Production deployment `dpl_3jPXzADr1sJqHM7xPWTtK1k8hySS` runs commit `1c0b9f886015f9612b077a83fdedc4f529b9cd26`. Compare confirms main is 21 commits ahead; the prior 13-commit count is superseded.
- Supabase Production migration history now includes 2026-12-28 changes for POS idempotency, contact permission enforcement, shipment currency capture, HR salary confidentiality, and server-side pagination.
- Confirmed by read-only catalog query that Purchase currency save/lookup/classification RPCs and Product/Opening Stock/POS search/posting routines exist; authenticated EXECUTE privileges were present for the explicitly checked functions. Runtime success is not claimed.
- Reconciled the earlier Purchase save RPC blocker: exact routine now exists in Production catalog, so only the catalog-parity blocker is closed; E2E remains unverified.
- Browser access to the login route did not provide authenticated, hydrated UI. No production workflow instructions or PDF were published.
- Updated README index and verification status on the existing documentation branch only. Main direct commit is still blocked by repository PR-required rule; no PR was opened.
- No Production data writes, DDL, migrations, application changes, deployment changes, environment changes, or Actions schedule changes were made.
