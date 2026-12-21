# Cash–Bank Subledger Policy Decision Proposal v1

Status: **Proposal for Accounting approval — not an approved accounting policy.**
Base reviewed: GitHub `main` at `d5fa2bc0db11540970a08f7bff350b326fc6f93f`.
Scope: Design decisions required before Cash Drawer / Bank movement schema and RPC implementation.

This document is deliberately non-executable. It changes no schema, RPC, UI, migration, production data, or deployment. No proposal below authorizes Production activity.

## 1. Proposed operating model

### 1.1 Cash Drawer ownership

**Proposed default: one Cash Drawer per Location + Register.**

- A Drawer is a physical cash custody point, not a Staff account and not a Bank Account.
- A Location may own multiple registers and therefore multiple Drawers.
- A Drawer is reused across shifts; Staff identity is assigned through time-bounded custody sessions.
- Do not create one permanent Drawer per Staff member.
- Every Drawer must have a stable company-scoped ID, location, register code, active state, and effective date.

Rationale: register-level reconciliation remains stable when Staff or shift assignments change, while location/register identifiers provide operational traceability.

### 1.2 Custody and handover

**Proposed default: one accountable primary custodian per Drawer at a time.**

- A custody session records Drawer, custodian, shift start/end, opening counted cash, expected cash, and close count.
- Handover requires outgoing and incoming Staff acknowledgement, timestamp, counted amount, expected amount, variance, and evidence/reason where applicable.
- A new custodian cannot take control while the prior custody session remains open, except through a separately permissioned supervisor takeover with mandatory reason and audit event.
- Shared access by multiple Staff does not imply shared accountability. Record operators separately if the business needs operator attribution.
- Drawer close is immutable after approval; corrections use reversal/replacement or a controlled reopen event with maker/checker and full audit history.

**Approval still required:** whether supervisor takeover and emergency dual-custody are permitted, and the minimum evidence/approval threshold.

### 1.3 Cash and Bank separation

- Keep Cash Drawer and Bank Account as separate subledgers.
- Cash movements must never update a Bank Account balance.
- Bank movements must never update a Cash Drawer balance.
- Keep existing GL `1001` as the shared Cash/Bank control account for the first implementation stage, provided runtime tests prove independent Cash and Bank subledger tie-outs and a combined GL tie-out.
- Do not split GL `1001` or infer component mappings from Bank Account type metadata in this stage.
- If independent component tie-outs cannot be established with reliable source attribution, block posting implementation until Accounting approves company-specific mapping or a GL split.
- `3000` remains Opening Stock only and is not a Cash/Bank contra account.

### 1.4 Logistics cost versus payment

**Proposed default: Delivered is a logistics milestone, never proof of payment.**

- Shipment delivery must not auto-create a Cash-paid Expense.
- Record logistics cost incurred separately from Cash/Bank settlement.
- If a carrier is unpaid, keep the verified cost pending settlement / payable recognition under an approved source-to-GL mapping.
- If paid, require an explicit settlement action with actual Cash Drawer or Bank Account, amount, date, reference, and idempotency key.
- Purchase-linked freight before GRN must be capitalized exactly once into landed cost; the carrier payable/settlement path must not duplicate the inventory capitalization journal.
- Do not automatically repurpose Shipment Cost AP until its source ownership, GL mapping, and relationship to Purchase landed cost have been reconciled.

**Approval still required:** exact recognition account, payable owner, and whether Shipment Cost AP is the source of record for unpaid carrier costs.

### 1.5 Purchase prepayment

- Purchase commercial terms (Cash/Credit) are not a payment-source record.
- Each prepayment must be a distinct settlement event with actual Cash Drawer or Bank Account, amount, date, reference, source Purchase, and immutable journal lineage.
- Support partial payments; cumulative valid prepayments cannot exceed the permitted purchase commitment/payable amount.
- Drafting or editing a Purchase must not silently settle it.
- Existing historical prepayments with missing custody source remain unclassified; no inference or automatic migration.

**Approval still required:** supplier balance recognition at prepayment, refund treatment, and the exact ceiling calculation for draft/confirmed/received purchases.

### 1.6 Sales Return refunds

- Cash refund must select and post against a Cash Drawer.
- Bank refund must select and post against a Bank Account.
- The UI label, selected custody source, ledger movement, and balance mutation must agree.
- Credit/customer-balance refund remains a separate non-cash outcome.
- No Cash-labelled refund may update a Bank Account.

### 1.7 Cash shortage / overage

- Record expected cash, independently counted cash, variance, reason, preparer, reviewer, and evidence.
- Never rewrite Drawer balance or opening float to force the count to match.
- Variance remains a review item until approved.
- Any journal adjustment requires separately approved variance accounts, thresholds, permissions, maker/checker, period guard, and immutable posting.
- No automatic balancing plug or silent write-off.

**Approval still required:** variance materiality thresholds, permitted reasons, journal accounts, and approval roles.

### 1.8 Cash ↔ Bank transfer

- One immutable Transfer ID links exactly two custody legs.
- Cash-to-Bank: Cash Drawer outflow + Bank Account inflow.
- Bank-to-Cash: Bank Account outflow + Cash Drawer inflow.
- Both legs commit atomically, use the same MMK amount, and cannot be independently edited/deleted.
- A transfer is not revenue or expense. Bank fees and FX differences are separate transactions and outside this MMK-only stage.
- In-transit status may be needed where physical cash deposit/withdrawal and bank statement recognition occur at different times; do not force reconciliation by inventing a matching leg.

**Approval still required:** whether to support in-transit transfer states and how to reconcile deposit/withdrawal timing differences.

## 2. Opening balance and cutover

- Follow the existing Company Opening Balance Cutover Contract v1: ERP2 Cutover Date is the default; FY Start is allowed only after complete historical backfill and reconciliation.
- Cash Drawer opening float and Bank opening position must come from the same approved cutover snapshot and source evidence.
- Opening balances must tie to the company-wide Opening Batch and GL control without double counting.
- Non-zero Bank opening values remain blocked until the Opening Batch implementation and no-double-counting runtime tests are approved.
- Do not create fake Bank Accounts for cash floats.
- Do not infer historical Cash/Bank sources from NULL attribution.

## 3. Non-negotiable implementation controls

Any later implementation PR must include, in one backward-compatible cutover:

1. Company-scoped foreign keys and tenant isolation for Drawer, custody session, Bank Account, source, movement, journal, and transfer.
2. Server-derived company and actor; permission and active custody enforcement inside RPC.
3. Fixed search path, schema-qualified references, narrow EXECUTE grants, and no direct authenticated writes to posted movements or balances.
4. Company-scoped idempotency key plus canonical payload hash; concurrent replay tests.
5. Row/advisory locks, accounting-period checks, settlement ceilings, available balance checks, and atomic journal + subledger posting.
6. Immutable posted movements and close records; reversal/replacement lineage.
7. MMK-only validation, finite numeric checks, precision/overflow bounds.
8. No historical source inference, auto-repair, or balancing plug.
9. Isolated PostgreSQL 17 runtime coverage for tenant isolation, role/permission denial, duplicate/concurrent requests, source lineage, reversal, close/handover, transfer atomicity, Cash/Bank/GL tie-outs, and opening-batch compatibility.
10. UI and database contract switched atomically; no intermediate state where the UI still writes an old contract or the database revokes a path still in use.

## 4. Approval register

The following remain explicit Accounting approval gates before schema implementation:

| Gate | Proposed default | Approval needed |
|---|---|---|
| Drawer cardinality | Location + Register | Confirm |
| Custody | One accountable primary custodian per open shift; dual acknowledgement on handover | Confirm takeover / dual-custody rules |
| GL mapping | Keep shared GL 1001 initially; prove separate subledger tie-outs | Confirm or provide company-specific mapping |
| Shipment costs | Delivery does not settle; unpaid cost remains payable/pending; no auto Cash | Approve recognition account and payable owner |
| Purchase prepayment | Separate source-bound settlement event | Approve supplier balance/refund/ceiling semantics |
| Sales Return | Cash Drawer vs Bank Account must match refund method | Confirm |
| Cash variance | Count and review first; no automatic journal | Approve thresholds and accounts |
| Transfers | Atomic paired legs with one Transfer ID | Confirm in-transit/timing policy |
| Opening balances | Cutover snapshot + Opening Batch; no duplicate movement | Confirm evidence and tie-out requirements |

## 5. Explicit exclusions

- No Production database writes or queries that mutate data.
- No migration deployment, schema changes, Storage or Edge Function changes, or Vercel deployment.
- No historical balance repair, inferred source classification, or bulk backfill.
- No multi-currency Cash/Bank settlement or FX transfer.
- No PR merge without explicit user approval after exact-head CI Green and full diff/review audit.
- No implementation PR until the approval register is resolved.
