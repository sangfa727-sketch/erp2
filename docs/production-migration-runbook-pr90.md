# PR #90 — Production Migration Runbook (Approval-Gated)

Status: PREPARATION ONLY. This document does not authorize applying migrations, changing Production schema, writing business data, merging the PR, or deploying the application.

## 1. Verified Production target and current migration state

- Supabase project: `RetailERP`
- Project ref: `cyxunjciqhwifogxvehy`
- Current recorded latest migration observed during the read-only metadata check: `20261214164835_restore_grn_gated_purchase_receive`
- The historical GRN migration is already recorded as `20261203024154_link_purchase_orders_to_partial_grn`.
- The following PR #90 migrations were not present in the Production migration history at the time of this check:
  - `20261215150000_damaged_supplier_return_lifecycle.sql`
  - `20261215160000_secure_ap_ledger_reconciliation.sql`
  - `20261216120000_damaged_supplier_return_accounting_policy_v2.sql`
  - `20261216190000_allow_purchase_read_of_grn_receipts.sql`
  - `20261216200000_replace_grn_rpc_generated_cost_fix.sql`
  - `20261216210000_secure_ar_ledger_reconciliation.sql`
  - `20261216220000_reject_non_finite_manual_ar_and_expense_amounts.sql`

Re-check migration history immediately before any approved change window. Do not infer that a migration is unapplied from this historical snapshot alone.

## 2. Intended application order

Apply only after explicit Production migration approval, after rechecking the live migration history and reviewing the exact SQL at the approved commit:

1. `20261215150000_damaged_supplier_return_lifecycle.sql` — creates the Supplier Return base tables, policies, and v1 lifecycle objects.
2. `20261215160000_secure_ap_ledger_reconciliation.sql` — AP reconciliation references the Supplier Return base table, so the base migration must precede it.
3. `20261216120000_damaged_supplier_return_accounting_policy_v2.sql` — extends the base lifecycle schema and replaces dispatch/settlement behavior with the approved quantity-aware policy.
4. `20261216190000_allow_purchase_read_of_grn_receipts.sql` — adds tenant-scoped Purchase-only SELECT policies for GRN headers and receipt lines; does not grant GRN writes.
5. `20261216200000_replace_grn_rpc_generated_cost_fix.sql` — forward-replaces the deployed eight-argument GRN RPC and omits the GENERATED ALWAYS `damaged_stock.total_cost` column from INSERT.
6. `20261216210000_secure_ar_ledger_reconciliation.sql` — adds AR reconciliation and verified payment enforcement.
7. `20261216220000_reject_non_finite_manual_ar_and_expense_amounts.sql` — forward-replaces Manual AR, Expense, and manual stock-adjustment RPCs with explicit NaN/Infinity rejection before idempotency or inventory mutation. It preserves existing SECURITY DEFINER, restricted search_path, ownership, and RPC ACLs.

This is the reviewed intended order, not an instruction to run blindly. If live migration history shows a partial or unexpected state, STOP and reconcile it before proceeding. Never re-run an already-recorded migration by editing migration history or applying its SQL a second time.

## 3. Mandatory preflight — read-only

Before scheduling the change:

- Confirm project ref is exactly `cyxunjciqhwifogxvehy` and environment is Production.
- Confirm the approved PR head SHA is unchanged and the two required CI workflows are successful on that exact SHA.
- Re-read Supabase migration history and compare every target version/name.
- Inspect the seven exact migration files from the approved commit; verify no unreviewed changes.
- Confirm Production backup/PITR availability, recovery point, retention, and a tested restore procedure. If restore capability cannot be established, STOP.
- Latest read-only account check found the Supabase organization is on the Free plan and has no Supabase development branches. Current Supabase documentation states automated daily backups are provided for Pro, Team, and Enterprise projects; Free-tier projects should regularly export data and keep off-site backups. Do not assume an automatic daily backup or PITR exists for this Production project.
- Before any Production migration, the owner must independently create a fresh encrypted logical database export using an approved client-side backup method, store it off-site with restricted access, verify the artifact can be read, and document a recovery path. The assistant has not exported or accessed Production business data. If the backup artifact and recovery path cannot be demonstrated, STOP.
- A backup file existing is not equivalent to a tested restore. Restoration must be rehearsed in an independently authorized, isolated recovery target; do not restore over Production as a test. No recovery target or restore drill is currently verified.
- Confirm no concurrent schema migration, deployment, or accounting close is in progress.
- Record the change owner, approver, start time, expected duration, and rollback decision owner.
- Confirm a safe test environment exists. The configured Vercel Preview shares the Production Supabase project and MUST NOT be used for write-based E2E.

## 4. Controlled application

- Before the first migration, establish and verify a change-window write freeze for the affected write paths: Supplier Return dispatch/settlement, AP payments, GRN creation, and AR payments. Confirm in-flight requests/transactions have drained.
- Keep the write freeze in place across all seven migrations, post-migration schema/security checks, and deployment of an application version compatible with the new RPC/schema contracts. Re-enable writes only after the release owner signs off the verification evidence.
- The base Supplier Return migration temporarily introduces the legacy v1 lifecycle RPC before the v2 migration revokes browser execution. Do not leave this intermediate state exposed to normal application traffic. If an existing, tested maintenance/write-freeze control cannot be demonstrated, STOP; do not improvise unapproved Production DDL or proceed with the migration window.
- Use the Supabase migration workflow for the exact approved project and exact reviewed files.
- Apply one migration at a time in the intended order, checking the result and migration history after each one.
- Stop immediately on any SQL error, unexpected object definition, lock/availability issue, or migration-history mismatch.
- Do not use manual DDL, direct schema edits, migration-history repair, business-row updates, or ad-hoc data cleanup as a workaround.
- Do not combine unrelated migrations or proceed past a failed migration.
- Keep the application deployment blocked until post-migration verification is complete.

## 5. Post-migration verification — read-only checks first

Verify all of the following against the same Production project:

- All seven migration versions are recorded once, with the expected names.
- Supplier Return tables, event quantity columns, constraints, and RLS policies exist.
- `rpc_update_damaged_supplier_return_v2` exists with the expected signature; v1 browser execution is revoked as designed.
- AP and AR reconciliation RPCs exist with expected signatures and authenticated-only EXECUTE grants; PUBLIC/anon must not retain unintended execution.
- GRN Purchase SELECT policies are tenant-scoped; no Purchase INSERT/UPDATE/DELETE access was added.
- `damaged_stock.total_cost` remains GENERATED ALWAYS.
- The deployed `rpc_create_grn_v2` definition does not explicitly insert into `damaged_stock.total_cost`; its SECURITY DEFINER, restricted search_path, and intended ACL remain intact.
- `rpc_create_manual_ar`, `rpc_record_expense_v2`, and `rpc_adjust_product_stock_v2` reject NaN and both infinities before idempotency processing or stock mutation; their existing SECURITY DEFINER, restricted search_path, and exact role grants remain intact.
- PostgREST schema cache has refreshed and the new RPCs are discoverable.
- Supabase security/performance advisors are reviewed and any unexpected finding blocks release.

Do not query or expose Production business rows as part of this schema verification.

## 6. Functional verification gate

Because Preview and Production share the same database, do not use Preview for write tests. Before Production business writes are considered, provide a separately approved safe test environment or obtain explicit approval for a tightly controlled Production write test with a documented test tenant/records, exact cleanup/compensation plan, and audit trail.

Required role/device scenarios:
- Owner, Admin, Purchase, AP, AR, and unauthorized staff permissions.
- Supplier Return dispatch, partial acceptance, confirmed partial Credit Note, refund, offset, rejection, and evidenced physical receipt.
- Journal balance and account allocation: Dr 2100 + Dr 5100 + Dr 5200 = Cr 1200.
- Supplier balance changes only on confirmed Credit Note; no dispatch/acceptance/rejection posting.
- Idempotency and concurrent quantity/amount caps.
- Purchase-only GRN read visibility, tenant isolation, and no GRN write privilege.
- GRN save using a real PO-linked receipt; generated-column SQLSTATE 428C9 must not recur.
- AP/AR reconciliation, payment caps, and no cross-tenant visibility.
- Mobile and desktop UI, including failure/retry behavior.

## 7. Rollback / incident response

- Prefer stopping the release and rolling the application back to a version compatible with the current schema if post-migration verification fails.
- Do not automatically reverse accounting migrations or delete newly created tables/functions after any business activity may have used them.
- Any database rollback/restore requires a separately approved recovery decision, a verified recovery point, and an assessment of transactions committed since that point.
- Preserve logs, migration output, timestamps, and audit evidence. Do not repair Production business rows without explicit approval.

## 8. Merge and deployment gates

PR #90 remains open and unmerged. CI Green is necessary, not sufficient. Do not merge or deploy until:
1. Approved Production migration window is completed and verified, or a separately approved safe environment provides equivalent migration/runtime verification.
2. Role/device E2E and final accounting/security/diff audit pass.
3. A final exact-HEAD CI check is Green.
4. Explicit merge approval is obtained again.

No Production migration, DDL, repair, business-data write, merge, or deployment is authorized by this runbook.
