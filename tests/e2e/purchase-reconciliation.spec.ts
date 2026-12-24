import { expect, test, type Page } from '@playwright/test'

const mockUrl = 'http://127.0.0.1:54321'
const password = 'Currency-E2E-Only!'
const ownerProfileId = '11111111-1111-4111-8111-111111111111'
const purchaseId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
const entryId = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
const groupId = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'

async function login(page: Page) {
  await page.goto('/login')
  await page.getByPlaceholder('admin@company.com').fill('owner@currency.test')
  await page.getByPlaceholder('••••••••').fill(password)
  await page.getByRole('button', { name: /ဝင်မည်/ }).click()
  await expect(page).toHaveURL(/\/dashboard$/)
  await page.locator('[data-stailla-transition="true"]').waitFor({ state: 'detached', timeout: 20000 })
}

test.beforeEach(async ({ request }) => {
  await request.post(`${mockUrl}/__test/reset`)
})

test('Owner can inspect reconciliation history and cannot review own annotation', async ({ page }) => {
  await page.route('**/rest/v1/rpc/rpc_list_purchase_reconciliations_v1', route => route.fulfill({
    status: 200, contentType: 'application/json',
    body: JSON.stringify({
      items: [{
        id: 'dddddddd-dddd-4ddd-8ddd-dddddddddddd', purchase_id: purchaseId,
        po_no: 'PO-000012', case_key: 'PO-000012-duplicate-posting', revision_no: 1,
        source_ledger_entry_ids: [entryId], source_ledger_group_ids: [groupId],
        evidence: [{ kind: 'ledger', source: 'General Ledger', reference: 'LEDGER-E2E-01', captured_at: '2026-12-25T00:00:00Z', description: 'Verified source evidence' }],
        accounting_net_effect_conclusion: 'unresolved', source_group_linkage_conclusion: 'unresolved',
        rationale: 'Historical duplicate posting requires source-group reconciliation.',
        limitations: 'Exact reversal linkage is not established.', preparer_profile_id: ownerProfileId,
        preparer_name: 'Test Owner', prepared_at: '2026-12-25T00:00:00Z', review: null,
      }], total_count: 1, page: 1, page_size: 25,
    }),
  }))
  await login(page)
  await page.goto('/purchase-reconciliation')
  await expect(page.getByRole('heading', { name: 'Purchase Reconciliation' })).toBeVisible()
  await expect(page.getByText('PO-000012', { exact: false }).first()).toBeVisible()
  await page.getByRole('button', { name: /PO-000012/ }).click()
  await expect(page.getByText(/သင်သည် ဤ annotation ၏ Preparer ဖြစ်သောကြောင့် Review မလုပ်နိုင်ပါ/)).toBeVisible()
  await expect(page.getByRole('button', { name: 'Review this annotation' })).toHaveCount(0)
  await expect(page.getByText(/Historical duplicate posting requires source-group reconciliation/)).toBeVisible()
})

test('Prepare retries retain the same request ID and form data after a failed response', async ({ page }) => {
  let attempts = 0
  const requests: Record<string, unknown>[] = []
  await page.route('**/rest/v1/rpc/rpc_list_purchase_reconciliations_v1', route => route.fulfill({
    status: 200, contentType: 'application/json',
    body: JSON.stringify({ items: [], total_count: 0, page: 1, page_size: 25 }),
  }))
  await page.route('**/rest/v1/rpc/rpc_prepare_purchase_reconciliation_v1', async route => {
    attempts += 1
    requests.push(route.request().postDataJSON() as Record<string, unknown>)
    if (attempts === 1) {
      await route.fulfill({ status: 400, contentType: 'application/json', body: JSON.stringify({ code: '40001', message: 'Temporary database failure' }) })
      return
    }
    await route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify({ success: true, annotation_id: 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee', revision_no: 1, idempotent_replay: false }) })
  })
  await login(page)
  await page.goto('/purchase-reconciliation')
  await page.getByRole('button', { name: /Prepare annotation/ }).click()
  await page.getByLabel('Case key').fill('PO-000012-duplicate-posting')
  await page.getByLabel('Purchase UUID', { exact: true }).fill(purchaseId)
  await page.getByLabel('Ledger entry UUIDs (JSON array)').fill(JSON.stringify([entryId]))
  await page.getByLabel('Ledger group UUIDs (JSON array)').fill(JSON.stringify([groupId]))
  await page.getByLabel('Evidence JSON array').fill(JSON.stringify([{ kind: 'ledger', source: 'General Ledger', reference: 'LEDGER-E2E-01', captured_at: '2026-12-25T00:00:00Z', description: 'Verified source evidence' }]))
  await page.getByLabel('Rationale').fill('Evidence-based historical reconciliation; no ledger mutation.')
  await page.getByRole('button', { name: 'Append annotation' }).click()
  await expect(page.getByText('Temporary database failure', { exact: true })).toBeVisible()
  await expect(page.getByLabel('Rationale')).toHaveValue('Evidence-based historical reconciliation; no ledger mutation.')
  await page.getByRole('button', { name: 'Append annotation' }).click()
  await expect(page.getByRole('heading', { name: 'Prepare immutable annotation' })).toHaveCount(0)
  expect(attempts).toBe(2)
  expect(requests[0].p_request_id).toMatch(/^[0-9a-f-]{36}$/i)
  expect(requests[1].p_request_id).toBe(requests[0].p_request_id)
  expect(requests[1]).toMatchObject({ p_purchase_id: purchaseId, p_source_ledger_entry_ids: [entryId], p_source_ledger_group_ids: [groupId] })
})
