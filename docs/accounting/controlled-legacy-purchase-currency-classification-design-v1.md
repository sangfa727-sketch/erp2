# Controlled Legacy Purchase Currency Classification — Design Contract v1

## Status

Design baseline only. This document does not authorize a Production migration, Production data update, historical backfill, or bulk classification.

The implementation depends on `20261220235900_purchase_currency_foundation.sql` being merged and applied first. That migration is currently absent from Production and must remain unapplied until its own fresh preflight and explicit approval.

## Problem

The Purchase Currency Foundation intentionally leaves historical `purchases.purchase_currency_code` values NULL. GRN, AP settlement, and Purchase shipment-cost workflows fail closed while a Purchase remains unclassified. The existing `rpc_save_purchase_draft_currency_v1` is a commercial draft-save RPC; it does not collect classification reason/source evidence and must not be reused as the historical classification authority.

## Scope

Provide a dedicated, single-Purchase classification workflow for legacy Purchase rows. Classification records the verified transaction currency without changing supplier, lines, quantities, prices, paid amounts, prepayments, receipt state, transport charges, stock, supplier balances, cash/bank balances, or ledger entries.

No bulk action, auto-MMK default, inferred currency, or silent backfill is permitted.

## Eligibility gate — all conditions required

A row is eligible for this normal classification workflow only when all checks pass inside one database transaction after locking the Purchase row:

- The row belongs to `current_company_id()`.
- The caller is authenticated and has the explicitly approved classification permission (separate from ordinary Purchase editing if the permission model supports it).
- `purchase_currency_code IS NULL`.
- `is_received IS FALSE`.
- `coalesce(amount_paid, 0) = 0` and `coalesce(prepaid_amount, 0) = 0`.
- No GRN exists for the same Purchase and company.
- No AP payment exists for the same Purchase and company.
- No Purchase shipment-cost row exists for the same Purchase and company.
- No ledger row references the Purchase through `ref_id`, or its current `ledger_entry_group_id`.
- The chosen currency exists in `currency_master` and is active.
- For non-MMK currency, the company has a configured functional currency.
- For non-MMK currency, legacy scalar `transport_fee` is zero; foreign-currency transport recognition is not supported by the current workflow.

Any failed gate returns a stable actionable error and leaves every business row unchanged.

## Excluded / reconciliation-only rows

Rows with any receipt, payment/prepayment, AP payment, shipment cost, ledger reference, non-zero transport fee when classifying to foreign currency, or other historical accounting activity must not be classified through this workflow. They remain blocked and enter a separately designed Finance reconciliation process. Do not weaken the Foundation trigger or bypass its immutability checks to make them eligible.

## RPC contract

Implement a dedicated RPC only after confirming the repository's current permission and idempotency helper semantics. Prefer SECURITY INVOKER. Use SECURITY DEFINER only if a documented privilege/RLS requirement makes it necessary; in that case place the privileged implementation in a non-exposed schema, explicitly require a non-null auth.uid(), derive the active Profile and company from trusted server-side context, enforce the permission check inside the function, pin search_path, and prove that the definer owner cannot widen tenant access. If the browser must invoke this through PostgREST, expose only a narrowly scoped SECURITY INVOKER wrapper in an exposed schema; the wrapper must delegate to the non-exposed implementation without accepting actor/company identity from the client, and its schema/function grants must be tested. Do not make the privileged implementation directly PostgREST-exposed. The RPC must:

1. Derive company and actor from authenticated context; never accept company or actor IDs from the client.
2. Require a non-null request UUID, active currency code, non-empty reason (1–500 trimmed characters), and source-evidence reference/description (bounded length; no secrets or bank-account numbers).
3. Claim a company-scoped idempotency key using the existing idempotency mechanism; same key + same request must not create a second classification event.
4. Lock the target Purchase `FOR UPDATE`, then evaluate every eligibility gate from current database state.
5. Update only `purchase_currency_code`; do not call the normal draft-save RPC and do not rewrite commercial fields.
6. Insert `purchase_currency_classified` into `audit_events` in the same transaction, including actor profile, request ID, Purchase ID/PO number, previous NULL currency, selected currency, reason, source evidence, and classification path.
7. Return the Purchase ID, PO number, currency code, and idempotent result.
8. Keep all failures atomic: failed audit insert or any later validation must roll back the currency update.
9. Revoke execution from PUBLIC, anon, and service_role; grant only to authenticated users who pass the RPC's internal permission checks. If SECURITY DEFINER is justified, keep the function outside exposed schemas and explicitly test that unauthenticated callers, cross-company IDs, and unauthorized authenticated roles are denied.

The exact permission name and idempotency helper behavior must be verified against source and isolated runtime tests before implementation. Do not guess either contract.

## UI contract

- Show a clear "Legacy Currency Unclassified" status for NULL currency.
- Show a per-row "Classify Currency" action only to authorized users.
- Require currency, reason, and source evidence before submit.
- Show a warning that classification records the original transaction currency; it does not convert amounts or authorize GRN/AP/Shipment workflows for unsupported foreign currency.
- Submit one Purchase at a time with a fresh request UUID and duplicate-submit protection.
- Preserve entered reason/evidence on failure; refresh the row only after confirmed success.
- Display reconciliation-only rows as blocked with a safe explanation; never offer a bypass action.
- Do not imply that classifying currency resolves historical ledger or supplier-balance discrepancies.

## Required tests

Run against an isolated disposable database fixture after both migrations are present:

- Eligible unreceived, unpaid, no-activity legacy Purchase can be classified once.
- MMK and supported foreign currency paths; foreign currency requires functional currency.
- Missing/invalid/inactive currency, blank/oversized reason, missing evidence, and missing request ID are rejected.
- Cross-company Purchase ID is denied without leaking row existence.
- Unauthorized role is denied; anon and service_role cannot execute the RPC, and SECURITY DEFINER (if justified) cannot bypass tenant or actor checks.
- Received, GRN-linked, AP-paid, prepayment-positive, shipment-cost-linked, ledger-ref-linked, and foreign/non-zero-transport-fee rows are rejected.
- Concurrent duplicate submissions serialize and produce one classification/audit event.
- Same idempotency key with a different payload is rejected.
- Audit failure rolls back the Purchase currency update.
- Direct table update remains blocked by existing Foundation guards and cannot bypass the RPC.
- Existing Purchase values (supplier, lines, quantities, totals, paid/prepaid amounts, receipt flags, transport fee, stock, balances, ledger) are byte-for-byte unchanged except the currency field.
- Tenant isolation, permission denial, idempotency, rollback atomicity, and stable error mapping are tested end-to-end.

## Delivery gates

1. Foundation migration PR merged and its Production migration separately preflighted and explicitly approved before Production APPLY.
2. Classification migration + RPC + UI + isolated runtime tests implemented in a separate PR.
3. CI Green on exact PR head; complete diff/security audit; explicit user merge approval.
4. After merge, read-only Production preflight for the Classification migration; never auto-apply.
5. Before Production classification, pilot one explicitly evidenced Purchase at a time, with separate confirmation for each record.

## Current Production posture

Production currently has 21 historical Purchase rows and no `purchase_currency_code` column because the Foundation migration is not applied. Do not run this workflow or mutate Production data until all delivery gates above pass.
