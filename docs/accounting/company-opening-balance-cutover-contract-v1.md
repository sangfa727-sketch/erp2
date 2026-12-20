# Company-wide Opening Balance & Cutover Contract v1

Status: **Design baseline only.** This document does not authorize Production database changes, migration deployment, historical data repair/backfill, Storage/Edge Function changes, or Vercel deployment.

Reviewed source: GitHub `main` at `c16d650d5a14ba1cb0eee4ae1d543edefe1e7868` (PR #161 merge commit).

## 1. Objective and governing principle

Establish a controlled company-wide opening position when a company starts operating ERP2 (Stailla Accounting Control). Opening balances must represent a verified accounting snapshot, not independent balances entered into individual modules.

The workflow must preserve double-entry accounting, tenant isolation, immutable evidence, module-to-GL reconciliation, and a clear boundary between pre-cutover history and post-cutover ERP2 transactions.

A balanced trial balance is necessary but not sufficient: every supported subledger must also tie to its mapped GL control account. No automatic balancing plug, guessed contra account, inferred currency, or historical auto-repair is permitted.

## 2. Cutover-date policy

### 2.1 Default — ERP2 Cutover Date

- The company selects and approves the date on which ERP2 becomes the live system.
- The opening position is sourced from the verified closing snapshot immediately before that date (for example, a 2026-12-31 closing snapshot for a 2027-01-01 cutover).
- The snapshot must identify its source system, extraction/as-of timestamp, accounting date, preparer, reviewer, and supporting evidence.
- The opening position is effective at the start of the cutover date. Normal ERP2 transactions begin from that date.
- Pre-cutover transactions are not silently represented as ERP2 transaction history. They remain summarized opening positions unless separately backfilled under an approved scope.

### 2.2 Conditional alternative — FY Start

FY Start may be selected only after complete historical backfill for the required financial year has been completed and independently reconciled. The evidence must cover the full transaction population and all relevant GL and subledger movements, including opening and closing balances. Partial backfill is not sufficient.

### 2.3 Company-specific configuration

The cutover date, financial-year boundaries, source snapshot, and selected method must be stored as approved company policy. A global hard-coded date is prohibited. Changing a posted cutover policy requires a separately approved correction/re-cutover process; it is not a normal settings edit.

## 3. Opening Batch lifecycle

The target workflow is one company-scoped Opening Batch with child source/subledger details and one or more linked journal groups.

Suggested lifecycle:

`draft → validated → submitted → approved → posted`

Rejected or cancelled drafts must not create accounting effects. A posted batch is immutable. Corrections require a linked reversal and replacement batch with a reason and new evidence.

Minimum batch metadata:
- company and immutable batch identifier;
- cutover/effective date and selected policy method;
- source system, snapshot as-of timestamp, evidence references and content hashes;
- functional currency and explicit source currencies where supported;
- creator, submitter, approver, poster and timestamps;
- status, idempotency key, canonical payload hash;
- validation summary, child module totals, journal group references;
- reversal/replacement references and reasons.

The server derives company and actor from trusted authentication context. A user-supplied company ID is never authoritative.

## 4. Balancing scope — company-wide plus module-level

### 4.1 Company-wide journal balance

All journal lines belonging to the Opening Batch must aggregate to:

`SUM(debit) = SUM(credit)`

The check is performed in the company's functional currency at the permitted currency precision. It applies to the complete batch, including all included module opening journals. It is not a requirement that every subledger independently has equal debits and credits.

No automatic suspense, retained-earnings, or equity plug may be generated to force a batch to balance. If the source closing trial balance does not balance, posting is blocked for investigation.

### 4.2 Module-level subledger tie-out

Each supported module must independently reconcile its detailed opening population to its explicitly mapped company GL control account(s), using the correct normal balance and sign convention:

- Bank: sum of bank-account opening positions to the approved bank GL control balance.
- Cash: cash-on-hand / cash-drawer opening detail to its approved cash GL control balance, if a distinct cash subledger is implemented.
- AR: customer-level opening receivables to the approved AR control account.
- AP: supplier-level opening payables to the approved AP control account, preserving distinct payable sources where required.
- Inventory: SKU/warehouse quantity and valuation to the approved inventory asset control account.
- Other assets, liabilities and equity: source trial-balance lines to active company-owned COA mappings.

A module is eligible only when its mapping, source population, currency treatment, and tie-out are verified. Unsupported modules must remain blocked rather than be silently omitted.

### 4.3 Posting gate

Posting requires both:
1. company-wide debit/credit equality; and
2. successful tie-out for every module included in the batch.

All child source records, subledger openings, journal groups, balance snapshots, audit events and batch status changes must commit atomically. Any failure rolls back the entire posting operation.

## 5. Chart-of-Accounts and Opening Stock isolation

- COA mappings must be validated against the active company's chart of accounts at posting time; global code existence alone is insufficient.
- Account type, active status, tenant ownership, currency and intended control-account role must be checked.
- Do not infer a bank GL mapping from `bank_account_types`; current bank-account types are UI metadata, not an accounting mapping.
- Current documentation defines `3000 – Opening Balance Equity` as **Opening Stock only**. It must not be used as a generic Bank/Cash/AR/AP balancing account.
- The existing Opening Stock workflow posts Dr `1200` / Cr `3000` per product and has its own source record, idempotency and reversal behavior. Future company-wide opening must link those stock records/journal groups to the company Opening Batch or replace them through a separately tested orchestrator. It must not post the same stock value twice.
- Opening Stock lines remain included in the company-wide batch debit/credit aggregate and Inventory-to-GL tie-out. Their `3000` credit is not a general-purpose balancing plug.

## 6. Bank/Cash reconciliation contract

Current Bank Reconciliation uses:

`expected = bank_accounts.opening_balance + SUM(bank-linked ledger debit - credit)`

The current server RPC aggregates all ledger rows with a non-null `bank_account_id`; it has no Opening Batch exclusion/classification filter. Therefore:

- Opening journal lines must not be counted again as normal bank movements under the current formula.
- The provisional compatible approach is to store each bank account's verified opening amount in its controlled opening subledger fields and post the corresponding GL opening line without `bank_account_id`. Subsequent bank movements retain their real `bank_account_id`.
- This approach is not approved for implementation until isolated PostgreSQL runtime tests prove the bank subledger-to-GL tie-out and no double counting.
- Any classification such as `OPENING_BALANCE`, `NORMAL_MOVEMENT`, or reconciliation scope must be server-derived and immutable after posting. A client-controlled generic `is_excluded` flag is prohibited.
- Bank account creation remains zero-balance-only. Non-zero opening values can be set only through the future approved Opening Batch posting RPC; direct authenticated INSERT/UPDATE remains prohibited.
- Current GL code `1001` is used as Cash/Bank in existing workflows. The present design does not yet establish separate Cash and Bank control accounts or a cash-on-hand subledger. Do not claim separate Cash tie-out is supported until that architecture and its mappings are verified.
- Keep the current scalar Bank Account balance model MMK-only. Foreign-currency Bank/Cash opening and settlement remain blocked until a currency-aware subledger and statement reconciliation design is implemented.

## 7. Accounting-period and cutover lock rules

The existing `company_accounting_period_locks` table and `fn_assert_accounting_period_open` helper enforce date-range locks for posting workflows. They are not an Opening Batch lifecycle or a reconciliation exclusion mechanism.

- Lock the historical period ending before the cutover date after the source snapshot and opening policy are approved.
- Do not lock the live cutover operating date with the generic period lock while normal ERP2 transactions must be posted on that date.
- Opening Batch immutability is enforced by batch/source/journal state and database permissions, not by relying only on a period lock.
- The Opening Batch posting operation must have a deterministic, server-side period validation rule. Any exceptional posting path must be narrowly scoped to the approved batch and must not become a general period-lock bypass.
- Unlock/reopen actions remain permission-gated, reason-required and audited. Reopening a period never makes a posted Opening Batch editable.

## 8. Security, evidence and integrity invariants

1. Tenant isolation is enforced in RPC predicates, foreign keys where applicable, RLS, and privilege tests.
2. Only authorized roles can create, submit, approve and post; maker/checker separation is enforced for approval/posting.
3. Authenticated users cannot directly insert/update/delete opening source, journal, balance, or batch records.
4. SECURITY DEFINER functions use fixed `search_path`, schema-qualified references, explicit EXECUTE grants and trusted auth-derived tenant/actor.
5. Idempotency is company-scoped and payload-hashed. Same key/same payload replays the original result; same key/different payload is rejected.
6. Concurrent posting is serialized with row/advisory locks and unique constraints.
7. All monetary values reject null, negative (unless a separately approved account-normal-balance representation explicitly permits signed source input), NaN, Infinity, overflow and invalid precision.
8. Posted source snapshots and evidence references are immutable. Evidence files should be referenced by durable URI and SHA-256 hash; no evidence means no posting where evidence is required.
9. Reversals are exact, linked, reasoned and single-use; original posted records are never overwritten or deleted.
10. No auto-repair or silent backfill of historical Bank, Cash, AR, AP, Inventory, GL, contacts or source transactions.

## 9. Current Main audit findings and implementation gaps

Reviewed on GitHub Main at `c16d650d5a14ba1cb0eee4ae1d543edefe1e7868`:

- Controlled bank-account creation exists and always creates zero opening/current balances. There is no non-zero Bank Opening posting RPC.
- `rpc_get_bank_reconciliation_v1` performs a complete tenant-scoped server aggregate, but includes every ledger row with a non-null bank account and has no Opening Batch classification.
- `company_accounting_period_locks` and `fn_assert_accounting_period_open` exist. They enforce date locks but do not provide an Opening Batch approval/immutability lifecycle.
- `opening_stock_entries` and `rpc_post_opening_stock` exist, with Dr 1200 / Cr 3000, per-product one-time controls and reversal support. They do not currently link to a company-wide Opening Batch.
- AR and AP reconciliation are source-oriented and separate. Purchase AP and Shipment Cost AP are distinct. No unified company-wide opening source/batch was found.
- Existing `contacts.current_balance` is a legacy scalar and is not a safe multi-currency opening subledger.
- Existing GL `1001` is a shared Cash/Bank account code in current workflows. Bank account type metadata does not supply a company COA mapping. A distinct Cash subledger/control-account tie-out remains unresolved.
- No existing `opening_batch_id`, `opening_trial_balance`, `reconciliation_scope`, or equivalent company-wide opening-batch structure was found in Main.

These are source-code findings only. They do not prove which Main migrations are deployed to Production.

## 10. Required design decisions before schema work

The Accounting Design Audit must resolve and document:

1. Company-specific functional currency and permitted opening source currencies.
2. Approved company COA control-account mapping for Bank, Cash, AR, AP, Inventory and equity/liability opening lines.
3. Whether Cash has a distinct subledger and GL control account or remains part of a combined Cash/Bank control account; how physical cash drawers are represented.
4. How the existing per-product Opening Stock RPC and journal groups are linked into one company-wide batch without duplicate posting.
5. How AR/AP opening details are represented without corrupting legacy `contacts.current_balance` or mixing purchase AP with Shipment Cost AP.
6. How the verified source closing trial balance is imported and proven complete; no balancing plug is allowed.
7. How the batch posting period guard coexists with the live cutover date and existing period locks.
8. How opening lines are excluded from bank movement aggregation while remaining in the GL and batch trial balance.
9. Whether a cutover policy can be changed before posting, and the controlled re-cutover/reversal procedure after posting.

Until these decisions are resolved, non-zero Bank/Cash opening posting and the company-wide Opening Batch posting RPC remain disabled.

## 11. Required isolated PostgreSQL 17 verification

Synthetic fixtures only; never use Production business data for write tests.

- Company-wide batch debit/credit balance and rejection of an unbalanced batch.
- Independent Bank, Cash, AR, AP and Inventory module tie-outs, including sign/normal-balance cases.
- Missing, inactive, wrong-type and cross-tenant COA mappings rejected.
- Opening Stock journal included once in batch totals; duplicate product/batch posting rejected.
- Bank opening subledger equals GL opening balance without being counted as a bank movement; subsequent bank movements reconcile correctly.
- Historical date locked while the live cutover date remains usable for normal ERP2 transactions.
- Opening batch immutable after posting, even if a period is reopened.
- Maker cannot approve own batch; unauthorized staff and cross-tenant access denied.
- Same idempotency key/payload replays; changed payload and concurrent duplicate posting fail safely.
- Injected failure at every posting stage rolls back all child sources, subledger balances, journal groups, evidence events and batch state.
- Reversal/replacement preserves original evidence and produces exact opposite journal effects.
- Existing POS, Purchase/GRN, AR, AP, Shipment Cost AP, Expenses, Stock Adjustment, Damaged Stock and Bank Reconciliation regressions remain Green.

## 12. Delivery boundary

This contract is a design-only baseline. The next work is the Accounting Design Audit and a reviewed implementation plan. Schema, RPC, UI and runtime implementation must be delivered in separately reviewed additive PRs, one PR at a time.

No Production DB writes, migration deployment, migration-history repair, historical balance correction/backfill, Storage/Edge Function changes, or Vercel deployment are authorized by this document. Merge requires exact-head CI Green, full diff/security audit, and separate explicit user approval.
