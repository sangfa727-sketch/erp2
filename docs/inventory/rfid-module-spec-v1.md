# Stailla ERP2 — RFID Inventory Module Specification v1

**Status:** Design only. This document authorizes no code, migration,
hardware purchase, Production data change, or deployment.
**Maturity:** 0 — not built, not device-verified, not Production-verified.
**Base reviewed:** `sangfa727-sketch/erp2` `main` at `a888d6a` (PR #260),
2026-12-29.
**Decision date:** 2026-12-29, at the owner's direction to write the design
before building anything.

## မြန်မာ အကျဉ်းချုပ်

RFID ကို စာရင်းဖတ်စနစ် သီးသန့် repo အသစ် အဖြစ် မဆောက်ဘဲ
**erp2 အတွင်းက module တစ်ခု** အဖြစ် တွဲဆောက်မယ်။ Product စာရင်း၊
stock အရေအတွက်၊ စာရင်းဖတ် session၊ ကွာဟချက် စစ်ဆေးမှုနဲ့
approve လုပ်ပြီးမှ စာရင်းပြင်တဲ့ workflow အားလုံးက ERP ထဲမှာပဲ ရှိမယ်။
Reader hardware နဲ့ ဆက်သွယ်ဖို့ Android/vendor SDK လိုအပ်မှသာ
tag ဖတ်ပြီး ERP ဆီ ပို့ပေးတဲ့ **edge/bridge app** ကို repo သီးသန့်
ခွဲနိုင်တယ် — အဲဒီ app ထဲမှာ product/stock စာရင်း လုံးဝ မရှိရဘူး။

အရေးကြီးဆုံး စည်းကမ်းက **scan လုပ်လိုက်တာနဲ့ stock ကို
အလိုအလျောက် မပြင်ရဘူး** ဆိုတာပါ။ RFID က အနီးအနားစင်က ပစ္စည်းကို
မှားဖတ်တာ၊ သတ္တု/အရည်ကြောင့် မဖတ်မိတာ၊ tag ကွာကျနေတာမျိုး
ရှိတတ်လို့ ကွာဟချက်ကို လူက စစ်ပြီး approve လုပ်ပြီးမှသာ
ရှိပြီးသား inventory adjustment workflow ကနေ စာရင်းပြင်ရမယ်။

v1 scope က **ကုန်ပစ္စည်းစာရင်း ဖတ်ခြင်း (stock count)** တစ်ခုတည်းပါ။
POS မှာ RFID နဲ့ ငွေရှင်းတာ၊ ထွက်ပေါက် gate မှာ ခိုးယူမှု စစ်တာ၊
real-time location tracking တွေက v1 မှာ မပါဘူး — သီးသန့်
ဆုံးဖြတ်ချက်နဲ့မှ နောက်ပိုင်း ထည့်မယ်။

---

## 1. Decision: module inside ERP2, not a separate inventory system

RFID is a **capture method**, not a business domain. It reads the same
products, stock, and locations that ERP2 already owns — the same way the
existing POS barcode scanner (`src/components/pos/BarcodeScanner.tsx`)
feeds the same product master instead of holding its own catalogue.

| Option | Verdict | Reason |
|---|---|---|
| Separate inventory repo/system | **Rejected** | Two product masters, two stock truths, permanent sync, duplicated login/permission/audit; every variance becomes an argument about which system is right. |
| Module inside ERP2 | **Chosen** | One product master, one stock quantity, one audit trail; count variance posts through the existing inventory-adjustment workflow and ledger. |
| Separate edge/bridge repo | **Allowed, thin only** | Only if reader hardware needs a native Android/vendor SDK or a fixed-reader service. It reads tags and forwards events; it owns no master data (see §9). |

This follows the same architecture logic already agreed for other
verticals: a different business domain (hotel) gets its own repo/backend;
work that shares the retail core (restaurant module, and now RFID) stays
inside ERP2 with separated module tables.

### Shared-core risk, stated plainly

Keeping RFID inside ERP2 means a bad RFID migration or deploy touches the
same system as POS and accounting. That risk is limited by:

- module-separated tables (all prefixed `rfid_`), no changes to existing
  product/stock columns in v1;
- a feature flag, default **off**, per company;
- posting only through the existing audited adjustment RPC path, never a
  new direct-write path;
- small slices (§14), each merged and verified separately.

The alternative cost — a second system — is a permanent sync and
reconciliation burden for a solo maintainer, which is worse.

## 2. Current-state grounding (verified on base `a888d6a`)

These facts were checked in source before writing this spec. Re-verify at
implementation time; do not treat this list as permanently true.

- Stock quantity lives on `public.products.stock_qty`, scoped by
  `company_id`. There is **no warehouse/branch stock table** and no
  inventory-count table in the codebase today (code search for
  `inventory_count` returns nothing; "warehouse" appears only as a UI
  icon/label).
- An inventory-adjustment ledger workflow exists in migrations
  (`20261218190000_inventory_adjustment_ledger_posting.sql`,
  `inventory_adjustment_entries`), and
  `docs/accounting/manual-stock-adjustment-control-design.md` defines the
  accounting treatment: verified surplus → Dr 1200 Inventory /
  Cr 4100 Inventory Adjustment Gain; verified non-damage shrinkage →
  Dr 5110 Inventory Shrinkage Loss / Cr 1200 Inventory; Damage Loss 5100
  stays reserved for the separate damaged-stock workflow; missing/invalid
  landed cost blocks posting instead of guessing.
- POS barcode scanning exists with exact-match product lookup. RFID
  reuses the product master the same way; it does not create a parallel
  catalogue.
- ERP2 production gates are not yet closed (no workflow is
  Production-verified end to end). RFID therefore starts as design +
  simulator, not as a customer-facing feature (§14).

### Consequence of the current stock model

Because stock is one quantity per product per company, **v1 count scope is
company-level**. A session may carry a free-text/zone label (e.g. "ဂိုဒေါင်
A စင် ၃") for operator guidance, but that label is not a stock location
and must not be presented as one. True per-branch/per-warehouse counting
requires a location-stock model first — a separate decision, out of
scope here.

## 3. Scope

### v1 — in scope

1. **Tag registry**: commission tags and assign each tag to a product
   (item-level) or a case/carton quantity, with full assignment history.
2. **Stock count sessions**: full or cycle count of a defined product
   scope, with an expected-quantity snapshot taken when counting opens.
3. **Scan ingestion**: batched tag reads from a simulator/CSV first, then
   one real reader; duplicates collapsed; unknown/unexpected tags
   classified, never silently dropped.
4. **Variance review**: missing / unexpected / unknown / wrong-scope
   lists per product, with reason codes and recount support.
5. **Approved posting**: variance converts to stock adjustment only after
   human approval, through the existing inventory-adjustment workflow.
6. **Audit**: every tag assignment, scan batch, review decision, and
   posting is attributable to a user/device and timestamp.

### Out of scope for v1 (each needs its own later decision)

- RFID checkout at POS; exit-gate / anti-theft alarming.
- Automatic stock correction from scans (explicitly forbidden, §6).
- Real-time location tracking or shelf-presence monitoring.
- GRN receiving verification and transfer/dispatch verification
  (planned as later phases, §14 — design must not block them).
- Supplier EPCIS exchange, customer-facing tag features.
- Multi-location (branch/warehouse) stock counting (blocked on a
  location-stock model, §2).

## 4. Tagging model

### 4.1 Tag levels and quantity semantics

| Level | Meaning | Counted quantity |
|---|---|---|
| `item` | Tag on one sellable unit (apparel, high-value goods) | 1 |
| `case` | Tag on a carton/pack | Pack quantity snapshot taken at assignment |
| `pallet` | Tag on a pallet | Declared quantity snapshot; verification by case/item recount on variance |
| `asset` | Tag on equipment, not sellable stock | 0 — never enters stock variance |

Rules:

- A count session declares which levels it counts. Item and case tags for
  the same product may be counted in one session only if the expected
  snapshot separates them; otherwise the variance arithmetic is
  meaningless.
- Only **discrete, countable** products are item-taggable. Weight/volume
  bulk goods (sold by kg/litre) are excluded from item tagging; case
  tagging is allowed where the case is a fixed quantity.
- The pack quantity on a case tag is a snapshot. If a case is opened and
  partially sold, the tag must be retired or re-commissioned — the system
  must not keep counting the original pack quantity.

### 4.2 Identifiers

- `tag_uid`: normalized EPC (uppercase hex, no separators). Where GS1
  SGTIN is used, store the decoded GTIN + serial alongside; where it is
  not, the EPC is a company-scoped opaque identifier. The spec does not
  require GS1 membership for v1.
- Optional `tid` (factory tag ID) may be stored for clone detection; it
  is never the primary key.
- An EPC must **never encode** price, customer, or personal data.
- Uniqueness: one **active** assignment per `tag_uid` per company,
  enforced by a partial unique index. The same physical tag read under a
  different company is an unknown tag for that company — never resolved
  across tenants.

### 4.3 Tag lifecycle

`commissioned → assigned → in_stock → (sold | damaged | retired | lost)`

- Assignment and every lifecycle change write a history row (§5); history
  is append-only.
- Item tags that leave with a sold product are **not reused** by default.
  Reusable tags (asset/case) may be reassigned only after an explicit
  retire-and-recommission step that closes the previous assignment.
- A tag found detached from its product is a variance reason
  (`tag_detached`), not proof the product is missing.

## 5. Data model (proposed, all tables new and `rfid_`-prefixed)

No existing table is altered in v1. Company and user are always derived
server-side from trusted auth context, never accepted from the client
payload — the same rule the rest of ERP2 follows.

### `rfid_tags`
- `id`, `company_id`, `tag_uid`, `tid` (nullable), `level`
  (item/case/pallet/asset), `status`, `created_by/at`, `retired_at`,
  `retire_reason`.
- Partial unique index: `(company_id, tag_uid)` where status is active.

### `rfid_tag_assignments` (append-only history)
- `id`, `company_id`, `tag_id`, `product_id`, `pack_qty` (case/pallet
  snapshot, else 1), `assigned_by/at`, `ended_at`, `end_reason`
  (sold/damaged/retired/reassigned/lost).

### `rfid_devices`
- `id`, `company_id`, `name`, `kind` (simulator/csv/hid/handheld/fixed),
  `status` (active/revoked), `last_seen_at`, `created_by/at`.
- Device credentials are scoped to one company and revocable; a revoked
  device's batches are rejected, not queued.

### `rfid_count_sessions`
- `id`, `company_id`, `title`, `zone_label` (guidance only, §2),
  `levels` counted, `status` (§7), `snapshot_at`, `created_by/at`,
  `submitted_by/at`, `approved_by/at`, `posted_at`, `cancel_reason`.

### `rfid_count_lines` (expected snapshot, one row per product in scope)
- `id`, `company_id`, `session_id`, `product_id`, `expected_qty`
  (from `products.stock_qty` at snapshot), `expected_tag_count`,
  `counted_qty`, `variance_qty`, `reason_code`, `review_note`,
  `adjustment_entry_id` (set when posted).

### `rfid_scan_batches` + `rfid_scan_observations`
- Batch: `id`, `company_id`, `session_id`, `device_id`,
  `idempotency_key`, `request_hash`, `received_at`, `tag_count`,
  `source` (simulator/csv/hid/handheld/fixed).
- Observation: one row per unique tag per session — `tag_uid`,
  `classification` (§8), `first_seen_at`, `last_seen_at`, `read_count`,
  `max_rssi` (nullable), `antenna` (nullable).
- Raw per-read events are **not** stored long-term; the observation row
  is the durable record. (A short-retention raw log may exist for pilot
  debugging, with a stated purge rule.)

## 6. Non-negotiable invariants

1. **A scan never changes stock.** Scans only create observations.
   Stock changes only via an approved variance posting (§10).
2. **One stock truth.** `products.stock_qty` (and its future
   location-stock successor) is the only stock quantity. RFID tables
   hold expectations and observations, never a competing balance.
3. **Tenant isolation.** Every RFID row is company-scoped; cross-company
   tag/session/device access is impossible, proven by negative tests
   (Company A cannot read, scan into, approve, or post Company B data).
4. **Idempotent ingestion.** Replaying the same scan batch (same
   idempotency key + same payload) changes nothing; the same key with a
   different payload is rejected. Offline retries are therefore safe.
5. **Immutable after posting.** A posted session, its lines, and its
   observations cannot be edited. Corrections use reversal of the
   adjustment plus a new session.
6. **No guessed valuation.** Variance posting uses the existing
   adjustment workflow's cost snapshot rules; missing/invalid landed
   cost blocks posting and routes to reconciliation.
7. **Damage is not shrinkage.** Damaged goods found during a count go
   through the damaged-stock workflow (5100), never written off as
   count shrinkage (5110), and never double-counted in both.
8. **Fail closed.** Unknown device, revoked device, closed session,
   period-locked posting date, or ambiguous tag assignment rejects the
   operation with a clear reason — never a silent partial success.

## 7. Count session lifecycle

```
draft → counting ⇄ paused → submitted → in_review → approved → posted
                     ↘ cancelled        ↘ rejected → counting (recount)
```

- **draft**: scope chosen (all products / category / selected products),
  levels declared. No snapshot yet.
- **counting**: opening the session freezes the expected snapshot
  (`rfid_count_lines`) from current stock. Scan batches are accepted
  only in this state.
- **paused**: batches rejected; resume returns to counting. Pausing does
  not re-snapshot.
- **submitted**: counting closed; variance computed; no more batches.
- **in_review**: reviewer works the exception lists (§8), sets reason
  codes, may send back for recount (`rejected → counting`, snapshot
  unchanged, observations kept and marked as recount round).
- **approved**: variance and reasons accepted. Approval is not posting.
- **posted**: adjustment entries created (§10); session immutable.
- **cancelled**: allowed from draft/counting/paused with a reason; a
  submitted session is rejected, not cancelled, so the review trail
  survives.

### Movements during counting

Sales, GRN receipts, or adjustments touching scoped products while a
session is counting make the snapshot stale. v1 handling:

- The session screen warns, by product, when intervening movements are
  detected after `snapshot_at`.
- Variance review shows those movements next to the variance.
- Approval of an affected line requires either a recount of that product
  or an explicit reviewer note acknowledging the movement; the system
  must not silently absorb the difference.
- Operational guidance (count outside selling hours, or freeze the zone)
  is part of the operator procedure, not just the software.

## 8. Scan classification and variance

Each observed tag is classified exactly once per session:

| Classification | Meaning |
|---|---|
| `matched` | Known active tag, product in scope, level counted |
| `unexpected` | Known active tag, product **not** in this session's scope |
| `unknown` | Tag not registered to this company |
| `inactive` | Registered but retired/sold/damaged assignment |
| `wrong_level` | Known tag whose level this session does not count |

Expected tags never observed are **missing** — derived at submit time
from assignments vs observations, listed per product.

Per product line: `variance_qty = counted_qty − expected_qty`, where
counted quantity sums matched tags (item = 1, case = pack snapshot).
Reason codes: `shrinkage_unexplained`, `surplus_found`, `damage_found`
(routes to damage workflow), `misplaced_found_elsewhere`,
`tag_detached`, `tag_unreadable`, `recount_corrected`, `other` (note
required).

Unknown and unexpected tags never enter variance arithmetic. They are
exception lists for the reviewer: register, reassign, investigate, or
dismiss with a note.

## 9. Device and edge-bridge contract

Ingestion is one server endpoint/RPC accepting a batch:

```json
{
  "session_id": "uuid",
  "device_id": "uuid",
  "idempotency_key": "device-generated-uuid",
  "sent_at": "2026-12-29T21:45:00+06:30",
  "reads": [
    { "tag_uid": "E280689400005001A2B3C4D5", "rssi": -52,
      "antenna": 1, "read_at": "2026-12-29T21:44:58+06:30" }
  ]
}
```

- Server validates company/device/session state, dedupes within and
  across batches into observations, classifies, and returns per-batch
  counts (matched/unexpected/unknown/duplicate) so the operator gets
  immediate feedback.
- Clock skew: server receipt time is authoritative for ordering;
  device `read_at` is evidence, not truth.
- **HID/keyboard-wedge readers** need no bridge: the ERP count screen
  accepts tag UIDs as typed input, exactly like a barcode.
- **Android handhelds with vendor SDKs** or **fixed readers (LLRP/network)**
  may live in a separate thin bridge repo (working name
  `Stailla-RFID-Edge`). Its contract: authenticate as a registered
  device, queue batches offline, retry with the **same** idempotency
  key, forward to ERP, display ERP's classification counts. It stores no
  product, price, or stock data, and holds no database credentials.
- Simulator and CSV import implement the same batch contract, so the
  full workflow is testable before any hardware is bought.

## 10. Variance approval and posting

1. Reviewer confirms each variance line's reason code; `damage_found`
   lines are split out to the damaged-stock workflow.
2. Approver approves the session. Default policy: **approver ≠ counter**
   (dual control), configurable per company only by an owner-level
   setting, with the setting change itself audited.
3. Posting creates inventory-adjustment entries through the existing
   workflow — surplus Dr 1200 / Cr 4100, shrinkage Dr 5110 / Cr 1200 —
   with cost snapshots, period-lock check, and one journal group per
   adjustment, atomically with the stock quantity change and audit
   event. RFID code never updates `products.stock_qty` directly.
4. Tag assignments are updated to match the posted reality (missing
   item tags → `lost`, found surplus tags → assigned) in the same
   transaction, each with history rows.
5. Reversal follows the existing adjustment-reversal rules; the session
   records the reversal link and stays immutable.

## 11. Permissions and audit

Proposed permission keys (server-enforced, following ERP2's existing
effective-permission pattern):

`rfid.view`, `rfid.tag.assign`, `rfid.tag.retire`, `rfid.count.create`,
`rfid.count.scan`, `rfid.count.submit`, `rfid.count.approve`,
`rfid.count.post`, `rfid.device.manage`.

Audit events: `rfid_tag_commissioned`, `rfid_tag_assigned`,
`rfid_tag_retired`, `rfid_session_opened`, `rfid_scan_batch_received`,
`rfid_session_submitted`, `rfid_variance_reviewed`,
`rfid_session_approved`, `rfid_session_posted`, `rfid_device_revoked`.
Each carries company, actor (user or device), session/tag references,
and before/after values where state changes.

## 12. UI/UX requirements

Consistent with the Stailla premium standard and the primary-list rule:

- Entry point under Inventory: **RFID စာရင်းဖတ်** (RFID Count). Hidden
  entirely when the company feature flag is off — no dead buttons.
- Session list is the primary view. Exception material (missing,
  unexpected, unknown) sits behind a badge-count entry that opens its
  own view with a way back, and disappears when the count is zero.
- Counting screen: three large, calm numbers — ဖတ်ပြီး (counted),
  ပျောက်နေသေး (missing so far), မမျှော်လင့်ထား (unexpected) — plus
  last-tag feedback. Scan feedback uses sound/vibration **and** visual
  state, never colour alone.
- One-hand phone operation while holding a reader; tablet layout for
  review. No overlay may cover the last card or the submit action.
- Burmese-first labels; every number shown is server-confirmed, and no
  success state appears before the server confirms the batch.
- The UI distinguishes physical count, book quantity, variance, unit
  cost, estimated value, approval state, and posting result — the same
  separation the manual-adjustment design requires.

## 13. Accuracy and operations (pilot must measure, not assume)

RFID reads are probabilistic. The pilot (§14, slice 3) must measure on
the owner's real products and shelving:

- read rate of expected tags in a controlled set, by product material
  (metal/liquid contents are known hard cases);
- stray-read rate from neighbouring shelves at the chosen reader power;
- sweep pattern and time per zone vs barcode/manual counting;
- tag placement rules per product type, and detached-tag rate.

Acceptance targets are set **from pilot measurements**, recorded back
into this document. No accuracy percentage is promised to customers
before that evidence exists — the same honesty rule as ERP2 readiness
numbers.

## 14. Rollout slices and gates

Each slice: small PR, tests, explicit merge approval, and the stated
verification before the next slice starts. RFID work does not jump the
queue ahead of ERP2's open production gates; slices 1–2 are
simulator-only and safe to build alongside gate work, slice 3 needs the
owner's hardware decision.

| Slice | Deliverable | Gate before next |
|---|---|---|
| 0 | This spec approved | Owner decisions in §15 recorded |
| 1 | Tag registry + count sessions + simulator/CSV ingestion + classification (flag off by default) | Contract tests; cross-tenant negative tests; idempotent replay test; authenticated E2E of count flow with simulated tags |
| 2 | Variance review + approval + posting via existing adjustment workflow | Posting/reversal tests incl. missing-cost block, period lock, dual-control; ledger balance check |
| 3 | One real reader pilot (HID first; bridge repo only if SDK requires) | Device test on owner's phone/handheld + real products; accuracy measured per §13 |
| 4 | GRN receiving verification (expected vs received tags) | Separate design addendum; GRN workflow E2E-verified first |
| 5 | POS / exit-gate use | Separate owner decision; not implied by slices 1–4 |

## 15. Open decisions for the owner

1. **First use case**: stock count only (recommended), or receiving
   verification equally urgent?
2. **Tag level**: item-level for which product categories? Case-level
   for the rest? Which categories stay barcode-only on cost grounds?
3. **Counting scope**: company-level counts acceptable for v1, or is
   branch/warehouse stock a prerequisite (much larger work, §2)?
4. **Dual control**: approver ≠ counter enforced, or owner-only shops
   allowed single-person approve+post?
5. **Tag reuse**: confirm sold item tags are never reused; reusable
   case/asset tags allowed?
6. **Hardware budget/timing**: reader type and purchase only after
   slice 2 proves the workflow with the simulator.

## 16. Alternatives considered

- **Barcode/QR only**: cheapest, already partly built; counting stays
  line-of-sight and one-by-one. Remains the right answer for low-margin
  small goods; RFID is additive for categories where count speed and
  bulk reads pay for tags.
- **NFC/HF tags**: phone-readable, short range; good for asset checks,
  too slow for bulk shelf counts.
- **Separate RFID inventory product**: rejected in §1 — it duplicates
  the stock truth ERP2 exists to protect.

---

*Maintenance rule: when a slice is built and verified, update this
document's status/maturity and record the evidence in the same PR, the
same way the AI foundation registry is maintained. Design-only text must
never be quoted as a working feature.*
