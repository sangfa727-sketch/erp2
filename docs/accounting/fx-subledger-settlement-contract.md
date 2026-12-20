# Currency-Aware Supplier and Cash/Bank Subledgers — Settlement Contract

Status: Proposed accounting and implementation contract; no runtime behavior is enabled by this document.
Baseline: `main` at `33d741f984e0d0bc98bc3b59be7fea659633bc57`.
Scope: Manual AP settlement and currency-aware supplier/cash-bank accounting. No AI, Production migration, business-data write, Storage change, or deployment is authorized.

## 1. Purpose and release boundary

Foreign-currency Shipment Cost AP recognition is now implemented. It preserves the original payable currency and amount, records the functional-currency carrying amount and immutable FX provenance, and deliberately blocks non-MMK settlement.

The remaining blockers are not just a payment-form limitation. Existing supplier and bank balances are scalar amounts without a currency dimension, and the legacy Cash/Bank journal mapping uses a fixed account code. Enabling settlement before replacing those assumptions could mix currencies, corrupt balances, or post an unbalanced functional-currency journal.

This contract defines the required currency-aware subledger boundary. It does not enable settlement.

## 2. Currency model

- Every company has one configured, active functional currency. The value is company-scoped and immutable for posted accounting history; changing it requires a separately reviewed migration and must not reinterpret historical amounts.
- Every supplier payable has an original transaction currency and source amount. Every bank/cash account has one denomination currency. The settlement currency is the denomination currency of the selected cash/bank account.
- Transaction, functional, and settlement currencies are separate dimensions. They may be equal or different; equality must never be assumed.
- Currency metadata defines ISO code, minor-unit precision, active status, and supported operations. Unsupported or inactive currencies fail closed.
- Do not aggregate balances across currencies. Every supplier, bank, cash, and reconciliation read model must group by currency and expose the functional-currency equivalent separately where relevant.
- No implicit triangulation or hidden conversion is allowed. A cross-currency payment requires explicit, independently approved snapshots for every conversion leg and must preserve the actual settlement currency.

## 3. Supplier AP subledger

Introduce an append-only, company- and supplier-scoped AP subledger derived from immutable source obligations and settlement allocations.

Each obligation must retain:
- Source type and source record identity.
- Supplier identity and company identity.
- Original currency code and original amount.
- Functional currency code and initial functional carrying amount.
- Exact recognition FX rate ID and immutable conversion snapshot ID, where conversion is required.
- Recognition date, accounting period, and source journal group.
- Created-by identity and immutable event/audit linkage.

Each settlement allocation must retain:
- Payable/obligation identity and supplier identity.
- Original payable currency, settled source amount, and remaining source amount.
- Functional carrying amount relieved and remaining carrying amount.
- Settlement currency and cash/bank account identity.
- Exact settlement-date FX snapshot(s), rate IDs, and conversion path.
- Functional cash/bank outflow, realized FX gain/loss amount, payment date, journal group, and idempotency identity.

Invariants:
- Outstanding is calculated per obligation and currency from immutable recognition less verified settlement allocations and reversals; never trust a client-supplied balance.
- A supplier may owe USD, THB, CNY, and MMK simultaneously. These balances remain separate.
- Existing `contacts.current_balance` is legacy compatibility only. Do not write foreign or mixed-currency values into it. Existing MMK behavior must remain unchanged until an independently reviewed cutover plan exists.
- Credits, returns, debit notes, reversals, and corrections must be explicit source-linked immutable entries. Never auto-repair supplier balances.
- Missing, duplicated, ambiguous, or mismatched source/journal links block settlement and surface an integrity review status.

## 4. Currency-aware Cash/Bank subledger

A bank/cash account must have an explicit denomination currency, company ownership, active status, and a validated functional-currency ledger mapping. A bank account's denomination cannot be inferred from its name, bank, or current balance.

The design must provide:
- Company-scoped account currency and functional currency references.
- Append-only account transactions with source, currency amount, functional amount, exact FX snapshot provenance, date, journal group, and idempotency identity.
- Currency-specific running balances derived from immutable transactions; no mixed-currency scalar.
- Functional-currency ledger mapping that is company-owned, active, account-type validated, and not hard-coded to universal COA codes.
- Opening balances supported by explicit currency, functional carrying amount, source evidence, approval, and balanced opening journal.
- Bank reconciliation and statement matching scoped to the bank account's denomination currency, with functional values separately visible.
- Account transfers represented as two linked account-side movements. If currencies differ, require explicit conversion snapshots and balanced functional-currency accounting; do not model a transfer as a single currency-neutral amount.

Legacy `bank_accounts.current_balance` must not be reinterpreted or overwritten as a foreign-currency balance. Preserve existing MMK behavior. Any migration/backfill must classify legacy rows from authoritative evidence; unknown currency is not guessed and must be quarantined for review.

## 5. Settlement and realized FX posting

A settlement request must bind the payable, supplier, source currency and amount, settlement currency and amount, bank/cash account, payment date, exact FX snapshot IDs, conversion path, and idempotency key. The server derives tenant identity from the authenticated profile.

For settlement:
1. Verify payable recognition and all linked journal rows are intact and balanced.
2. Calculate source-currency outstanding from immutable entries; reject overpayment and currency mismatch.
3. Calculate functional carrying amount relieved. Partial settlement uses deterministic PostgreSQL numeric proportional allocation and functional minor-unit rounding; final settlement consumes the exact remaining carrying value, including rounding residual.
4. Calculate functional cash/bank outflow from explicit approved settlement snapshot(s). No implicit rate lookup, fallback, override, or triangulation.
5. Compare the functional outflow with the carrying amount relieved. Post realized FX loss or gain to explicit company-purpose mappings when the values differ.
6. Post a balanced functional-currency journal: debit AP for carrying value relieved; credit Cash/Bank for functional outflow; post the difference to realized FX loss/gain with correct debit/credit direction.
7. Atomically append supplier allocation, cash/bank transaction, FX realization, event records, and journal linkage.

For a same-currency foreign payable paid from a bank account denominated in that same currency, the settlement still requires an approved settlement-date snapshot to determine functional cash/bank value. For a cross-currency settlement (for example, USD payable paid from a THB account), preserve the USD obligation, THB cash movement, and all approved conversion legs; do not collapse them into one pair or one scalar.

## 6. FX policy and approvals

- FX rate selection is explicit and company-scoped. The exact approved rate and immutable snapshot are bound to the transaction.
- Effective date must be on or before the accounting/payment date and freshness must follow the approved company policy; the current three-calendar-day policy remains the default until separately reviewed.
- Snapshot records preserve source, approver, approval timestamp, currency pair, rate, effective date, and source evidence reference.
- Rate changes never mutate historical snapshots or posted journals.
- Realized FX Gain and Realized FX Loss use explicit company-level account-purpose mappings with validated Income and Expense account types. No universal hard-coded account codes.
- Money changing / currency dealing is outside this accounting contract. Recording a commercial payable and its approved accounting conversion does not authorize or implement a money-exchange service.

## 7. Security, concurrency, and immutability

- Tenant identity comes only from the authenticated profile; never trust caller-supplied company or supplier IDs.
- Enforce finance permissions, active membership, and open accounting period inside every posting RPC.
- Use SECURITY DEFINER only where necessary, with fixed search_path, explicit authenticated grants, and PUBLIC/anon/service-role revocation as appropriate.
- RLS must enforce company isolation for obligations, allocations, bank accounts, account transactions, snapshots, and events.
- Posted subledger entries, FX snapshots, settlement allocations, cash/bank transactions, events, and journal rows are immutable. Corrections use explicit reversal and replacement.
- Idempotency keys are unique in company scope and bind a canonical hash of every economically material request field. Changed-payload replay is rejected.
- Use row locks or equivalent concurrency control on payable outstanding and bank account balance derivation. Concurrent settlements cannot overpay a payable or double-spend an account balance.
- Reject zero, negative, NaN, Infinity, overflow, unsupported currency, invalid minor-unit precision, stale/future rate, wrong-company mapping, inactive account, and insufficient available balance before any write.
- No automatic balance repair, journal repair, or historical data rewriting.

## 8. Read models and UI

- Supplier AP views group source outstanding by supplier and currency, with functional carrying values displayed separately.
- Cash/Bank views show account denomination currency, transaction-currency balance, and functional carrying value as separate labeled values.
- Settlement UI must clearly show payable currency, outstanding amount, bank account currency, settlement amount, rate/snapshot provenance, functional cash outflow, carrying value relieved, and realized FX gain/loss preview.
- Cross-currency settlement requires explicit conversion legs and user-visible review; no hidden automatic selection.
- Integrity failures, missing snapshots, missing mappings, ambiguous sources, or journal mismatches disable settlement and provide a review reason.
- Existing MMK purchase AP, supplier payments, Cash/Bank, and shipment-cost settlement flows must remain unchanged.

## 9. PostgreSQL 17 runtime acceptance matrix

Run only in an isolated synthetic PostgreSQL 17 database.

### Currency and migration
- MMK legacy accounts retain exact existing balances and posting behavior.
- USD, THB, and CNY accounts remain independently denominated.
- Unknown legacy account currency is quarantined; no guessed backfill.
- Wrong-company, inactive, unsupported, or changed account currency is rejected.
- Functional currency changes cannot reinterpret posted history.

### Supplier subledger
- Multiple currencies per supplier; same currency across multiple obligations.
- Partial settlement, exact final remainder, returns/credits, reversal and replacement.
- Source/ledger mismatch, missing journal, duplicate source, and unallocated payment block settlement.
- Concurrent settlement cannot overpay or duplicate allocation.
- Legacy scalar supplier balance remains MMK-only and unchanged for foreign obligations.

### Cash/Bank subledger
- Currency-specific opening balances and transactions.
- Insufficient balance, inactive/deleted account, wrong company, and account currency mismatch.
- Concurrent disbursements cannot overdraw or double-spend.
- Transfers within same currency and cross-currency with explicit snapshots.
- Bank reconciliation never nets different currencies.

### FX and settlement
- Same-currency foreign settlement and cross-currency settlement.
- USD payable paid from USD, MMK, or THB account with explicit conversion path.
- Partial carrying-value allocation, deterministic rounding, exact final residual.
- Positive, negative, and zero realized FX difference.
- Missing, pending, rejected, future-dated, stale, wrong-pair, or wrong-company snapshot.
- Missing/wrong-type FX gain/loss mapping blocks posting.
- Balanced functional journal, source and bank subledger linkage, idempotency replay, changed-payload replay, rollback, period lock, and tenant isolation.

## 10. Phased implementation and release gates

Recommended order:
1. Implement currency-aware supplier AP obligation and allocation read model without enabling foreign settlement.
2. Implement currency-aware Cash/Bank account and transaction subledger, including a safe legacy-MMK compatibility boundary.
3. Implement same-currency foreign settlement and realized FX posting.
4. Implement cross-currency settlement with explicit multi-leg snapshots.
5. Independently audit reconciliation, permissions, RLS, concurrency, and UI before enabling each phase.

Each phase requires its own migration preflight, exact grants/RLS, immutable triggers, isolated PostgreSQL 17 runtime tests, exact-head CI Green, and full diff/security/accounting audit. Do not combine phases into one risky release.

Production migration, Production business-data writes, Storage changes, and Vercel deployment require separate explicit authorization. A documentation merge does not authorize runtime changes. Merge requires separate user approval.
