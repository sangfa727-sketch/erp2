# Cash–Bank Subledger Integration Contract v1

Status: **Design contract only — no schema, implementation, migration, or Production authorization.**

Scope: ERP2 (Stailla Accounting Control), company-scoped Cash Drawer and Bank Account movement attribution, and their integration with the existing Cash/Bank GL control account.

## 1. Purpose and non-negotiable accounting rules

The system must distinguish physical cash custody from money held in a bank account. A generic Bank Account row must never be used as a substitute for a cash drawer.

The current GL account code `1001` remains the shared Cash/Bank control account for this design phase. This contract does not authorize splitting it into separate Cash and Bank GL accounts. Each supported operational subledger must tie independently to the applicable portion of GL 1001, and the combined GL control total must reconcile.

No transaction may be labelled paid merely because goods arrived, a shipment was delivered, an invoice was created, or a workflow status changed. An incurred cost and its settlement are separate accounting events.

No historical payment source may be inferred from missing or NULL fields. No automatic balance repair, balancing plug, or silent historical backfill is permitted.

All monetary balances remain MMK-only until currency-aware Cash and Bank subledgers, FX provenance, precision rules, and currency-specific reconciliation are separately designed and approved.

## 2. Current Main source findings

Reviewed against GitHub `main` at `80dd36c3a2dac713a2a68401886435fa64649094`.

### 2.1 Existing GL and Bank design

- GL `1001` is used by current Cash and Bank workflows.
- Bank accounts have scalar `opening_balance` and `current_balance`; the current controlled creation RPC creates zero-balance accounts only.
- Bank reconciliation is based on the opening balance plus bank-linked ledger movements. The server-side reconciliation RPC aggregates ledger entries carrying `bank_account_id`.
- Bank account type records are UI metadata and are not a company-specific GL mapping.
- The company-wide Opening Balance/Cutover contract is design-only. It explicitly prohibits treating COA `3000` as a generic Cash/Bank contra account; `3000` remains Opening Stock only under current policy.

### 2.2 Purchase prepayment

- Purchase UI currently offers `Cash` or `Credit`, and sends `amount_paid` to the legacy Purchase draft RPC through `rpc_save_purchase_draft_currency_v1`.
- The Purchase UI does not collect a Cash Drawer ID, Bank Account ID, payment reference, or a distinct settlement event for that prepayment.
- The Purchase currency migration explicitly blocks foreign-currency prepayments because legacy Supplier and Cash/Bank balances are scalar and have no currency dimension.
- Therefore, a Purchase prepayment's actual cash/bank custody source is not adequately attributable in the current UI contract. Do not infer the source from the `Cash` label or from legacy ledger rows.

### 2.3 Shipment delivery and generated expense

- The current `rpc_save_shipment_v2` implementation automatically calls `rpc_record_expense_v2` with payment method `cash` and no Bank Account ID when a positive-charge shipment first transitions to `delivered`.
- For Purchase-linked shipments, the resulting expense is linked to `purchase_shipment_costs`.
- Delivery status does not prove that the carrier was actually paid. The automatic Cash-paid treatment is therefore an accounting semantics risk.
- The Shipment RPC has idempotency, company scope, row locking, and delivered-row financial immutability; those protections do not resolve the incorrect assumption that delivery equals cash settlement.
- The separate Shipment Cost Payable lifecycle and settlement workflow must remain a distinct source until a separately reviewed integration maps it. Do not merge its balances with Purchase AP or legacy shipment-generated Expenses by inference.

### 2.4 Other source paths already mapped

- POS currently supports a Cash tender or a Bank tender for the paid portion, plus a Credit remainder in Split mode. Split is not a combined Cash+Bank tender.
- POS reversal preserves the original bank attribution for Bank transactions and does not falsely attach Cash movements to a Bank Account.
- AR, Purchase AP, Expense, Sales Return, and Shipment Cost settlement have source-specific RPCs. Bank payment paths require a valid Bank Account ID; Cash paths currently post to GL 1001 without a Bank Account ID.
- Sales Return currently presents a Cash refund while its UI asks for a Bank Account and its RPC updates the selected Bank Account. This is a Cash-versus-Bank semantic mismatch. A future Cash refund must use a Cash Drawer; a Bank refund must use a Bank Account.
- GRN prepayment accounting currently posts to GL 1001 without a Bank Account attribution in the inspected path. Its actual source must be captured prospectively; historical NULL source values must remain unclassified.

These are Main source findings. They do not establish which migrations or UI versions are deployed to Production.

## 3. Target subledger model

### 3.1 Bank Account subledger

Each Bank Account represents one real company-owned bank account. A Bank movement must carry:

- company ID derived from authenticated server context;
- Bank Account ID belonging to that same company and active state;
- immutable source type and source record ID;
- payment/receipt date, amount, direction, currency, and reference;
- idempotency key and canonical payload hash;
- linked journal group and audit evidence;
- reversal/replacement lineage where corrected.

Bank movements are reconciled per Bank Account against bank statements. No cash-drawer movement may be attributed to a Bank Account merely to make the reconciliation balance.

### 3.2 Cash Drawer subledger

A Cash Drawer represents a physical cash custody point, not a bank account. The proposed entity is company-scoped and associated with a defined location/register and an accountable custodian or custody assignment.

A Cash movement must carry:

- company ID derived from trusted server context;
- Cash Drawer ID belonging to the active company and valid for the transaction date;
- immutable source type and source record ID;
- movement direction, amount, date, currency, and reference;
- idempotency key and canonical payload hash;
- linked journal group and audit evidence;
- reversal/replacement lineage where corrected.

The Cash Drawer lifecycle must support controlled opening float, receipts, disbursements, custody transfers, daily close, counted cash, expected cash, variance, reviewer, and immutable close evidence. A closed drawer period cannot be silently edited or reopened.

**Policy gate:** the final assignment cardinality (per register, per location, per staff custodian, or a controlled combination) must be approved before schema design. Do not assume one drawer per staff member or one drawer per branch without an explicit operating policy.

### 3.3 Common movement contract

Cash and Bank subledgers must share a consistent movement envelope and source lineage, but remain separate custody ledgers. Each movement is append-only after posting. Corrections use a linked reversal and replacement, not destructive edits.

The source record and movement must be committed atomically with the journal and balance snapshot. Client-supplied company IDs are never authoritative.

## 4. Source workflow rules

| Workflow | Cash path | Bank path | Required rule |
|---|---|---|---|
| POS sale | Cash Drawer ID | Bank Account ID | Preserve exact tender amount and source; current Split remains paid tender (Cash OR Bank) plus Credit remainder. |
| AR receipt | Cash Drawer ID | Bank Account ID | Receipt must reference the customer AR source and exact settlement allocation. |
| Purchase prepayment | Cash Drawer ID | Bank Account ID | Replace ambiguous `amount_paid`-only attribution with a controlled payment-source event; never infer legacy source. |
| Purchase AP settlement | Cash Drawer ID | Bank Account ID | Keep Purchase AP separate from Shipment Cost AP; enforce outstanding and supplier/payment caps. |
| Expense payment | Cash Drawer ID | Bank Account ID | Separate expense recognition from settlement; payment method and custody ID are mandatory. |
| Sales Return refund | Cash Drawer ID | Bank Account ID | UI label and selected custody source must agree. Cash refund must not require or mutate a Bank Account. |
| Shipment Cost settlement | Cash Drawer ID | Bank Account ID | Keep the dedicated Shipment Cost Payable lifecycle distinct; settle only verified payable balances. |
| GRN-related prepayment | Cash Drawer ID | Bank Account ID | Capture the actual source at payment time and link the exact journal movement. |
| Cash ↔ Bank transfer | Cash Drawer out + Bank Account in, or reverse | Paired movement | One transfer ID, two linked legs, balanced amount, no income/expense recognition. |

All source workflows must reject missing, inactive, cross-company, or incompatible custody IDs. If a workflow cannot identify the actual source, it must remain pending/unsettled rather than defaulting to Cash or Bank.

### 4.1 Purchase prepayment treatment

The Purchase order's commercial state (Cash/Credit or paid/unpaid) must not substitute for a payment-source record. A prepayment is a separate settlement event with its own date, amount, custody source, idempotency identity, and journal lineage.

Partial prepayments must be supported. The sum of valid linked prepayments cannot exceed the permitted Purchase commitment/payable amount. Replays must return the original settlement; changed payload reuse must be rejected. A Purchase edit after receipt or payment activity must remain blocked under the existing commercial-term immutability policy.

### 4.2 Shipment delivery treatment

A transition to `delivered` records logistics completion only. It must not automatically call a Cash-paid Expense settlement.

For a positive shipment charge, the future workflow must explicitly distinguish:
1. cost incurred / payable recognized;
2. payment pending;
3. partial or full settlement through a selected Cash Drawer or Bank Account.

If a carrier is actually paid at delivery, the user must explicitly record the settlement source and amount. If unpaid, the cost must remain a verified payable/accrual or an approved unposted cost state. The exact recognition account and whether the existing Shipment Cost Payable lifecycle can own this cost require a separate source-to-GL mapping review before implementation.

### 4.3 POS tender semantics

Current POS Split means one paid tender (Cash or Bank) plus a Credit remainder. Preserve that contract. If multiple simultaneous tenders are introduced later, require an explicit payment-allocation collection with one immutable movement per tender and journal lines that reconcile to the sale total. Never reinterpret existing Split records as Cash+Bank.

## 5. Reconciliation rules

### 5.1 Bank reconciliation

Per Bank Account:

`Expected Bank Balance = Verified Opening Bank Balance + Σ(Bank-linked inflows − Bank-linked outflows)`

Only posted movements with the exact Bank Account ID participate. Opening journal attribution must remain compatible with the company Opening Balance/Cutover contract and must not be double-counted as an ordinary Bank movement. The current no-`bank_account_id` opening-journal approach remains provisional until PostgreSQL runtime tests prove the tie-out.

### 5.2 Cash Drawer reconciliation

Per Cash Drawer and close interval:

`Expected Cash = Opening Float + Σ(Cash Receipts) − Σ(Cash Disbursements) + Σ(Transfers In − Transfers Out)`

At close, record independently counted cash, expected cash, variance, reason, preparer, reviewer, and evidence. Variance must be visible and classified; the system must not silently alter the ledger or opening float to force equality. Any approved variance posting requires a separately mapped and permissioned journal path.

### 5.3 GL 1001 control tie-out

The combined Cash Drawer and Bank Account subledger balances must reconcile to the applicable GL 1001 control balance, after accounting for approved timing/reconciliation classifications. Each subledger must also tie independently to its documented component of the combined control balance.

No component mapping may be inferred from UI account types. Company-specific COA mapping and normal-balance semantics must be explicitly approved. If the current single GL 1001 cannot support a reliable independent Cash/Bank tie-out without ambiguity, implementation is blocked until the accounting policy resolves that limitation.

### 5.4 Transfers

A Cash-to-Bank or Bank-to-Cash transfer is a paired custody movement with one immutable transfer ID. Both legs must be created atomically, have equal functional-currency value, and carry explicit source/destination IDs. A transfer must not create revenue, expense, AR, or AP. Fees, FX differences, and timing differences require separately modeled transactions and are outside this MMK-only contract.

## 6. Opening balances and cutover compatibility

- The company-wide Opening Balance/Cutover contract remains the governing policy.
- Cash Drawer opening floats and Bank opening positions must originate from the same approved company snapshot and be tied to the corresponding GL control balance.
- `3000` remains Opening Stock only; it must never be used as a generic Cash/Bank contra.
- Non-zero Bank opening values remain blocked until the company-wide Opening Batch policy, approved COA mapping, evidence, and no-double-counting tests are complete.
- Cash Drawer opening float must not be implemented as a fake Bank Account or by directly inserting a Bank Account balance.
- Opening journals, source subledger rows, batch ID, and audit evidence must be linked and immutable after posting.
- Existing per-product Opening Stock posting must not be duplicated by a future company-wide batch.

## 7. Security and integrity requirements

1. Enforce tenant isolation in every RPC, RLS policy, foreign key, source join, and runtime fixture.
2. Derive company and actor from trusted authentication context; never trust client-supplied tenant identity.
3. Use fixed `search_path`, schema-qualified object references, narrow EXECUTE grants, and revoke unnecessary PUBLIC/anon/service-role access.
4. Require feature permission and role/custody assignment for each operation; enforce maker/checker separation for drawer close approval and sensitive adjustments.
5. Deny direct authenticated INSERT/UPDATE/DELETE against posted movement, balance, journal, and close records.
6. Enforce finite numeric values, non-negative amounts where applicable, currency precision, overflow bounds, and explicit direction semantics.
7. Use company-scoped idempotency keys, canonical payload hashes, unique constraints, row/advisory locks, and safe concurrent replay behavior.
8. Validate source existence, ownership, active status, settlement ceiling, available balance, and open accounting period inside the same transaction.
9. Prevent double settlement, overpayment, negative custody balances unless a separately approved overdraft/cash-short policy permits them, and cross-drawer/cross-bank movement.
10. Posted movements, journal lineage, evidence hashes, and close records are immutable. Corrections require exact linked reversal/replacement.
11. No historical source attribution, balance repair, or backfill without a separately approved evidence-based migration plan.
12. Production database, migration, Storage, Edge Function, and deployment changes require separate explicit authorization.

## 8. Required PostgreSQL 17 synthetic runtime coverage

All write tests must run only against an isolated synthetic PostgreSQL 17 database. The minimum fixture matrix is:

- tenant A and tenant B: cross-company Cash Drawer/Bank Account/source/journal references denied;
- Cash receipt changes only the selected drawer and GL 1001, never a Bank Account;
- Bank receipt changes only the selected Bank Account and GL 1001, never a Cash Drawer;
- missing, inactive, archived, wrong-company, or wrong-location/custodian custody assignment rejected;
- same idempotency key and same payload replays one movement; changed payload rejected;
- concurrent duplicate requests create exactly one movement and one journal group;
- partial and full AR/AP/Expense/Shipment Cost settlement; overpayment and double-spend rejected;
- Purchase prepayment Cash and Bank source paths, partial prepayment, retry, changed payload, and edit-after-payment denial;
- Sales Return Cash refund uses Cash Drawer; Bank refund uses Bank Account; no cross-attribution;
- Shipment delivered-but-unpaid creates no Cash settlement; explicit Cash/Bank settlement records the selected custody source;
- POS Cash and Bank tender posting and reversal preserve exact attribution; Split remains paid tender plus Credit;
- GRN-related prepayment records source attribution without inferring legacy NULL values;
- Cash Drawer open, receipt, disbursement, custody transfer, close, counted-cash variance, review, and immutable close;
- Cash-to-Bank and Bank-to-Cash paired transfer atomicity, equal legs, and no income/expense effect;
- accounting-period lock, permission denial, finite precision, overflow, inactive COA mapping, rollback, reversal, and replacement behavior;
- Bank reconciliation >1,000 movements, Cash Drawer close reconciliation, and independent/combined GL 1001 tie-outs;
- opening batch integration with no double counting and no use of COA 3000 for Cash/Bank.

## 9. Implementation gates and unresolved policy approvals

This contract does not authorize implementation. Before schema work, Accounting must approve:

1. Cash Drawer ownership and cardinality: per register, per location, per custodian, or a controlled combination.
2. Whether multiple concurrent custodians can operate one drawer and how custody handover is recorded.
3. Company-specific GL 1001 component mapping and whether a distinct Cash/Bank GL split is ultimately required.
4. Recognition account and payable ownership for delivered logistics charges; whether existing Shipment Cost AP can safely own them without mixing sources.
5. Purchase prepayment recognition and supplier-balance semantics, including partial payment and refund/reversal treatment.
6. Cash variance classification, approval thresholds, and journal mapping.
7. Cash/Bank transfer fees, bank statement timing, and reconciliation difference treatment.
8. The source evidence and cutover snapshot required to initialize each Cash Drawer and Bank Account.

After policy approval, the next implementation must be one additive, isolated PR with schema, RPC, UI, source migrations, and PostgreSQL 17 runtime fixtures reviewed together. Do not revoke or alter existing live paths in a separate prerequisite PR if that would leave UI and database contracts incompatible. The Cash/Bank cutover must be atomic and backward-compatible for existing users, while legacy unknown-source records remain review-only.

## 10. Explicit exclusions

- No Production data writes, historical repair, backfill, migration deployment, Storage/Edge Function change, or Vercel deployment.
- No multi-currency Cash/Bank settlement or FX conversion.
- No automatic classification of historical Cash/Bank movements.
- No use of COA 3000 as Cash/Bank contra.
- No assumption that shipment delivery means payment.
- No merging Purchase AP and Shipment Cost AP populations.
- No implementation of a new GL split until the accounting mapping is approved.
