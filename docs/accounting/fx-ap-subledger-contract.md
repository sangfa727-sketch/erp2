# Foreign-Currency AP Subledger and Realized FX Contract

Status: Proposed accounting and implementation contract; no runtime behavior is enabled by this document.
Baseline: `main` at `21a4b0207aa29c6c78cc68d9a4269d00643207e5`.
Scope: Manual AP accounting only. No AI, Production migration, business-data write, Storage change, or deployment is authorized.

## 1. Purpose and current boundary

The FX foundation and immutable conversion snapshot engine exist. Shipment Cost AP currently supports Credit recognition and settlement only when the cost line has a verified same-currency snapshot. Foreign-currency recognition is deliberately rejected.

This contract defines the accounting boundary required before foreign-currency AP can be enabled. It is not permission to bypass the existing guards.

## 2. Recognition accounting

For a foreign-currency supplier obligation:

- Preserve the supplier invoice / cost amount and ISO currency as the legal subledger amount.
- Require the company's immutable functional currency setting and one exact, approved, company-owned FX rate ID matching the source and functional currencies.
- Require the approved rate effective date to be on or before the accounting transaction date and no more than three calendar days old. No implicit rate lookup, fallback, or override.
- Create an immutable source-bound conversion snapshot. The functional amount is calculated in PostgreSQL `numeric` only and rounded to the functional currency's configured minor unit.
- Post the recognition journal in functional currency: Dr the mapped expense/cost account and Cr the mapped AP control account for the snapshot's functional amount.
- Store both original currency amount and functional carrying amount on the payable source, with the exact snapshot ID and rate provenance. Never replace the source amount with the converted amount.
- The payable remains outstanding in its original transaction currency. AP read models must aggregate and display balances by currency; they must not add USD, MMK, EUR, etc. into one misleading scalar total.

### Supplier balance compatibility

The existing `contacts.current_balance` is a single numeric field and has no currency dimension. It must not be incremented with a foreign-currency amount or mixed with a functional-currency amount. Until a currency-aware supplier subledger is implemented, foreign-currency payables must be derived from immutable payable and settlement sources and shown separately by currency. Existing same-currency MMK behavior must remain unchanged.

## 3. Settlement and realized FX policy

A settlement must use an immutable settlement-date conversion snapshot and an explicit, independently reviewed rate. The settlement request must bind the payable ID, source currency, settlement currency, source amount, exact rate/snapshot ID, payment date, payment method, and bank account where applicable into its idempotency hash.

For a same-currency settlement of a foreign-currency payable:

1. Determine the source-currency amount being settled; it cannot exceed the verified source-currency outstanding.
2. Determine the functional carrying amount relieved. For partial settlement, allocate the remaining functional carrying amount proportionally to the remaining source amount using deterministic PostgreSQL numeric arithmetic and functional-currency minor-unit rounding. The final settlement consumes the exact remaining functional carrying amount, including any rounding residual.
3. Convert the settlement source amount to functional currency using the settlement-date snapshot.
4. Compare the functional cash/bank outflow with the AP carrying amount relieved:
   - If functional cash/bank outflow is greater, debit Realized FX Loss for the difference.
   - If functional cash/bank outflow is lower, credit Realized FX Gain for the difference.
   - If equal, no FX gain/loss line is created.
5. The journal must balance exactly in functional currency. It must debit AP for the carrying amount relieved and credit Cash/Bank for the settlement snapshot's functional amount, with the difference posted to the correct realized FX gain/loss account.
6. Preserve source-currency paid-to-date and outstanding amounts, functional carrying amount relieved and remaining, settlement snapshot provenance, and the complete balanced journal linkage.

### Critical current-schema blocker

The existing Cash/Bank ledger mapping uses account code `1001`, while the inspected `bank_accounts` model has a single `current_balance` amount and no currency dimension. That is not sufficient evidence that a bank account holds the payable's transaction currency or that its balance can safely be updated by a foreign-currency settlement.

Therefore **foreign-currency settlement must remain disabled** until a separate, reviewed change introduces currency-aware cash/bank account balances and functional-currency ledger mapping. Do not write a USD amount into an MMK bank balance, or a functional-currency amount into a foreign-currency balance.

## 4. Initial release scope and explicit blocks

The first implementation may enable foreign-currency AP recognition only after the subledger fields, AP read model, UI, and runtime tests are complete.

The following remain blocked until the cash/bank currency subledger is implemented and independently tested:

- Foreign-currency payable settlement.
- Cross-currency settlement (for example, USD payable paid in MMK).
- Foreign-currency Cash/Bank balance mutation.
- Automatic FX rate selection or stale-rate override.
- Period-end unrealized FX revaluation.
- Netting different currencies into one supplier balance.

A later settlement phase must not be represented as complete merely because the payable recognition journal is supported.

## 5. Chart-of-accounts requirements

- AP control and expense/capitalization accounts must be active, company-mapped, and type-validated.
- Realized FX Gain and Realized FX Loss must use explicit company-level account-purpose mappings with validated Income and Expense account types respectively.
- Do not hard-code assumed account codes such as a universal gain/loss number. Company COA mappings may differ.
- Missing, inactive, wrong-type, or cross-company mappings must fail closed before any posting.
- Any future account-mapping change must be audited and must not rewrite historical journals.

## 6. Required invariants

- Tenant identity comes from the authenticated profile; no request-supplied company ID is trusted.
- Finance permission, active profile, and open accounting period are checked inside the posting RPC.
- Recognition and settlement are atomic, idempotent, and safe under concurrent requests.
- Reusing an idempotency key with a changed payload, rate, snapshot, amount, date, method, or bank account is rejected.
- FX snapshots, payable source records, settlements, events, and posted ledger rows are immutable. Corrections use an explicit reversal + replacement workflow.
- Source-currency amounts must respect the source currency's minor unit; functional amounts must respect the functional currency's minor unit.
- NaN, Infinity, negative, zero, excessive precision, overflow, and unsupported currencies are rejected.
- Reconciliation independently verifies source amount, functional carrying value, settlement amounts, FX differences, and every linked journal group. A missing or mismatched journal blocks further settlement.
- Existing same-currency Shipment Cost AP recognition, partial settlement, period locks, and purchase AP workflows remain unchanged.

## 7. PostgreSQL 17 runtime acceptance matrix

### Recognition
- MMK functional currency with MMK payable (existing behavior regression).
- MMK functional currency with USD/EUR/THB payable and exact approved FX rate.
- Missing functional currency; inactive currency; wrong company or wrong currency-pair rate.
- Pending, rejected, future-dated, and stale (>3 days) rates.
- Exact 0-day and 3-day freshness boundaries.
- Invalid precision for source and functional currencies, NaN/Infinity, zero, negative and overflow values.
- Expense/AP journal amounts equal the immutable snapshot's functional amount.
- Original currency amount and functional carrying amount remain separately queryable.
- Foreign-currency payable does not mutate the scalar `contacts.current_balance`.
- Missing/wrong-type FX Gain/Loss mappings do not affect recognition where not required and block settlement where required.

### Settlement (future phase; must remain blocked until currency-aware cash/bank support exists)
- Partial settlements, exact final remainder, repeated and concurrent requests.
- Positive, negative and zero realized FX differences.
- Source amount and carrying-value proportional allocation with deterministic rounding.
- Settlement-date rate freshness and exact snapshot binding.
- Same-currency foreign settlement and cross-currency settlement rejection until explicitly enabled.
- Bank account currency mismatch, inactive/deleted bank account, insufficient balance, and wrong-company bank account.
- Balanced AP/Cash/Bank/FX Gain/FX Loss journals in functional currency.
- Locked period, overpayment, changed-payload idempotency replay, rollback, and tenant isolation.
- Missing or tampered recognition/settlement journal blocks the next settlement.

Tests run only against isolated synthetic PostgreSQL 17. Production business data must never be used for runtime tests.

## 8. Release gates

- No foreign-currency AP code path may be enabled by documentation alone.
- Implementation must include migration preflight, exact grants/RLS, immutable triggers, tenant and permission checks, UI/read-model currency grouping, and isolated PostgreSQL 17 runtime tests.
- Exact PR HEAD CI must be fully completed and Green; full diff/security/accounting audit is mandatory.
- Production migration, Production data write, Storage bucket creation, and Vercel deployment require separate explicit authorization.
- Merge requires separate explicit user approval.
