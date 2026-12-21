# Cash–Bank Source-to-Accounting Event Matrix and PostgreSQL 17 Test Design v1

Status: design/test contract only. Based on GitHub Main `4f4d178e9758ea7b5ba9c8f082655e5a73634d26` (2026-12-21). This document authorizes no Production query that mutates data, migration deployment, schema change, historical repair, or Vercel deployment.

Related approved contracts:
- `cash-bank-approved-policy-baseline-v1.md`
- `cash-bank-subledger-integration-contract-v1.md`
- `company-opening-balance-cutover-contract-v1.md`
- `bank-cash-integrity-implementation-contract-v1.md`

## 1. Accounting event vocabulary

Every workflow must distinguish these events. A UI status or operational milestone is not itself evidence of settlement.

| Event | Meaning | Required accounting consequence |
|---|---|---|
| Recognition | An asset, liability, revenue, expense, or customer/supplier obligation is incurred/earned | Source-bound balanced journal; no assumption that cash moved |
| Settlement | A receivable/payable is actually paid or collected | Immutable settlement record, actual Cash Drawer or Bank Account, journal and subledger movement |
| Custody movement | Physical cash is moved between controlled custodians/locations or deposited/withdrawn | Paired, traceable Drawer movements; transfer is not income/expense |
| Reconciliation | Compare source subledger, GL control, and external evidence | Read-only variance; never silently adjust balances |
| Reversal/replacement | Correct an already-posted event | New linked immutable reversal/replacement; never edit/delete original posting |

For each event, persist the source type and source ID, company, actor, effective date, amount/currency, actual settlement instrument when relevant, idempotency key + canonical payload hash, journal group, and reversal lineage. Derive company and actor on the server.

## 2. Current Main source-to-event matrix

| Workflow / source | Current Main source path | Recognition / GL behavior | Current settlement or attribution behavior | Required target behavior / gate |
|---|---|---|---|---|
| POS Sale — Cash | `src/components/pos/PaymentModal.tsx`; POS posting migrations; `20261207091955_fix_pos_reversal_bank_integrity.sql` | Sale posts through canonical POS financial posting path; GL 1001 is used for tender | Cash tender has no `bank_account_id`; POS reversal preserves cash as unbanked | Create immutable Cash Drawer tender movement linked to sale/journal; enforce open shift + custodian; reversal creates linked drawer reversal |
| POS Sale — Bank | Same | Same sale journal | Bank tender requires selected Bank Account and bank attribution; reversal preserves bank link | Bank subledger movement must match bank-linked GL 1001 leg and account reconciliation |
| POS Split | `PaymentModal.tsx` | Paid tender + credit remainder | Current split permits exactly one paid tender (Cash OR Bank) plus Credit; it is not combined Cash+Bank | Preserve current explicit semantics; do not call it Cash+Bank split. Separate multiple tender support requires its own design and tests |
| AR receipt — Cash | `rpc_record_ar_payment_v2` (AR payment migrations) | Reduces customer receivable; GL 1001 debit | Cash has no Bank Account ID | Record actual Drawer ID and custody shift; Cash Drawer + AR subledger + GL tie-out atomically |
| AR receipt — Bank | `rpc_record_ar_payment_v2` | Reduces customer receivable; GL 1001 debit | Requires active same-company Bank Account and links bank movement | Bank subledger and selected account balance/reconciliation update atomically |
| Purchase AP payment — Cash | `rpc_record_ap_payment_v2`; Purchase AP payment source | Reduces Purchase AP; GL 1001 credit | Cash path has no Drawer reference | Require actual Drawer and open custodian shift; do not merge with Shipment Cost AP |
| Purchase AP payment — Bank | `rpc_record_ap_payment_v2` | Reduces Purchase AP; GL 1001 credit | Requires active same-company Bank Account; linked bank leg | Bank movement, AP settlement, journal, and bank balance reconcile atomically |
| Manual Expense — Cash | `rpc_record_expense_v2`; `20260930161155_post_expenses_to_ledger.sql`; period/finite-value guards | Expense recognition/posting currently combines expense with payment method; GL 1001 credit | Cash path has no Drawer ID | Separate expense recognition from settlement. Cash settlement must identify Drawer. If unpaid, represent payable/accrual explicitly; never default to Cash |
| Manual Expense — Bank | Same | Expense journal | Bank path requires valid Bank Account; linked bank movement | Separate recognition and bank settlement if workflow supports unpaid expense; preserve bank source lineage |
| Sales Return — Credit | `src/app/sales-return/page.tsx`; `rpc_record_sales_return_v2`; sales-return hardening migrations | Return / customer-credit accounting | Credit path does not require Bank Account | Credit/refund liability must reconcile to customer account; no cash/bank movement |
| Sales Return — “Cash” | Same | Sales return journal | UI asks for Bank Account when refund method is labelled Cash; RPC receives `p_bank_account_id` and the current path mutates Bank balance / bank-linked GL | **Semantic mismatch.** Target Cash refund must use Drawer; Bank refund must use Bank Account. Do not relabel or silently reinterpret historical events |
| Purchase prepayment | `src/app/purchases/page.tsx`; `rpc_save_purchase_draft_currency_v1`; GRN posting path | Purchase draft captures `amount_paid`; GRN path posts GL 1001 for prepayment | UI does not capture Drawer ID, Bank Account ID, payment reference, or a distinct immutable settlement event | Block new prepayment settlement until source, supplier-balance recognition, refund/reversal and ceiling rules are approved; then create source-bound settlement event |
| GRN / receipt | Purchase-to-GRN RPC/migrations and runtime contract | Inventory/GRN recognition is distinct from payment | Existing prepayment-related GL 1001 line lacks Bank Account attribution in inspected path; actual custody source is not established | GRN receipt must never imply payment. Preserve historical NULL attribution; capture prospective actual settlement source only through approved prepayment workflow |
| Legacy Shipment — Delivered | `src/app/shipments/page.tsx`; `rpc_save_shipment_v2`; `20261217180000_fix_shipment_generated_total_charge.sql`; `20261218210000_shipment_accounting_period_guard.sql` | First Delivered transition with positive charge calls `rpc_record_expense_v2(...,'cash',...)`; Purchase-linked shipment creates `purchase_shipment_costs` link | Delivery milestone automatically creates a Cash-paid expense despite no actual payment confirmation or Drawer ID | **Critical behavior gap.** Delivered must be logistics-only. Recognize incurred cost to approved payable/expense source; settle separately when actual payment is confirmed. Do not implement until Shipment Cost AP ownership and duplicate landed-cost treatment are approved |
| Trip / Cargo / Stage logistics | `20261219200000_shipment_operational_rpc_lifecycle.sql`; `src/app/shipments/trips/[tripId]/page.tsx` | Migration explicitly scopes operational Trip/Cargo/Stage lifecycle with no ledger/AP/expense/GRN side effects | No settlement implied by Trip/Stage status | Keep logistics events separate from financial recognition/settlement; verify UI route does not invoke legacy delivered-payment side effects |
| Shipment Cost AP recognition | `20261219180000_shipment_cost_payable_foundation.sql`; `20261219240000_shipment_cost_fx_snapshot_integration.sql`; `20261219250000_shipment_cost_approval_lifecycle.sql`; `20261220200000_shipment_cost_ap_payable_lifecycle.sql` | Source-bound payable recognition; immutable journal; supplier scalar balance is incremented | Recognition is not payment; foreign-currency recognition uses approved FX snapshot | Preserve distinct Shipment Cost AP source. Confirm payable owner and avoid duplicate Purchase landed-cost capitalization before enabling integration |
| Shipment Cost AP settlement — Cash | `rpc_record_shipment_cost_ap_settlement_v1` in `20261220200000_shipment_cost_ap_payable_lifecycle.sql` | Reduces payable; GL 1001 credit | Current cash settlement has no Drawer ID | Target must require Drawer ID, open custody shift, and available Drawer balance; currency remains MMK-only |
| Shipment Cost AP settlement — Bank | Same | Reduces payable; GL 1001 credit | Requires Bank Account, validates available balance, links bank movement | Preserve current source/ceiling/period/idempotency checks; tie Bank movement to GL and payable settlement |
| Cash-to-Bank transfer | No approved production workflow in current source set | Must not create revenue or expense | No paired transfer event identified | New transfer model requires one Transfer ID, atomic Drawer out + Bank in, in-transit policy decision, bank statement timing and reversal rules |
| Opening Cash / Bank | Company Opening Batch contract is design-only | Company-wide opening journal and subledger snapshot | No approved Cash Drawer opening workflow; bank controlled creation is zero-balance only | Keep non-zero opening positions blocked until snapshot evidence, mapping, reviewers, cutover date and balanced company-wide Opening Batch are approved |

### Important source distinctions

- Purchase AP (`ap_payments`) and Shipment Cost AP (`shipment_cost_settlements`) are separate subledgers and must not be combined.
- GL 1001 is provisionally shared. Cash and Bank must reconcile independently and together to the GL control balance. If independent tie-out cannot be proven, block affected posting pending approved mapping/split.
- Existing scalar Bank and Supplier balances are MMK-only. No multi-currency settlement or aggregation is allowed.
- Historical NULL payment methods or Bank IDs remain unknown. Never infer Cash, Bank, Drawer, or account identity from missing values.
- The newer Trip/Cargo/Stage RPC migration is logistics-only; it does not by itself remove the legacy `rpc_save_shipment_v2` Delivered-to-Cash-expense behavior. Both paths must be considered during cutover.

## 3. Required PostgreSQL 17 isolated runtime test design

All tests must run against isolated synthetic PostgreSQL 17 fixtures. Do not run write tests against Production. Use at least Company A and Company B, multiple Locations/Registers, multiple Bank Accounts, multiple Drawer shifts, and deterministic synthetic source documents.

### A. Security, tenancy and custody

1. Company A cannot read, create, mutate, settle against, or reconcile Company B Drawers, shifts, Bank Accounts, sources, settlements, or journal groups.
2. Client-supplied company/actor IDs are ignored or rejected; server derives authenticated company and actor.
3. Missing feature permission, inactive/deleted user, wrong company membership, inactive Bank Account, closed Drawer, wrong Location/Register, or non-custodian actor is denied.
4. Primary custodian uniqueness per open Drawer shift is enforced under concurrency.
5. Handover requires outgoing + incoming acknowledgement, counted amount, timestamp, variance and evidence; no silent custody transfer.
6. Supervisor takeover/emergency dual custody remains blocked until its authorization policy is approved; tests must not invent a role/threshold.

### B. Amount, idempotency, concurrency and atomicity

7. Reject zero/negative where disallowed, NaN, Infinity, overflow, malformed precision, unsupported currency, and over-precision MMK values.
8. Same idempotency key + same canonical payload replays the exact original result without duplicate movement/journal/balance mutation.
9. Same key + changed payload is rejected.
10. Concurrent duplicate settlement requests serialize and create exactly one settlement and one journal group.
11. Concurrent settlements cannot spend the same Drawer/Bank available balance twice.
12. Settlement cannot exceed verified source outstanding balance; test exact ceiling, one unit over, prior partial settlements, reversals and concurrent attempts.
13. Any failure after source, movement, journal or balance writes rolls back the entire transaction.
14. Closed accounting period, stale source, inactive account, deleted source, or mismatched company blocks posting.

### C. Double-entry and subledger invariants

15. Every posted event has a balanced journal group; no unbalanced or orphan GL line can commit.
16. Drawer movement sum equals Drawer subledger balance; Bank movement sum equals each Bank Account subledger balance.
17. Cash-only movements have no Bank Account ID; Bank movements require the exact same-company Bank Account ID.
18. Cash Drawer and Bank Account balances never mutate each other.
19. Cash subledger total + Bank subledger total ties to GL 1001 under the approved component mapping. If mapping is unresolved or the tie-out cannot be proven, posting is denied.
20. Transfer legs share one Transfer ID and commit or roll back together; transfer creates no revenue/expense. In-transit tests remain gated on policy decision.
21. Reconciliation is read-only, reports source-level differences and never inserts balancing plugs or changes balances.

### D. Workflow-specific adversarial cases

22. POS Cash, POS Bank, and current Cash-or-Bank + Credit split each create only the intended tender; POS reversal preserves original tender attribution and does not duplicate movements.
23. AR Cash receipt and Bank receipt reduce the same verified receivable once and update only the selected subledger.
24. Purchase AP Cash and Bank payments remain distinct from Shipment Cost AP; partial payment, full payment, overpayment, reversal and duplicate replay are covered.
25. Expense recognition without payment creates no Cash/Bank movement. Actual Cash or Bank settlement is a separate source-bound event.
26. Sales Return Credit creates no cash/bank movement. Cash refund requires Drawer; Bank refund requires Bank Account. Cross-selecting or omitting the instrument is rejected.
27. Purchase prepayment cannot settle from a draft save; it requires approved source, actual instrument, supplier-balance treatment and ceiling. GRN receipt alone cannot settle.
28. Shipment Delivered creates no Cash-paid settlement. Shipment cost recognition and actual settlement are separate; duplicate Purchase landed-cost capitalization is rejected.
29. Shipment Cost AP foreign-currency recognition preserves immutable FX snapshot and functional-currency journal; foreign-currency Cash/Bank settlement remains blocked.
30. Reversal/replacement leaves original event immutable and links exact compensating entries; repeated reversal is rejected or idempotently replayed according to approved contract.

## 4. Explicit unresolved policy gates

Do not invent or implement these parameters:
- Supervisor takeover/emergency dual-custody roles, evidence and approval thresholds.
- Shipment-cost recognition account, payable owner, and whether Shipment Cost AP is the approved source of record versus Purchase landed-cost capitalization.
- Purchase prepayment supplier-balance recognition, refunds/reversals, and ceiling calculation across Draft / Confirmed / Received states.
- Cash variance materiality thresholds, allowed reasons, journal accounts and approval roles.
- Transfer in-transit state and bank statement timing/reconciliation policy.
- Opening Drawer/Bank snapshot format, source evidence, reviewer and approval requirements.

Affected workflows remain blocked, read-only, or review-only until the relevant decision is approved. No placeholder defaults.

## 5. Safe implementation sequence

1. Resolve the policy gates that affect each source path.
2. Design additive Drawer, shift/custody, movement, transfer and reconciliation schemas without changing historical rows.
3. Specify source-specific recognition and settlement RPC contracts; use narrow grants, fixed search_path, server-derived tenant/actor, permission/period checks, payload-hash idempotency, row/advisory locks and immutable journal lineage.
4. Implement one coherent atomic cutover per PR. Do not ship a UI that calls a new RPC before its schema/RPC/grants exist, or revoke legacy writes before all UI call paths are switched.
5. Add PostgreSQL 17 runtime fixtures for all relevant adversarial cases before enabling the feature.
6. Exact-head CI Green, full source/diff/security/accounting audit, review/comment audit and explicit user merge approval are mandatory.

## 6. Exclusions

- No Production DB writes, migration deployment, data repair/backfill, Storage/Edge Function changes, or Vercel deployment.
- No non-zero opening-balance posting.
- No multi-currency Cash/Bank settlement.
- No automatic variance adjustment or balancing plug.
- No inferred historical payment source.
- This design document is not approval to implement unresolved accounting policies or merge a future PR.
