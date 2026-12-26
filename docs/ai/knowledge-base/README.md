# Stailla AI Knowledge Base

**Status:** Structure and schema only. Articles are written per workflow as
that workflow is verified; an article must never run ahead of its evidence.
**Companions:** `../README.md`, `../rules/stailla-erp-rules-registry-v1.md`,
`../stailla-ai-capability-registry-v1.md`

## 1. Purpose

The knowledge base (KB) is what a future AI reads to guide a user through
Stailla ERP in the user's own language: exact menu labels, step-by-step
flows, field meanings, exceptions, and what to do when figures disagree.
Rules say what must never break; KB articles say how the work is done.

Operator-facing content is **Burmese-first** (English terms kept where the UI
keeps them). Schema and maintenance notes are in English so any provider or
maintainer can work with them.

## 2. Taxonomy

One folder per domain, mirroring the capability registry:

```text
knowledge-base/
  purchase/        # purchase draft, currency, supplier, legacy classification
  grn-inventory/   # receiving, stock, adjustment, damage, valuation
  pos-sales/       # POS sale, payment allocation, credit sale, returns/refunds
  ar-ap/           # ရရန် အကြွေး / ပေးရန် အကြွေး, partial payment, aging
  cash-bank/       # cash drawer, bank accounts, transfer, reconciliation
  expenses/        # expense entry, source, approval
  shipment-fx/     # shipment cost, freight, multi-currency, FX snapshots
  reports-audit/   # dashboard, reports, audit trail, discrepancy cases
  getting-started/ # login, PIN, roles, setup, daily checklist
```

## 3. Article schema

Every article starts with frontmatter (see `article-template.md`):

| Field | Meaning |
|---|---|
| `id` | Stable ID, e.g. `KB-POS-001`; never reused |
| `title_my` / `title_en` | Burmese title first |
| `domain` | Taxonomy folder |
| `workflow` | Capability-registry workflow name |
| `maturity` | 0–6 per capability registry; article may not claim above it |
| `status` | `draft` / `source-grounded` / `verified` / `stale` |
| `rules` | Rule IDs this article operationalizes (R-xxx) |
| `source_commit` | Main commit the article was checked against |
| `last_verified` | Date + how (code read / authenticated E2E / device test) |
| `roles` | Roles that may perform/see this workflow |
| `unresolved` | Open questions the AI must ask about, not guess |

Article body sections: purpose → exact menu path and labels → steps →
field-by-field notes → exceptions and error cases → discrepancy checks →
what needs approval → related articles.

## 4. Status lifecycle

- **draft** — written from design/docs; AI may use it only with a clear
  "not yet verified" caveat.
- **source-grounded** — checked against current Main source and labels.
- **verified** — exercised in an authenticated session (role + persistence +
  accounting impact) or device test; only verified articles support
  capability maturity 1+.
- **stale** — a behavior-changing merge landed after `source_commit`;
  treated as draft until rechecked.

Promotion happens in the same change that verifies the workflow
(`../README.md` §5). Demotion to stale is automatic on relevant merges —
when in doubt, mark stale.

## 5. Terminology (seed glossary)

Use exact UI labels; do not invent synonyms in guidance.

| Burmese (UI) | English | Meaning for the AI |
|---|---|---|
| ရရန် အကြွေး | Accounts Receivable (AR) | Money customers owe the shop; not cash (R-022) |
| ပေးရန် အကြွေး | Accounts Payable (AP) | Money the shop owes suppliers; not yet paid |
| အရောင်းစနစ် | POS / Sales system | Selling flow |
| စိစစ်ရန် | Needs review | Exception queue behind its badge entry |
| ကွာဟချက် | Discrepancy | Figures that disagree; trace, never plug (R-070) |

Extend this table from `docs/user-guide/` and the app's i18n labels as
articles are written. If a label changes in the UI, update the glossary and
affected articles in the same change.

## 6. Writing rules

1. No invented features, prices, terms, or guarantees — real behavior only.
2. Every amount example names currency and scope (R-021).
3. Exceptions are first-class content, not footnotes: partial payment,
   damaged goods, locked period, duplicate submission, missing currency.
4. If the honest answer is "not yet working / not yet verified", the article
   says exactly that, in Burmese, at the top.
5. Screenshots, when added, must be from the real current build and dated;
   never mock a screen that does not exist.
