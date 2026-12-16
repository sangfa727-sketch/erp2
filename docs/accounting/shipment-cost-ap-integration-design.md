# Shipment Cost, Multi-Stage Logistics & AP Integration — Design Specification

Status: Design baseline only; no schema or runtime implementation is included.
Base: `main` (read-only source audit; latest known merged commit `7593572ae98b9cdfa490138f0a70db8305d47b42`).
Scope: Manual ERP workflows only. No AI scope. No Production migration or deployment is authorized by this document.

## 1. Objectives and invariants

Support both direct transport (one stage) and multi-stage transport (ordered legs) with multiple independently attributable costs per stage. Preserve current Purchase → Shipment → GRN → Stock → AP/GL workflows.

Non-negotiable invariants:

1. Existing `shipments.id`, `purchase_shipment_costs`, GRN records, purchase references, and historical expense rows remain valid.
2. No cost is posted or capitalized twice. A cost line has one recognition lifecycle and explicit links to any expense, payable, payment, and landed-cost allocation.
3. Cash, Bank, and Credit reflect the actual settlement state; delivery must never infer Cash.
4. Every financial posting is balanced, atomic, tenant-scoped, idempotent, period-valid, and traceable to its source cost line.
5. Posted records are immutable. Corrections use reversal + replacement; no silent mutation.
6. Logistics completion, cost approval, finance recognition, payment settlement, goods receipt, and QC are separate states.
7. Existing GRN partial-allocation and final-remainder behavior must remain unchanged unless a replacement passes equivalent and expanded runtime tests.

## 2. Audited current-state constraints

- `shipments` currently represents a single transport record with one origin/destination and one aggregate charge model; no explicit ordered stage/group abstraction exists.
- Multiple shipment rows may be linked to one Purchase, but no reliable sequence/parent relationship exists.
- `purchase_shipment_costs` currently has `unique(shipment_id)` and `unique(expense_id)`; it can represent only one linked cost/expense per shipment.
- GRN requires purchase-linked shipment legs to be Delivered or Cancelled.
- Shipment delivery currently calls `rpc_record_expense_v2` with `paid_by='cash'` and no bank account. This misstates Bank/Credit costs.
- Expense RPC enforces Expense permission, creating a hidden dependency for a user who has Shipment permission but not Expense permission.
- Expense posting supports Cash/Bank, not a complete Credit payable lifecycle.
- AP payment/reconciliation is purchase-oriented. An unallocated supplier payment is surfaced as an integrity/reconciliation issue; it must not be used as a workaround for shipment-cost AP.
- GRN aggregates `purchase_shipment_costs.amount` and allocates shipment freight across partial GRNs, including a final remainder adjustment. The journal debits Inventory (1200) and credits the freight reclassification account (5200) for the allocated freight component.
- Existing GRN deletion uses controlled reversal entries. This does not establish that shipment cost expense reversal is already implemented.
- Existing source includes immutable-ledger and idempotency patterns; reuse those patterns rather than introducing a generic weak idempotency table.

## 3. Recommended data model (additive)

### 3.1 Shipment grouping and ordered stages

Add a logical shipment-group/consignment record, scoped to company and normally linked to a Purchase:

- `shipment_groups`: id, company_id, purchase_id (nullable only for supported non-purchase shipments), reference, status, created_by, created_at, updated_at.
- Add nullable `shipment_group_id` and positive `stage_no` to existing `shipments`.
- Unique(company_id, shipment_group_id, stage_no) where group_id is not null.
- Preserve legacy shipments with null group_id; do not fabricate historical group/stage assignments.
- Direct shipment is one group with one stage. Multi-stage shipment is one group with N ordered stages.
- Validate same-company ownership of Purchase and Shipment. Stage numbers cannot be duplicated. Do not allow stage N+1 to be completed while required prior stage is incomplete, except an explicitly approved exception with audit reason.

### 3.2 Multiple cost lines per stage

Add `shipment_cost_lines`:

- id, company_id, shipment_id, cost_code, description, amount, currency_code, supplier_contact_id (nullable only for non-payable cash expense where policy permits), incurred_at, evidence metadata/hash, approval_status, approved_by, approved_at, created_by, created_at.
- Cost codes: freight, loading, unloading, handling, storage, insurance, customs, other.
- Positive finite amount; currency must match company functional currency until FX support is explicitly designed.
- Cost line immutable after posting; draft may be edited under permission.
- One shipment has many cost lines. Do not overload `shipments.charge_rate` as the detailed cost ledger.

### 3.3 Settlement and posting links

Do not assume one cost line equals one expense or one AP payment. Introduce explicit source links:

- Cost recognition must record exactly one accounting source: expense posting (Cash/Bank paid) OR payable recognition (Credit/unpaid) OR an approved split allocation if partial payment-at-recognition is explicitly supported.
- A cost line can have multiple settlement events over time.
- Each settlement event records amount, method (cash/bank), bank_account_id when bank, payment date, idempotency key/hash, actor, and ledger entry group.
- Credit recognition creates a payable obligation linked to the transporter/supplier contact. Later settlement debits AP (2100) and credits Cash/Bank (1001 or the configured bank mapping).
- Keep payment records distinct from cost recognition; never create a second expense on AP payment.
- AP reconciliation must include shipment-cost payable sources as first-class obligations, not classify their payments as unallocated purchase payments.
- Prefer a source-aware AP model or a dedicated shipment-cost payable source view/table with stable source IDs. Do not silently repurpose purchase_id for a shipment cost.
- The final physical schema must be reconciled with the actual `ap_payments` columns, constraints, RPC signatures, and AP reconciliation view before implementation.

### 3.4 GRN freight bridge

Preserve `purchase_shipment_costs` as the compatibility bridge consumed by current GRN allocation, but change its cardinality safely:

- Replace one-row-per-shipment uniqueness only after a migration has established an aggregate contract.
- Recommended: one row per approved/recognized shipment cost line, with `shipment_id`, `purchase_id`, `cost_line_id`, amount, and source posting link; unique(cost_line_id).
- GRN freight amount for a purchase = sum of eligible, approved, recognized, not-yet-reversed freight/landed-cost lines for that Purchase.
- Non-capitalizable costs must be explicitly excluded by policy and remain operating expense.
- A cost line must not be eligible for GRN allocation before it is approved and accounting-recognized.
- Partial GRNs allocate proportionally under the existing method. Final GRN takes the exact remaining eligible balance with deterministic rounding.
- Store allocated-to-date and remaining-to-allocate at source level or derive them from immutable allocation rows. Never mutate source cost amount to simulate allocation.
- Add a unique GRN/cost-line allocation key to prevent duplicate allocation. Reversal must unwind only the corresponding unallocated/allocated portion under a defined policy.
- Block deletion/reversal of a cost line once any GRN has capitalized it unless a dedicated atomic unwind path reverses the affected GRN/stock/ledger chain. Default safe behavior: block and route to controlled correction.

## 4. Accounting treatment

Use existing approved COA mappings and verify each company's actual account availability before posting. Do not assume all tenants have all accounts seeded.

### 4.1 Paid at recognition

Cash:
- Dr 5200 eligible freight/transport clearing
- Cr Cash account (1001 or configured cash mapping)

Bank:
- Dr 5200 eligible freight/transport clearing
- Cr selected company bank ledger mapping
- Update bank balance atomically with ledger and cost source.

### 4.2 Credit / payable at recognition

- Dr 5200 eligible freight/transport clearing
- Cr 2100 Accounts Payable
- Update supplier balance atomically.
- Link payable to exact shipment cost line and transporter/supplier.

### 4.3 Later payment of payable

Cash:
- Dr 2100
- Cr Cash

Bank:
- Dr 2100
- Cr selected Bank account

Payment cannot exceed outstanding amount. Partial payments are supported; settlement status is derived as unpaid / partially paid / paid. Supplier balance and ledger must reconcile.

### 4.4 GRN capitalization

For eligible shipment cost allocated to received goods:
- Dr 1200 Inventory
- Cr 5200 freight/transport clearing

This clears the recognized freight clearing balance while retaining the cash/bank/AP settlement accounting. The transporter's AP remains outstanding until actually paid. Do not credit the transporter AP a second time during GRN.

### 4.5 Cost eligibility

Define a company accounting policy for capitalizable costs. Freight, loading, unloading, and directly attributable handling may be capitalizable where applicable. Storage after goods are available for sale, penalties, abnormal waste, and unrelated operating costs must not be automatically capitalized. Require explicit cost_code eligibility and approval. Tax/local legal treatment remains separately configurable.

## 5. RPC contracts and authorization boundaries

Proposed RPC responsibilities (names are provisional; exact signatures follow codebase conventions):

1. `rpc_create_shipment_group_v1`: create consignment; company and purchase ownership checks.
2. `rpc_assign_shipment_stage_v1`: attach existing shipment to group and assign unique ordered stage; prevent cross-company linking.
3. `rpc_upsert_shipment_cost_line_v1`: create/update draft cost lines only; validate cost code, amount, currency, supplier, evidence and idempotency.
4. `rpc_submit_shipment_cost_line_v1`: freeze submitted cost and create approval task/state.
5. `rpc_approve_shipment_cost_line_v1`: independent approval; enforce no self-approval if company policy requires.
6. `rpc_post_shipment_cost_v1`: one atomic recognition path; cash/bank/credit explicit; request hash + advisory transaction lock; source snapshot; ledger group; audit event; update supplier/bank balance as appropriate.
7. `rpc_settle_shipment_cost_payable_v1`: partial/full cash or bank settlement; AP debit, cash/bank credit; exact payable source; idempotent.
8. `rpc_allocate_shipment_cost_to_grn_v1` OR integrate a source-aware allocator into existing GRN RPC: allocate eligible cost lines once; preserve partial/final allocation and rounding.
9. `rpc_reverse_shipment_cost_v1`: allowed only when no downstream allocation/payment dependency exists, or performs a fully controlled chain reversal. Never delete source rows.
10. Shipment stage delivery RPC: logistics-only transition. It must not auto-create a Cash expense. Delivery should not require Expense permission unless the actor is explicitly performing a finance posting action.

Authorization:
- Logistics role: stage create/update/deliver only.
- Finance role: cost recognition and settlement.
- Approver: cost approval, ideally independent from creator.
- Receiving/QC role: GRN and condition assessment.
- All RPCs derive company/user from trusted auth context, enforce tenant equality, use fixed search_path SECURITY DEFINER only where required, and revoke direct table writes from API roles.
- Use exact permission checks, not a broad OR list when the action requires a specific permission.

## 6. State machines

Stage: planned → in_transit → delivered; cancelled only with reason and authorization.

Cost line: draft → submitted → approved → posted; rejected/voided only before posting. Posted corrections: reversed → replacement posted.

Payable: unpaid → partially_paid → paid. Disputed/held is an additional controlled state, not a deletion.

GRN allocation: unallocated → partially_allocated → fully_allocated; reversal tracked by separate immutable reversal/allocation records.

Do not conflate stage delivery with cost approval, finance posting, payment, or GRN receipt.

## 7. Required tests (must run in disposable local/CI PostgreSQL)

### Logistics and cost capture
1. Direct one-stage shipment with multiple cost lines.
2. Three-stage shipment with distinct origins/destinations, carriers, and stage sequence.
3. Duplicate stage number rejected; later stage cannot complete before prior stage without approved exception.
4. Multiple cost lines per stage accepted; cross-company line/shipment rejected.
5. Missing supplier on Credit cost rejected.
6. Delivery with Shipment permission only succeeds without Expense permission and creates no implicit cash posting.

### Recognition and settlement
7. Cash recognition posts Dr 5200 / Cr Cash exactly once.
8. Bank recognition posts Dr 5200 / Cr selected Bank and updates that bank balance exactly once.
9. Credit recognition posts Dr 5200 / Cr 2100 and increments correct supplier balance.
10. Partial and full AP settlement post Dr 2100 / Cr Cash-or-Bank; overpayment rejected.
11. Retry same idempotency key + same payload returns original result; same key + different payload rejected.
12. Concurrent duplicate recognition produces one journal group only.
13. Bank account from another company, inactive account, or invalid payment method rejected.
14. All journal groups balance to the smallest currency unit; supplier and bank subledgers reconcile.

### GRN and landed cost
15. One GRN allocates all eligible cost lines exactly once.
16. Multiple partial GRNs allocate proportional cost with deterministic rounding.
17. Final GRN receives exact remaining cost; no residual cent or over-allocation.
18. Non-capitalizable cost excluded from Inventory and remains expense.
19. Unapproved/unposted/reversed cost excluded from GRN.
20. Duplicate GRN request and retry do not duplicate cost allocation.
21. Cost line reversal after partial allocation is blocked unless the complete downstream unwind succeeds atomically.
22. Existing purchase shipment freight fixtures remain unchanged and pass regression tests.

### Reversal, security, and audit
23. Posted cost cannot be edited/deleted by authenticated direct table mutation.
24. Reversal creates equal/opposite linked journal entries and preserves original record.
25. Tenant A cannot read, approve, post, settle, allocate, or reverse Tenant B records.
26. Permission matrix: Logistics, Finance, Approver, Receiving, Admin.
27. Self-approval denied when policy enabled.
28. Audit captures actor, company, request ID, before/after snapshots, evidence hash, reason, timestamps, source cost line, journal group, and downstream GRN allocation IDs.
29. Closed accounting period rejects recognition, settlement, allocation, and reversal unless controlled period-adjustment policy applies.
30. Failure injected between source mutation, ledger insert, bank/supplier update, and audit insert rolls back the entire transaction.

## 8. Migration sequencing and rollout gates

Migration A — additive schema:
- Add group/stage, cost-line, settlement/source-link, and allocation tables/columns.
- Add constraints, indexes, RLS, and no direct authenticated write access.
- No legacy row rewrite.

Migration B — RPCs:
- Add draft/submit/approve/recognize/settle/stage assignment functions.
- Add exact grants and permission tests.
- Do not alter current delivery behavior until new UI and RPC path are ready.

Migration C — GRN compatibility:
- Add source-aware cost aggregation and allocation rows.
- Backward-compatible read of existing `purchase_shipment_costs` rows.
- Prove old and new aggregate totals match for legacy data before enabling new writes.
- Keep final-remainder behavior and deletion guards.

Migration D — UI:
- Shipment group/stage sequence UI.
- Multi-cost-line capture.
- Explicit payment method and bank account.
- Approval/Finance settlement views.
- Reconciliation drill-down from cost → payable/payment → ledger → GRN allocation.

Migration E — controlled cutover:
- Feature flag per company.
- Existing shipments remain on legacy flow until explicitly migrated/closed.
- No backfill of historical cost/payment values without source evidence.
- Reconciliation report must show zero unexplained difference before enabling.

## 9. Blocking questions / facts to resolve before implementation

These are implementation gates, not assumptions:

1. Fetch exact current `ap_payments` schema, constraints, triggers, RLS, and all RPC call sites; decide whether a source-aware extension is safer than a dedicated payable table.
2. Fetch full current AP reconciliation view/function definition and prove how a shipment-cost payable will appear without being treated as an unallocated payment.
3. Verify company bank-account-to-ledger account mapping and cash account mapping; do not hardcode 1001 for all payment instruments without checking.
4. Verify all company COA account availability and account types for 1200, 2100, 5200, 1001, and bank mappings.
5. Inspect the exact current Shipment delivery function and UI to define a safe transition from auto-Cash posting; no silent behavior change.
6. Run current GRN runtime fixtures and AP reconciliation runtime fixtures before and after implementation.
7. Obtain a working local checkout/CI environment. GitHub DNS prevented local clone in the previous session; do not bypass build/test requirements with untested direct source edits.

## 10. Completion criteria

The feature is not complete until:
- Direct and multi-stage journeys both work.
- Multiple cost lines per stage work.
- Cash, Bank, and Credit are faithfully represented.
- AP, Bank, Cash, Inventory, and GL reconcile.
- Partial/final GRN allocation and rounding pass runtime tests.
- Duplicate/concurrent calls are idempotent.
- Reversals are immutable and safe.
- Tenant isolation and permission matrix pass.
- Exact PR HEAD CI is Green and a full diff/security/accounting audit is complete.
- No Production migration or deployment occurs without separate explicit approval.


## 11. Additional Production metadata audit — AP and Bank source constraints

Read-only Production metadata/function-definition audit (no business rows read):

- `ap_payments` has nullable `purchase_id`, `contact_id`, `company_id`, `payment_method`, `bank_account_id`, `idempotency_key`, and `request_hash`. Its foreign keys point to Purchase, Contact, Company, and Bank Account. It has no explicit `source_type` / `source_id` discriminator.
- `rpc_record_ap_payment_v2` accepts `p_purchase_id` as nullable, but when it is null the payment is not attached to a specific payable source. Its own comments and the AP reconciliation function treat such payments as unallocated supplier payments. Do not use this nullable path for shipment-cost payable settlement.
- `rpc_ap_reconciliation_v1` constructs its primary rows from `public.purchases` only. It calculates source AP from ledger references to Purchase/GRN and related return dispositions, and links payment totals by `ap_payments.purchase_id`. Supplier-level payments with null purchase_id are flagged as `unallocated_supplier_payment`. Shipment-cost liabilities are not currently first-class AP rows.
- `v_ap_outstanding` is only a supplier-contact balance view; it does not provide source-level payable traceability.
- `bank_account_types` has name/icon/company metadata but no GL account-code mapping column. `bank_accounts` has `account_type_id`, balances, active/deleted flags, and company scope. `ledger` has a `bank_account_id` attribution column and a foreign key to Bank Account.
- Current Expense and AP payment RPCs post to generic account code `1001` for the cash/bank credit leg and attach `bank_account_id` to the ledger row when Bank is selected. The current bank account type does not select a separate GL account code. New work must preserve this existing convention unless a separate approved COA/bank-mapping project is completed; do not invent per-bank GL codes.
- `ledger.account_code` is constrained by the company-specific COA foreign key. Every posting must verify the required account exists and is active for that company before insert.
- Production `ap_payments` RLS currently exposes SELECT to authenticated users with company scope and AP permission. Direct writes remain RPC-controlled. New shipment payable/payment tables must follow the same server-controlled write boundary.

### Updated implementation decision

A dedicated source-aware shipment payable subledger is required unless the AP module is deliberately refactored to support polymorphic payable sources end-to-end. The safer first implementation is:

1. Keep existing `ap_payments` purchase-only semantics unchanged.
2. Add shipment-cost payable obligations keyed by immutable `shipment_cost_line_id`, supplier/contact, company, and recognition ledger group.
3. Add shipment-cost settlement records keyed to that payable source, with cash/bank details and idempotency hash.
4. Extend `rpc_ap_reconciliation_v1` to return a separately typed `shipment_cost_payables` collection (or a normalized source union) while preserving its existing `purchases` response contract for current UI clients.
5. Extend AP UI to show source type, stage, shipment reference, transporter, original payable, paid-to-date, outstanding, and linked journal groups. Do not let shipment settlements enter the purchase-level `ap_payments` aggregation.
6. Keep supplier contact balance reconciliation as a cross-check, not the sole source of payable truth. Purchase AP + shipment-cost AP + other approved supplier obligations must reconcile to the supplier control balance with explicit source attribution.

### Additional blocking gates

- Inspect all call sites and grants for both `rpc_record_expense_v2` overloads. The legacy non-idempotent overload must not be used by new shipment workflows.
- Verify exact COA active-account state per tenant through an approved non-business-data metadata/aggregate check before enabling posting.
- Verify bank account balance updates and ledger attribution reconcile under concurrent AP and expense payments.
- Decide whether supplier balance is a materialized control total or derived from payable source rows; migration must reconcile existing balances before changing update semantics.


### Confirmed RPC grants and immutable ledger trigger

A final read-only grant/trigger check confirmed:

- The idempotent `rpc_record_expense_v2(text,date,text,text,numeric,text,uuid,text,uuid)` overload is executable by `authenticated`.
- The older non-idempotent `rpc_record_expense_v2(date,text,text,numeric,text,uuid,text,uuid)` overload is executable by `postgres` only; it is not exposed to `authenticated`. New workflows must call only the idempotent overload.
- `rpc_record_ap_payment_v2` and `rpc_ap_reconciliation_v1` are executable by `authenticated` (with internal AP permission checks).
- Ledger has BEFORE UPDATE and BEFORE DELETE triggers calling `fn_block_ledger_mutations()`; the ledger remains append-only through those mutation paths.
- No direct table triggers were found on `ap_payments`, `bank_accounts`, or `expenses` in the inspected Production metadata. Source mutation, audit event, balance update, and journal creation therefore need to remain explicit in the atomic SECURITY DEFINER RPC transaction; do not assume a hidden trigger will provide missing audit coverage.


## 12. Shipment / GRN / AP constraint audit — exact schema and source confirmation

Read-only Production metadata plus current-main source review:

### 12.1 Exact relational constraints

- `shipments` is company-scoped with primary key `id`, but the table has no composite `(company_id,id)` unique key exposed in the inspected constraints. Its `ref_type` supports purchase/sale/standalone; `status` supports pending/in_transit/delivered/cancelled.
- `purchase_shipment_costs` has mandatory `purchase_id`, `shipment_id`, `expense_id`; FK delete behavior is RESTRICT for Purchase, Shipment, and Expense. It enforces both `UNIQUE(shipment_id)` and `UNIQUE(expense_id)`.
- `ap_payments` has nullable `purchase_id`, contact and bank account references, amount > 0 check (currently NOT VALID), idempotency key/hash columns, but no source discriminator or composite company-scoped foreign keys in the inspected constraints.
- Shipment RLS policies currently permit company-scoped reads and Shipment-permission writes; the UI calls `rpc_save_shipment_v2`, not direct table writes.
- `purchase_shipment_costs` has RLS enabled and all direct API privileges revoked; it is RPC-only.

### 12.2 Exact delivery behavior confirmed in source

The current `rpc_save_shipment_v2`:
- Requires the Shipment permission.
- Uses request hash + company/domain/key advisory lock.
- When transitioning a shipment to Delivered, locks and validates the Purchase, then calls the idempotent Expense RPC in the same database transaction.
- Hardcodes `paid_by='cash'` and `bank_account_id=NULL`.
- The Expense RPC requires Expense permission. Thus a Shipment-only staff member may fail delivery because of an unrelated Finance permission dependency.
- For Purchase shipments it writes exactly one `purchase_shipment_costs` row, which is why the existing schema has one freight aggregate per shipment.
- Inserts a shipment audit event in the same transaction.
- Deletion is blocked for Delivered or financially posted shipments; it requires controlled reversal.

This confirms the bug is not merely a UI label: the database function itself records every delivered shipment charge as Cash. It also confirms that shipment update, expense creation, cost bridge insert, and audit event are transactionally coupled; any replacement must preserve atomic rollback while removing the false Cash assumption.

### 12.3 GRN contract that must remain stable

The current GRN RPC:
- Requires all Purchase-linked shipment rows to be Delivered or Cancelled.
- Sums `purchase_shipment_costs.amount` for the Purchase.
- Uses `v_target_shipment_fee`, prior allocated freight and `v_receipt_shipment_fee` to allocate partial receipts, including the final remainder.
- Existing contract tests explicitly require these tokens and the freight capitalization behavior.

### 12.4 Important schema correction to the proposed group model

Do not add only `shipment_group_id` and assume the current `shipments.ref_id` model is enough. The additive migration must add a same-company composite key/reference strategy (or a SECURITY DEFINER-only assignment RPC with explicit same-company validation and supporting unique index) so a Shipment Group cannot be linked across tenants. The same applies to cost-line → shipment → purchase → supplier relationships.

### 12.5 Revised safest migration strategy

- Keep the existing `purchase_shipment_costs` table and its legacy rows intact; do not immediately drop `UNIQUE(shipment_id)`.
- Add a new source-of-truth table for cost lines and a separate allocation bridge. Legacy rows continue to feed the existing GRN aggregate.
- Change GRN to aggregate legacy freight plus only new-format eligible cost allocations. A strict source discriminator / migration state must guarantee that one shipment's cost is represented in either legacy or new format, never both.
- For each new shipment cost line, create one approved accounting recognition source. If the cost is Credit, it creates a source-aware payable; if paid Cash/Bank, it creates a settled expense source. Do not create a second expense automatically on delivery.
- Prefer stage-only delivery RPC with no financial side effect. A separate Finance posting RPC records the explicit payment method / payable.
- New cost line → payable → payment → ledger → GRN allocation links must use immutable source IDs and composite company-scoped FKs wherever possible.


## 13. Exact Expense posting convention confirmed from current-main function source

The idempotent Expense RPC body in `20261216162946_reject_non_finite_manual_ar_and_expense_amounts.sql` confirms the existing convention:

- It creates an Expense row with `paid_by`, `bank_account_id`, `ledger_entry_group_id`, `idempotency_key`, and `request_hash`.
- It posts Dr 5200 / Cr 1001, and stores the selected `bank_account_id` on the credit ledger line.
- When a bank account is supplied, it decrements `bank_accounts.current_balance` by the expense amount in the same RPC transaction.
- It checks Expense permission and is therefore not suitable as an implicit side effect of a Logistics-only delivery action.
- This means 1001 is the current system's cash/bank control account convention; the selected bank account is separately attributed on the ledger row. Do not introduce a new per-bank GL account mapping in this shipment feature.
- The new shipment Finance RPC must follow the existing posting convention for paid Cash/Bank costs, but add explicit bank-account ownership/active validation and audit linkage to the shipment cost line. Credit/unpaid costs must use Dr 5200 / Cr 2100 and must not create a Cash/Bank expense record.
- At GRN capitalization, the existing Dr 1200 / Cr 5200 reclassification clears the eligible freight clearing amount. The same amount must not be expensed again or credited to AP again.

Implementation acceptance check: for a $100 eligible freight cost, the source must produce exactly one of (a) Dr 5200 $100 / Cr 1001 $100 with the correct Cash/Bank attribution, or (b) Dr 5200 $100 / Cr 2100 $100 as an unpaid transporter payable. Later GRN capitalization produces Dr 1200 $100 / Cr 5200 $100 exactly once. If Credit is later paid, settlement is Dr 2100 / Cr 1001 and does not touch 5200 or re-capitalize inventory.
