# Bank/Cash Integrity Implementation Contract v1

Status: design and test contract only. This document does not authorize a Production database change, migration deployment, data repair, or Vercel deployment.

## Objective

Close the bank-account creation and balance-integrity gap without changing historical balances automatically. A bank account's opening balance must not be accepted from an untrusted browser write. Any future opening-balance posting must be supported by an approved company accounting policy and a balanced, auditable journal.

## 1. Security and RLS contract

- Authenticated clients may read only bank accounts belonging to their authenticated company and permitted feature scope.
- Authenticated clients must not INSERT bank accounts directly.
- Authenticated clients must not UPDATE `opening_balance` or `current_balance` directly.
- Authenticated clients must not hard-DELETE bank accounts. Existing UI archive behavior is a tenant-scoped soft-delete/status update and must remain permission-checked.
- Metadata updates may remain available only for the existing explicit allowlist: `account_name`, `account_number`, `account_type_id`, `is_active`, and `is_deleted`; they must be protected by tenant and `bank_accounts` permission checks.
- Service operations and future SECURITY DEFINER RPCs must have explicit grants, fixed `search_path`, validated caller identity/tenant/permission, and no unintended API-role EXECUTE access.
- RLS is not a substitute for SQL privileges; both layers must be tested independently.
- Audit triggers record evidence but do not authorize, validate, or post an opening balance.

### PR boundary

PR #1 establishes an isolated PostgreSQL 17 target-privilege contract and regression coverage. It does not revoke the live application's current INSERT path. PR #2 must implement the controlled RPC and switch the UI before revoking authenticated direct INSERT in the same atomic security cutover.

## 2. CoA / 3000 isolation

- Do not infer that `3000 Opening Balance Equity` is a valid bank-opening contra account merely because it exists in company COA.
- Current stock-adjustment accounting documentation defines `3000` as **Opening stock only**. Bank opening balances must not post to it under this contract.
- Do not invent a bank-specific GL code or mapping from `bank_account_types`; that table currently describes UI metadata, not a GL account mapping.
- The bank/cash opening contra account must be selected by an approved company-wide Opening Balance Policy, with active company-scoped COA validation.
- If no approved mapping or company opening-balance setup exists, non-zero opening-balance posting must remain blocked. Zero-balance account metadata creation may be handled separately by the controlled creation RPC.

## 3. Reconciliation safety

The existing reconciliation model compares:

`current_balance = opening_balance + SUM(bank-linked ledger debit - credit)`

Therefore:
- Opening-balance journals must not carry `bank_account_id` under the current formula; otherwise the same opening amount may be counted twice.
- This attribution rule is provisional until PR #2 runtime tests prove both GL correctness and per-bank reconciliation behavior.
- Subsequent bank movements must carry the correct `bank_account_id`; cash-only movements must not be falsely attributed to a bank.
- Keep the existing scalar bank balance model MMK-only. Do not aggregate unlike currencies or introduce partial multi-currency behavior.
- Never auto-correct historical balances, ledger rows, or source transactions.

## 4. Accounting Policy Gate

Before enabling non-zero opening-balance posting, the implementation must have:
1. Approved company-wide opening-balance effective date and accounting-period rules.
2. An explicit active company COA contra-account mapping, excluding `3000` under the current stock-only policy.
3. A balanced journal design and documented opening-journal attribution rule.
4. A defined relationship to other opening assets, liabilities, equity, cash, and inventory balances; avoid treating each bank account as an independent equity event.
5. MMK precision/range validation and rejection of negative, malformed, NaN/Infinity, or overflow values unless a separately approved policy explicitly supports them.
6. Idempotency key + canonical payload hash, row locking, period guard, tenant/permission checks, atomic rollback, and reversal/replacement semantics.

If any gate is unresolved, keep non-zero opening-balance posting disabled. Do not substitute a guessed contra account.

## 5. PR implementation scope

### PR #1 — Security & Contract Foundation
- Add isolated PostgreSQL 17 contract tests for target bank-account table privileges and RLS behavior.
- Cover direct INSERT denial, direct DELETE denial, balance-column UPDATE denial, the exact existing metadata/status update allowlist, tenant isolation, and trusted service-role setup.
- Keep existing audit fixture behavior intact until the UI/RPC cutover.
- Document the CoA `3000` exclusion and the PR compatibility boundary.
- No Production DB writes, no deployed migration, and no historical data repair.

### PR #2 — Controlled Zero-Balance Creation & Atomic Cutover
- Add a SECURITY DEFINER bank-account creation RPC that derives company context from the authenticated identity and requires the bank_accounts manual permission.
- The creation RPC accepts metadata only and always writes opening_balance = 0 and current_balance = 0. It has no opening-balance input parameter and creates no GL journal.
- Use a dedicated company-scoped idempotency table with canonical payload hash, advisory transaction lock, replay response, and changed-payload rejection. Do not reuse the legacy idempotency_keys table, which has no request-hash column.
- Validate account name/number bounds, active account type, and global-or-same-company account-type ownership.
- Switch the UI from direct INSERT to the controlled RPC. Keep one generated idempotency key for the modal submission/retry lifecycle.
- In the same PR/cutover, revoke authenticated direct INSERT and hard DELETE, remove balance-column UPDATE, and retain only the explicit metadata/status update allowlist.
- Keep the existing tenant-scoped soft-archive UI behavior.
- Add isolated PostgreSQL 17 runtime tests for permissions, tenant isolation, account-type ownership, zero-balance invariants, duplicate replay, changed-payload rejection, direct-write denial, and atomic rollback.
- Do not add or enable an opening-balance posting RPC in this PR. A separate posting RPC and its reconciliation tests require the Accounting Policy Gate and a separately reviewed design. Non-zero posting remains blocked.

### Future Phase — Company-wide Opening Balance Setup
Build the reusable company-wide workflow for assets, liabilities, equity, bank, cash, and inventory. Bank-account creation must not create an isolated equity balance. The workflow must reconcile opening subledgers to the opening trial balance before normal posting is enabled.

## 6. Required verification and release gates

- Exact-head CI must complete successfully; queued/in-progress is not Green.
- Review all changed files, SQL grants, RLS policies, RPC ownership/search_path/EXECUTE grants, UI call paths, and fixtures.
- Run isolated PostgreSQL 17 tests; never use Production data for write tests.
- Confirm the existing bank-account UI remains functional until the PR #2 atomic cutover.
- Merge requires a separate explicit user approval after the full audit.
- Production migration, data correction/backfill, Storage, Edge Function, and Vercel deployment each require separate explicit authorization.
