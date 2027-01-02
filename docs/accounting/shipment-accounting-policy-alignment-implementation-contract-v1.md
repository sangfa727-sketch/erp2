# Shipment Accounting Policy Alignment — Implementation Contract

**Status:** Audit/design gate; no Production change authorized.  
**Baseline:** Approved Cash/Bank Accounting Policy (2026-12-21), Shipment Cost AP Integration Design, and current Main migrations inspected 2026-12-25.  
**Scope:** Legacy Shipment currency capture, delivery cost capture, Purchase GRN capitalization bridge, Finance classification/read queue.  
**Out of scope:** Purchase Currency feature, historical backfill/repair, AP settlement implementation, Cash/Bank multi-currency enablement.

## 1. Source of truth

The approved Accounting Policy is authoritative. A shipment delivery is a logistics milestone only. It must not create an Expense, AP settlement, Cash movement, Bank movement, or GL posting. Recognition, settlement, and inventory capitalization are separate controlled events.

Preserve historical rows and legacy `purchase_shipment_costs` links. Do not infer missing historical currency, rewrite historical ledger/Expense/AP/GRN data, or dual-count old and new shipment-cost sources.

## 2. Audited source facts

| Source | Current finding | Required disposition |
|---|---|---|
| `20261221150000_shipment_transaction_currency_capture.sql` | Adds currency capture/precision/immutability and 18-arg save RPC, but Delivery still calls `rpc_record_expense_v2(...,'cash',...)`. It also requires company functional currency settings at Delivery. | Do not apply standalone. Retain currency safeguards; remove delivery-time finance side effects and functional-currency dependency. |
| `20261221180000_legacy_shipment_pending_cost_capture.sql` | Captures one pending `legacy_shipment` cost line and immutable capture event; no AP/GL/Cash/Bank/GRN posting. | Use as the target delivery behavior, preserving its actor, timezone, source, idempotency, company and historical guards. |
| `20261221170000_legacy_shipment_cost_grn_allocation_foundation.sql` | Creates immutable allocation table/trigger. Runtime test inserts allocations directly. It does not replace or integrate `rpc_create_grn_v2`. | Foundation alone is insufficient. Integrate allocation creation atomically into GRN RPC or do not enable its GRN-blocking guard. |
| Existing `rpc_create_grn_v2` in `20261218200000_company_accounting_timezone.sql` | Computes shipment freight from `purchase_shipment_costs`; posts Inventory Dr / Freight clearing Cr for that aggregate. It does not read `shipment_cost_lines` or create `legacy_shipment_cost_grn_allocations`. | Replace the old-source-only freight calculation with a reconciled, source-aware total; do not add new freight on top of an already represented legacy amount. |
| `20261221200000_legacy_shipment_finance_classification.sql` | Finance-only classification, explicit supplier, FX snapshot, immutable event/request history; no AP/GL/settlement/GRN posting. | Keep separation. Audit validator patch and permissions under PG17. |
| `20261221210000_legacy_shipment_finance_queue_read_model.sql` | Finance-scoped queue, bounded supplier and FX lookup, keyset pagination; read-only. | Keep read-only; verify access helper, tenant isolation, cursor stability, query plans and UI company-switch behavior. |

## 3. Migration strategy

Do not expose an intermediate state in which the new 18-argument shipment RPC still creates Cash Expenses.

Preferred sequence, subject to migration-history verification:

1. Create one atomic prospective shipment-currency + pending-cost-capture migration. It must install the currency column/constraints and the final 18-argument `rpc_save_shipment_v2` in the same transaction.
2. The final RPC must retain the currency precision and immutability checks, safe legacy idempotency replay, reference ownership checks, purchase lock, no-delivery-after-GRN guard, delivered-field immutability, and historical-unclassified block.
3. Delivery creates exactly one pending source cost line/event for a positive delivered charge; zero-charge delivery creates neither. Delivery must not require Finance permission or functional-currency settings and must not create Expense, ledger, AP, Cash, Bank, or GRN allocation rows.
4. Retire the duplicate later RPC replacement in Migration 4 without deleting or renumbering migration history. Decide whether to keep it as a guarded compatibility/no-op migration or consolidate un-applied migrations only after checking remote migration history and every supported deployment path.
5. Keep GRN allocation as a separate atomic feature migration only when the GRN RPC, allocation records, accounting journal, reversal/deletion behavior, and tests are all integrated. Do not apply the current allocation foundation by itself if it introduces a GRN block without a completing path.
6. Keep Finance classification and queue migrations sequenced after their schema/RPC prerequisites. They do not complete AP recognition or settlement.

## 4. GRN allocation integration contract

For each Purchase-linked GRN, within the existing Purchase -> GRN lock order and one database transaction:

- Lock the Purchase, relevant delivered Purchase shipments, cost lines, and prior allocation rows deterministically.
- Select only source cost lines with `source_kind='legacy_shipment'`, exact Purchase linkage, delivered source shipment, matching source amount/currency, and Finance state `capitalizable / approved / posted` with verified functional amount/currency/FX snapshot.
- Use Purchase-value proportional allocation. Snapshot total ordered value and cumulative received value before/after. On final receipt allocate the exact unallocated remainder to eliminate rounding drift.
- Create the balanced Inventory / Freight clearing journal and immutable allocation event/row in the same transaction. The allocation trigger must validate the same GRN, source event, journal group, actor, tenant, cumulative basis and exact amount.
- Prevent double counting: a given freight source must be represented once in the GRN freight total. Existing `purchase_shipment_costs` rows and new `shipment_cost_lines` must be reconciled by explicit source identity, not simply summed. If a legacy source has already been represented by the old bridge, it must not be added again.
- Operating expenses are not inventory freight and must not block GRN. Pending/draft/unclassified capitalizable freight must block GRN with an actionable Finance classification reason.
- Partial GRNs must allocate proportionally; final GRN must consume the exact remainder. Concurrent GRNs must serialize on the Purchase and cost source.
- GRN reversal/deletion must not leave immutable allocations pointing to a deleted/reversed GRN or leave freight capitalized twice. Design a controlled reversal event/ledger reversal path before enabling allocation immutability in production. Do not bypass immutability with direct deletes.

## 5. Required regression and runtime tests

### Shipment save / delivery
- New shipment requires active currency; currency precision for 0/2 minor units; reject unsupported/inactive currency and >2 minor units.
- Currency immutable after assignment; historical NULL currency remains NULL and cannot be guessed.
- Safe pre-currency idempotency replay remains compatible; reused key with changed payload rejects.
- Same-company Purchase/Sale reference checks; tenant-crossing references reject.
- Delivery with positive cost creates exactly one pending source line and one capture event.
- Repeated delivery/replay does not duplicate line/event.
- Zero-cost delivery creates no line/event.
- Delivery creates no Expense, ledger, AP, Cash/Bank, or GRN allocation rows and does not require Finance permission or company functional currency configuration.
- Existing Trip/Cargo shipment-cost workflow remains functional after nullable `trip_id` foundation and validator changes.

### Finance configuration
- Finance-only authorization; no access for Logistics-only, other tenant, anon, service_role, or unauthenticated callers.
- Explicit active same-company supplier; capitalizable requires Purchase source.
- Functional currency and FX rate must be approved and valid for company-local transaction date; snapshot must be immutable and source-bound.
- Configuration idempotency, changed-payload rejection, event evidence, and retry behavior.
- Validator allows only the narrow payee/configuration transition and blocks all other source mutation.

### GRN and accounting
- Legacy-only, new-only, mixed-source and zero-freight receipts.
- Explicit reconciliation prevents old/new duplicate freight.
- Pending capitalizable cost blocks GRN; approved operating expense does not.
- Partial and final receipt rounding; final remainder exact.
- Concurrent partial/final GRNs; retry idempotency; rollback atomicity.
- Same-company Purchase/GRN/cost/event/actor/journal checks; cross-tenant attempts reject.
- Journal balanced; Inventory debit and Freight clearing credit reconcile exactly to allocated amount.
- Reversal/deletion creates controlled accounting reversal and preserves immutable source/allocation evidence.
- Existing GRN, stock, AP, supplier balance, and ledger regressions remain green.

### Runtime / CI
- Execute migrations and SQL runtime tests on PostgreSQL 17, not just static parsing.
- Run relevant existing shipment, GRN, purchase, inventory, accounting, RLS and permission test suites.
- Run authenticated UI E2E for Logistics -> Finance classification -> GRN -> stock and verify persisted records and balances.
- Verify grants, RLS policies, `SECURITY DEFINER` ownership, pinned `search_path`, actor/company derivation and period guards.
- CI Green is necessary but not sufficient; perform a full diff and accounting/security audit before merge.

## 6. Production safety gates

- First perform read-only Production migration-history/schema preflight. Do not infer migration application state from repository order.
- No historical backfill, inferred currency, ledger/AP/Expense rewrite, or existing GRN repair.
- No Production apply until preflight passes and the user explicitly approves the exact migration.
- One PR at a time. Exact PR HEAD CI Green -> full diff/accounting/security audit -> explicit user approval -> merge. After merge, repeat read-only Production preflight before requesting migration approval.
- This document and any PR containing it do not authorize merge, deployment, or Production migration.

## 7. Additional implementation blockers found in the deeper GRN audit

The following source-level findings must be resolved before writing or applying the GRN integration migration:

1. **The current GRN delete path is incompatible with immutable allocation rows.** Migration 3 defines legacy_shipment_cost_grn_allocations.grn_id with ON DELETE RESTRICT, and its trigger rejects allocation UPDATE/DELETE. The existing rpc_delete_grn_v2 deletes the GRN row and has no allocation reversal/void path. Once allocations exist, deletion will be blocked by the FK; do not weaken the FK or delete immutable evidence. Add a controlled reversal model and explicit delete-RPC integration first.
2. **The current allocation journal check is aggregate, not source-exact.** The trigger checks that the GRN journal group is balanced and that aggregate account 1200 debit / 5200 credit are each at least the allocation amount. It does not prove that the exact allocated amount is represented by a dedicated freight journal line for that cost source. Strengthen the journal/source identity contract so unrelated freight in the same GRN group cannot satisfy or mask an allocation.
3. **Migration 4 deliberately fail-closes Purchase GRNs but the complete release path is absent.** Its BEFORE INSERT trigger blocks a delivered positive-cost shipment when no historical bridge exists and the new cost line remains pending/draft or capitalizable-but-unrecognized. Existing rpc_create_grn_v2 does not create allocations from shipment_cost_lines; therefore the guard can block receiving indefinitely until the full Finance -> GRN path is integrated.
4. **Finance configuration is not itself approval or posting.** Migration 5's rpc_configure_legacy_shipment_cost_v1 classifies the line, assigns an explicit supplier and FX snapshot, and records an event. It does not set approval_status='approved' or posting_status='posted', nor create AP/GL recognition. The allocation validator requires capitalizable / approved / posted. Audit the existing approval lifecycle and define a real recognition/posting step before treating configured lines as GRN-eligible.
5. **Migration 3 test coverage proves validator rejection/acceptance through direct inserts, not the production GRN RPC lifecycle.** Add PG17 tests that call the real rpc_create_grn_v2 and rpc_delete_grn_v2, then assert stock, ledger, supplier/AP, cost allocations, event evidence and reversal behavior after both success and forced rollback.
6. **Lock and accounting basis must be reconciled with existing GRN behavior.** The current GRN RPC calculates freight from purchase_shipment_costs, includes it in landed unit cost and accounting totals, and writes Inventory/Freight ledger lines. The new bridge must replace/reconcile this basis without double-counting and without changing existing GRN stock/AP semantics for purchases with no new-source freight.

These are implementation blockers, not reasons to discard the approved policy or historical source records. Preserve the existing fail-closed posture until the full atomic path and reversal tests are available.

## 8. Finance approval and AP recognition lifecycle audit

1. **The generic submit/review lifecycle is Finance-only and source-agnostic after the source validator permits the row.** `rpc_submit_shipment_cost_line_v1` requires a verified source-bound FX snapshot, a resolved capitalization class (not `pending_policy`), and an unposted Draft row. `rpc_review_shipment_cost_line_v1` permits only Submitted -> Approved/Rejected, blocks creator/submitter self-review, records immutable events, and uses request-hash idempotency. The row guard limits these status transitions to the RPC context. These are useful controls to retain.
2. **Legacy Shipment classification is a separate Finance-only configuration step, not approval.** `rpc_configure_legacy_shipment_cost_v1` accepts only an untouched `legacy_shipment` capture, validates that its Shipment remains Delivered with the exact captured amount/currency, requires an explicitly selected active same-company supplier, and permits `capitalizable` only for a same-company Purchase-linked Shipment. It creates an immutable FX snapshot using the company accounting date and records a configuration event/request. It leaves `approval_status='draft'` and `posting_status='unposted'`; it does not approve, recognize, create AP, or post GL.
3. **The current Legacy Shipment runtime test does not prove the complete configure -> submit -> independent review -> recognize lifecycle.** Its focused assertions cover configuration, FX snapshot, idempotency, invalid source/payee/tenant and queue access. The separate approval/AP runtime tests exercise Trip-source cost creation, submit/review and operating-expense Credit recognition. Add a PG17 test that creates a real legacy Shipment capture, configures it, submits it, reviews it with a different Finance actor, and then exercises the exact permitted recognition outcome.
4. **Current AP recognition has no valid capitalizable-freight posting path.** Both the MMK and foreign-currency versions of `rpc_post_shipment_cost_payable_v1` require `capitalization_class='operating_expense'`. The foreign-currency migration expands FX snapshot validation and functional-currency ledger carrying value; it does not add capitalizable freight recognition. The existing Production COA has no approved Freight Clearing Asset mapping. In particular, `5200` and `6000` are Expense accounts, not assets; `Dr 5200 / Cr 2100` would incorrectly recognize capitalizable freight as an operating expense. Do not use `Dr 5200 / Cr 2100` or `Dr 1200 / Cr 5200` as the proposed new capitalizable-freight lifecycle. The future path must fail closed until an approved active company Freight Clearing Asset mapping and source-aware recognition RPC are available.
5. **Do not simply remove the capitalizable guard.** The recognition RPC must branch by source kind and capitalization class, verify the source is a same-company Purchase-linked delivered Shipment, verify active supplier and exact source-bound FX snapshot, validate the company mappings and period, create one payable and balanced ledger group, and keep AP open after GRN capitalization. It must also avoid contaminating `contacts.current_balance` for foreign-currency or non-MMK functional balances; that field has no currency dimension.
6. **Approval/recognition permission and maker-checker semantics must remain explicit.** Configuration, submission, review and posting currently require Finance permission. Review rejects self-review by creator/submitter. Recognition is a separate Finance RPC and is not implied by approval. Keep the sequence and ensure the posting actor is captured from the active company profile, not caller-supplied IDs.
7. **The approved policy still leaves some account ownership/mapping decisions unresolved.** Do not assume that 5200/2100 and supplier scalar balance are universally correct for every company or every shipment-cost class. Verify the approved company COA mapping and payable owner before enabling capitalizable recognition. The cash settlement route remains blocked until Drawer/custody integration; FX payable settlement remains fail-closed.

These findings mean the existing approval machinery is reusable, but the Legacy Shipment Finance-to-GRN workflow is not complete. The next implementation unit must add and test a source-aware capitalizable recognition path before GRN allocation is enabled.

## 9. Critical Auth UUID versus Profile UUID mismatch in the existing approval/posting guard

The AP lifecycle migration replaces `fn_guard_shipment_cost_approval_transition()` and initializes its local `v_actor` directly from `auth.uid()`. However, the submit/review/recognition RPCs call `fn_shipment_cost_assert_finance_access()`, which deliberately resolves `auth.uid()` to the active company's `profiles.id`, then writes that profile UUID into `submitted_by`, `reviewed_by`, and `recognized_by`. The trigger compares those profile UUID columns to the raw Auth UUID.

The runtime fixtures currently set `profiles.id` equal to the Auth user UUID, so they do not expose this mismatch. In deployments where `profiles.id <> auth.uid()` (which the helper explicitly anticipates), valid Finance submit/review/post transitions can fail with the immutable-transition guard. This is a functional blocker and the tests currently mask it.

Required correction before enabling the workflow:
- Resolve the active company profile UUID inside the trigger through the same trusted helper used by the RPC, rather than comparing profile metadata to raw `auth.uid()`.
- Keep `auth.uid()` as the authentication-presence check and keep company/Finance permission validation server-derived.
- Add PG17 adversarial fixtures where Auth UUID and Profile UUID are intentionally different, and verify submit, independent review, posting, actor attribution, tenant switching and direct-write denial.
- Do not change stored historical actor IDs or infer missing actors.

This correction must cover both `app.shipment_cost_approval_rpc` and `app.shipment_cost_posting_rpc` branches, and should be tested against the real legacy-source path as well as the existing Trip-source regression path.

## 10. Read-only Production confirmation (2026-12-25)

A read-only query of `supabase_migrations.schema_migrations` confirms Production has already applied `20261219250000_shipment_cost_approval_lifecycle`, `20261220200000_shipment_cost_ap_payable_lifecycle`, and `20261220220000_foreign_currency_shipment_cost_ap_recognition`. The later proposed Shipment currency/pending capture/GRN allocation/Finance queue migrations (`20261221150000` through `20261221210000`) are not present in the returned recent history; only the source-foundation migration was applied later as Production version `20261225160525`.

A read-only `pg_get_functiondef` inspection of the live Production database confirms the deployed `fn_guard_shipment_cost_approval_transition()` initializes `v_actor := auth.uid()` and compares it to `submitted_by`, `reviewed_by`, and `recognized_by`, while the deployed `fn_shipment_cost_assert_finance_access()` explicitly resolves Auth UUID to `profiles.id` and the RPCs write that Profile UUID. Therefore the identity mismatch described in Section 9 is present in the currently deployed function definitions, not only in an un-applied migration file.

No Production data rows were selected or changed to establish this finding. No Production SQL writes, migration apply, permission changes, or function replacement were performed. Treat this as a Production code-path risk requiring a new additive corrective migration and a PG17 regression test with deliberately distinct Auth/Profile UUIDs. Do not edit the already-applied migration files or attempt an in-place Production patch.

## 11. Root-cause confirmation: later AP migration reintroduced the UUID mismatch

A subsequent source-order audit resolved why the approval migration's current Main file contains a Profile UUID-aware trigger while Production still has the raw Auth UUID comparison:

- 20261219250000_shipment_cost_approval_lifecycle.sql defines the approval guard using the Finance access helper to resolve the active Profile UUID.
- 20261220200000_shipment_cost_ap_payable_lifecycle.sql later executes CREATE OR REPLACE FUNCTION public.fn_guard_shipment_cost_approval_transition() and resets v_actor := auth.uid(). It compares submitted_by, reviewed_by and recognized_by to that raw Auth UUID.
- Production migration history confirms both migrations were applied in this order. The live function definition matches the later AP migration's raw-Auth implementation. The later foreign-currency migration (20261220220000) does not replace this trigger.
- Therefore the mismatch is not unexplained drift: the AP lifecycle migration overwrote the earlier correction. Fixing only the earlier migration source or editing an already-applied migration would not repair deployed databases and would leave clean installations vulnerable when the later migration runs.

**Required corrective implementation:** a new additive migration, generated with the Supabase CLI after the repository is checked out in a controlled development environment. It must replace the guard once, resolve the active company Profile UUID through the trusted Finance access helper for both approval and posting branches, retain an explicit non-null auth.uid() authentication check, and retain all existing immutable-field/state-transition checks. It must not change historical actor columns, relax maker-checker, widen grants, or add a public execution path.

**Regression requirements:** run the complete migration chain in PostgreSQL 17 in source order, then test deliberately distinct Auth/Profile UUIDs for Draft -> Submitted, Submitted -> Approved/Rejected, and Approved/Unposted -> Posted. Assert submitted_by, reviewed_by, recognized_by, and immutable event actor IDs equal the expected Profile UUIDs; assert creator self-review, cross-company switching, direct table writes, unauthenticated calls, and changed-payload idempotency are rejected. Keep the existing same-UUID fixture as a separate compatibility case.

**Tooling gate:** no repository shell or Supabase CLI environment is currently connected to this session, and no existing disposable development box is available. A new migration filename has therefore not been fabricated and no corrective SQL was written or applied. Establish a controlled repository checkout with Supabase CLI, verify its version/help, and run supabase migration new <descriptive-name> before authoring the additive migration. Production remains read-only until a specific migration is reviewed and explicitly approved.

## 12. Test-scope correction after inspecting both runtime fixtures

The statement in Section 9 that the runtime fixtures generally set Profile UUID equal to Auth UUID was too broad and is corrected here:

- `shipment_cost_approval_lifecycle_runtime.sql` does deliberately make `profiles.id` differ from `profiles.auth_user_id` (200… profile UUIDs versus 210… Auth UUIDs) and exercises submit/review. It runs the FX integration and approval lifecycle migrations, but does **not** apply the later AP payable migration that replaces the trigger.
- `shipment_cost_ap_payable_lifecycle_runtime.sql` applies the AP payable migration (and later read-model / foreign-currency migrations) and exercises submit, independent review and Credit posting, but its fixture keeps `profiles.id = auth_user_id`. It therefore masks the regression introduced by the AP migration.
- The combined test gap is precise: the distinct-UUID test validates the pre-AP trigger; the AP test validates the later posting trigger only with matching UUIDs. The complete ordered migration chain has not been tested with distinct Auth/Profile UUIDs.

Accordingly, the corrective PG17 regression must run the AP payable migration after the approval migration and then exercise both approval and posting with deliberately different Auth/Profile UUIDs. Keep both existing suites as separate compatibility/regression tests; do not describe the earlier approval test as missing distinct-UUID coverage.

## 13. Corrected GRN fail-closed predicate and Production RPC security boundary (2027-01-01)

A further exact-source audit refines Section 7 item 3. The current fn_block_grn_with_unintegrated_legacy_shipment_cost() predicate is:

```sql
l.approval_status <> 'rejected'
AND l.posting_status <> 'reversed'
AND (
  l.capitalization_class IN ('pending_policy','capitalizable')
  OR l.approval_status IN ('draft','submitted')
)
```

For a capitalization_class='capitalizable' line, the first class condition remains true after Finance approval and posting and is not cleared by creating an allocation. Therefore, absent an explicit consumed/released state or trusted integrated GRN path, every subsequent Purchase GRN remains blocked indefinitely. This is stronger than the earlier shorthand that described only pending/draft or unrecognized capitalizable lines. The earlier description is superseded by this exact predicate analysis.

The fix must not weaken the guard to a client-controlled GUC or caller-supplied flag. The durable options are:
- Move the fail-closed check into the trusted rpc_create_grn_v2 transaction and make the integrated RPC itself perform the exact allocation, recognition-state checks and journal creation; or
- Use an equally strong database-side authorization design that cannot be forged by an authenticated caller, with direct table insertion still denied.

A client-settable PostgreSQL GUC is not an authorization boundary. The integrated path must lock Purchase -> source cost lines -> prior allocations in a deterministic order, create the GRN and exact source-linked allocation atomically, and distinguish an allocated/consumed cost from an unallocated pending cost. Partial receipts must remain eligible for subsequent allocations until the exact final remainder is consumed. The guard must then allow the next legitimate partial GRN without permitting a bypass.

### Production GRN write boundary — read-only verification

A read-only Production inspection on 2027-01-01 returned:
- public.grn has an INSERT RLS policy for authenticated that checks company ownership and the grn manual permission.
- However, authenticated has only SELECT table privilege on public.grn; it has no INSERT privilege. The policy alone does not grant SQL write access.
- service_role has INSERT/UPDATE/DELETE table privileges and therefore remains a trusted privileged boundary; it must never be exposed to clients.
- rpc_create_grn_v2(text,uuid,date,text,text,text,jsonb,uuid) and rpc_delete_grn_v2(uuid) are SECURITY DEFINER functions owned by postgres; authenticated can EXECUTE and anon cannot.

This supports keeping the authenticated GRN write path behind the SECURITY DEFINER RPC. The replacement migration must preserve the current execute grants, pinned search_path, server-derived company/profile identity, permission checks, and RLS/tenant constraints. Add explicit privilege tests for authenticated direct INSERT denial, anon RPC denial, authenticated RPC success, and service-role access isolation. Review whether the apparently permissive INSERT RLS policy should remain for clarity or be removed in the same controlled migration; do not treat that policy as an actual grant.

### Atomic GRN runtime test requirement

The existing allocation foundation runtime test inserts allocation rows directly to exercise its trigger. That is useful for validator coverage but does not prove that the authenticated GRN RPC can cross the fail-closed boundary or complete the accounting lifecycle. Add a PostgreSQL 17 test that applies the full ordered migration chain and calls the real rpc_create_grn_v2 as an authenticated actor. It must cover:
- First partial GRN allocates the proportional freight amount and writes exact Inventory Dr / dedicated Clearing Asset Cr source-linked rows.
- A second partial GRN remains allowed and consumes only the next proportional amount.
- Final GRN consumes the exact remaining functional amount.
- Pending/unapproved cost blocks GRN with a specific reason; approved operating expense does not block inventory receipt.
- Direct authenticated GRN INSERT is denied; anon cannot execute the RPC; tenant-crossing source IDs are rejected.
- Injected failure after GRN row creation, after stock update, after ledger insert, and after allocation/event insert rolls back all rows and stock changes.
- Idempotent replay returns the original GRN without duplicate stock, ledger, allocation, or events.
- GRN deletion either performs an exact controlled allocation reversal while preserving immutable history, or fails closed before any mutation if the allocation/payment state is not safely reversible.
- A successful delete/reversal cannot leave an allocation FK dangling, double-reverse AP/Clearing, or change stock after downstream stock movement.

No Production write, migration apply, grant change, deployment, or merge was performed for this audit.

## 14. Production COA and existing GRN journal compatibility audit (2027-01-01)

A further read-only Production inspection compared the global seed COA with the Star light company COA:

- Global `chart_of_accounts` contains Asset accounts 1001 Cash/Bank, 1100 Accounts Receivable and 1200 Inventory; Liability 2100 Accounts Payable; Equity 3000; Revenue 4000 and 4100; Expense 5000, 5100 and 5110. It has no Freight Clearing Asset account.
- Star light `company_chart_of_accounts` additionally contains 5200 Operating Expenses and 6000 Operating Expenses, both `account_type='Expense'`. It has no dedicated Freight Clearing Asset mapping.
- Therefore 5200 and 6000 are not valid substitutes for a capitalizable Freight Clearing Asset. No new account code is selected by this audit. The integrated posting must fail closed until an approved company COA mapping exists and is active.

The current deployed/source `rpc_create_grn_v2` in `20261218200000_company_accounting_timezone.sql` was inspected through its full posting path:

- It reads old freight from `purchase_shipment_costs` and includes `purchases.transport_fee` in the product landed-unit-cost calculation.
- It does not read `shipment_cost_lines` or `legacy_shipment_cost_grn_allocations`.
- It posts a GRN journal group with Inventory `1200 Dr`, Purchase AP `2100 Cr`, supplier prepayment `1001 Cr`, and the old shipment-fee component as `5200 Cr`.
- It updates `contacts.current_balance` only for the Purchase receipt debt. This is the existing legacy path and must not be silently reinterpreted as the new source-aware capitalizable freight payable.
- The new capitalizable shipment-cost recognition path must create its own verified Freight Clearing Asset `Dr` / AP `Cr` recognition once, then GRN allocation must move the allocated amount from that clearing asset into Inventory without creating a second AP liability or mutating the currency-less supplier scalar balance.

The existing `rpc_delete_grn_v2` copies every ledger line in the GRN's entry group into a reversal group, then restores stock snapshots, inserts a GRN tombstone and deletes GRN rows. With immutable allocation rows referencing `grn_id ON DELETE RESTRICT`, the final GRN delete will fail and the whole transaction should roll back; however, this is not a designed allocation reversal workflow. Do not rely on the FK failure as the final design. The replacement must explicitly preflight allocations and either (a) preserve the GRN as reversed with immutable allocation/reversal evidence, or (b) create controlled reversal evidence and safely retire the GRN without breaking source FKs. It must preserve the separate shipment payable and its settlement history; reversing a GRN must not accidentally reverse the original freight AP recognition or cash/bank settlement.

These findings are based on read-only Production catalog/data inspection and repository source review. No Production rows, COA mappings, grants, functions, or migrations were changed.


## 15. GRN allocation reversal data model and atomic RPC contract (2027-01-01)

This section defines the next design gate. It does not authorize a schema migration or select a Production COA account.

### 15.1 Preserve the original GRN and allocation evidence

The preferred target is a **soft-reversed GRN**, not physical deletion, when one or more immutable freight allocations exist. The current allocation FK is intentionally `ON DELETE RESTRICT`, and allocation rows/events must remain immutable. Do not weaken that FK, mutate allocation rows, or rely on a late FK exception as the normal reversal workflow.

Before implementation, inspect every GRN consumer (list/detail/read RPCs, stock views, Purchase received-state calculation, tombstone uniqueness, and idempotency) and choose an explicit lifecycle representation compatible with those consumers. The contract requires:

- Preserve the original GRN identity, item lines, original request hash, allocation rows, source events, and original journal-group references.
- Represent reversal as a separate immutable event/record. Do not overwrite the original GRN payload or delete its evidence.
- Exclude a reversed GRN from active received quantities and active stock receipt views exactly once; do not make it eligible for an idempotent create replay.
- Preserve the GRN number as permanently consumed. A reversed number must not be reusable for a new receipt.
- Keep a unique, immutable reversal request key and payload hash so retry returns the same reversal result; reuse of the key with changed payload must fail.
- If current schema/read models cannot safely represent a reversed lifecycle, fail closed and retain the existing GRN rather than inventing a status column or bypassing constraints.

### 15.2 Append-only allocation reversal evidence

Add a dedicated append-only table (proposed name: `legacy_shipment_cost_grn_allocation_reversals`) with, at minimum:

- `id`, `company_id`, `allocation_id`, `cost_line_id`, `purchase_id`, `grn_id`.
- `original_ledger_entry_group_id` and `reversal_ledger_entry_group_id`.
- `reversal_event_id`, `actor_profile_id`, `reason_code`, bounded `reason_text`.
- `idempotency_key`, canonical `request_hash`, `created_at`.
- Composite same-company foreign keys to the allocation, cost line, Purchase, GRN, event, and actor; unique `(company_id, allocation_id)` and `(company_id, idempotency_key)`.
- A trigger that rejects UPDATE/DELETE and validates the immutable event and exact reversal journal evidence.

The table is evidence, not an alternate source of truth. Reversed allocation totals must be derived from verified reversal rows and their exact journal groups; never update or delete the original allocation. Enforce that one allocation can be reversed at most once. If partial allocation reversal is later required, design a separate bounded amount model with cumulative caps and explicit accounting approval; do not infer partial support from this full-reversal contract.

### 15.3 Separate the two accounting events

The freight payable recognition and GRN capitalization transfer are different events and must remain independently reversible:

1. **Freight recognition (when Finance posts the approved source):** dedicated, active company Freight Clearing Asset Dr / AP 2100 Cr, source-linked to the shipment cost line. It creates the freight payable once.
2. **GRN allocation (when stock is received):** Inventory 1200 Dr / the same Freight Clearing Asset Cr for the exact allocated functional amount, in a dedicated allocation journal group linked to the allocation and GRN. This transfers the recognized asset into inventory; it creates no second AP credit.
3. **Allocation reversal:** reverse only the allocation transfer, Freight Clearing Asset Dr / Inventory 1200 Cr, for the exact original allocation amount, in a separate reversal group. Do not reverse the original Freight Clearing Asset Dr / AP 2100 Cr recognition and do not reverse any freight AP settlement.
4. **GRN receipt reversal:** reverse the Purchase receipt's own Inventory/AP/prepayment effects using its own verified original journal lines and stock evidence. Keep this distinct from the freight allocation reversal. Do not copy an aggregate mixed journal group and accidentally reverse freight recognition or settlement.

The current legacy GRN journal's 5200 Expense credit is not a valid clearing account and must not be reused for the new source-aware transfer. Until an approved active company Freight Clearing Asset mapping exists, the integrated capitalizable-freight posting path must reject without partial GRN, stock, ledger, allocation, or event writes. Do not substitute 5200/6000 or invent a code.

### 15.4 Atomic reversal RPC sequence

The authenticated caller must use a SECURITY DEFINER RPC with pinned `search_path`; derive company and actor/profile from trusted server-side identity; require GRN and Purchase permissions; enforce tenant scope and open accounting period; and never accept caller-supplied company, actor, account code, ledger group, or authorization GUC as trusted inputs.

Within one transaction, the reversal RPC must:

1. Validate request shape, reason, idempotency key and canonical request hash; acquire the company-scoped idempotency/advisory lock.
2. Lock Purchase, GRN, source cost lines and allocations in one documented deterministic order, then re-check company ownership and current lifecycle state.
3. Reject if already reversed under a different request, if the GRN is not eligible, if any source allocation is missing/ambiguous, or if any relevant ledger evidence fails exact validation.
4. Check downstream stock movements and current on-hand by affected item/location. If the received quantity has been sold, transferred, adjusted, reserved, or otherwise consumed such that restoring the pre-GRN state would make stock negative or falsify history, reject before writes. A separate controlled inventory correction workflow is required; do not rewrite historical movements.
5. Verify the original GRN journal and each allocation journal by exact entry-group ID, company, source reference, account mapping, debit/credit side, currency, amount, and expected row cardinality. Aggregate account totals are insufficient.
6. Insert the exact allocation reversal journal group(s), immutable reversal event(s), and reversal evidence rows. The allocation reversal must use the original allocation amount and the approved active Freight Clearing Asset mapping.
7. Reverse the Purchase receipt journal/stock state only through the verified GRN-specific reversal path; recompute active received quantities from non-reversed receipts and preserve Purchase invariants. Do not mutate the separate freight AP payable or settlement rows.
8. Mark/record the GRN as reversed using the lifecycle representation approved after read-model inspection; preserve the GRN row and allocation FKs.
9. Commit all accounting, stock, event, reversal, and idempotency evidence together. Any injected failure at any stage must roll back every write.

If any prerequisite is not met, fail before the first write. A GRN with allocations must never be physically deleted by the legacy delete RPC.

### 15.5 Required runtime and compatibility tests

Run on PostgreSQL 17 against the full ordered migration chain using disposable GitHub Actions PostgreSQL only. Include:

- No-allocation legacy GRN delete behavior remains compatible and safe.
- Allocated GRN physical delete is denied before mutation; the new reversal RPC preserves the GRN/allocation FKs.
- One allocation reversal only; duplicate same-key retry is idempotent; changed-payload key reuse rejects.
- Exact source-linked allocation reversal group: Clearing Asset Dr / Inventory 1200 Cr; no AP, Cash, Bank, or settlement rows change.
- Separate GRN receipt reversal has exact Purchase AP/prepayment/Inventory effects and does not reverse shipment recognition or settlement.
- Multiple cost lines and multiple partial GRNs; each allocation can be reversed once; source unallocated remainder is recalculated from immutable allocations less verified reversals.
- Stock untouched, partially consumed, fully consumed, transferred, adjusted, and negative-stock edge cases; unsafe historical stock rewrite is denied.
- Accounting period locked/closed, inactive/missing clearing account, wrong account type, cross-tenant IDs, anon execution, direct table writes, and forged GUC attempts all fail closed.
- Injected failure after each journal/event/evidence/stock/lifecycle write leaves no partial state.
- Existing GRN list/detail, Purchase received quantity, inventory on-hand, AP reconciliation, shipment payable read model, and idempotent GRN creation remain correct after reversal.

**Implementation gate:** do not implement the reversal migration until the read-model/stock-consumption audit identifies every consumer and the exact GRN lifecycle representation. Do not apply it to Production without a separate migration preflight and explicit approval.


## 16. Production GRN lifecycle and reversal precondition audit (2027-01-01)

A further read-only inspection of the deployed GRN RPCs establishes the compatibility constraints that must be preserved before any soft-reversal schema is implemented.

### 16.1 Current GRN creation and read-model behavior

- `rpc_create_grn_v2` requires a Purchase Order, locks the Purchase before GRN creation, then locks Purchase Items and Products in stable order. It increments `purchase_items.received_qty` by physical received quantity (good + damaged), while `products.stock_qty` increases only by good quantity.
- It records per-GRN product snapshots in `grn_product_cost_snapshots` containing previous and resulting stock quantity, base cost, and landing cost. These snapshots are used as strict optimistic-state evidence by the current delete path.
- When the final PO quantity is received, it sets `purchases.is_received=true`. A reversal must not blindly flip this flag; the state must be recomputed from the surviving non-reversed receipt quantities and the Purchase's own invariants.
- `rpc_grn_page_v1` currently returns every row in `grn` for the company and counts every row. There is no lifecycle filter.
- `rpc_grn_purchase_detail_v1` returns only not-fully-received Purchase Orders and Purchase Items with `qty > received_qty`. Reversal must restore the eligible remaining quantity accurately without making a reversed GRN replayable.

### 16.2 Current delete RPC safety gates

The deployed `rpc_delete_grn_v2` currently:

- Locks Purchase before GRN to align with the create RPC's lock order.
- Rejects deletion when the Purchase is already fully received, when later GRNs exist, or when AP payment history may have settled the receipt debt.
- Rejects damaged-stock rows that have left pending quarantine; it locks and rechecks those rows before proceeding.
- Locks affected Products and requires current stock quantity, base cost, and landing cost to exactly match the GRN's resulting snapshot. If any later stock/cost movement changed the snapshot, deletion is rejected rather than overwriting current stock.
- Requires a snapshot to exist, reverses the GRN's complete ledger group, restores the prior product snapshot, writes a tombstone, removes pending quarantine rows and GRN items, recalculates Purchase Item received quantities from remaining GRN items, and finally deletes the GRN.
- The delete path does not establish a general-purpose historical stock movement reversal model. Its strict snapshot equality is a deliberate guard against erasing subsequent activity.

The next implementation must preserve or strengthen every gate above. In particular, do not use a soft-reversal status to bypass the current latest-partial-only rule, AP settlement guard, damaged-stock disposition guard, or stock snapshot equality. A separate, fully designed Purchase-level reversal workflow is required for fully received Purchases or non-latest GRNs; it is outside the current safe scope.

### 16.3 Required read-model and stock-state design before migration

Before adding any lifecycle column or reversal table, map and test all consumers of:
- `grn` and `grn_items` (page, detail, counts, exports, audit/history, direct application queries).
- `purchase_items.received_qty`, `purchases.is_received`, and GRN eligibility.
- `products.stock_qty`, `base_cost`, `landing_cost`, and `grn_product_cost_snapshots`.
- `damaged_stock.source_grn_id/source_grn_item_id` and its disposition/return/resale workflows.
- GRN receipt tombstones, request hashes, unique GRN number behavior, ledger reversal guards, and all FKs referencing GRN or GRN Items.
- Any stock movement or valuation report that assumes a GRN row or GRN item row is an active receipt.

The soft-reversal read model must preserve history visibility while excluding reversed quantities from active Purchase receipt totals exactly once. It must not delete GRN Items needed by damaged-stock evidence or downstream references. If any downstream consumer cannot distinguish active from reversed receipt state, do not migrate until that consumer is updated and covered by a regression test.

**Scope decision:** the safe first release remains a guarded reversal of an eligible latest partial GRN only, with no downstream stock/cost changes and no settled Purchase AP. Fully received Purchase reversal, reversal of a non-latest GRN, and stock-history compensation are explicitly deferred to separately designed workflows. This is a compatibility constraint, not an authorization to modify Production.
