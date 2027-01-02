# Legacy Shipment Cost Recognition and GRN Bridge — Design v1

Status: Implementation design; no runtime/schema changes are included in this document.
Base: `main` at `be59d9b6a1bf5b9f0a264344ad113ce981c87e17`.
Policy authority: `docs/accounting/shipment-cost-accounting-policy-approved-v1.md`.
Scope: Legacy Shipment → Purchase → GRN only. The newer Trip/Cargo/Stage source family remains distinct.
Production migrations, data changes, Storage/Edge Function changes, and deployments are not authorized.

## 1. Decision

Replace the implicit Delivered → Cash Expense side effect with a source-bound Shipment Cost record that enters Finance review. Reuse the existing Shipment Cost approval and Credit payable lifecycle where safe, while keeping legacy Shipment identity and GRN consumption explicit.

Do not:
- Keep treating delivery as proof of payment.
- Create an Expense or ledger entry merely because a Shipment becomes Delivered.
- Put a new non-Expense row into `purchase_shipment_costs`; its current `expense_id` is NOT NULL and UNIQUE and represents the legacy Expense linkage.
- Reuse Trip `shipment_cost_allocations` for legacy Shipment rows.
- Infer a carrier's supplier identity from `carrier_name` text.
- Infer transaction currency from locale, carrier, or historical amount.
- Rewrite or reclassify historical Expense, ledger, `purchase_shipment_costs`, GRN, or stock records.

## 2. Verified current constraints

1. `rpc_save_shipment_v2` requires Shipment permission, validates company-scoped Purchase/Sale references and idempotency, and currently calls `rpc_record_expense_v2(..., 'cash', ...)` on first Delivered transition when charge is positive.
2. For Purchase-linked Shipments, that Expense is linked through `purchase_shipment_costs`.
3. `purchase_shipment_costs` has a required Expense foreign key and unique Shipment/Expense linkage. It is not a neutral cost-intake table.
4. The current GRN RPC sums legacy `purchase_shipment_costs.amount`, then distributes the Purchase freight across partial GRNs by cumulative received purchase value. The final GRN uses the exact remaining amount after prior GRNs.
5. The existing historical/legacy GRN path uses Purchase transport fee plus legacy Shipment cost total and currently credits account 5200 in its freight component. Production COA maps 5200 as Operating Expenses / Expense, so this legacy behavior must be treated as a compatibility risk to audit and reconcile; it is not an approved account mapping for new capitalizable freight.
6. `shipment_cost_lines` currently requires `trip_id`; its validator requires a same-company Trip. It already has currency/FX snapshots, classification, approval state, immutable events, and links to Shipment Cost payables/settlements.
7. `rpc_post_shipment_cost_payable_v1` currently permits only `operating_expense`; capitalizable freight is explicitly blocked pending a landed-cost bridge.
8. The existing Shipment Cost settlement Cash path has no Drawer ID/custody shift. It is not an approved production Cash settlement path.

## 3. Canonical source model

Extend the existing Shipment Cost source model additively to support two explicit source kinds:

- `trip_stage`: existing Trip/Cargo/Stage workflow; keep its current semantics and constraints.
- `legacy_shipment`: one source cost line tied to exactly one legacy `shipments.id`.

Proposed additive source columns on `shipment_cost_lines`:
- `source_kind text NOT NULL DEFAULT 'trip_stage'` with a check for the two supported kinds.
- `legacy_shipment_id uuid NULL` with a restrictive FK to `shipments(id)`.
- A company-scoped unique key on `(company_id, legacy_shipment_id)` where the ID is not null.
- Make `trip_id` nullable only after updating all trip-specific constraints, triggers, RPCs, and tests. A row must satisfy exactly one source shape:
  - Trip source: `source_kind='trip_stage'`, non-null `trip_id`, null `legacy_shipment_id`.
  - Legacy source: `source_kind='legacy_shipment'`, null `trip_id`, non-null `legacy_shipment_id`, null `stage_id`.

The legacy source validator must prove that the Shipment belongs to the same company, is Delivered, has a positive immutable `total_charge`, and is not cancelled/reopened. For Purchase-linked shipments it must also prove the Purchase belongs to that company. The validator must not require a carrier contact; payee assignment remains an explicit Finance action.

The source amount is captured from the immutable Shipment `total_charge`. The cost line's payee, cost classification, transaction currency, functional-currency snapshot, evidence, and recognition date remain explicit finance-controlled data. If currency cannot be established from an authoritative company setting or explicit input, the line remains unpostable; do not silently assume MMK.

## 4. Delivery and capture lifecycle

On the first transition to Delivered with a positive charge:
1. Save the logistics state and immutable Shipment financial snapshot.
2. Create exactly one unposted legacy Shipment Cost line, linked by `legacy_shipment_id`, with `capitalization_class='pending_policy'`, `approval_status='draft'`, and no payee unless explicitly selected through the Finance workflow.
3. Create an immutable source event identifying the Shipment and captured amount.
4. Do not create Expense, payable, settlement, bank/cash mutation, or ledger rows.
5. Do not require Expense or Finance permission merely to deliver the Shipment. Shipment permission remains the logistics authorization boundary.
6. Use the Shipment request idempotency key and row/advisory locks so retries or concurrent first-delivery requests cannot create duplicate cost lines/events.

Zero-charge deliveries create no cost line. Repeated delivery updates do not create another source line. Existing delivered Shipment financial fields remain immutable. Corrections use a controlled reversal/replacement process.

Standalone/Sale Shipment charges may be captured as cost lines but must remain `pending_policy` until an explicit Finance classification and beneficiary/payee decision is recorded. They are never automatically capitalized to a Purchase.

## 5. Finance recognition and settlement

Reuse the existing submit/review lifecycle only after its authorization and source validators accept the explicit `legacy_shipment` source shape.

- `pending_policy` cannot be submitted.
- Operating Expense classification follows the approved Shipment Cost AP/Expense policy and must not be routed into GRN freight.
- Capitalizable classification is permitted only for directly attributable Purchase freight supported by a same-company Purchase link and source evidence.
- Credit recognition may reuse the existing payable model only after the source line is approved, payee is an active same-company supplier, and immutable FX snapshot is verified.
- Capitalizable Credit recognition must post Dr Dedicated Freight Clearing (Asset; account code not yet approved) / Cr Accounts Payable 2100 exactly once. The later GRN capitalization entry must post Dr Inventory 1200 / Cr the same Dedicated Freight Clearing account for the exact allocated amount. The supplier payable remains open until actual settlement. Do not use 5200 or 6000 for this new path; both are Operating Expenses / Expense in Production company COA.
- Bank settlement must use a same-company active Bank Account, sufficient balance, exact payable linkage, period guard, idempotency, and atomic journal/subledger update.
- Cash settlement remains blocked until Cash Drawer and shift-custody controls are implemented. Do not use generic GL 1001 as a substitute for Drawer custody.
- Existing operating-expense recognition must remain behaviorally compatible.

The recognition RPC must explicitly distinguish the two source kinds. Trip-source capitalizable posting remains blocked until the separate Trip GRN allocation bridge is implemented and tested.

## 6. Legacy GRN source bridge

Keep `purchase_shipment_costs` as the immutable historical Expense-linked compatibility source. Do not alter its historical semantics.

Add a dedicated immutable legacy Shipment Cost → GRN allocation table, separate from Trip `shipment_cost_allocations`. Each allocation row must include:
- company ID, legacy cost line ID, Purchase ID, GRN ID;
- allocated amount in the company's verified functional currency;
- allocation basis/value snapshot, rounding adjustment;
- allocation status (active/reversed), actor, timestamp, and source event/journal references.

Required constraints:
- Composite same-company foreign keys for cost line, Purchase, and GRN wherever the existing schema allows; otherwise trigger validation under row locks.
- Unique active source/GRN identity so a retry cannot consume the same source twice.
- A per-cost-line serialization lock and a hard ceiling: total active GRN allocations cannot exceed the recognized capitalizable source amount.
- Allocation is permitted only for approved, posted, `capitalizable` legacy Shipment Cost lines whose Shipment is linked to that same Purchase.
- A source cost line cannot be reclassified, reduced, reversed, or deleted after allocation unless the complete downstream GRN/stock/ledger unwind is performed atomically. Default behavior is to block and require a controlled correction.

GRN aggregation:
- Historical component = sum of existing `purchase_shipment_costs.amount` for the Purchase.
- New component = sum of eligible, recognized capitalizable legacy Shipment Cost lines, net of immutable reversals and prior allocations.
- Never include a new source line in both components.
- Preserve the current proportional partial-GRN calculation and exact final remainder rule. Record each GRN's consumption against the individual source lines, not only as one Purchase-level scalar.
- The new source component must be included in Inventory landed unit cost and the GRN receipt journal exactly once.
- Pending, rejected, operating-expense, unapproved, unposted, reversed, or unlinked costs are excluded. A Purchase GRN must be blocked with a clear actionable error if a delivered positive-charge legacy Shipment has a pending/unclassified cost line; otherwise the operator could receive stock while silently omitting known freight.
- Preserve current GRN idempotency, Purchase row locks, period guards, stock snapshots, damage quarantine, and rollback semantics.

## 7. Accounting invariants

For every capitalizable cost line:
- Recognition: Dr Dedicated Freight Clearing (Asset; account code pending explicit COA approval) / Cr AP 2100 (Credit), or a separately approved and supported actual payment instrument.
- GRN allocation: Dr Inventory 1200 / Cr the same Dedicated Freight Clearing Asset account for only the allocated amount.
- Outstanding AP remains unchanged by capitalization; it is cleared only by actual settlement.
- The sum of active GRN allocations plus remaining unallocated eligible amount equals the recognized functional amount exactly, within the currency's minor-unit precision.
- No cost line may be recognized as both operating expense and capitalizable freight.
- No source amount may be included from both legacy `purchase_shipment_costs` and the new legacy cost-line source.
- Journal groups balance and are atomic with source state, allocation rows, stock valuation, supplier/bank balances, and audit events.

## 8. Migration and rollout order

A. Schema-only additive foundation:
- Add explicit source discriminator/legacy Shipment FK and the separate GRN allocation/event structures.
- Relax `trip_id NOT NULL` only with a mutually exclusive source-shape constraint and updated validation.
- Preserve existing rows as `trip_stage`; no historical backfill or source inference.
- Keep all direct API writes revoked; add tenant-scoped read policies and narrow RPC grants.

B. Test-first RPC changes:
- Add legacy cost capture RPC and update Shipment delivery RPC to create the pending source line instead of calling Expense.
- Update Finance submit/review/recognition validators and keep the Trip source path unchanged.
- Add GRN source allocation logic with exact partial/final behavior.
- Add reversal guards and explicit audit events.

C. UI:
- Shipment delivery stays in Logistics scope.
- Finance queue exposes the captured cost for classification, payee, evidence, currency/FX, approval, and recognition.
- GRN UI clearly reports any pending freight policy/recognition blocker; it must not provide a hidden override or balancing plug.

D. Controlled release:
- Feature-flag by company if needed.
- Do not backfill historical data or rewrite historical Expense/GRN/stock rows.
- Compare pre/post synthetic fixtures and reconcile source cost, GRN allocations, inventory valuation, Dedicated Freight Clearing, AP and supplier balances before enabling.

## 9. Required PostgreSQL 17 adversarial tests

1. Shipment-permission-only delivery succeeds; no Expense permission is required.
2. First positive-charge delivery creates one pending cost line and no Expense, payable, settlement, bank mutation, or ledger row.
3. Zero-charge delivery creates no cost line.
4. Repeated and concurrent delivery retries create one source line/event only.
5. Same idempotency key with changed payload is rejected.
6. Cross-company Shipment, Purchase, payee, GRN, or cost-line references are rejected.
7. Historical `purchase_shipment_costs` and Expense rows remain unchanged.
8. Existing Trip-source creation/approval/recognition tests remain unchanged.
9. Pending/unclassified positive freight blocks Purchase GRN with no stock/ledger mutation.
10. Approved operating expense never enters GRN freight or Inventory.
11. Approved capitalizable legacy cost can be Credit-recognized once with a balanced journal and correct supplier balance.
12. Bank settlement is source-bound, balance-checked, period-guarded, and idempotent; Cash settlement is denied until Drawer controls exist.
13. One partial GRN consumes the correct proportional amount per eligible source line.
14. Multiple partial GRNs preserve deterministic rounding; final GRN consumes the exact remainder with no residual cent.
15. Duplicate/concurrent GRN retries cannot double-consume a source line.
16. GRN receipt journal credits the approved Dedicated Freight Clearing Asset account only for the amount capitalized and debits Inventory 1200 exactly once.
17. Supplier AP remains outstanding after capitalization and clears only on actual settlement.
18. Source line amount/classification/payee cannot be changed after approval/posting/allocation outside controlled reversal.
19. Reversal after allocation is blocked unless the complete GRN/stock/ledger chain unwinds atomically.
20. Closed accounting periods, inactive payees, invalid FX snapshots, and missing company COA mappings block posting.
21. Injected failures at source capture, recognition, allocation, stock update, ledger insert, supplier update, and audit insert roll back all effects.
22. Company A/B isolation holds for all source, event, payable, settlement, and allocation reads/writes.
23. Legacy and Trip source families cannot consume the same shipment cost twice.
24. No new runtime path uses legacy `purchase_shipment_costs` with a null or fabricated `expense_id`.

## 10. Merge and production gates

This design is not implementation approval and does not authorize Production changes.

A code PR is merge-ready only after:
- exact-head GitHub CI and all PostgreSQL 17 runtime jobs complete successfully;
- existing GRN, Shipment, Purchase→GRN, Trip cost, AP, stock valuation, period-lock, tenant-isolation, and ledger-immutability regressions pass;
- every changed migration/RPC and full diff are audited;
- no review thread or failing/queued check remains.

Production migration, data migration/backfill, feature-flag enablement, and deployment each require separate explicit approval.
