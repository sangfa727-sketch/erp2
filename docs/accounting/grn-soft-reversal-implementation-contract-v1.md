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
3. Lock in a deterministic order compatible with current Production RPCs: Purchase → relevant shipment-cost source rows / allocation rows → GRN → Purchase Items → all source damaged-stock rows (primary-key order) → linked Supplier Return cases (primary-key order, only if required) → affected Products (primary-key order). Never acquire Product and then wait for Damaged Stock, or Supplier Return Case and then wait for Damaged Stock. For physical-return-received, the current Supplier Return RPC uses Damaged Stock → Supplier Return Case; the reversal must preserve that dependent-row order.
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

## 11. Proposed first-release lifecycle schema and state machine

This section narrows the design for implementation review; it is not an applied migration.

### GRN header state

Add an additive `grn.status` column with:
- Existing rows backfilled to `posted`.
- `NOT NULL`, default `posted`, and a CHECK constraint allowing only `posted` / `reversed`.
- A partial index for operational reads on `(company_id, purchase_id, created_at, id)` where `status='posted'`, after confirming existing index overlap and query plans.
- Reversal metadata must not be independently client-writable. The trusted reversal RPC changes status in the same transaction as its evidence and journal writes; authenticated table UPDATE remains denied.

A separate append-only `grn_reversal_events` table is the canonical reversal record. Minimum fields:
- `id`, `company_id`, `grn_id`, `request_id`, `idempotency_key`, `request_hash`;
- `original_grn_no`, `original_ledger_entry_group_id`, `reversal_ledger_entry_group_id`;
- `occurred_at`, `reason`, `reversed_by` (Profile ID), `created_at`;
- optional immutable JSON evidence containing the exact pre/post stock and Purchase receipt aggregates, plus references to retained damage/allocation evidence.

Required uniqueness / ownership rules:
- One successful reversal event per `(company_id, grn_id)`.
- Unique `(company_id, request_id)` and `(company_id, idempotency_key)`; a replay must compare the full canonical request hash and return the original result only for an identical payload.
- Composite same-company FK from `(company_id, grn_id)` to `grn(company_id,id)`; retain or add a matching unique key only after preflight verifies it.
- Actor Profile must be resolved from authenticated Auth UUID and active same-company Profile, never accepted from RPC input. Enforce same-company actor relationship in the database where the existing Profile key model permits it.
- Revoke all direct API-role INSERT/UPDATE/DELETE privileges on the event table; expose read access only through an appropriately permission-gated read model if the UI needs it.
- Add a database trigger rejecting UPDATE/DELETE on reversal events, including service-role attempts, unless a separately reviewed retention/repair process is defined. No ordinary reversal path may mutate evidence.

### Allowed transition

Only `posted → reversed` is allowed, exactly once, by the trusted SECURITY DEFINER reversal RPC. No `reversed → posted` transition and no client-supplied status. The original GRN header, items, cost snapshots, damaged-stock rows, supplier-return rows, and shipment allocation rows remain present.

The first release is deliberately partial-only:
- Reject a GRN if its Purchase is already `is_received=true`; do not toggle finalization off or modify finalized Purchase commercial terms.
- Reject if a later active GRN exists for that Purchase or product stock/cost snapshots no longer match the exact post-GRN state.
- Reject if AP payment history, supplier return/credit-note settlement, consumed/disposed damaged stock, or immutable shipment allocation evidence makes the original posting unsafe to reverse.
- Pending untouched quarantine may only be transitioned through an explicit audited state supported by the existing damaged-stock lifecycle; do not delete it.
- Recalculate each affected Purchase Item's `received_qty` from `grn_items` joined to parent GRNs with `status='posted'`. Recompute Purchase completion only within the allowed partial-only state; do not clear a previously finalized header.
- The Purchase Item guard must continue to enforce immutable `purchase_id`, `product_id`, `qty`, and `unit_price`; only its receipt-sum predicate changes to active GRNs.

### Atomicity and lock order

Use one transaction and a stable request hash. Lock Purchase first, then source shipment-cost/allocation rows in deterministic key order, then GRN, Purchase Items ordered by primary key, source damaged-stock rows ordered by primary key, linked Supplier Return case rows ordered by primary key only when needed, and Product rows ordered by primary key only after damaged-stock locks. This dependency order is subject to the stricter first-release rejection policy in §13: if any Supplier Return disposition/case/event exists for the GRN's damaged-stock evidence, reject reversal without mutating Supplier, bank, or settlement records. Never acquire Product and then wait for damaged stock, or Supplier and then wait for damaged stock. Re-read all authoritative relationships and preconditions after locks are acquired; an unlocked lookup is only for identifying candidate IDs. Reconcile every trigger and RPC lock path against §13 before coding.

The reversal must create exact reversal ledger lines only for the original GRN-owned entry group, using the existing reversal linkage columns and verifying the original group balances before writing. It must not reverse freight AP recognition, freight settlement, AP payment, supplier return, or unrelated ledger groups. All state changes, event writes, journal rows, and audit events roll back together on any error.

### Existing tombstone compatibility

The current `grn_receipt_tombstones` table was designed for physically deleted GRNs and keyed by company + GRN number. Soft reversal keeps the original GRN number and row, so the new lifecycle must not create a tombstone that conflicts with the retained record or use tombstones as the reversal evidence source. Preserve historical tombstone behavior for old physical-delete records; preflight the GRN number uniqueness and create/retry path before choosing how a reversed number is reserved.

### Migration preflight

Before applying the forward migration, assert:
- no existing GRN has an invalid or ambiguous company/Purchase relationship;
- `grn(company_id,id)` uniqueness exists for composite event FK;
- all existing GRNs can be backfilled to `posted` without violating constraints;
- no duplicate reversal request/idempotency identities exist in the proposed namespace;
- current triggers, table grants, RLS policies, RPC owners, search_path values, and EXECUTE ACLs match the audited baseline;
- all final effective read RPC definitions are identified, including later redefinitions;
- no historical migration is edited and the migration is additive / transactionally reversible before commit.

Do not implement this schema until the full dependency inventory and exact FK/trigger/ACL preflight are reviewed. This contract intentionally does not authorize a Production migration.

## 12. Existing ledger reversal-claim integration

The current ledger integrity migration already provides a strict, append-only reversal ownership mechanism that the new GRN lifecycle must reuse:

- `ledger_reversal_claims` has one primary-key claim per `(company_id, original_entry_group_id)` and one unique reversal group per company. Original posting creates the claim with a null reversal group; the first valid reversal journal claims it.
- The ledger INSERT integrity trigger requires a reversal row to reference an existing normal original group, use a distinct entry group, carry a non-empty reason, and claim the original group. It rejects a second reversal group or mixing normal/reversal rows in one group.
- The deferred reversal-group validator requires the reversal to contain the same number of rows and the exact multiset of original account codes with debit/credit swapped, with consistent target group and reason.
- The existing GRN-specific guard currently verifies this complete reversal before allowing physical deletion of the GRN. A soft-reversal implementation will no longer invoke that DELETE guard, so the lifecycle RPC must explicitly verify the same original-group completeness and ownership before changing `grn.status`.
- The reversal event must persist the exact original and claimed reversal entry-group IDs. Do not create a parallel claim table, bypass `ledger_reversal_claims`, weaken the ledger triggers, or treat a balanced total alone as proof of exact reversal.
- If the GRN has a non-null original `ledger_entry_group_id`, require the exact original group to contain only its GRN-owned rows (`company_id`, `entry_group_id`, `ref_id=grn.id`, normal rows) and require the complete reversal group to reference the same GRN and original group. If the GRN has no recorded group but any ledger rows reference its ID, fail closed as the existing delete guard does.
- The runtime suite must verify claim creation/claim-once behavior, exact duplicate-aware account/debit-credit mirroring, no second reversal, no normal posting into a claimed original group, and rollback if any reversal line or final group validation fails.

This integration is a mandatory implementation dependency, not an optional hardening enhancement.


## 13. Production damaged-stock lock-order reconciliation (verified against Production, 2027-01-02)

This section records the current implementation after PR #294. The original lock-order risk was real; it is no longer accurate to describe the physical-return-received branch as case-first. The GRN Soft Reversal RPC itself remains a future design item and must follow the verified order below.

### Verified existing acquisition sequences

- `rpc_create_grn_v2`: Purchase `FOR UPDATE` → Purchase Items in ID order `FOR UPDATE` → Products in ID order `FOR UPDATE` → inserts GRN / GRN Items / pending damaged-stock rows. It does not lock pre-existing damaged-stock rows.
- `rpc_delete_grn_v2`: reads GRN reference → Purchase `FOR UPDATE` → GRN `FOR UPDATE` → damaged-stock rows in ID order `FOR UPDATE` → Products in ID order `FOR UPDATE`; it then reverses ledger and deletes pending quarantine rows.
- `rpc_return_damaged_stock_to_supplier`: damaged-stock row `FOR UPDATE` → Supplier Contact `FOR UPDATE` → inserts disposition; an AFTER INSERT trigger creates the Supplier Return case. The trigger reads the source damaged-stock row but does not explicitly lock it.
- `rpc_resell_damaged_stock_v2`: damaged-stock row `FOR UPDATE` → optional Customer `FOR UPDATE` → Product `FOR UPDATE` → canonical POS posting while Product lock remains held.
- `rpc_update_damaged_supplier_return_v2`: for `physical_return_received`, it now performs an unlocked lookup to identify the linked Damaged Stock row, locks Damaged Stock first, locks Supplier Return Case second, and revalidates the case/disposition/damaged-stock linkage after both locks. This is the PR #294 correction; the old case → damage inversion no longer applies to this branch.

### PR #294 implementation and verification

PR #294 (`078021818b3aaadf7377ddf6d90214a406367fe4`) was squash-merged to Main as `3a888ad66bc3118c600f3419dc8ce279667e911e` and its forward migration `supplier_return_damage_lock_order` was applied to Production with explicit approval.

The applied function was read back and verified to retain SECURITY DEFINER, pinned `search_path=pg_catalog, extensions, public, pg_temp`, authenticated EXECUTE, and no anon/public EXECUTE. Source inspection confirmed Damaged Stock is the first locked row and Supplier Return Case is locked second, followed by relationship revalidation. The PR's PostgreSQL 17 runtime/concurrency suite passed on the exact PR head; it covered physical-receipt overrun, duplicate idempotency replay, physical receipt versus supplier dispatch, and physical receipt versus the real discounted-resale/POS RPC path. Main CI also passed after merge.

### Required GRN reversal order

The GRN reversal design must use this dependent-row order after its Purchase/source/GRN/Purchase Item locks:

1. All source damaged-stock rows ordered by primary key.
2. Linked Supplier Return case rows ordered by primary key only if the policy permits inspecting them under lock.
3. Product rows ordered by primary key only after damaged-stock rows are locked.

The first-release policy remains fail-closed: reject reversal if any Supplier Return disposition, case, event, credit-note/refund/offset settlement, resale, or other consumed downstream evidence exists for the GRN's damaged-stock rows. Do not mutate Supplier, bank, return-settlement, or Supplier Return accounting as a side effect of GRN reversal. If pending untouched quarantine is not provably free of dependent activity under the acquired locks, reject rather than attempt cleanup.

### Remaining concurrency tests for the future reversal RPC

PR #294 closes the existing physical-return-received lock inversion; it does not prove a future GRN reversal RPC. When that RPC is implemented, add deterministic two-session PostgreSQL 17 tests with barriers for:
- GRN reversal racing with damaged-stock resale;
- GRN reversal racing with supplier-return dispatch;
- GRN reversal racing with physical-return-received;
- GRN receipt racing with reversal on the same Purchase;
- duplicate reversal requests racing on the same idempotency key.

Assert bounded completion or a controlled serialization failure, never an unhandled deadlock or partial write. After each race, assert exact damaged quantities, Product stock/cost, Purchase Item active received_qty, GRN state, append-only events, and ledger claim/journal invariants. Keep the existing PR #294 race tests as regression coverage; do not describe them as proof of the not-yet-implemented reversal path.

### Status

The Supplier Return lock-order correction is implemented, merged, and applied to Production. The GRN Soft Reversal schema/RPC/UI/read-model work is not implemented or authorized by this document. No Production GRN reversal schema, RPC, trigger, data, grant, or deployment was changed by this documentation update.


## 14. Exact AP, tombstone, and downstream-consumer reconciliation (verified against Main, 2027-01-02)

The following details are implementation requirements, not optional follow-up cleanup:

### AP payment source identity must be split

- `rpc_record_ap_payment_v2` currently builds `v_grn_ids` from every GRN linked to the Purchase. That collection is used to locate source ledger rows and Supplier Return Credit Note rows. After lifecycle introduction, it must distinguish:
  - all historical GRN IDs, retained for source-ledger and Supplier Return evidence resolution;
  - active `posted` GRN IDs, used to determine whether the Purchase has an active receipt and whether a new AP payment is eligible.
- `rpc_ap_reconciliation_v1` must similarly separate:
  - `grn_count`: count only `posted` GRNs;
  - `allocated_prepaid`: sum `accounting_paid` only for `posted` GRNs;
  - historical GRN IDs: include both states when resolving original/reversal ledger references and Supplier Return Credit Note links, so retained history is not lost;
  - payment eligibility: require an active receipt (or the existing finalized-Purchase path), not merely a reversed historical GRN.
- Do not simply filter every AP subquery to `status='posted'`: that would hide retained reversal and Supplier Return evidence and could misstate source AP reconciliation. Use separate active and historical ID sets.

### Supplier Return dependencies are hard blockers in release one

- `damaged_stock_supplier_returns.source_grn_id` is a durable link to the source GRN. The related `damaged_stock_dispositions` and `damaged_stock_supplier_return_events` preserve supplier acceptance, Credit Note, refund, offset, and physical-return history.
- Any Supplier Return disposition, case, or event associated with the GRN's damaged-stock rows blocks reversal in release one, even if the case currently appears unsettled. This avoids mutating supplier/contact/bank balances or rewriting return evidence.
- Keep the established Damaged Stock → Supplier Return Case lock order from PR #294. Do not acquire a Supplier Return Case lock before its Damaged Stock row.

### Tombstone and create-idempotency interaction

- The current `rpc_create_grn_v2` checks `grn_receipt_tombstones` before it checks an existing GRN row and checks tombstones again after the GRN-number advisory lock.
- A soft reversal must not insert a tombstone: the original GRN row and unique company/GRN number remain reserved. Tombstones continue to represent legacy physical deletions only.
- The create RPC must be lifecycle-aware. If an existing GRN number resolves to a `reversed` row, reject it as a used number before returning the ordinary idempotent replay response. A `posted` row with an identical request hash may retain the existing replay behavior; a different payload remains rejected.
- Preserve the current advisory-lock serialization on company + normalized GRN number. Add a concurrent create/reversal test so a replay cannot turn a reversed GRN into an apparent successful new receipt.

### Inventory and shipment dependencies

- `rpc_reverse_inventory_adjustment` currently treats any later GRN Item as downstream stock activity. Its later-GRN check must count only `posted` GRNs as active stock movements while retaining reversed GRN history for audit.
- Any row in `legacy_shipment_cost_grn_allocations` for the GRN blocks reversal in release one. The allocation is immutable and protected by a composite FK; do not update, delete, or bypass it.
- Keep shipment cost recognition and settlement journals independent from GRN reversal. A blocked GRN reversal must not alter shipment-cost source rows, allocation rows, AP, cash/bank, or supplier balances.

### Supplier balance rule remains unresolved and must not be guessed

- The current hard-delete RPC subtracts the GRN's account-2100 AP debt from `contacts.current_balance` after a balance sufficiency check. The v1 soft-reversal contract currently prohibits changing Supplier balance unless a currency-safe reconciliation contract is separately verified.
- Do not copy this side effect automatically. Before implementing the reversal journal, verify how the current Supplier balance is maintained for partial receipts, purchase prepayments, AP payments, credit notes, refunds, and offsets, including currency-specific fields and all triggers/RPC writers.
- If the balance contract cannot be proven from the full source, fail closed and keep the implementation in Draft rather than shipping a ledger/balance mismatch. The final contract must explicitly state whether the GRN reversal adjusts the Supplier balance and prove the exact delta against the reversal journal and outstanding AP calculation.

### Additional verified currency-safety boundary in the existing GRN posting path

- The effective `rpc_create_grn_v2` definition from `20261216162928_replace_grn_rpc_generated_cost_fix.sql` calculates `v_receipt_debt`, posts that exact amount as the GRN-owned account-2100 credit, and increments `contacts.current_balance` by the same amount.
- The RPC body itself does not compare Purchase currency and functional currency at the point of this update. However, the current database-level Purchase currency guards enforce the surrounding boundary: unknown legacy Purchase currency is rejected for GRN receipt, and the PostgreSQL 17 runtime test explicitly verifies that a USD Purchase cannot create a GRN. The same suite verifies that foreign-currency AP settlement and prepayment remain blocked. Therefore, it would be inaccurate to claim that the current supported GRN workflow freely posts foreign-currency receipts into the Supplier scalar.
- This is consistent with the FX AP contracts: `contacts.current_balance` has no currency dimension; foreign-currency amounts must not be written into it; legacy MMK behavior must remain unchanged; and source-currency AP must be derived from currency-specific payable/settlement evidence.
- The reversal may only consider a Supplier-balance delta if it revalidates the same database-enforced currency boundary at runtime (classified Purchase currency and company functional currency both MMK), verifies that the original GRN's 2100 credit exactly equals the scalar delta originally posted, and proves there is no AP payment, Supplier Return, credit-note, refund, offset, or other source-specific settlement/dependency. The existing first-release hard blockers cover the linked Purchase and linked damaged-stock return paths, but do not by themselves prove the Supplier's aggregate legacy scalar is fully reconciled.
- Before enabling the delta, audit all current Supplier balance writers and triggers and reconcile the affected Supplier's scalar against authoritative MMK obligations and settlement evidence, including any legacy opening balance or pre-migration history. Do not backfill, normalize, or auto-repair balances as part of GRN reversal.
- Until that reconciliation is proven, do not assume that subtracting the original AP credit is safe merely because this GRN is unpaid. If leaving the scalar unchanged would make existing AP payment/read-model behavior inconsistent with the reversed journal, reject reversal rather than proceeding with a ledger/subledger mismatch. A future release may explicitly support a proven MMK-only compatibility path, but only after preflight proves the affected Supplier balance is MMK-only and reconciled; no such proof is currently established.

### Production function-catalog audit: Supplier scalar is shared across payable sources

A read-only catalog audit of the current Production database confirms that `contacts.current_balance` is not a GRN-only balance:

- `rpc_create_grn_v2` adds the GRN's account-2100 debt to the Supplier scalar.
- `rpc_record_ap_payment_v2` subtracts payments from the same scalar. Its source allocation includes every GRN ID for a Purchase, Purchase ledger groups, and Supplier Return Credit Note evidence. It also supports Supplier-level payments with no Purchase ID, so aggregate balance and a single GRN's unpaid state are not equivalent.
- `rpc_update_damaged_supplier_return_v2` changes the same scalar for Credit Note confirmation and refund receipt; offsets consume that aggregate balance. A return linked to a different GRN/Purchase can therefore affect the same Supplier scalar.
- `rpc_post_shipment_cost_payable_v1` and `rpc_settle_shipment_cost_payable_v1` also change the same Supplier scalar. The current FX-aware recognition path only preserves the scalar for MMK payable + MMK functional currency, but settlement still consults and decrements the aggregate scalar. Shipment allocations linked to the target GRN are blocked by the GRN contract; independent shipment payables for the same Supplier are not eliminated by that blocker.
- The catalog also contains legacy AR/customer functions that update the same generic contact field; these are not valid Supplier AP evidence and must not be treated as such.

Therefore, a target GRN having no directly linked AP payment does not prove its amount remains in `contacts.current_balance`. The scalar may include or be affected by other Purchase, unlinked AP, Supplier Return, Shipment Cost, and legacy opening/migration balances for that same contact. Reversal must not blindly subtract the GRN's 2100 amount, nor may it use the scalar alone to decide whether the GRN has been paid.

**Required policy before implementation:** build a source-aware Supplier reconciliation for the affected contact that enumerates all active and historical GRN source groups, Purchase-level AP payments, Supplier-level unlinked AP payments, all Supplier Return credit-note/refund/offset evidence, Shipment Cost payable recognition/settlement evidence, and any legacy/opening balance. Prove that the target GRN's AP component is still outstanding and that the scalar delta can be reversed without disturbing another source. If any component is unlinked, ambiguous, currency-mixed, or unreconciled, fail closed. This is a release blocker, not a reason to guess a new balance formula.

### Follow-up Production function-body audit: aggregate scalar is also a shared settlement gate

Read-only inspection of the live Production function definitions confirms:

- `rpc_record_ap_payment_v2` locks the Supplier contact and validates the requested amount against `contacts.current_balance` before source-level checks. For Purchase-linked payment it separately validates AP from the Purchase ledger, every linked GRN ID, Supplier Return Credit Note references, and the Purchase journal group; it rejects any Supplier-level AP payment with `purchase_id IS NULL`. After inserting the AP payment, it subtracts the amount from the same Supplier scalar.
- The AP payment's source allocation and the scalar are distinct controls: a source-level Purchase AP check does not establish that the scalar contains only that Purchase/GRN's unpaid amount. A GRN reversal cannot safely infer a scalar delta from its own original account-2100 journal.
- `rpc_post_shipment_cost_payable_v1` increases the same scalar only for MMK payable in an MMK functional-currency company. Foreign-currency shipment payable is not added to this currency-less scalar.
- `rpc_settle_shipment_cost_payable_v1` checks the same Supplier scalar for sufficient balance, then subtracts the settlement amount regardless of whether the source is the GRN's Purchase. This means independent Shipment Cost settlement competes for the same scalar and must be included in any reconciliation/locking model.
- `rpc_update_damaged_supplier_return_v2` decreases the scalar for Credit Note confirmation and increases it for recorded refund. Offset checks scalar sufficiency but does not itself change the scalar. These actions have separate source/disposition ledger and event evidence.
- All these are SECURITY DEFINER source RPCs in Production; the inspection was read-only. No table trigger was found as a substitute source of truth in the earlier trigger audit.

**Implementation consequence:** GRN reversal must not subtract its account-2100 amount from `contacts.current_balance` by formula. Nor can it simply leave the scalar untouched if active AP settlement/read models then become inconsistent. Before enabling reversal, the system needs a source-aware, currency-safe reconciliation that covers Purchase/GRN, unallocated Supplier AP, Supplier Return Credit Note/refund/offset, Shipment Cost payable/settlement, and legacy opening balances. The reconciliation must be serialized against every writer that mutates or consumes this scalar (at minimum all the RPCs above), or reversal must fail closed. Current Production writers do not expose one shared source-allocation ledger for the scalar; this remains a release blocker.

### Follow-up Production schema audit: source rows do not provide a complete scalar allocation ledger

Read-only inspection of current Production columns confirms:

- `contacts.current_balance` is one nullable `numeric` field, with no currency or source-allocation dimension.
- `ap_payments` stores `company_id`, `contact_id`, nullable `purchase_id`, `amount`, payment date/method, bank, and idempotency metadata, but no currency code or GRN allocation rows.
- `shipment_cost_payables` does preserve payable currency, functional amount/currency, FX rate/snapshot, source cost line, and Supplier; `shipment_cost_settlements` preserves payable ID and settlement amount but not a separately allocated Supplier scalar movement.
- Supplier Return records preserve source GRN, Supplier, Credit Note amount, refunded amount, offset amount, status, and event-level action/amount/ledger-group references. These are source evidence but do not allocate the generic scalar movement across all other payable sources.
- Purchase rows preserve purchase currency and totals, but `ap_payments` has no independent currency field; currency must be resolved from its Purchase when linked, while unlinked payments have no source currency dimension in that row.

Consequently, a read-only aggregation of today's source tables cannot prove the historical composition of the generic Supplier scalar for every company, especially legacy/opening balances and unlinked AP rows. A safe future design requires an explicit migration/reconciliation of opening balances and a durable, immutable, currency-aware Supplier balance movement/allocation ledger. Every source writer and consumer must post/reference a source movement under a common Supplier-row lock. Existing legacy amounts without provable source/currency allocation must remain quarantined and block reversal/settlement that depends on a precise amount; do not infer their currency or silently normalize them.

### Required shared-Supplier balance runtime matrix

The disposable PostgreSQL 17 suite must prove the aggregate-scalar problem with real source writers, not only hand-edited `contacts.current_balance` values:

1. Create two partial GRNs for distinct Purchases belonging to the same Supplier. Pay only the second Purchase through `rpc_record_ap_payment_v2`; reversal of the first GRN must not reduce the scalar by the second Purchase's payment or make the second Purchase payable twice.
2. Create an AP payment with `purchase_id IS NULL` for the same Supplier. The existing AP reconciliation quarantine must remain intact, and reversal of a separate GRN must not absorb or erase the unallocated payment.
3. Create a Supplier Return Credit Note/refund/offset against another GRN/Purchase for the same Supplier using the real Supplier Return RPC. A reversal of the target GRN must not disturb that return's ledger evidence, settlement state, or scalar delta.
4. Create an independent MMK Shipment Cost payable for the same Supplier and settle it using the real Shipment Cost recognition/settlement RPCs. Reversal of the target GRN must not alter the independent shipment payable or its settlement evidence.
5. Verify target GRN source AP is unpaid, then reverse only that source. Assert exact source-group ledger multiset reversal, original GRN and items retained, stock and Purchase received_qty restored once, and Supplier scalar delta is correct without changing any other source's outstanding balance.
6. Repeat with each independent source already settled, partially settled, and unallocated/ambiguous. Ambiguous source attribution must fail closed with no partial ledger, stock, Purchase, Supplier, or event mutation.
7. Assert same-Supplier concurrent operations serialize safely: GRN reversal vs AP payment, Supplier Return settlement, and Shipment Cost settlement. Revalidate source attribution after acquiring locks; no stale pre-lock scalar calculation is permitted.
8. Assert tenant isolation, MMK-only classification and company functional-currency checks. Any foreign currency, unknown currency, legacy unreconciled scalar, or source writer lacking a source-aware allocation must block reversal.
9. Verify retry/idempotency returns the original reversal result and never repeats Supplier scalar delta, stock restoration, Purchase quantity restoration, or reversal journal rows.

These are release-blocking tests. A test that directly seeds the desired scalar and calls a formula is insufficient; each source must be created through its production RPC path (or a documented faithful isolated fixture when the source RPC cannot run in the minimal harness).

### Required tests added by this audit

- AP payment RPC rejects a Purchase whose only historical GRNs are reversed, but retains the all-history GRN IDs for source-evidence reconciliation.
- AP reconciliation reports zero active GRNs and zero active receipt prepayment for a reversed-only Purchase while preserving historical GRN/reversal and Supplier Return evidence.
- A reversed GRN number cannot be replayed as a successful new receipt; a posted identical request still replays.
- A Supplier Return disposition, case, event, credit note, refund, offset, or physical-return event blocks reversal without changing any linked row or balance.
- Any immutable shipment allocation blocks reversal without changing the allocation or its source event.
- Inventory adjustment reversal ignores reversed GRN Items as active later stock movements but still retains their audit links.
