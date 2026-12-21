# Approved Shipment Cost Accounting Policy — v1

Status: User-approved accounting policy baseline; documentation only.
Scope: ERP2 manual accounting and logistics workflows.
Approval: Explicit user approval recorded in the project conversation on 2026-12-21.
Safety: This document authorizes policy documentation and subsequent isolated implementation work only. It does not authorize Production database writes, migration deployment, historical data repair, Storage/Edge Function changes, or Production deployment.

## 1. Policy objectives and invariants

1. Logistics events, cost incurrence, accounting recognition, payment settlement, GRN receipt, and inventory capitalization are separate events.
2. Shipment Delivered never proves that a carrier was paid.
3. Every source cost has one recognition lifecycle. A cost cannot be expensed and capitalized, or recognized through legacy and new paths, more than once.
4. Actual payment method and custody source must be explicit. Cash requires a controlled Cash Drawer; Bank requires a same-company active Bank Account.
5. Capitalization requires a direct, evidenced relationship to acquisition of identifiable goods and an approved allocation to Purchase/Cargo.
6. All accounting postings must be balanced, atomic, tenant-scoped, idempotent, period-valid, immutable after posting, and traceable to source evidence.
7. Historical records are not reclassified or backfilled by inference. Corrections use approved reversal/replacement workflows.

## 2. Approved cost classification

### 2.1 Operating expense

Use this classification when the cost is not eligible for inventory capitalization under the company's approved accounting policy.

- Recognize through the Shipment Cost AP / operating-expense lifecycle.
- Credit recognition creates a supplier payable; it is not payment.
- Actual settlement is a separate event.
- Costs must not be included in GRN landed-cost allocation.
- Examples may include storage after goods are available for sale, penalties, abnormal waste, and unrelated operating charges. Cost-code eligibility remains subject to applicable accounting policy and law.

### 2.2 Capitalizable freight and directly attributable acquisition costs

Use this classification only when the cost is directly attributable to bringing identifiable purchased goods to their present location and condition, and the source evidence and allocation are approved.

- Link the cost to a Trip/Cargo and the beneficiary Purchase line(s).
- Allocate only to eligible goods using an approved allocation basis.
- GRN consumes the eligible recognized allocation balance, proportionally for partial receipts and the exact remaining balance on the final receipt, with deterministic rounding.
- Inventory capitalization uses the approved GRN bridge (Dr Inventory / Cr freight clearing).
- Do not also recognize the same cost as an operating expense.
- A payable, if the carrier is unpaid, remains an independent liability until actual settlement. GRN capitalization must not create a second payable or settle the first one.
- A cost with no valid Purchase/Cargo beneficiary is not capitalizable merely because it is a transport charge.

### 2.3 Unlinked or uncertain charges

- Default classification is `pending_policy`.
- Do not infer capitalization from cost description, carrier, shipment status, or proximity to a Purchase.
- Require evidence, a responsible payee where payable recognition is requested, and an authorized classification decision.
- Until resolved, block accounting recognition and GRN allocation. Do not create a balancing plug.

## 3. Recognition and settlement are separate

- Cost incurrence/approval is not payment.
- Recognition establishes the accounting treatment and, where applicable, the supplier obligation.
- Settlement records the actual transfer of funds and reduces the payable.
- Shipment Delivered, Trip Delivered, Stage Delivered, GRN receipt, or Purchase completion must not automatically create a Cash-paid expense or settlement.
- Cash settlement requires a Cash Drawer ID, an open authorized custody shift, a valid custodian/permission check, sufficient available balance, and an immutable settlement journal/event.
- Bank settlement requires a same-company active Bank Account, sufficient available balance, and a source-bound immutable settlement journal/event.
- Until Cash Drawer subledger and custody controls are implemented for the relevant path, Cash settlement must be blocked. Do not substitute generic GL 1001 for proof of physical cash custody.
- Settlement cannot exceed the outstanding payable. Partial settlements are allowed only with exact source linkage and idempotency.

## 4. Legacy Shipment compatibility and no-double-count boundary

The existing legacy path uses `shipments` and `purchase_shipment_costs`. Existing GRN logic aggregates legacy `purchase_shipment_costs.amount` and allocates freight across partial GRNs, including a final remainder adjustment.

The newer Trip workflow uses `transport_trips`, `trip_cargo`, `transport_stages`, `shipment_cost_lines`, and `shipment_cost_allocations`.

These are separate source families:

- Preserve legacy shipment IDs, legacy cost links, GRN history, and historical expense rows.
- Do not reuse `purchase_shipment_costs` as the new Trip allocation store.
- Do not aggregate the same freight from both legacy `purchase_shipment_costs` and new Trip allocations into one GRN.
- Add an explicit source discriminator and immutable GRN-to-source-allocation records before enabling the new Trip landed-cost bridge.
- A unique source/allocation/GRN key must prevent duplicate consumption under retries and concurrent GRN requests.
- Do not invent historical Trip/Stage links or rewrite old rows.

### Required legacy behavior correction

The current legacy `rpc_save_shipment_v2` path automatically calls `rpc_record_expense_v2` with `cash` when a positive-charge shipment first becomes Delivered. For Purchase-linked shipments it then records the expense in `purchase_shipment_costs`.

This behavior conflicts with the approved policy. A forward-only, tested correction must make delivery logistics-only and must not silently mark the cost as Cash paid. Preserve historical rows and their original journals. Define a safe prospective cost-recognition path before removing or replacing the legacy side effect; do not simply discard the cost or rewrite history.

## 5. Current implementation constraints confirmed by source audit

1. `rpc_post_shipment_cost_payable_v1` currently permits Credit recognition only when `capitalization_class='operating_expense'`. It explicitly blocks other classes until landed-cost allocation is implemented.
2. The current payable recognition posts Dr 5200 / Cr 2100 and updates the supplier scalar balance.
3. The current payable settlement RPC supports Cash/Bank and posts against GL 1001, but its Cash path has no Cash Drawer ID or custody-shift linkage. It must not be treated as a production-ready controlled Cash settlement.
4. New `shipment_cost_allocations` are a distinct Trip source. The existing validation constrains allocation totals to the source cost line; the GRN bridge, recognized-capitalizable eligibility, reversal, and source discriminator still need an explicit implementation and runtime proof.
5. Legacy `purchase_shipment_costs` and new Trip allocations have different source identities and must remain non-overlapping.

These constraints are not approval to deploy or execute a migration.

## 6. Required implementation sequence

### Phase A — legacy delivery/payment separation

- Replace the implicit Delivered-to-Cash assumption with a logistics-only transition.
- Design a source-bound cost recognition workflow that preserves the legacy cost and GRN compatibility contract.
- Ensure Shipment permission does not implicitly require Expense permission merely to deliver goods.
- Preserve idempotency, company scoping, period guards, immutable ledger history, and existing GRN partial/final allocation behavior.
- Add adversarial PostgreSQL 17 runtime tests for first delivery, repeated delivery, concurrent retries, positive/zero charges, Purchase-linked/unlinked shipments, permission boundaries, rollback, and historical compatibility.

### Phase B — operating-expense Shipment Cost AP

- Keep approved operating expenses on the existing controlled recognition lifecycle.
- Make settlement independent from recognition.
- Block Cash settlement until Cash Drawer/custody integration exists.
- Verify Bank account ownership, availability, balance, period, payable ceiling, supplier balance, ledger group, idempotency, and rollback.
- Test partial/full settlement and concurrent duplicate requests.

### Phase C — capitalizable cost and GRN bridge

- Implement a dedicated recognition treatment for capitalizable costs; do not route them through the operating-expense-only RPC.
- Define the clearing/payable accounting entries so that the supplier payable is recognized once and remains outstanding until settlement.
- Permit GRN allocation only for approved, recognized, capitalizable cost lines with verified beneficiary Purchase/Cargo allocations.
- Add immutable source-to-GRN allocation and reversal records, unique consumption keys, partial receipt math, deterministic final remainder, and atomic rollback.
- Prove that legacy freight and new Trip freight cannot overlap or be counted twice.

### Phase D — Cash Drawer and reconciliation

- Implement Cash Drawer per Location + Register, one accountable primary custodian per open shift, and approved takeover/emergency controls.
- Require Drawer ID and active custody shift on all cash settlements/refunds/transfers.
- Reconcile Drawer subledger, Bank subledger, and shared GL 1001 control balance independently.
- Never auto-adjust cash variance or create balancing plugs.

### Phase E — controlled rollout gates

- Run all new database tests only in isolated synthetic PostgreSQL 17.
- Run full existing GRN, Shipment/Expense, Shipment Cost AP, Bank, tenant isolation, and accounting regression suites.
- Require exact-head CI Green, full diff review, and post-merge Main CI Green before proceeding to another PR.
- Production migrations, Production DB changes, historical data changes, and deployments each require separate explicit approval.

## 7. Mandatory adversarial invariants

- One cost source cannot have both expense recognition and landed-cost capitalization.
- One source allocation cannot be consumed twice by one or multiple GRNs.
- Partial GRNs plus final GRN must equal the exact eligible source amount, with no over-allocation or unexplained remainder.
- Unapproved, pending-policy, reversed, unrecognized, or ineligible cost is excluded from GRN capitalization.
- Delivery cannot create Cash settlement or mutate Drawer/Bank balances.
- Cash settlement without Drawer and open custody shift is rejected.
- Bank settlement with another tenant's, inactive, or deleted account is rejected.
- Tenant A cannot inspect or mutate Tenant B costs, payables, allocations, settlements, or journals.
- Same idempotency key and payload replays the original result; same key with a different payload is rejected.
- Concurrent retries produce exactly one recognition, settlement, or GRN allocation.
- Closed periods reject financial posting unless a separately approved adjustment policy permits it.
- Any failure between source transition, ledger insert, supplier/bank/drawer update, allocation, and audit write rolls back the entire transaction.
- Posted history is immutable; corrections use controlled reversal and replacement.

## 8. Explicit exclusions

This policy does not authorize:
- Production database writes or migrations.
- Historical expense, payable, stock, balance, or cost reclassification.
- Automatic repair of ledger, supplier balance, stock, cost, or quantity.
- Production Storage or Edge Function changes.
- Vercel or other Production deployment.
- Enabling Cash settlement before Cash Drawer custody controls are complete.
