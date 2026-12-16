# PR #90 — Production Migration Runbook (Approval-Gated)

Status: PREPARATION ONLY. This document does not authorize applying migrations, changing Production schema, writing business data, merging the PR, or deploying the application.

## 1. Verified Production target and current migration state

- Supabase project: `RetailERP`
- Project ref: `cyxunjciqhwifogxvehy`
- Current recorded latest migration observed during the read-only metadata check: `20261214164835_restore_grn_gated_purchase_receive`
- The historical GRN migration is already recorded as `20261203024154_link_purchase_orders_to_partial_grn`.
- The following PR #90 migrations were not present in the Production migration history at the time of this check:
  - `20261216162849_damaged_supplier_return_lifecycle.sql`
  - `20261216162900_secure_ap_ledger_reconciliation.sql`
  - `20261216162910_damaged_supplier_return_accounting_policy_v2.sql`
  - `20261216162919_allow_purchase_read_of_grn_receipts.sql`
  - `20261216162928_replace_grn_rpc_generated_cost_fix.sql`
  - `20261216162938_secure_ar_ledger_reconciliation.sql`
  - `20261216162946_reject_non_finite_manual_ar_and_expense_amounts.sql`

Re-check migration history immediately before any approved change window. Do not infer that a migration is unapplied from this historical snapshot alone.

## 2. Intended application order

Apply only after explicit Production migration approval, after rechecking the live migration history and reviewing the exact SQL at the approved commit:

1. `20261216162849_damaged_supplier_return_lifecycle.sql` — creates the Supplier Return base tables, policies, and v1 lifecycle objects.
2. `20261216162900_secure_ap_ledger_reconciliation.sql` — AP reconciliation references the Supplier Return base table, so the base migration must precede it.
3. `20261216162910_damaged_supplier_return_accounting_policy_v2.sql` — extends the base lifecycle schema and replaces dispatch/settlement behavior with the approved quantity-aware policy.
4. `20261216162919_allow_purchase_read_of_grn_receipts.sql` — adds tenant-scoped Purchase-only SELECT policies for GRN headers and receipt lines; does not grant GRN writes.
5. `20261216162928_replace_grn_rpc_generated_cost_fix.sql` — forward-replaces the deployed eight-argument GRN RPC and omits the GENERATED ALWAYS `damaged_stock.total_cost` column from INSERT.
6. `20261216162938_secure_ar_ledger_reconciliation.sql` — adds AR reconciliation and verified payment enforcement.
7. `20261216162946_reject_non_finite_manual_ar_and_expense_amounts.sql` — forward-replaces Manual AR, Expense, and manual stock-adjustment RPCs with explicit NaN/Infinity rejection before idempotency or inventory mutation. It preserves existing SECURITY DEFINER, restricted search_path, ownership, and RPC ACLs.

This is the reviewed intended order, not an instruction to run blindly. If live migration history shows a partial or unexpected state, STOP and reconcile it before proceeding. Never re-run an already-recorded migration by editing migration history or applying its SQL a second time.

## 3. Mandatory preflight — read-only

Before scheduling the change:

- Confirm project ref is exactly `cyxunjciqhwifogxvehy` and environment is Production.
- Confirm the approved PR head SHA is unchanged and the two required CI workflows are successful on that exact SHA.
- Re-read Supabase migration history and compare every target version/name.
- Inspect the seven exact migration files from the approved commit; verify no unreviewed changes.
- This is a pre-launch build. An owner-managed Supabase backup/restore rehearsal is NOT a current PR #90 merge prerequisite.
- The Production Supabase organization was observed on the Free plan with no development branches. Do not assume automated daily backups or PITR are available; confirm current plan and recovery capabilities again before a Production change window.
- Before applying any potentially destructive or difficult-to-reverse Production migration, the owner should create a fresh encrypted logical export, store it off-site with restricted access, verify the artifact is readable, and document a recovery path. This is a Production change-window safeguard, not a Preview-review or PR-merge blocker by itself.
- A backup artifact is not a tested restore. If the proposed Production change has material data-loss risk and no credible recovery path can be established, postpone that Production change. Do not restore over Production as a test. The assistant has not exported or accessed Production business data.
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

## 8. Pre-launch Preview, merge, and Production release gates

PR #90 remains open and unmerged. The agreed pre-launch sequence is:

1. Complete the code, accounting, security, migration-source, and diff audit on the exact PR HEAD.
2. When the owner explicitly requests a Preview link/deployment, prepare Preview for UI and read-only review. The configured Preview uses the Production Supabase project; do not perform write-capable workflows, create/delete records, or run functional mutation tests there.
3. The owner reviews Preview on mobile and desktop, including navigation, layout, read-only screens, error presentation, and visible workflow structure. Record feedback and fix it within PR #90.
4. Re-run CI on the final exact PR HEAD; require all relevant checks Green. Complete the final accounting/security/diff audit and obtain explicit merge approval.
5. Merge PR #90 only after the preceding pre-launch gates pass. Merge does not itself authorize Production migrations or deployment.
6. Schedule Production migration and application deployment as a separate, explicitly approved release operation. Re-check migration history and exact SQL, establish the affected-write freeze, and assess backup/recovery safeguards before applying migrations. Verify schema/RPC/RLS and run only separately approved safe functional tests before enabling normal writes.

Because Preview shares Production Supabase, Preview review before merge is limited to UI/read-only checks. If write-based E2E is required before merge, an isolated test database or another explicitly approved safe boundary is required; do not use live Production records as test fixtures.

No Production migration, DDL, repair, business-data write, or deployment is authorized by this runbook. Merge still requires the owner's final explicit approval.
