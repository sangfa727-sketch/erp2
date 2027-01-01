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


## 9. Additional trigger and migration-chain dependencies found during audit

The read-model contract above is not sufficient unless database invariants are updated too:

- `fn_guard_received_purchase_item()` currently requires `purchase_items.received_qty` to equal the sum of every linked `grn_items.qty_received`. A soft-reversed GRN retains its items, so this trigger must be changed to sum only items whose parent GRN is active. Otherwise the correct active-only received_qty recalculation will be rejected.
- The same trigger protects permanent Purchase Item anchors and received Purchase commercial terms. Preserve those protections; do not disable the trigger or weaken its commercial immutability checks as a shortcut.
- `fn_purchase_master_logic()` and `fn_guard_received_purchase()` enforce Purchase finalization and post-receipt immutability. Because the current reversal policy rejects a fully received Purchase, the first release must not silently un-finalize a finalized Purchase. Define the eligible partial-only state transition explicitly and test its interaction with the Purchase header trigger.
- `rpc_grn_page_v1` is redefined in `20261227070000_enforce_module_read_permissions.sql`, not only in the earlier GRN bounded-read migration. The lifecycle-aware replacement must preserve the later SECURITY DEFINER owner, pinned search_path, tenant check, GRN permission check, bounded pagination, and authenticated-only EXECUTE grants.
- The later module-permission migration also replaces the GRN page read model. Updating only the earlier migration would be ineffective on a clean full-chain install; add a new forward migration and update source contracts to assert the final definition.
- `rpc_purchases_page_v1` is defined in `20261222160000_purchases_server_pagination.sql` and later redefined in `20261225150000_enforce_purchase_grn_read_permissions.sql`. The forward migration must replace the final effective definition, not edit historical applied migrations.
- `rpc_grn_purchase_detail_v1` and `rpc_grn_pending_purchases_v1` are defined in the bounded-read migration and depend on active Purchase receipt counters. Their final effective definitions and UI consumers must be included in the read-model audit.
- `rpc_ap_reconciliation_v1` source AP calculation depends on all linked GRN IDs and damaged supplier-return rows linked by `source_grn_id`. Reversed GRN evidence must remain available for audit, but it must not be counted as an active receipt or cause a supplier return / credit-note journal to be lost or double-counted.
- Existing migration tests assert historical physical-delete behavior and tombstone semantics. Add new forward-migration tests for the soft-reversal lifecycle without rewriting old migration history or weakening old regression coverage.

The PostgreSQL runtime suite must include the real Purchase Item guard trigger: after a successful reversal, the stored active receipt sum and `received_qty` must match exactly; a direct attempt to falsify the counter must still fail.

## 10. GRN UI and operational consumer audit

The current application page is not lifecycle-aware and must be changed in the same implementation series:

- `src/app/grn/page.tsx` calls `rpc_grn_page_v1`, `rpc_grn_pending_purchases_v1`, and `rpc_grn_purchase_detail_v1`; keep these bounded server-side reads rather than replacing them with direct unbounded table queries.
- The current GRN card has no lifecycle status field or reversal metadata display. After soft reversal, history must visibly distinguish `posted` from `reversed`, show the reversal timestamp / actor / reason where authorized, and keep original item and cost details available for audit.
- The current Delete action calls `rpc_delete_grn_v2`. Replace it with the explicit reversal action and new RPC contract; do not leave a hard-delete UI path available to ordinary users.
- The current button visibility uses only `!g.purchase?.is_received`. This client condition is not a safety boundary. Server-side preconditions remain authoritative, and the UI should present the server's fail-closed reason without optimistic status changes.
- GRN-only users can view history, while create/reversal additionally require Purchase permission (and create also requires Products permission). Preserve this separation and revalidate permission state before displaying or invoking reversal controls.
- The Purchase page consumes `rpc_purchases_page_v1` and renders `receipt_lines`. Its receipt breakdown must distinguish active receipt quantities from reversed historical evidence and must not inflate received totals or hide the original GRN audit trail.
- AP UI consumes `rpc_ap_reconciliation_v1` and displays `grn_count` / `payment_enabled`; ensure these represent active GRNs while preserving linked payment and reversal-ledger evidence.
- `rpc_reverse_inventory_adjustment` currently treats any later GRN Item as downstream stock activity. Its guard must ignore reversed GRNs as effective stock movements while retaining historical references for audit.

Add source-contract and browser/runtime coverage for: status rendering, reversed history visibility, active-only totals, no hard-delete RPC call, permission-gated reversal action, tenant switch during refresh, duplicate/replayed reversal requests, and safe UI behavior when the server rejects reversal.
