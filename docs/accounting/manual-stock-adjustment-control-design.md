# Manual Stock Adjustment — Accounting Control Design

Status: Design and audit finding only. No schema or runtime behavior is changed by this document.
Base reviewed: `main` at `00f8cc633f70a4ec6036bd193786b2e7fd715150`.
Production inspection: read-only PostgreSQL catalog/function metadata only; no business transaction rows were read or modified.

## 1. Confirmed current-state finding

The Inventory UI calls `public.rpc_adjust_product_stock_v2(p_product_id, p_delta, p_reason)` for both manual stock intake and manual stock adjustment.

The current Production function definition:

- checks the caller's company context and a broad permission list;
- locks the company-owned, non-deleted Product row;
- rejects zero/non-finite deltas and negative resulting stock;
- updates only `products.stock_qty`;
- writes a `manual_stock_adjustment` audit event containing previous quantity, delta, new quantity and reason.

The inspected function body does **not**:

- capture an idempotency key or request hash;
- capture the stock valuation basis or a unit-cost snapshot;
- post a balanced General Ledger journal;
- create a stock-adjustment source document with approval/reversal state;
- enforce an accounting-period lock.

The Production catalog showed no Product UPDATE trigger that adds an accounting journal. The current UI also sends no unit-cost, valuation date, adjustment category, approval reference, or idempotency key.

Therefore the current manual quantity adjustment is an operational quantity mutation with an audit event, not a complete accounting adjustment workflow. This is a confirmed design/control gap. Do not infer a monetary discrepancy amount from the quantity delta alone.

## 1.1 Implementation proposal — PR #112 (not yet merged)

PR #112 introduces a replacement workflow; until its merge and Production migration, the confirmed Production finding above remains the live behavior.

- A positive physical surplus posts **Dr 1200 Inventory / Cr 4100 Inventory Adjustment Gain**.
- A negative unexplained shrinkage posts **Dr 5110 Inventory Shrinkage Loss / Cr 1200 Inventory**.
- Both sides use a verified `landing_cost` snapshot and a rounded monetary value; missing or invalid landed cost blocks posting rather than guessing.
- Stock quantity, immutable adjustment source, balanced journal and before/after audit event are committed in one RPC transaction.
- Request/idempotency binding, tenant scoping and the reusable accounting-period lock helper are enforced.
- Reversal uses the Ledger reversal-claim guard and is allowed only if stock/cost remain unchanged and no later stock-affecting source activity exists.
- The legacy quantity-only RPC is revoked from API roles. Purchase receipts must continue through GRN; damaged goods must continue through the separate Damage workflow and account 5100 is not repurposed.

Remaining work after this PR: a dedicated missing-landed-cost reconciliation queue for existing products, period-lock integration into every other posting workflow, two-person approval, and evidence-file/hash handling.

## 2. Separate the business events

Do not use one generic quantity-delta operation for every inventory event.

### 2.1 Opening stock

Opening stock is a controlled conversion of an existing physical inventory balance into the accounting opening position.

- Product is created with zero stock.
- Opening stock entry requires a verified physical quantity, explicit landed unit cost, valuation date, evidence, and approval.
- Journal: Dr Inventory (1200) / Cr Opening Balance Equity (3000).
- Opening stock must be one-time per company/product/opening cutover scope and idempotent.
- Do not treat ordinary later stock receipts as opening stock.

### 2.2 Positive stock adjustment / verified surplus

For a later physical count that proves more stock exists than the book quantity:

- Require a reason code, count evidence, approved quantity, and an explicit unit-cost basis.
- Use the approved valuation policy and a server-side cost snapshot; never accept a client-supplied total value as authoritative.
- Journal: Dr Inventory (1200) / Cr Inventory Adjustment Gain (4100).
- If reliable valuation cannot be established, route to reconciliation and do not silently post a guessed amount.

### 2.3 Negative stock adjustment / shrinkage

For a verified shortage not classified as damage:

- Require a reason code, count evidence, approved quantity, and an explicit unit-cost basis.
- Use the cost basis applicable to the item and effective date, with the valuation method recorded in the source snapshot.
- Journal: Dr Inventory Shrinkage Loss (5110) / Cr Inventory (1200).
- Keep Damage Loss (5100) reserved for the separate damaged-stock workflow; never repurpose it for ordinary shrinkage.

### 2.4 Damage, supplier return, and sale of damaged goods

These remain separate workflows with their own disposition and accounting treatment. A damaged item must not be written off again through generic shrinkage after its damaged-stock disposition has already posted.

## 3. Required source document and immutable snapshots

Introduce a first-class stock adjustment source record rather than making the Product row the only record of the event.

Minimum fields:

- id, company_id, product_id, adjustment_no;
- adjustment_type: opening, surplus, shrinkage, damage-reclassification (only if separately approved);
- quantity_before, quantity_delta, quantity_after;
- unit_cost, valuation_method, valuation_date;
- transaction_currency_code and functional_currency_code once multi-currency foundation is enabled;
- functional_unit_cost and functional_total_value snapshots;
- reason_code, reason_text, evidence references/hashes;
- status: draft, submitted, approved, posted, rejected, reversed;
- created_by/at, submitted_by/at, approved_by/at, posted_by/at;
- idempotency_key, request_hash, ledger_entry_group_id;
- reversal_of_adjustment_id and reversal_reason.

The server must derive company/user from trusted auth context, lock the Product and relevant valuation rows, and calculate all before/after values. Posted snapshots are immutable. Corrections use reversal plus replacement.

## 4. Posting and accounting invariants

1. Every posted adjustment has exactly one source record and one balanced journal group.
2. Debit equals credit in company functional currency to the configured smallest currency unit.
3. Quantity and value are updated atomically with journal, audit, and source status.
4. No posting is permitted if the required company COA mapping is missing, inactive, or of the wrong account type.
5. Account codes are not globally assumed to exist. Validate each company's COA mapping at posting time.
6. Opening balance, surplus gain, shrinkage loss, and damage loss remain distinct events.
7. A stock adjustment cannot create negative stock unless a separately approved company policy explicitly permits the specific adjustment type; default is reject.
8. An adjustment cannot be posted into a closed accounting period.
9. Concurrent requests for the same idempotency key produce one posting; same key with a different payload is rejected.
10. Failure at any point in source insert, Product update, ledger insert, bank/supplier mutation (if later relevant), or audit insert rolls back the entire transaction.
11. A reversal restores the exact quantity and value effect through a linked opposite journal; it must not overwrite the original source or audit record.
12. No direct authenticated table writes may bypass the posting RPC.

### Required account mappings

| Code | Account | Use |
|---|---|---|
| 1200 | Inventory | Inventory asset |
| 3000 | Opening Balance Equity | Opening stock only |
| 4100 | Inventory Adjustment Gain | Verified surplus only |
| 5110 | Inventory Shrinkage Loss | Verified non-damage shortage |
| 5100 | Damage Loss | Existing damaged-stock process only |

These mappings must be provisioned and validated per company. The existing global COA seed path was previously found to have a missing global seed source; do not assume new companies receive these accounts until the seed defect is corrected and tested.

## 5. Authorization and user workflow

- Inventory staff may create a count/adjustment draft and attach evidence.
- A permitted approver reviews the count, reason, valuation and evidence.
- Finance permission is required to post the accounting effect.
- Separate creator and approver where company policy requires dual control.
- The UI must clearly distinguish: physical count quantity, book quantity, difference, unit cost, estimated value, approval state and posting result.
- Do not show a success state until the server confirms the atomic posting.
- If valuation or account mapping is unavailable, show a reconciliation task with the exact missing requirement; do not silently update quantity.

## 6. Runtime and regression tests required before implementation is accepted

Use synthetic isolated PostgreSQL 17 fixtures only. Never use Production business rows as test fixtures.

1. Positive surplus posts Dr 1200 / Cr 4100 once and updates quantity once.
2. Negative shrinkage posts Dr 5110 / Cr 1200 once and updates quantity once.
3. Opening stock posts Dr 1200 / Cr 3000 and cannot be duplicated.
4. Damage remains on the separate 5100 workflow and cannot be double-written off.
5. Missing/invalid unit cost, missing functional currency, or missing COA mapping blocks posting without changing quantity.
6. Wrong account type or inactive account mapping blocks posting.
7. Cross-company Product, adjustment, account mapping, or approver is rejected.
8. Unauthorized roles cannot approve or post; direct table INSERT/UPDATE cannot bypass RPC.
9. Same idempotency key + same payload replays the original result; changed payload is rejected.
10. Concurrent same-key requests create one source and one journal group.
11. Concurrent different-key adjustments serialize Product quantity and valuation correctly.
12. Closed accounting period blocks posting.
13. Injected failure between source creation, Product update, journal insert and audit insert rolls back all effects.
14. Reversal produces exact opposite journal and quantity delta; repeated reversal is rejected.
15. Existing GRN, Supplier Return, Damaged Stock, POS/COGS and Product stock-insert ACL regression contracts continue to pass.
16. A reconciliation report can trace Product → adjustment source → evidence → approver → journal group.

## 7. Dependencies and rollout gates

1. Correct and test company COA seeding for 3000, 4100 and 5110; preserve 5100 semantics.
2. Establish the company functional-currency and multi-transaction-currency foundation. Do not infer a currency or retrofit legacy amounts.
3. Establish the reusable accounting-period lock framework.
4. Reconcile Production migration history before any Production schema change. Do not blindly replay, repair, or mark migration versions applied.
5. Create and verify a safe backup/restore path before Production migration. Schema-only snapshot is not a business-data backup.
6. Implement additive source tables and RPCs with isolated PostgreSQL 17 runtime coverage.
7. Replace the current generic quantity-only UI only after the new workflow is complete and backward-compatible.
8. Enable by company only after zero unexplained stock/GL reconciliation differences and successful end-to-end verification.

## 8. Release decision

The current manual stock adjustment path must not be described as accounting-complete. This document records the verified gap and the required target behavior; it does not authorize Production DDL, Production data changes, migration-history repair, or deployment.
