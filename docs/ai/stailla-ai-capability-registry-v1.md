# Stailla AI Capability Registry v1

**Status:** Initial source-grounded inventory; not a production AI enablement specification.  
**Product:** Stailla ERP2 / Staillstock POS & Accounting Control  
**Repository:** `sangfa727-sketch/erp2`  
**Baseline branch/commit:** `main` / `7b9375718d8823352d601099258241e720cd62ef` (refreshed 2026-12-27; original inventory baseline `93d272a`, 2026-12-26)  
**Production database inspected:** Supabase project `cyxunjciqhwifogxvehy`, read-only on 2026-12-26 (not re-inspected in the 2026-12-27 refresh); latest applied migration then reported: `20261225160525_shipment_cost_legacy_source_foundation`.  
**Review boundary:** Repository and database source/history only. Authenticated Production UI workflows were not exercised in this run.

> This registry records what source and migration evidence support. A UI component, RPC, migration file, green CI run, or design document alone does not prove that an end-to-end Production workflow is available. Unknown behavior remains explicitly unknown. This document does not authorize a model connection, AI Bubble enablement, Production migration, data repair, financial posting, or deployment.

## 1. Capability maturity scale

Each workflow receives one maturity level only when its acceptance evidence is present:

| Level | Meaning | Minimum evidence |
|---:|---|---|
| 0 | Not AI-mapped / unavailable to AI | No complete, verified AI knowledge or tool contract |
| 1 | Verified explain / guide | Current source-grounded steps, terminology, rules, exceptions, and verification status |
| 2 | Guided manual entry | Field-level validation and guidance tested against current UI |
| 3 | Authorized read / search | Server-derived identity and company scope; positive and negative tenant tests |
| 4 | Deterministic analysis / draft | Tested deterministic calculations, explicit scope/formula, non-posting preview |
| 5 | Confirmed execution | Existing secure action contract, execution-time authorization, confirmation, idempotency, audit |
| 6 | Persisted verification | Re-read persisted state and reconcile expected vs actual effects |

**Important:** This is a workflow-level scale, not a claim about model intelligence. No workflow can be rated 3–6 until the relevant server-side identity and tenant boundary are proven. The current AI model/provider is not selected or connected.

## 2. Source-of-truth and confidence labels

- **Verified source fact:** directly present in the cited Main code, migration history, or approved policy document.
- **Design only:** documented proposal/contract; not evidence of an implemented or Production-enabled path.
- **Production migration applied:** version appears in the live Supabase migration history. This proves migration history only, not every UI/runtime behavior.
- **Not Production-verified:** no authenticated UI + role + persistence + accounting-impact test evidence in this run.
- **Blocked:** required prerequisite, permission, identity, policy, or migration is missing or unresolved.

Do not convert standard accounting theory into a Stailla-specific rule. Company-configurable or user-approval-dependent rules must stay unresolved until their source is recorded.

## 3. Manual-to-AI capability matrix

| Domain / workflow | Manual source evidence at baseline | Roles / access boundary | Verified accounting or workflow rule | AI maturity | Remaining evidence / blocker |
|---|---|---|---|---:|---|
| Purchase draft and currency | Purchase UI/source and Purchase currency design contract; Main includes currency-save guidance. The 2026-12-26 user-guide verification refresh (`34f8289`–`a57ee62`) re-recorded the same parity blocker; no Purchase source change landed after the original baseline. | Exact Production role matrix and save parity must be rechecked. | Currency is not freely mutable after accounting activity; historical NULL currency must not be guessed or bulk-defaulted. | 0 | Source calls `rpc_save_purchase_draft_currency_v1`; Production guide records a routine-name mismatch against `rpc_save_purchase_draft_v2`. Verify current source/DB parity before any AI guide. |
| Legacy Purchase currency classification | `docs/accounting/controlled-legacy-purchase-currency-classification-design-v1.md`. | Dedicated Finance classification permission is a design requirement, not yet treated as verified implementation. | One Purchase at a time; evidence and reason; no inferred MMK; no rewrite of amounts, stock, payments, balances, or ledger; historical activity routes to reconciliation. | 0 | Design-only. Foundation migration absent from the live migration list inspected on 2026-12-26; do not run classification. |
| GRN / receiving | GRN UI/RPC and migration lineage; Purchase/GRN read permission enforcement appears in Production history. | Purchase/GRN read permissions and RPC ACL migration are present in source/history; runtime role matrix still needs tests. | Receiving is period-guarded; GRN, stock and freight recognition must not be inferred from logistics delivery. | 0 | Need role-specific E2E, good/damaged quantity and reversal coverage, exact current API/RPC mapping. |
| Inventory adjustment / valuation | Migrations include opening-stock period controls and inventory-adjustment ledger posting. | Role/warehouse permissions require current source-to-RLS mapping. | Stock quantity and stock value are different measures; valuation must use deterministic ERP logic. | 0 | Verify valuation method, exact posting paths, negative-stock behavior and reversal invariants before AI analysis. |
| POS / Sales | POS UI and posting workflow; CI includes POS search and Sales period-lock workflows. Since the original baseline: committed-sale recovery on idempotent retry (`df8f4eb`), concurrent v2 idempotent-retry runtime test (#233, `e6b6003`), and canonical posting omitting zero-value journal legs under the existing ledger guard (#235, `7b93757`), each with PostgreSQL 17 runtime regression coverage in source/CI. | Authenticated staff/company context remains a critical cross-cutting concern. | POS totals must reconcile to payment allocation and ledger; period lock applies; a retry of a committed sale recovers the original instead of double-posting; zero-value legs are omitted, never plugged. | 0 | AI POS route is retired/closed; no AI posting. Merged source + runtime tests are not Production migration, deployment, or authenticated E2E proof (PR #235 recorded no Production migration applied at PR time). Need manual E2E and trusted staff session before authorized AI reads. |
| Sales returns / refunds | Sales return history/selectors migrations and cash-bank policy baseline. Since the original baseline: repeated POS product lines are aggregated before return processing, with PostgreSQL 17 duplicate-line runtime regression (`8e40481`). | Refund source account must be authorized and same-company. | Cash refund uses Cash Drawer; bank refund uses Bank Account; source, ledger and balance mutation must agree; duplicate product lines on one sale return as one aggregated line. | 0 | Verify current refund execution, reversal and settlement paths in Production; merged source/tests are not deployment or E2E proof. Do not infer from history pagination. |
| Cash / Bank | Approved policy baseline; controlled bank-account creation and bank reconciliation server aggregate migrations appear in Production history. | Finance permissions, cash drawer custody and account ownership must be proven. | Cash and Bank subledgers remain separate; transfer is not revenue/expense; settlement remains MMK-only until approved currency-aware subledgers exist. | 0 | Exact Cash Drawer model, opening balance cutover and reconciliation exceptions need source/runtime matrix. |
| Bank reconciliation | `20261225155437_bank_reconciliation_server_aggregate` appears in live migration history. | Finance-scoped access must be verified for each role and company. | Aggregate is read-oriented; no automatic balancing plug or silent write-off. | 0 | Need exact RPC contract, source rows, date scope, pagination, stale-data behavior and tenant-negative tests. |
| Accounts Receivable / Payable | AR source-detail and AP/AR reconciliation migrations appear in source/history; period guards exist. | Separate read, payment and reconciliation permissions. | Outstanding receivable/payable is not cash; settlement and recognition are separate. | 0 | Verify allocations, partial payment, aging, reversal, FX and report reconciliation before live analysis. |
| Expenses | Expense period guard and ledger posting lineage exist. | Expense create/read/approve roles need exact mapping. | Shipment delivery must not create an Expense automatically; cash/bank source must be explicit. | 0 | Verify current expense source, approval, attachments, account mapping and reversal. |
| Shipment cost / freight | Main includes the shipment policy alignment implementation contract (commit e53fe47); Production history includes shipment cost payable/FX foundations. | Logistics capture and Finance approval are distinct roles. | Delivery is a logistics milestone, not payment or automatic GL/AP/Cash/Bank posting. GRN capitalization requires integrated source-aware allocation and reversal. | 0 | The policy-alignment implementation contract is present in Main as design/audit work, not proof of complete GRN integration or Production runtime behavior. |
| FX / multi-currency | FX snapshot and multi-currency migrations appear in Production history; Purchase currency foundation is a separate prerequisite. | Finance-controlled rates/configuration; actor/company context required. | Historical transactions use their bound rate snapshot, not silently today's rate. Cash/Bank settlement remains MMK-only under the approved policy. | 0 | Verify transaction-specific currency support, precision, source/date, realized/unrealized FX and production parity per workflow. |
| Audit Trail / discrepancy cases | Audit Trail Viewer and discrepancy evidence migrations appear in Production history. | Read access must be scoped by company and role; evidence is private. | Audit history is evidence, not proof of fraud; annotations do not themselves change stock, payment or ledger. | 0 | Need exact event coverage, actor provenance, visibility and immutable retention tests. |
| Financial reports | Reporting views and ledger source exist, but the user guide explicitly marks production end-to-end guide as unverified. | Finance-only and tenant-scoped. | Statements require complete source mapping and reconciled ledger totals. | 0 | No AI financial analysis until report formulas, opening balances, subledger tie-outs and source freshness are verified. |

### Maturity summary

- **AI Explain / Guide:** no workflow promoted to level 1 in this registry yet. Existing accounting documents are source material, but complete UI/role/exception verification is not yet established.
- **AI Search:** 0. No model-connected, server-authorized AI read tool.
- **AI Calculate / Analyze:** 0. Existing ERP deterministic logic is not yet exposed through a tested AI tool contract.
- **AI Draft / Preview:** 0.
- **AI Execute:** 0. Retired AI routes remain disabled.
- **AI Persisted Verify:** 0.

This conservative rating avoids confusing manual ERP functionality with AI capability.

## 4. Existing source documents to reuse (do not duplicate)

| Existing source | What it can support | Limitation |
|---|---|---|
| `docs/accounting/cash-bank-approved-policy-baseline-v1.md` | Approved Cash/Bank operating principles and unresolved decisions | Not a full implementation or Production E2E proof |
| `docs/accounting/cash-bank-integrity-implementation-contract-v1.md` | Cash/Bank integrity design and source-event controls | Contract/test design only |
| `docs/accounting/fx-conversion-snapshot-contract.md` | FX snapshot semantics | Verify current migrations and runtime per domain |
| `docs/accounting/fx-ap-subledger-contract.md` | FX/AP subledger design | Do not infer all settlement paths are enabled |
| `docs/accounting/controlled-legacy-purchase-currency-classification-design-v1.md` | Legacy Purchase currency classification gates | Design-only; Foundation migration prerequisite absent in live history |
| `docs/accounting/shipment-cost-accounting-policy-approved-v1.md` | Approved shipment-cost policy | Must be reconciled with current implementation contract |
| `docs/accounting/shipment-accounting-policy-alignment-implementation-contract-v1.md` | Shipment delivery, Finance recognition, GRN integration and reversal gaps | Contract is present in Main; still design/audit guidance, not proof of completed GRN integration or Production E2E |
| `docs/user-guide/README.md` | Production guide verification status and known source/DB mismatches | Authenticated Production UI unavailable in its latest recorded audit |

## 5. Cross-cutting identity and security gate

The following GitHub security issues remain open as of this run:

- Issue #13 — staff sessions and server-verified company context.
- Issue #14 — AI POS service-role endpoint authorization.
- Issue #15 — inventory and protection of all service-role API routes.

Main currently keeps `AI_FEATURES_ENABLED = false` in `src/components/ai/ChatBubbleGate.tsx`. The Main `src/app/api/ai/execute/route.ts` handler returns HTTP 404 and contains no legacy RPC executor. This is a defense-in-depth shutdown, not proof that every service-role API route in the application is safe.

Supabase Security Advisor currently reports:
- Leaked Password Protection disabled.
- 71 SECURITY DEFINER functions executable by authenticated users (warning count; not 71 confirmed vulnerabilities).

Each function requires a purpose/caller/grant/RLS/tenant review. Do not bulk-revoke grants. The staff identity issue must be solved without breaking current staff login, POS, permissions, and company switching. No AI data retrieval or execution is allowed until server-verified identity and Company A → Company B negative tests pass.

## 6. Foundation asset status

| Asset | Status at v1 |
|---|---|
| Foundation Charter | `README.md` — purpose, layers, non-negotiable principles, maintenance rule (added 2026-12-27) |
| Accounting Knowledge Base | Structure, taxonomy, article schema, template and seed terminology in `knowledge-base/` (added 2026-12-27); verified operator articles not yet written — they follow workflow verification |
| ERP Workflow Registry | **This document is the initial registry baseline**; many rows remain source-only and incomplete |
| Accounting Rules Registry | `rules/stailla-erp-rules-registry-v1.md` — numbered rules R-001… with rationale, confidence label and source (added 2026-12-27); unresolved company rules explicitly remain unresolved |
| Tool / Action Catalog | Not started; no AI tool may call RPCs directly |
| Role & Company Context Contract | Blocked by identity/tenant security issues #13–#15 |
| Model Adapter Interface | Not started; keep provider-neutral; do not connect a provider |
| Deterministic Accounting Engine | Existing ERP calculations must be inventoried and tested before wrapping; do not duplicate arithmetic in model prompts |
| AI Evaluation Suite | `evals/` — scoring gates plus v1 Burmese/English case set (grounding, money/scope, tenant/permission, workflow, discrepancy, approval/injection, communication) drafted 2026-12-27; no provider run yet |

## 7. Next acceptance sequence

1. Complete the Main-to-Production workflow parity matrix for Purchase, GRN, Bank Reconciliation, Audit Trail, Shipment Cost and FX; capture exact UI, RPC, permission, migration and runtime evidence.
2. Resolve staff session / tenant identity and inventory all service-role API routes. Retired AI routes must remain closed until this gate passes.
3. Convert verified source facts into small versioned Burmese-first Knowledge Base articles using the `knowledge-base/` schema (source commit, module, verification label, owner/role, last-verified date, unresolved questions), and keep rules-registry labels current in the same change.
4. Define provider-neutral read-only Tool Catalog contracts only after the trusted identity contract is approved and negative tests pass.
5. Add deterministic calculation wrappers around existing tested ERP logic; never let the model calculate authoritative money values.
6. Extend the `evals/` suite as workflows verify (unauthorized, cross-tenant, stale-context, ambiguous-period, duplicate and accounting-invariant cases); every candidate provider must pass its critical gates before connection.
7. Only then consider a provider adapter. Provider selection and connection require separate explicit user approval.

## 8. Run evidence and limitations

- Main branch was confirmed at `93d272a9399703b499d1e6da036348ebb94ca685` on 2026-12-26.
- Main CI workflow run `ERP2 CI #4824` and all 25 returned workflow runs for that exact push SHA completed successfully.
- GitHub API returned no open pull requests at the time of this run.
- Production Supabase project was ACTIVE_HEALTHY; live migration history ends at `20261225160525`.
- Supabase Security Advisor returned the warnings listed above.
- Main source for AI Bubble gate and AI Execute shutdown was inspected directly.
- No authenticated Production UI session was available; no UI/E2E claim is made.
- No code, schema, Production data, migration, deployment, AI provider, or Bubble setting was changed by this document.
- This document itself is a first-pass inventory and requires review before being treated as an authoritative operator knowledge base.

## 9. Addendum 2026-12-27 — foundation structure

At the owner's direction, this branch now also carries the knowledge-layer
structure around this registry: the foundation charter (`README.md`), the
numbered rules registry (`rules/`), the Burmese-first knowledge-base schema
and article template (`knowledge-base/`), and the provider-neutral
evaluation suite v1 (`evals/`). The purpose is that a future AI — connected
one day via n8n, a direct API, or an offline model — understands and obeys
Stailla ERP rules from the start. **No model is connected or authorized by
this addendum**, and no workflow maturity changes: every workflow remains
maturity 0 until its acceptance evidence exists.

Refresh note (2026-12-27): the §3 matrix was refreshed against Main
`7b93757`. Commits since the original `93d272a` baseline were the
2026-12-26 user-guide verification refresh (`34f8289`, `1f9a6cb`,
`a57ee62`), POS idempotent-retry recovery (`df8f4eb`), concurrent-retry
runtime tests (#233, `e6b6003`), sales-return duplicate-line aggregation
(`8e40481`), and POS zero-value ledger-leg omission (#235, `7b93757`).
Only the Purchase, POS / Sales, and Sales returns rows changed; all other
rows had no Main change in that range and stand as originally recorded.
Security issues #13, #14, and #15 were rechecked open on 2026-12-27, and
`AI_FEATURES_ENABLED = false` was reconfirmed in Main source. The
Production database was **not** re-inspected in this refresh, so Production
parity statements remain as of 2026-12-26. Section 8 remains the record of
the original 2026-12-26 run and is not rewritten.
