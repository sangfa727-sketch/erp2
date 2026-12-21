# Cash–Bank Approved Policy Baseline v1

Status: **User-approved policy baseline; detailed accounting sub-decisions remain gated.**
Approval recorded: 2026-12-21, based on the user's explicit approval of the proposed defaults in the Cash–Bank Policy Decision Proposal v1.
Base: PR #164 merge commit `507d2f464749483b9a71b55b977d94915da852b9`.

This document records the approved operating principles for subsequent design and isolated runtime-test planning. It does not authorize Production changes, migration deployment, or live accounting posting changes.

## 1. Approved policy decisions

1. **Cash Drawer cardinality:** one physical Cash Drawer per Location + Register. A Drawer is not a Staff account and must never be represented as a fake Bank Account.
2. **Custody:** one accountable primary custodian per open Drawer shift. Custody is time-bounded; handover requires outgoing and incoming acknowledgement and a counted amount, timestamp, variance, and audit evidence.
3. **Cash and Bank subledgers:** maintain separate Cash Drawer and Bank Account subledgers. Cash movements must not mutate Bank balances; Bank movements must not mutate Drawer balances.
4. **GL mapping:** retain shared GL `1001` provisionally for the initial design. Cash and Bank subledgers must each reconcile independently to their approved component balances and together tie to GL 1001. If the existing mapping cannot support provable independent tie-outs, block posting until an Accounting-approved company-specific mapping or GL split is designed. Do not infer mappings from bank-account type metadata.
5. **Shipment delivery:** Delivered is a logistics milestone, not evidence of payment. Delivery must not automatically create a Cash-paid settlement. Cost recognition and actual settlement are separate events.
6. **Purchase prepayment:** each prepayment is a separate source-bound settlement event with an explicit actual Cash Drawer or Bank Account, amount, date, reference, and immutable journal lineage. Editing or saving a Purchase must not silently settle it.
7. **Sales Return refunds:** Cash refund must post to a Cash Drawer; Bank refund must post to a Bank Account. UI label, custody source, ledger movement, and balance mutation must agree.
8. **Cash variance:** shortage/overage is recorded and reviewed first. No automatic balance adjustment, balancing plug, or silent write-off.
9. **Cash-to-Bank transfers:** use one Transfer ID and paired, atomic Cash/Bank legs. A transfer is not revenue or expense.
10. **Opening balances:** use the approved ERP2 Cutover Date snapshot and company Opening Batch approach. Do not create fake Bank Accounts for cash float, infer historical sources, or double-count opening journals as ordinary movements.
11. **Currency:** Cash/Bank settlement remains MMK-only until currency-aware subledgers, FX provenance, precision, and reconciliation are separately designed and approved.
12. **Integrity and security:** enforce tenant-scoped references, server-derived company/actor, permission and custody checks in RPCs, narrow grants, period guards, idempotency with payload hashes, locking, settlement ceilings, available-balance checks, immutable postings, reversals/replacements, and isolated PostgreSQL 17 runtime verification.

## 2. Detailed policy gates still unresolved

The user's approval confirms the defaults above. It does not supply missing company-specific accounting parameters. These remain explicit blockers where relevant:

- Supervisor takeover / emergency dual-custody permissions, evidence and approval thresholds.
- Shipment-cost recognition account, payable owner, and whether the existing Shipment Cost AP lifecycle is the approved source of record. Avoid duplicate Purchase landed-cost capitalization.
- Purchase prepayment supplier-balance recognition, refund/reversal treatment, and exact ceiling calculation across draft, confirmed, and received states.
- Cash variance materiality thresholds, allowed reasons, journal accounts, and approval roles.
- Whether transfers need an in-transit state and how bank-statement timing differences are reconciled.
- Exact source evidence, snapshot format, and reviewer requirements for each opening Cash Drawer and Bank Account position.

No default GL mapping, payable ownership, threshold, or approval role may be invented to fill these gaps. Affected posting paths must remain blocked or review-only until the relevant decision is approved.

## 3. Required next engineering sequence

1. Audit current Main source paths against this approved baseline; identify every affected UI, RPC, table, trigger, migration, journal mapping, and legacy behavior.
2. Produce a source-to-accounting event matrix separating recognition, settlement, custody movement, and GL posting.
3. Design the additive Cash Drawer / Bank movement model and backward-compatible cutover.
4. Specify isolated PostgreSQL 17 fixtures and adversarial tests before implementation.
5. Implement in one reviewed PR per coherent atomic cutover, including database, RPC, UI, source migrations, and runtime tests where splitting them would create an incompatible intermediate state.
6. Require exact-head CI Green, full diff/security/accounting audit, review/comment audit, and explicit user merge approval before merging.

## 4. Explicit exclusions

- No Production DB writes or business-data mutations.
- No Production migration deployment, schema changes, Storage/Edge Function changes, or Vercel deployment.
- No historical balance repair, inferred source classification, or bulk backfill.
- No multi-currency Cash/Bank settlement.
- No automatic accounting adjustments or balancing plugs.
- No implementation of unresolved accounting parameters by assumption.
- This approval is not merge approval for any future PR.
