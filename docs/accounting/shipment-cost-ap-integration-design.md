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

### 3.1 Trip, cargo, and ordered stages — canonical model

Use the additive first-class Trip model defined in Section 14.2 and confirmed in Section 15.2. Do not retrofit legacy `shipments` into the primary stage model.

- `transport_trips`: one physical transport journey, company-scoped; it may contain one Purchase (the normal/default case) or multiple Purchases (advanced consolidated case).
- `trip_cargo`: explicit Purchase / Purchase-line / Product quantity membership. A Purchase may be split across Trips; one Trip may carry cargo from several Purchases.
- `transport_stages`: ordered legs belonging to a Trip. A normal direct shipment has one stage; multi-stage transport has two or more sequential stages.
- `stage_cargo`: explicit cargo quantity carried on each stage, including partial unloading, transfer, and split movements.
- Keep existing `shipments` and `purchase_shipment_costs` unchanged as the legacy compatibility path. Do not invent historical Trip or Stage links and do not double-count legacy freight.
- Default UI path: create a Trip for one Purchase, one cargo group and one stage. Only reveal additional Purchase/Cargo or Stage sections when the user chooses to add them. Multi-supplier consolidation is an optional advanced workflow, not a mandatory step.
- Enforce company-scoped relational keys and same-company parent validation. Stage order must be unique; later-stage movement cannot exceed verified carried-forward cargo quantity or bypass an incomplete prior stage without an authorized, audited exception.

### 3.2 Multiple cost lines per stage or Trip

Add `shipment_cost_lines` as the detailed cost source for the new Trip workflow:

- id, company_id, trip_id, stage_id (nullable for a Trip-wide charge), cost_code, description, amount, currency_code, payee_contact_id, incurred_at, evidence metadata/hash, approval_status, approved_by, approved_at, created_by, created_at.
- Cost codes: freight, loading, unloading, handling, storage, insurance, customs, other.
- Positive finite amount; every cost line carries an explicit ISO 4217 transaction currency. The currency may differ from the company's functional currency; validate it against the enabled currency master and require a trusted, date-effective FX rate plus immutable conversion snapshot before functional-currency posting/capitalization. Never infer currency from locale.
- A Trip or Stage may have multiple independent cost lines. One cost line may be allocated to one or more beneficiary Purchases through immutable allocation rows.
- The payee (who receives payment) is distinct from the beneficiary Purchase(s) that absorb the cost.
- Cost line immutable after posting; draft may be edited under permission. Do not overload legacy `shipments.charge_rate` as the detailed cost ledger.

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

### 3.4 GRN freight bridge and legacy compatibility

Keep the existing `purchase_shipment_costs` table and its current uniqueness/semantics unchanged for legacy Shipment records. Do not drop `UNIQUE(shipment_id)`, rewrite historical rows, or use this table as the new multi-line Trip allocation store.

For the new Trip workflow:

- Use immutable `shipment_cost_allocations` rows to assign each eligible cost line to beneficiary Purchase/Cargo records.
- GRN must consume only each Purchase's eligible, approved, finance-recognized, capitalizable allocation balance, net of valid reversals and prior GRN allocations.
- Implement a separate source-aware GRN allocation bridge or immutable GRN/cost-allocation records; preserve a clear source discriminator so legacy `purchase_shipment_costs` amounts and new Trip allocations can never overlap or be counted twice.
- Non-capitalizable costs must be explicitly excluded by policy and remain operating expense.
- A cost line must not be eligible for GRN allocation before it is approved and accounting-recognized.
- Partial GRNs allocate proportionally under the existing method. Final GRN takes the exact remaining eligible balance with deterministic rounding.
- Store allocated-to-date and remaining-to-allocate at source level or derive them from immutable allocation rows. Never mutate source cost amount to simulate allocation.
- Add a unique GRN/cost-allocation key to prevent duplicate allocation. Reversal must unwind only the corresponding unallocated/allocated portion under a defined policy.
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

1. `rpc_create_transport_trip_v1`: create a company-scoped Trip; no mandatory multi-supplier input.
2. `rpc_add_trip_cargo_v1`: attach one or more Purchase lines/products with explicit quantity and unit snapshots; validate same-company ownership.
3. `rpc_add_transport_stage_v1` / `rpc_update_transport_stage_v1`: create and maintain ordered legs with stage-cargo membership and movement invariants.
4. `rpc_upsert_shipment_cost_line_v1`: create/update draft cost lines only; validate Trip/Stage, cost code, amount, currency, payee, evidence and idempotency.
5. `rpc_submit_shipment_cost_line_v1` and `rpc_approve_shipment_cost_line_v1`: freeze submitted cost and apply independent approval; enforce no self-approval if company policy requires.
6. `rpc_post_shipment_cost_v1`: one atomic recognition path; Cash/Bank/Credit explicit; request hash + advisory transaction lock; source snapshot; ledger group; audit event; update supplier/bank balance as appropriate.
7. `rpc_settle_shipment_cost_payable_v1`: partial/full Cash or Bank settlement; AP debit, cash/bank credit; exact payable source; idempotent.
8. `rpc_allocate_shipment_cost_to_grn_v1` OR integrate a source-aware allocator into existing GRN RPC: allocate eligible Trip cost allocations once; preserve partial/final allocation and rounding.
9. `rpc_reverse_shipment_cost_v1`: allowed only when no downstream allocation/payment dependency exists, or performs a fully controlled chain reversal. Never delete source rows.
10. Transport-stage delivery RPC: logistics-only transition. It must not auto-create a Cash expense. Delivery should not require Expense permission unless the actor is explicitly performing a finance posting action.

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
- Add Trip, Cargo, Stage, Stage-Cargo, cost-line, settlement/source-link, and allocation tables. Keep legacy Shipment tables as a separate compatibility path.
- Add constraints, indexes, RLS, and no direct authenticated write access.
- No legacy row rewrite.

Migration B — RPCs:
- Add Trip/Cargo/Stage movement plus draft/submit/approve/recognize/settle functions.
- Add exact grants and permission tests.
- Do not alter current delivery behavior until new UI and RPC path are ready.

Migration C — GRN compatibility:
- Add source-aware cost aggregation and allocation rows.
- Backward-compatible read of existing `purchase_shipment_costs` rows.
- Prove old and new aggregate totals match for legacy data before enabling new writes.
- Keep final-remainder behavior and deletion guards.

Migration D — UI:
- A guided Trip workspace inside the existing Shipment menu; keep the one-Purchase/one-stage path as the default and reveal multi-Purchase or multi-stage sections only when requested.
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


## 14. Required architecture correction — consolidated multi-supplier trips

This section supersedes any earlier wording in Sections 3.1, 3.2, 3.4, 5, and 7 that implies one shipment group/consignment belongs to only one Purchase. The design must support multiple suppliers and purchases in the same physical trip, and must support that trip moving through multiple sequential stages. This is a core requirement, not an optional future enhancement.

### 14.1 Domain distinction: trip, cargo, stage, cost bearer, and payee

Use separate concepts; do not overload one `shipment` row to represent all of them:

- **Transport Trip / Consignment**: one physical journey or consolidated transport operation. It belongs to exactly one company, but may carry goods from many Purchase Orders and suppliers.
- **Trip Cargo**: the quantity of goods from a specific Purchase (and, where practical, a specific purchase line/product) assigned to the trip. A trip has one or many cargo records.
- **Transport Stage / Leg**: one ordered movement between an origin and destination, with its own carrier, vehicle, dates, tracking and status. A trip has one or many stages.
- **Stage Cargo**: the quantity of a Trip Cargo item that is physically carried on a particular stage. This is necessary because cargo may be added, split, transferred, partially unloaded, or continue to later stages.
- **Cost Line**: a charge incurred for a trip or a specific stage, such as freight, loading, unloading, handling, storage, insurance or customs.
- **Cost Allocation**: the portion of a cost line attributable to a particular Trip Cargo / Purchase. This defines which purchase's landed cost bears the charge.
- **Payee / Creditor**: the carrier, transporter, warehouse or other party legally owed the cost.
- **Cost Bearer / Beneficiary**: the Purchase/Cargo to which the cost is attributed. This can be different from the payee. Never assume the supplier who supplied the goods is also the transporter or creditor.

A single trip can therefore contain Supplier A + Purchase A and Supplier B + Purchase B, use several stages, incur multiple cost lines per stage, owe those costs to one or more carriers, and allocate each cost line differently across the purchases.

### 14.2 Additive relational model — canonical names

Use these canonical table names consistently in future migrations and RPC contracts:

1. `transport_trips`: id, company_id, trip_reference, status, planned_start_at, completed_at, created_by, created_at, updated_at. A Trip has no single `purchase_id`; Purchase membership is represented by Trip Cargo.
2. `trip_cargo`: id, company_id, trip_id, purchase_id, purchase_line_id nullable, product_id, planned_qty, unit, created_at. Enforce same-company Purchase/Product/line relationships. Unique keys prevent accidental duplicate membership for the same Trip + Purchase line/Product where appropriate.
3. `transport_stages`: id, company_id, trip_id, stage_no, origin, destination, carrier_contact_id nullable, carrier_name snapshot, vehicle/tracking details, planned/actual departure and arrival, status, created_at. Unique(company_id, trip_id, stage_no).
4. `stage_cargo`: id, company_id, stage_id, trip_cargo_id, planned_qty, dispatched_qty, received_qty, unloaded_qty, status. A cargo item may appear on multiple sequential stages, but quantities must reconcile: a later stage cannot carry more than the prior stage's verified carried-forward quantity. Partial unloading and cargo split are explicit events, not silent quantity edits.
5. `shipment_cost_lines`: id, company_id, trip_id, stage_id nullable (Trip-wide charge if null), cost_code, description, amount, currency_code, payee_contact_id nullable only where policy permits, incurred_at, evidence/hash, approval state, created_by, created_at. Multiple cost lines are allowed per stage and per Trip.
6. `shipment_cost_allocations`: id, company_id, cost_line_id, trip_cargo_id, purchase_id, allocated_amount, allocation_basis, basis_quantity/value snapshot, rounding_adjustment, created_at. Allocation rows are immutable once posted; corrections use reversal/replacement.
7. Source-aware payable and settlement records remain linked to the cost line and **payee**, while allocation rows link the cost to the **beneficiary Purchases**. Do not conflate the two dimensions.
8. Existing `shipments` and `purchase_shipment_costs` remain a legacy compatibility path and are not repurposed as Trip/Stage records. No historical Shipment is automatically converted into a Trip.

Use composite company-scoped keys/foreign keys for every relationship wherever feasible, including trip → stage, trip → cargo, stage → stage-cargo, cost line → trip/stage, allocation → cost/cargo/purchase, payable → cost line/payee, and settlement → payable. Where a legacy table cannot support a composite FK without a risky alteration, use a SECURITY DEFINER RPC with explicit same-company checks plus a supporting unique constraint/index. RLS alone is not a substitute for relational integrity.

### 14.3 Cost allocation rules

Every cost line must be allocated exactly once across its eligible beneficiaries, or explicitly marked as non-capitalizable operating expense under approved policy.

Supported allocation modes:
- **Direct assignment**: 100% to one Purchase/Cargo.
- **Manual split**: user enters per-Purchase amounts.
- **Quantity-based**: proportional to eligible quantity.
- **Weight-based**: proportional to verified weight.
- **Volume-based**: proportional to verified volume.
- **Value-based**: proportional to eligible goods value.
- **Unallocated pending review**: allowed only before finance posting/capitalization; must not flow into GRN as if allocated.

Hard invariants:
- Sum(allocations) must equal the source cost amount to the currency's smallest unit before posting/capitalization.
- Deterministic rounding: calculate shares at defined precision, then assign the residual to a deterministic eligible allocation (or an explicitly selected adjustment line); record the rounding adjustment and rule.
- No allocation may exceed its source cost or be duplicated across purchases.
- A direct supplier-specific freight charge must not be spread to other suppliers unless the user explicitly changes the allocation and the change is audited.
- Shared freight may be split by quantity/weight/volume/value/manual method, with the chosen basis and source snapshots retained.
- Allocation changes after approval/posting require reversal and replacement; preserve before/after allocations and reason.
- Stage-specific charges are allocated only to cargo that used that stage, unless an approved trip-wide allocation rule says otherwise.
- A trip-wide charge can be allocated across all eligible trip cargo, or selected cargo, using a recorded basis.
- Payee is independent from allocation: one carrier invoice can be payable to Carrier X while its cost is allocated across Supplier A's and Supplier B's Purchase receipts.

### 14.4 Stage and cargo movement invariants

- Stage order is unique and explicit. A trip may not complete a later stage before the required earlier stage is complete, except via an authorized, reasoned exception.
- Stage cargo membership is recorded per leg. Cargo unloaded at a hub is not implicitly carried on subsequent legs.
- If cargo is split, each resulting cargo movement has explicit quantity and traceable parent/source cargo identity.
- Reconcile dispatched = received + documented loss/damage + documented transfer/unloaded quantity according to the stage's movement semantics. Never silently discard quantity differences.
- A Purchase can be split across multiple trips; a trip can combine multiple Purchases. These are many-to-many relationships.
- A supplier may appear alone in a trip or alongside multiple suppliers. The data model must not force dummy suppliers or dummy Purchase records to represent a carrier or shared trip.
- GRN remains Purchase-specific. Goods from Purchase A can be received and allocated independently of Purchase B, even when both shared the same trip.

### 14.5 GRN and landed-cost integration for consolidated trips

- Calculate eligible freight/handling cost per Purchase from immutable cost-allocation rows, not by dividing a trip's grand total equally.
- For each Purchase, the GRN allocator sees only that Purchase's eligible allocated amount, net of valid reversals and prior GRN allocations.
- Partial receipts allocate only the corresponding received portion for that Purchase. The final receipt for that Purchase takes its exact remaining eligible amount, including deterministic rounding residual.
- A partial receipt for Purchase A must not consume or change Purchase B's unreceived allocation.
- A cost allocation cannot be capitalized twice, and a trip cost must not be simultaneously counted through the legacy `purchase_shipment_costs` aggregate and the new allocation bridge.
- Legacy and new source formats require explicit per-source migration/eligibility state. New GRN aggregation must union the two sources without overlap; do not drop legacy uniqueness or rewrite legacy rows as an initial shortcut.
- If a trip cost is not fully allocated, it remains blocked from landed-cost capitalization until Finance resolves or explicitly classifies the remainder as non-capitalizable under policy.

### 14.6 UI/UX: keep the workflow simple despite the richer model

Do not add a separate sidebar item for every table or RPC. Keep the existing Shipment navigation entry and present a guided Trip workspace:

1. **Trip Overview** — reference, route summary, status, total cargo, total costs and outstanding actions.
2. **Cargo** — add one or many Purchases/Suppliers; show each Purchase and product/quantity independently.
3. **Stages** — ordered timeline; each stage shows origin/destination, carrier, date/status and cargo carried on that leg.
4. **Costs** — add multiple cost lines to a stage or the whole trip; identify cost type and payee.
5. **Allocation** — choose direct Purchase assignment or shared split; show each Purchase's share and a live check that allocations equal the cost total.
6. **Finance** — separately record Cash, Bank or Credit; require bank account for Bank; show payee, paid-to-date and outstanding.
7. **Receiving & Reconciliation** — show each Purchase's GRN progress, allocated/capitalized freight, residual and source-to-ledger drill-down.

Progressive disclosure:
- Simple case (one Purchase, one stage, one cost): show a short guided form and sensible defaults.
- Multi-supplier or multi-stage case: reveal repeatable Cargo/Stage sections only when needed.
- Do not make the user understand database concepts such as allocation bridge or payable subledger.
- Show supplier/purchase cost totals separately from carrier/payee outstanding balances.
- Warn before saving if cost allocations do not equal the source cost, stage cargo quantities do not reconcile, or a Bank payment lacks a valid company bank account.
- Keep legacy shipment history readable and clearly label whether a record uses Legacy or Trip workflow.

### 14.7 Expanded acceptance test matrix

Add these cases to the test suite in Section 7; all must run in disposable local/CI PostgreSQL:

31. One Supplier + one Purchase + one stage + one cost line; legacy-equivalent result.
32. One Supplier + one Purchase + one stage + multiple cost lines.
33. Multiple Suppliers + multiple Purchases + one consolidated stage; each Purchase has a different direct freight amount.
34. Multiple Suppliers + multiple Purchases + multiple sequential stages in one trip.
35. A stage carries cargo from A and B; only A is unloaded at an intermediate hub; next stage carries B only.
36. A Purchase is split across two trips; each trip's cost allocation contributes only its own share to that Purchase's GRN.
37. Shared trip-wide freight allocated across A/B/C by quantity; allocations sum exactly to source cost.
38. Shared stage freight allocated by weight, volume, value and manual split; verify each method and stored basis snapshot.
39. Supplier-specific charge for A remains 100% assigned to A and cannot leak to B/C.
40. One carrier/payee invoice is allocated across several Purchases; payable remains one source obligation or explicitly split obligations with exact total, while each Purchase receives its own landed-cost share.
41. Different cost lines in one trip have different payees and different settlement methods (Cash, Bank, Credit).
42. Partial GRN for Purchase A does not capitalize or consume Purchase B's allocated freight; final GRN for each Purchase clears its own exact remainder.
43. A trip cost with incomplete allocation cannot post to GRN; Finance must resolve or classify the balance.
44. Stage cargo quantity cannot exceed the prior stage's carried-forward verified quantity; partial unload/split has complete traceability.
45. Duplicate and concurrent allocation/posting requests cannot duplicate payable, expense, or GRN allocation.
46. Cross-company Purchase, supplier, carrier, stage, cost line or cargo references are rejected at the database boundary.
47. Allocation edit after posting is rejected; reversal + replacement preserves original allocation and audit evidence.
48. Legacy shipment/GRN fixtures remain unchanged and no legacy cost is double-counted after new-format rollout.

### 14.8 Revised implementation gate

Do not begin schema/RPC/UI implementation until this consolidated trip model is reflected in the approved design and the following are resolved:
- Decision closed: new Trip/Stage records are first-class and separate; legacy Shipment rows remain a read-compatible path and are not retroactively converted into stages.
- Define purchase-line/product quantity snapshots and units, including conversion rules where Purchase and Stock units differ.
- Define the carrier/payee contact model without changing the existing `contacts.contact_type` constraint casually; if carriers are stored as suppliers, expose a separate Carrier role/label rather than silently changing contact semantics.
- Define cost eligibility by cost code and accounting policy.
- Confirm the source-aware payable subledger and AP UI/API response compatibility.
- Define exact allocation rounding and partial-GRN math, then prove with runtime fixtures.
- Obtain a reproducible local/CI test path. No Production data writes, migration, or deployment are permitted by this design task.


## 15. Implementation-readiness audit — Production schema compatibility

Read-only metadata inspection of the current Production schema was performed on 2026-12-17. No business rows were read, and no Production data or schema was changed.

### 15.1 Confirmed relational constraints

- `contacts.contact_type` is constrained to `customer` or `supplier`. Do not add a third `carrier` value as a casual feature change. Model carrier capability separately (for example, a company-scoped contact-role relation or an explicit carrier profile) while preserving existing supplier/customer semantics and supplier AP behavior.
- `purchases` has `company_id` and `supplier_id`, but its inspected foreign keys independently reference `companies(id)` and `contacts(id)`; there is no composite company/supplier foreign key. Every new trip-cargo assignment must validate that Purchase and Supplier belong to the same active company.
- `purchase_items` contains `purchase_id`, `product_id`, `qty`, `received_qty`, and `unit_price`; it has no `company_id` and no purchase-unit snapshot column in the inspected schema. Its foreign keys independently reference Purchase and Product. New cargo-line assignment must validate the parent Purchase, its Supplier, and Product company scope through the parent relationships.
- `products` contains `company_id` and a single `unit` text field. No unit-conversion table was found in the inspected public schema. Do not infer that purchase quantity and stock quantity are interchangeable. The new design needs an explicit unit snapshot and conversion factor (or a strict same-unit restriction for the first release).
- `grn` contains both `purchase_id` and `supplier_id`, but the inspected foreign keys independently reference Purchase and Contact. `grn_items.purchase_item_id` independently references `purchase_items(id)`. Preserve the existing Purchase-specific GRN model and add explicit same-company / same-purchase / same-supplier validation in the receiving RPC or safe composite relational constraints.
- `shipments` has one polymorphic `ref_type/ref_id` reference (purchase, sale, standalone), company scope, and a single origin/destination/status. Its inspected constraints do not provide a composite `(company_id,id)` key or a relational Purchase FK for the polymorphic reference. It is not a safe primary Trip/Cargo model for consolidated multi-purchase journeys.
- `purchase_shipment_costs` has mandatory Purchase, Shipment and Expense references, plus `UNIQUE(shipment_id)` and `UNIQUE(expense_id)`. Its FKs are single-column. Preserve it for legacy GRN compatibility; do not repurpose it as the multi-cost-line allocation store or drop its uniqueness before a proven migration.
- `ap_payments` has nullable `purchase_id`, `contact_id`, `company_id`, and `bank_account_id`, but no source discriminator. Its FKs are single-column. Keep it purchase-oriented until a source-aware AP design is implemented end-to-end.
- `bank_accounts` is company-scoped, but the inspected FK from payment records to bank accounts is by ID only. New Finance RPCs must validate bank-account company, active/deleted state and sufficient balance rules while holding the relevant row lock.

### 15.2 Architecture decisions required by those constraints

1. Treat new `transport_trips`, `trip_cargo`, `transport_stages`, `stage_cargo`, `shipment_cost_lines`, `shipment_cost_allocations`, shipment-cost payables and settlement events as first-class records. Keep legacy `shipments` and `purchase_shipment_costs` as a compatibility path, not the source of truth for the new workflow.
2. Use company-scoped composite unique keys and foreign keys on new tables. Where legacy parent tables cannot safely be altered, use a server-side RPC that derives company from trusted auth context, locks the referenced rows, validates every parent-child company relationship and rejects mismatched Purchase/Supplier/Product/Carrier references. Do not rely on RLS alone.
3. For the first release, require the Purchase line's product stock unit to match the cargo unit, unless a validated unit-conversion snapshot is explicitly implemented. Never silently convert quantities.
4. Keep GRN Purchase-specific. A consolidated Trip must fan out to separate Purchase receipts; each Purchase's freight allocation, partial receipt and final residual must remain independent.
5. Keep carrier identity distinct from the cost beneficiary. A carrier may be a supplier contact for AP purposes, but the carrier role must be explicit and must not cause a carrier payable to be incorrectly assigned to the goods supplier.
6. Do not change existing Shipment delivery's automatic Cash posting until a backward-compatible replacement path and regression tests are ready. The known hardcoded Cash side effect remains a blocking defect for Bank/Credit shipment costs.

### 15.3 Readiness blockers and safe execution boundary

- The Production schema is available for metadata/function-definition reads only in this audit. No Production business data was queried.
- Runtime tests for the new multi-supplier workflow cannot be run against Production. They must run in disposable local/CI PostgreSQL with deterministic fixtures.
- The current working environment previously lacked a repository checkout, Supabase CLI, PostgreSQL client and Docker; GitHub DNS resolution also failed during clone attempts. Until a reproducible checkout/test path is available, no application code or migration should be authored as implementation.
- Existing GitHub CI contract tests are useful but do not replace new runtime tests for consolidated cargo movement, per-Purchase allocation, payable settlement, partial GRN residuals, concurrency and cross-tenant rejection.
- The design branch has no open PR. Keep it as a design branch until implementation prerequisites and review are complete.

Implementation may proceed only after the local/CI test path is reproducible, the unit policy and carrier-role model are decided, and the source-aware payable + per-Purchase allocation contract is fully specified. Production migration and deployment remain separately gated by explicit approval.


### 15.4 CI coverage audit

The current `.github/workflows/erp2-ci.yml` was inspected:

- CI provisions PostgreSQL 17 and runs several database runtime suites, including AP and AR reconciliation.
- The workflow does not currently invoke `supabase/tests/procurement_grn_contract.sql` or the GRN source-contract scripts. The repository search did not identify a dedicated shipment/GRN runtime fixture suite; do not describe static contract assertions as runtime coverage. These checks must not be assumed to run merely because the general CI workflow is Green.
- Push triggers include `main`, `feature/**`, `security/**`, `accounting/**`, `finance/**`, and `fix/**`; the current `design/**` branch is not a push-triggered branch. Pull requests targeting `main` do trigger CI.
- The current local runtime has Node 22 but no repository checkout, PostgreSQL client, Docker or Supabase CLI; GitHub DNS lookup failed. CI uses Node 24, so CI is the viable reproducible test runner once the implementation branch/PR is created.

Required CI work before shipment implementation can be considered testable:
1. Add a dedicated isolated PostgreSQL 17 job/database for shipment + procurement GRN fixtures.
2. Wire existing GRN contract tests into CI and add shipment lifecycle runtime tests.
3. Add new consolidated-trip runtime fixtures for multi-purchase cargo, multi-stage cargo movement, stage-specific/shared cost allocation, carrier/payee separation, per-Purchase partial/final GRN allocation, idempotency, concurrency and tenant isolation.
4. Require the exact implementation PR HEAD's complete CI run to pass before merge. A documentation-only CI result is not evidence that the new workflow works.


### 15.5 Multi-currency accounting architecture — required before Finance implementation

A read-only Production metadata audit and current Settings source inspection found no company-level functional-currency configuration, transaction-currency/FX snapshots on the inspected ledger schema, or complete multi-currency accounting contract. The absence of these fields is a readiness blocker, not a reason to assume MMK, USD, or any other currency.

**Architecture decision**

Stailla must support a company-selected functional currency and multiple transaction/settlement currencies. A company may trade, purchase, incur costs, hold bank balances, and settle obligations in more than one currency. Do not constrain every transaction to the company's functional currency.

1. **Company functional currency:** each company explicitly selects one functional currency for its primary financial statements and GL presentation. No tenant receives a default inferred from country, locale, language, UI text, or historical amounts. Configuration is owner/admin-controlled, server-validated, audited, and company-scoped.
2. **Transaction currency:** each foreign-currency-capable source transaction (Purchase, Sales, Shipment cost, Expense, AR/AP document, receipt/return) stores its explicit ISO 4217 currency code and original amount. Different transactions within one company may use different currencies.
3. **Settlement currency:** each payment/receipt records the actual currency and amount tendered, separately from the obligation's transaction currency. A settlement in a different currency must use an explicit approved exchange-rate/conversion record and calculate any realized FX gain/loss; never silently overwrite the original invoice currency or amount.
4. **Bank and cash accounts:** each bank/cash account has an explicit account currency. A bank settlement must match the account's currency or use an explicit conversion/FX settlement flow. Validate account ownership, currency, active state and balance under row lock. Do not assume all bank accounts use functional currency.
5. **Exchange-rate records:** store base currency, quote currency, rate convention, effective date/time, rate value, source/type (approved provider or authorized manual entry), creator/approver, and audit evidence. Define one unambiguous convention (for example, 1 unit of transaction currency = X units of functional currency) and use it consistently. Prevent duplicate/conflicting effective rates or require explicit selection where multiple approved rates exist.
6. **Immutable snapshots:** at recognition, preserve original transaction amount/currency, selected rate, rate date/source, functional-currency equivalent, rounding precision and rule. At settlement, preserve settlement amount/currency/rate and realized FX result. Posted snapshots cannot be edited; corrections require reversal and replacement.
7. **GL posting:** journal lines must balance in functional currency at the smallest functional-currency unit while retaining transaction-currency amount/code and rate snapshots where applicable. FX differences post to dedicated, configured realized/unrealized FX gain/loss accounts; never invent or silently reuse an unrelated COA code. Validate required COA mappings per company before posting.
8. **AR/AP subledgers:** retain each open item in its original transaction currency. Track original amount, settled amount and outstanding amount in that currency, plus functional-currency carrying value. Support partial settlement, over/underpayment controls, and realized FX gain/loss. Do not aggregate unlike currencies into one raw total; show currency-separated balances and a clearly labeled functional-currency equivalent.
9. **Revaluation:** define period-end foreign-currency monetary-item revaluation under IAS 21, including approved closing rate, unrealized FX gain/loss, reversal/revaluation tracking, period locks and audit trail. Non-monetary items measured at historical cost must not be retranslated as monetary balances. Inventory/landed-cost historical recognition must preserve the applicable transaction-date rate and cost basis.
10. **GRN / landed cost:** cost allocation remains in its source transaction currency. Before capitalization, convert the eligible allocated amount using the policy-defined recognition-date rate and preserve both source-currency allocation and functional-currency capitalization snapshots. Partial/final GRN allocation and rounding residuals must reconcile independently per Purchase and per currency. No double capitalization.
11. **Historical compatibility:** do not backfill historical ledger, Purchase, AP, bank or GRN currency using guesses. Legacy rows remain on their existing semantics and are labeled as legacy/unknown where necessary; new multi-currency workflows must not silently reinterpret them. Any controlled historical conversion is a separately scoped, evidenced and approved migration.
12. **Currency configuration changes:** changing a company's functional currency after financial posting exists is not a normal Settings edit. It requires a separately designed, approved conversion/revaluation process with opening balances, historical rate policy, audit and reconciliation. Block casual changes.
13. **Rollout:** implement in additive, reviewed stages. Until the relevant currency, rate, account mapping, snapshots and reconciliation controls are implemented, block new foreign-currency Finance recognition/settlement/capitalization rather than falling back to a guessed rate or currency. Draft capture may retain an explicit currency only if it is validated and clearly marked non-postable.

**Required tests — synthetic isolated PostgreSQL 17 only**

- Company functional currency can be configured explicitly; no default is inferred, and cross-company configuration access is rejected.
- One company can record separate Purchase/Sales/Expense/Shipment transactions in multiple enabled currencies while retaining one functional currency.
- Unsupported/disabled currency, missing rate, stale/out-of-period rate, invalid rate convention, and unauthorized manual rate are rejected.
- Exact transaction-date rate selection and rounding are deterministic and auditable.
- Bank accounts with different currencies accept only valid same-currency settlement or the explicit FX conversion path; cross-company/inactive/deleted accounts are rejected.
- Foreign-currency AP/AR supports partial settlement in same currency and a different settlement currency; outstanding balances remain correct in original currency and realized FX posts exactly once.
- Idempotent retries and concurrent settlement cannot duplicate bank mutation, payable reduction, or FX journal entries.
- Period-end revaluation applies only to eligible monetary balances and cannot double-revalue or alter historical-cost inventory.
- Shipment cost allocation and partial/final GRN capitalization preserve source and functional currency snapshots, deterministic residuals, and no double capitalization.
- Posted currency/rate snapshots are immutable; corrections use reversal + replacement.
- Legacy Purchase/AP/GRN/ledger fixtures remain unchanged and no inferred currency is backfilled.
- Tenant isolation, permission boundaries, period locks, balanced journals, audit completeness, and injected-failure atomic rollback are tested.
- No Production business rows are read or changed by tests; use synthetic isolated PostgreSQL 17 fixtures only.

This is a design gate, not permission to modify Production. The currency master/configuration, FX-rate engine, multi-currency subledgers, GL posting/revaluation, UI, RPC enforcement and runtime fixtures must be delivered through separately reviewed additive work before multi-currency Finance posting is enabled.
