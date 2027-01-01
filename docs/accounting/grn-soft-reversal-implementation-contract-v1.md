# GRN Soft Reversal — Implementation Contract v1

Status: design contract only. No schema, RPC, application behavior, Production data, or deployment is changed by this document.

## 1. Objective and non-goals

Replace the current guarded physical-delete behavior with an auditable, atomic reversal lifecycle while preserving existing Purchase, Inventory, AP, damaged-stock, supplier-return, and shipment-cost evidence.

This is not a general historical stock rollback. The first implementation must remain fail-closed when downstream activity makes a safe reversal impossible. It must not silently rewrite historical stock, supplier balances, AP settlements, freight recognition, or returns.

## 2. Verified current-state constraints

- `rpc_delete_grn_v2(uuid)` currently physically deletes `grn` and `grn_items`; `grn_product_cost_snapshots.grn_id` cascades on delete.
- A GRN receipt increments `purchase_items.received_qty` by physical received quantity (good + damaged), but increments `products.stock_qty` by good quantity only.
- GRN snapshots record prior and resulting stock quantity, base cost, and landing cost.
- Purchase completion is currently stored in `purchases.is_received`.
- `rpc_purchases_page_v1` builds `receipt_lines` from all linked `grn_items`; it currently has no lifecycle predicate.
- `rpc_grn_page_v1` lists and counts every physical `grn` row. Pending Purchase read models use `purchase_items.received_qty` and `purchases.is_received`.
- `rpc_ap_reconciliation_v1` counts all GRNs, sums all GRN `accounting_paid`, and includes all GRN IDs when resolving source AP and damaged supplier return links.
- Damaged-stock records preserve `source_grn_id` and `source_grn_item_id`; disposed/returned/resold evidence must not be removed by reversal.
- `damaged_stock_supplier_returns` preserves `source_grn_id` and has independent credit-note/refund/offset lifecycle events.
- `legacy_shipment_cost_grn_allocations` is immutable and its GRN FK is `ON DELETE RESTRICT`; it cannot be deleted or updated to make a GRN deletion pass.
- Inventory adjustment reversal rejects downstream stock activity by inspecting GRN/GRN Item history. Soft-reversed GRNs must not be mistaken for active stock movements, but their audit evidence must remain visible.
- Current GRN reversal guards require a latest eligible partial receipt, unchanged stock/cost snapshot, no AP payment history, and no disposed damaged-stock state. These safety conditions must not be weakened merely to enable more reversals.

## 3. Lifecycle data contract

Additive schema only; exact names and constraints are to be finalized during migration design.

The GRN header needs an explicit lifecycle state with at least:
- `posted` — active receipt, included in operational balances.
- `reversed` — reversal committed, excluded from active receipt calculations.
- No client-controlled lifecycle state transitions.

Persist immutable reversal evidence containing:
- company and GRN identity;
- original GRN number and original request hash;
- reversal timestamp, actor Profile ID, reason, request/idempotency identity;
- original and reversal ledger entry-group identities;
- stock/cost snapshot references and a deterministic reversal result;
- related damaged-stock and shipment-allocation evidence references where present.

Keep the original GRN, GRN Items, and cost snapshots. Do not cascade-delete source evidence. Reversal events must be append-only. Enforce same-company ownership with composite FKs or equivalent database constraints.

## 4. Atomic reversal RPC contract

The trusted SECURITY DEFINER RPC must:
1. Derive company and actor Profile identity server-side; require the existing GRN and Purchase permissions.
2. Validate non-empty bounded reason, occurrence timestamp, request ID, and idempotency key; hash the full request payload.
3. Lock in a deterministic order compatible with receipt creation: Purchase → relevant shipment-cost source rows / allocation rows → GRN → Purchase Items → affected Products → dependent damaged-stock rows.
4. Re-read and validate after lock acquisition.
5. Fail closed unless the GRN is the latest eligible receipt for the Purchase and no later stock, cost, payment, return, allocation, or other dependent activity makes reversal unsafe.
6. Preserve all original rows and append reversal evidence.
7. Reverse only the GRN-owned journal group. Never reverse or mutate independent AP payment, freight recognition, freight settlement, supplier return, or bank settlement groups.
8. Restore Purchase Item received quantities from remaining active GRN Items, recompute `is_received` and receipt completion timestamps consistently, and handle exact partial/final receipt boundaries.
9. Restore Product stock and cost only when current values exactly match the GRN resulting snapshot and all downstream movement guards pass.
10. Preserve damaged-stock evidence. Pending, untouched quarantine may be marked as reversed/voided through an explicit audited transition; any disposed, resold, returned, accepted, or otherwise consumed quantity blocks reversal unless a separately designed compensating workflow exists.
11. Preserve immutable shipment allocation rows. A GRN with allocation evidence must be blocked until an approved, separately specified allocation-reversal model exists; never bypass its FK/immutability guard.
12. Append an audit event and return a stable `REVERSED` or idempotent replay result. Any failure rolls back all state, journal, and evidence writes.

Direct authenticated table writes must remain denied. `anon` must not execute the RPC. No client GUC, caller-supplied company ID, or caller-settable flag may authorize a reversal.

## 5. Read-model and application compatibility

All read models must use one canonical definition of active GRN state:
- GRN history may show both active and reversed records with explicit state and reversal metadata; default operational totals must not count reversed records.
- Purchase receipt breakdowns must include only active GRN Items in active receipt totals. Reversed records may be shown separately as history.
- Pending Purchase lists and detail must derive remaining quantities and completion from active receipts, not stale denormalized values.
- AP reconciliation must use active GRNs for receipt counts, allocated prepayments, source AP, and payment eligibility. Reversal journal rows must net the original GRN journal without erasing AP payment history.
- Damaged Stock and Supplier Return screens must retain historical source links and display reversal state without deleting the return case or settlement evidence.
- Inventory movement / adjustment audit must distinguish active stock-affecting GRNs from reversed historical evidence.
- Exports, dashboards, reports, and direct table consumers must be audited before enabling lifecycle transitions.

No UI may expose an unrestricted hard-delete path after the lifecycle RPC is introduced.

## 6. Accounting invariants

- A GRN reversal may reverse only its own original receipt journal group, atomically and exactly once.
- AP payments and their 2100/1001 settlement journals remain intact. If payment history exists, the default policy is to reject GRN reversal.
- Capitalizable freight recognition (Freight Clearing Asset Dr / AP Cr), freight settlement, and GRN freight allocation are distinct source events. GRN reversal must not cancel freight AP recognition or settlement.
- Shipment delivery alone never creates Expense, AP, Cash, Bank, or GL.
- Non-stock operating Expense remains separate from inventory landed cost.
- No fallback to Expense account 5200/6000 as Freight Clearing Asset. Missing approved Asset mapping must fail closed.
- Supplier current_balance is not to be changed by a GRN reversal unless a separately verified, currency-safe accounting contract explicitly authorizes it.

## 7. PostgreSQL 17 runtime test matrix

Tests must run only on disposable PostgreSQL 17 in free GitHub Actions. Do not create paid Supabase branches or run these tests against Production.

Required cases:
- latest partial receipt succeeds and preserves header, items, snapshots, and reversal evidence;
- first of multiple partial receipts is rejected with no mutation;
- exact stock and cost snapshot match succeeds; any stock/cost drift rejects;
- full Purchase receipt rejects;
- AP payment history rejects without touching payment or settlement journals;
- pending untouched quarantine is transitioned with retained evidence;
- disposed, resold, supplier-returned, accepted, or settled damaged-stock evidence blocks;
- existing shipment allocation FK/immutability blocks reversal with no mutation;
- exact Purchase Item received_qty, is_received, and pending quantities after reversal;
- AP source balance, payment eligibility, and journal net-zero behavior;
- idempotent replay succeeds; same key with different payload rejects;
- concurrent receipt/reversal locking is deterministic and deadlock-safe;
- authenticated direct INSERT/UPDATE/DELETE remains denied; anon RPC denied; authenticated permission-gated RPC succeeds;
- cross-company GRN, Purchase, Product, damaged-stock, allocation, and actor references reject;
- all injected failure points roll back header state, quantities, stock, journal, and events.

## 8. Delivery gates

1. Complete read-consumer inventory across app, RPCs, views, exports, triggers, and reports.
2. Finalize schema and lock-order design; add migration preflight checks for all dependent constraints and grants.
3. Implement the RPC and read-model changes in one additive migration at a time.
4. Run ordered full-chain PostgreSQL 17 tests with distinct Auth UUID and Profile UUID.
5. Run all existing GRN, Purchase, AP, damaged-stock, inventory-adjustment, and shipment-allocation suites.
6. Review the complete diff and security grants; require all GitHub Actions checks green.
7. Merge only after explicit user approval. Production migration requires a separate preflight and explicit apply approval. No Production write or deployment is authorized by this design document.
