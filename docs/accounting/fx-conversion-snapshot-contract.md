# FX Conversion and Immutable Snapshot Contract

Status: Proposed implementation contract
Scope: ERP2 / Stailla accounting
Baseline: Multi-Currency FX Foundation merged at `374bf83af0790d03c801846554060dfecd985670`

## 1. Purpose

Define a safe, auditable conversion contract before any shipment-cost, AP, AR, settlement, or ledger workflow is allowed to post foreign-currency amounts. This document does not enable posting and does not authorize a Production migration or deployment.

## 2. Rate convention

A stored FX rate means:

> 1 unit of source currency = rate units of the company's functional currency.

Conversion is:

`functional_amount = round(source_amount * approved_rate, functional_currency_minor_unit)`

The implementation must use PostgreSQL `numeric` arithmetic only. Binary floating-point arithmetic is prohibited for accounting conversion.

## 3. Rate selection and freshness

- A posting request must identify the exact approved `fx_rate_id`; it must not silently select an arbitrary rate.
- The rate must belong to the active company and match both source currency and the company's configured functional currency.
- `effective_date` must be on or before the transaction date.
- Maximum rate age is **3 calendar days**: transaction date minus rate effective date must be between 0 and 3 days inclusive.
- A rate older than 3 days is rejected. No automatic fallback and no stale-rate override are enabled in this first implementation.
- Same-currency conversion is 1:1 only after validating that the transaction currency equals the company's configured functional currency. It does not require an FX rate row.

## 4. Rounding and residuals

- Round using the functional currency's `currency_master.minor_unit`.
- PostgreSQL `round(numeric, scale)` is the deterministic rule (ties away from zero).
- Store original amount, currency, approved rate ID, rate value, rate date, functional amount, functional currency, rounding scale/rule, and snapshot timestamp.
- Do not distribute or silently discard allocation/settlement residuals. Any residual allocation policy must be explicitly specified by the downstream workflow and reconciled to the source amount.

## 5. Immutable provenance

A conversion snapshot must preserve:
- company and source identity;
- source amount and currency;
- functional amount and currency;
- exact approved `fx_rate_id`;
- copied rate value, effective date, source and reference;
- minor-unit scale and rounding rule;
- actor, creation timestamp, idempotency key and request hash.

The snapshot must be validated against the approved rate row at creation. The referenced rate must be immutable after approval. Snapshot rows and their audit events must be append-only; direct API writes are denied. A snapshot must never be silently recalculated after its creation.

## 6. Rate correction

Approved rate records remain immutable. A correction must not update or delete an approved rate. A separate superseding/reversal workflow must preserve the old rate, the replacement rate, the reason, the independent reviewer, and all affected posting references. Until that workflow exists, an already-approved rate for a currency/date cannot be overwritten.

## 7. Settlement boundary

Initial shipment payable settlement is same-currency-only. Cross-currency settlement remains blocked until the ERP has a tested realized FX gain/loss posting contract, settlement-currency snapshots, cash/bank currency validation, and source-level reconciliation.

## 8. Required validation and PostgreSQL 17 tests

The implementation must test:
- missing functional currency and unsupported/inactive currency;
- exact rate ID, wrong company, wrong source/functional pair;
- pending/rejected/unapproved rate;
- future-dated rate and rate older than 3 days;
- age boundary at 0 and 3 days;
- zero, negative, NaN, Infinity and excessive precision;
- MMK/LAK 2 decimals and JPY/VND/KRW 0 decimals;
- positive and negative half-unit rounding boundaries;
- same-currency 1:1 conversion;
- idempotent exact retry and changed-payload key reuse;
- immutable snapshot and approved-rate provenance;
- tenant isolation, permission checks, direct-write ACLs;
- transaction rollback and duplicate/concurrent request behavior.

Tests must run only in isolated PostgreSQL 17. Production business data must not be written for tests.

## 9. Explicit non-goals

This contract does not itself implement shipment-cost approval, payable recognition, settlement, ledger posting, GRN landed-cost allocation, AP/AR currency reconciliation, realized FX gain/loss, period-end revaluation, UI, or Production rollout.

## 10. Release gates

- Exact PR HEAD CI must be Green.
- Full migration, grants/RLS, tenant-isolation, accounting-invariant, idempotency, rollback and edge-case diff audit must pass.
- No Production migration, Production data write, or Vercel deployment is authorized by this document.
- Merge requires separate explicit user approval.
