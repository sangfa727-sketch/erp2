# PO-000012 Historical Ledger Reconciliation — Design Contract v1

## Status and safety boundary

Design-only proposal for a historical reconciliation case. This document does not authorize a Production migration, annotation write, ledger update/delete, reversal posting, backfill, or accounting adjustment.

The historical Ledger is append-only. Existing Ledger UPDATE/DELETE guards must remain enabled. No trigger disabling, privileged bypass, direct SQL repair, or metadata backfill is permitted.

This case must remain unresolved at source-group linkage level unless authoritative evidence identifies the intended original posting and the two historical reversal groups. Do not infer the target group from timestamps, matching amounts, descriptions, row order, or expected accounting outcome alone.

## Case facts currently established

Purchase: `PO-000012`  
Purchase ID / Ledger ref_id: `3b3e8fa0-902c-42ed-97e8-57feb556977c`  
Company ID: `38e7b287-fd4e-4354-a1d1-9efae0b09eb9`

The Production read-only inspection found these seven Ledger rows across four groups:

| Historical group | Debit | Credit | Observed rows |
|---|---:|---:|---|
| Original Receive `30db8bf6-b1bf-4b31-ac40-60015b76bbdf` | 300,000 | 300,000 | Inventory Dr / A/P Cr |
| Additional Inventory Inbound `44cd10f9-e454-4ed0-ab44-e2b3bec99418` | 300,000 | 300,000 | Inventory Dr / A/P Cr plus zero-value Cash Payment row |
| Reversal A `3dd497a5-27bd-410d-ab11-e91ae3a89774` | 0 | 300,000 | Inventory Cr only |
| Reversal B `f31f37ac-6169-408c-9d7b-92121f2b9ed3` | 300,000 | 0 | A/P Dr only |

Both reversal rows carry the description:
`REVERSAL: Receive PO-000012 from ထူး (cleanup duplicate from rpc_receive_purchase pre-fix)`

All seven rows currently have NULL `reversal_of_entry_group_id` and NULL `reversal_reason`. Reversal A and B together reverse one 300,000 posting in aggregate, but each group is individually unbalanced and neither identifies which original group it reverses. The combined arithmetic does not establish the intended source-group linkage or prove full ledger integrity.

Current known arithmetic:
- The two original groups are individually balanced.
- Reversal A + Reversal B together net to a 300,000 debit/credit reversal.
- The aggregate effect appears to leave one 300,000 posting, but that is not sufficient evidence to assign either reversal to either original group.
- This finding is a historical reversal-group integrity and traceability exception. It is not proof of a company-wide ledger imbalance, missing money, or a confirmed loss.

## Objectives

Create a separately governed, immutable historical reconciliation annotation that records the investigation outcome without changing accounting source records.

The annotation must distinguish these independent conclusions:

1. **Accounting net effect reconciled** — arithmetic and supporting evidence explain the net effect to the required review standard.
2. **Source-group linkage verified** — authoritative evidence establishes the exact original group and exact reversal group relationship.
3. **Unresolved** — evidence is insufficient, conflicting, or not independently reviewed.

A case may have its accounting net effect marked reconciled while source-group linkage remains unresolved. Never collapse these into one PASS status.

## Non-goals

- Do not update/delete/insert into the historical `ledger` table for this annotation.
- Do not populate historical `reversal_of_entry_group_id` or `reversal_reason` fields.
- Do not create a new journal entry or reversal merely to make historical groups individually balance.
- Do not re-run Purchase receive, GRN, stock, supplier balance, or payment workflows.
- Do not change Purchase amounts, receipt flags, quantities, stock, supplier balance, or cash/bank balances.
- Do not automatically choose a reversal target based on equal amounts, nearby timestamps, matching descriptions, or presumed duplicate cleanup.
- Do not represent the annotation as an accounting posting or as a correction of the original books.

## Proposed immutable annotation record

Implementation may use a dedicated company-scoped table and controlled RPC, or an equivalent append-only mechanism, after schema and permission review. The design must support at least:

- Stable annotation ID and company ID.
- Case key / idempotency key unique within the company.
- Source Purchase ID and human-readable PO number as references, not copied authority.
- Explicit list of source Ledger entry IDs and group IDs reviewed.
- Evidence references with type, source, captured timestamp, content hash where applicable, and bounded description. Do not store passwords, tokens, full bank-account numbers, or unnecessary personal data.
- Reconciliation conclusion for accounting net effect: `reconciled`, `not_reconciled`, or `unresolved`.
- Separate source-group linkage conclusion: `verified` or `unresolved`.
- Rationale, limitations, and exact evidence supporting each conclusion.
- Preparer actor and timestamp; reviewer actor and timestamp; approval outcome.
- Actor attribution must come from authenticated server context. If historical actor evidence is absent, display exactly `Actor not captured`; never infer or label it `System`.
- Schema/design version and creation timestamp.
- Supersedes / correction reference for later review amendments; never overwrite the original annotation.

The annotation must be immutable after creation. Corrections must create a new append-only annotation that references the prior record and explains the change. Enforce company-scoped idempotency and prevent duplicate active case records for the same source incident.

## Authorization and database security contract

- Derive company and actor from trusted authenticated context; do not accept client-supplied company or reviewer identity.
- Require an explicit Finance/Audit reconciliation permission, distinct from ordinary Purchase editing.
- Require a separate reviewer approval capability for a conclusion that is marked reconciled or linkage verified; where separation of duties is configured, preparer cannot approve their own annotation.
- Use a SECURITY DEFINER RPC only if needed; pin `search_path`, validate all referenced rows belong to the resolved company, and keep function ownership/grants minimal.
- Revoke direct table INSERT/UPDATE/DELETE from PUBLIC, anon, authenticated, and service_role as appropriate to the chosen design. Grant only controlled RPC execution to authenticated users; perform authorization inside the RPC.
- Enable RLS and ensure cross-company reads and writes are denied. Do not add permissive policies for convenience.
- Do not expose service-role credentials or allow a client to select arbitrary company, actor, source row, or approval state.
- The annotation must not be referenced as a Ledger entry, journal group, payment, stock movement, or balance source by existing accounting calculations.

## Evidence and review workflow

1. Load the Purchase and exact source Ledger rows read-only under the current company context.
2. Capture evidence references and immutable source identifiers; preserve the raw historical rows.
3. Record the arithmetic separately from the source-group linkage assessment.
4. A qualified preparer proposes a conclusion and documents limitations.
5. An authorized independent reviewer checks source evidence and approves or rejects each conclusion separately.
6. If evidence does not identify the exact reversal target, keep source-group linkage `unresolved`. Do not force a PASS.
7. Publish a read-only case view showing source rows, evidence references, preparer/reviewer attribution, conclusions, and history.
8. Any later evidence or correction creates a superseding annotation; never mutate the original annotation or Ledger.

For PO-000012, the initial design-state outcome is:
- Accounting net effect: `unresolved pending independent evidence review` (aggregate arithmetic is known, but full source accounting context has not been established).
- Source-group linkage: `unresolved`.
- No target mapping between Reversal A/B and either original group is approved.

## Read-only UI/report contract

- Show a clearly labeled historical reconciliation case, not a normal transaction or journal.
- Display original and reversal groups separately with debit/credit totals and imbalance.
- Display aggregate arithmetic as informational only, with an explicit warning that aggregate cancellation does not prove linkage.
- Display both conclusion dimensions independently.
- Show evidence provenance, timestamps, reviewer decision, and actor attribution.
- Show `Actor not captured` when no reliable actor record exists.
- No edit/delete controls for source Ledger rows; no direct correction or post-reversal button from this view.
- Restrict case visibility to authorized company Finance/Audit users and preserve tenant isolation.

## Required isolated runtime and security tests

Run only against a disposable isolated PostgreSQL fixture. Production must remain read-only.

- Cross-company reads/writes and guessed Purchase/Ledger IDs are denied without leaking row existence.
- Unauthorized users cannot create, read, or approve annotations.
- Client cannot spoof company ID, actor ID, preparer, reviewer, timestamps, conclusion, or approval.
- Annotation rows cannot be updated or deleted through authenticated, anon, or service_role API paths.
- Duplicate case key is idempotent; same key with different payload is rejected.
- Concurrent submissions create one case record and deterministic response.
- Superseding annotation preserves the original record and full history.
- Preparer cannot self-approve when separation of duties is required.
- Missing or conflicting evidence cannot produce `verified` linkage.
- Matching amount, timestamp proximity, description, or row order alone cannot produce a verified linkage.
- Annotation creation and review cause zero Ledger inserts/updates/deletes and zero changes to GL totals, Purchase, GRN, stock, supplier, AP, cash, or bank balances.
- Existing Ledger append-only triggers and reversal integrity guards remain enabled and effective.
- Read-only view displays unresolved state and `Actor not captured` correctly.
- Audit events for annotation creation/review are atomic, immutable, tenant-scoped, and do not misrepresent annotation as a financial posting.

## Delivery gates

1. Review this design against current Ledger append-only, reversal integrity, RLS, and audit conventions.
2. Implement schema/RPC/read-only UI in a separate, narrowly scoped implementation PR only after design review.
3. Add isolated PostgreSQL runtime tests for authorization, tenant isolation, immutability, idempotency, concurrency, evidence gates, and zero GL impact.
4. Require exact-head CI Green and a full diff/security/accounting audit.
5. Obtain explicit user merge approval before merge.
6. After merge, run a fresh read-only Production migration preflight. Apply no migration without a separate explicit approval for that exact migration.
7. Do not mark PO-000012 reconciled until a qualified independent reviewer approves evidence for the relevant conclusion.

## Explicit prohibitions

No Production data changes, no migration application, no Ledger repair, no reversal posting, no stock/payment replay, and no merge are authorized by this design document.
