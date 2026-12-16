# PR #90 — Production Migration Runbook and Execution Record

Status: EXECUTED — seven migrations applied to Production on 2026-12-16 under the owner's explicit authorization. This record does not authorize Production app deployment, business-data testing, further DDL, rollback, or PR merge.

## 1. Verified Production target

- Supabase project: RetailERP
- Project ref: cyxunjciqhwifogxvehy
- Environment: Production
- Owner confirmed there were no Production users at the time of the migration window.
- Read-only preflight/postflight activity checks showed no other active sessions, open transactions, or lock waits.
- No Production business rows were queried or exported.

## 2. Applied migrations

Each source file was fetched from the PR branch and its SHA checked before individual application. All seven migrations completed successfully, in this order:

| Production version | Migration |
|---|---|
| 20261216162849 | damaged_supplier_return_lifecycle |
| 20261216162900 | secure_ap_ledger_reconciliation |
| 20261216162910 | damaged_supplier_return_accounting_policy_v2 |
| 20261216162919 | allow_purchase_read_of_grn_receipts |
| 20261216162928 | replace_grn_rpc_generated_cost_fix |
| 20261216162938 | secure_ar_ledger_reconciliation |
| 20261216162946 | reject_non_finite_manual_ar_and_expense_amounts |

Source SHA values verified before execution:
- 20261216162849: 67a0d2ada61cc84b2ce184b37921ff5a57bb9def
- 20261216162900: 3551d7a8c52d4295b5a90b7804c3fd34c4c236b7
- 20261216162910: 1fb77e6972303f4559823be9518d2a55cd39e987
- 20261216162919: 51bb9f62434db3456926f939118012776c468b50
- 20261216162928: 4c9bde4fd6d71830afe630beafb0586cb73bba22
- 20261216162938: 77ab9ad12f79661831d9c72ab6ab72aa1401a0fa
- 20261216162946: 0510ce39113212456e029107b56c2c32063d6151

Post-application Supabase migration history was re-read. All seven expected version/name pairs are present exactly once.

## 3. Read-only post-migration verification

Confirmed:
- Supplier Return case/event tables and quantity-aware v2 RPC exist.
- Authenticated can execute v2; anon cannot. Authenticated execution of legacy v1 is revoked.
- AP and AR reconciliation RPCs exist; authenticated execution is granted and anon/PUBLIC execution is not granted.
- Purchase-only GRN SELECT policies are present on GRN headers and receipt lines, scoped to the active company and Purchase permission. No Purchase GRN write privilege was added.
- damaged_stock.total_cost remains GENERATED ALWAYS; the deployed GRN RPC no longer explicitly inserts that generated column.
- Manual AR, Expense, and manual stock-adjustment RPC definitions have the expected hardened metadata, SECURITY DEFINER/search_path and ACL checks.
- Supabase Critical Issues query returned no critical issues.

Limitations and outstanding advisor findings:
- No Production business rows were queried.
- No Production business write or UI mutation test was performed.
- Function-level runtime behavior was validated in isolated CI PostgreSQL fixtures, not by writing to Production.
- Selected Supabase advisor warnings remain for separate review: leaked-password protection disabled, SECURITY DEFINER execution warnings, RLS initplan/performance warnings, and multiple permissive policy warnings. These have not all been audited or remediated; do not describe the entire project as warning-free.

## 4. CI verification at the code HEAD before documentation updates

At HEAD bb63787578356afabeb7abdfacfc3e4608a9a1ef:
- Push CI run 49851406378: SUCCESS.
- Pull Request CI run 49851417739: SUCCESS.
- Both jobs completed 37/37 steps, including dependency audit, migration/runtime tests, Supplier Return concurrency tests, AP/AR, RLS/security contracts, TypeScript, and Next build.

The PR description and this runbook were updated after those runs. Therefore these CI results do not certify the new documentation commit; rerun and verify CI on the resulting exact HEAD before merge.

## 5. Safety boundaries and remaining release gates

- Existing Vercel Preview shares this Production Supabase project and is pinned to an older application commit. No new Preview or Production deployment has been made as part of this execution.
- Do not use Preview for GRN Save/Purchase Receive, Supplier Return dispatch/acceptance, Credit Note/refund/AP offset, AR/AP payment, stock adjustment, Create/Edit/Delete, Restore, or Import. Read-only UI inspection only.
- No Production business-data repair, manual DDL, migration-history repair, or destructive rollback was performed.
- Production app deployment requires separate explicit authorization.
- Complete final diff, accounting, security, and migration-reference audit on the latest PR HEAD.
- Require exact-HEAD Push and PR CI Green after documentation updates.
- Record any Preview read-only UI feedback and fix within PR #90 if requested.
- PR #90 remains open and unmerged. Merge requires the owner's fresh explicit approval after all final gates pass.

## 6. Recovery / incident response

- If a post-migration schema check fails, stop release progression and keep application writes restricted as appropriate; do not improvise direct SQL repairs.
- Prefer an application version compatible with the current schema rather than automatically reversing accounting migrations.
- Any database restore/rollback requires a separately approved recovery decision, verified recovery point, and assessment of transactions committed since that point.
- Preserve migration output, timestamps, and audit evidence.
