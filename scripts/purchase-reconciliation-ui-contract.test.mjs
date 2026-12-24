import { readFileSync } from 'node:fs'
import assert from 'node:assert/strict'
import test from 'node:test'

const page = readFileSync(new URL('../src/app/purchase-reconciliation/page.tsx', import.meta.url), 'utf8')
const sidebar = readFileSync(new URL('../src/components/layout/Sidebar.tsx', import.meta.url), 'utf8')
const foundation = readFileSync(new URL('../supabase/migrations/20261225100000_purchase_reconciliation_annotation_foundation.sql', import.meta.url), 'utf8')
const readRpc = readFileSync(new URL('../supabase/migrations/20261225130000_purchase_reconciliation_read_rpc.sql', import.meta.url), 'utf8')

test('Purchase reconciliation UI calls only the approved company-scoped RPC contracts', () => {
  assert.match(page, /rpc_list_purchase_reconciliations_v1/)
  assert.match(page, /rpc_prepare_purchase_reconciliation_v1/)
  assert.match(page, /rpc_review_purchase_reconciliation_v1/)
  assert.match(page, /p_page_size:25/)
  assert.match(page, /p_purchase_id:filter\.trim\(\)\|\|null/)
  assert.match(page, /getAuthProfileContext/)
  assert.match(page, /purchase_reconciliation_prepare/)
  assert.match(page, /purchase_reconciliation_review/)
  assert.match(sidebar, /purchase-reconciliation/)
  assert.match(sidebar, /purchase_reconciliation_prepare/)
  assert.match(sidebar, /purchase_reconciliation_review/)
})

test('UI protects append-only evidence and independent reviewer workflow', () => {
  assert.match(page, /crypto\.randomUUID/)
  assert.match(page, /prepareRequest\|\|requestId\(\)/)
  assert.match(page, /reviewRequest\|\|requestId\(\)/)
  assert.match(page, /preparer_profile_id!==profileId/)
  assert.match(page, /Boolean\(profileId\)/)
  assert.match(page, /!reviewAccounting\|\|!reviewLinkage/)
  assert.match(page, /ဖြည့်ထားသောအချက်အလက်များကို ထိန်းသိမ်းထားသည်/)
  assert.match(foundation, /Preparer cannot review their own annotation/)
  assert.match(foundation, /financial_posting_created',false/)
  assert.match(readRpc, /a\.company_id = v_company_id/)
  assert.doesNotMatch(page, /\.from\(['"](?:ledger|purchases|products|purchase_reconciliation_annotations|purchase_reconciliation_reviews)['"]\)\.(?:insert|update|delete)/i)
})
