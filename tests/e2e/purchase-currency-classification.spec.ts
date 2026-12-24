import { expect, test, type Page } from '@playwright/test'

const credentials = { password: 'Currency-E2E-Only!' }
const legacyPurchase = {
  id: 'purchase-e2e-legacy-001',
  company_id: 'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
  supplier_id: 'supplier-e2e-001',
  po_no: 'PO-LEGACY-E2E-001',
  items_total: 100,
  amount_paid: 0,
  prepaid_amount: 0,
  transport_fee: 0,
  grand_total: 100,
  is_received: false,
  received_at: null,
  created_at: '2026-12-20T10:00:00.000Z',
  purchase_currency_code: null,
  supplier: { contact_name: 'Legacy Supplier E2E' },
  items: [],
}

async function login(page: Page, email: string) {
  await page.goto('/login')
  await page.getByPlaceholder('admin@company.com').fill(email)
  await page.getByPlaceholder('••••••••').fill(credentials.password)
  await page.getByRole('button', { name: /ဝင်မည်/ }).click()
  await expect(page).toHaveURL(/\/dashboard$/)
  await page.locator('[data-stailla-transition="true"]').waitFor({ state: 'detached', timeout: 20000 })
}

async function installPurchaseApi(page: Page, options: { failRefreshAfterClassify?: boolean; failFirstAttempt?: boolean } = {}) {
  const purchase: Record<string, any> = { ...legacyPurchase, supplier: { ...legacyPurchase.supplier }, items: [] as any[] }
  const classificationCalls: Record<string, unknown>[] = []
  let failFirstAttempt = options.failFirstAttempt !== false
  let failNextListRefresh = false

  await page.route('**/rest/v1/rpc/rpc_purchases_page_v1', async route => {
    if (failNextListRefresh) {
      failNextListRefresh = false
      await route.fulfill({ status: 500, contentType: 'application/json', body: JSON.stringify({ message: 'Temporary list refresh failure' }) })
      return
    }
    await route.fulfill({
      status: 200,
      contentType: 'application/json',
      body: JSON.stringify({ purchases: [purchase], total_count: 1 }),
    })
  })

  await page.route('**/rest/v1/rpc/rpc_classify_legacy_purchase_currency_v1', async route => {
    const body = route.request().postDataJSON() as Record<string, unknown>
    classificationCalls.push(body)
    if (
      body.p_purchase_id !== purchase.id ||
      !String(body.p_reason || '').trim() ||
      !String(body.p_source_evidence || '').trim() ||
      !String(body.p_request_id || '').trim() ||
      !String(body.p_idempotency_key || '').trim()
    ) {
      await route.fulfill({ status: 400, contentType: 'application/json', body: JSON.stringify({ message: 'Invalid classification request' }) })
      return
    }
    if (failFirstAttempt) {
      failFirstAttempt = false
      await route.fulfill({
        status: 400,
        contentType: 'application/json',
        body: JSON.stringify({ code: '40001', message: 'Temporary database failure' }),
      })
      return
    }
    purchase.purchase_currency_code = String(body.p_currency_code)
    if (options.failRefreshAfterClassify) failNextListRefresh = true
    await route.fulfill({
      status: 200,
      contentType: 'application/json',
      body: JSON.stringify({ success: true, purchase_id: purchase.id, purchase_currency_code: purchase.purchase_currency_code }),
    })
  })

  return { purchase, classificationCalls }
}

test.beforeEach(async ({ request }) => {
  await request.post('http://127.0.0.1:54321/__test/reset')
})

test('Owner classifies one eligible legacy Purchase with evidence and without amount conversion', async ({ page }) => {
  const api = await installPurchaseApi(page)
  await login(page, 'owner@currency.test')
  await page.goto('/purchases')

  const row = page.locator('table tbody tr').filter({ hasText: 'PO-LEGACY-E2E-001' })
  await expect(row).toBeVisible()
  const classifyButton = row.getByRole('button', { name: 'Currency သတ်မှတ်', exact: true })
  await expect(classifyButton).toBeVisible()
  await classifyButton.click()

  await expect(page.getByRole('heading', { name: 'Legacy Purchase Currency အတည်ပြုခြင်း' })).toBeVisible()
  await page.locator('.erp-select-trigger').last().click()
  await expect(page.getByRole('option', { name: 'JPY — Japanese Yen' })).toBeVisible()
  await page.getByRole('option', { name: 'MMK — Myanmar Kyat' }).click()
  const confirmButton = page.getByRole('button', { name: 'အတည်ပြုပြီး သတ်မှတ်မည်' })
  await confirmButton.click()
  await expect(page.getByText('အကြောင်းပြချက်ကို စာလုံး ၁ မှ ၅၀၀ အတွင်း ဖြည့်ပါ။')).toBeVisible()

  await page.getByPlaceholder('Invoice / PO အထောက်အထားအပေါ် အခြေခံ၍...').fill('  Verified supplier invoice  ')
  await confirmButton.click()
  await expect(page.getByText('အထောက်အထားရင်းမြစ်ကို ၁ မှ ၁၀၀၀ စာလုံးအတွင်း ဖြည့်ပါ။')).toBeVisible()

  const evidenceInput = page.getByPlaceholder('Invoice No, document reference, verified source...')
  await evidenceInput.fill('  Supplier invoice INV-E2E-001  ')
  await confirmButton.click()
  await expect(page.locator('p[role="alert"]')).toContainText('Currency Classification မအောင်မြင်ပါ')
  await expect(page.getByPlaceholder('Invoice / PO အထောက်အထားအပေါ် အခြေခံ၍...')).toHaveValue('  Verified supplier invoice  ')
  await expect(evidenceInput).toHaveValue('  Supplier invoice INV-E2E-001  ')
  await confirmButton.click()

  await expect(page.getByRole('heading', { name: 'Legacy Purchase Currency အတည်ပြုခြင်း' })).toHaveCount(0)
  await expect(row.getByRole('button', { name: 'Currency သတ်မှတ်', exact: true })).toHaveCount(0)
  await expect(row).toContainText('MMK 100')
  expect(api.classificationCalls).toHaveLength(2)
  expect(api.classificationCalls[0]).toMatchObject({
    p_purchase_id: 'purchase-e2e-legacy-001',
    p_currency_code: 'MMK',
    p_reason: 'Verified supplier invoice',
    p_source_evidence: 'Supplier invoice INV-E2E-001',
  })
  expect(String(api.classificationCalls[0].p_request_id)).toMatch(/^[0-9a-f-]{36}$/i)
  expect(String(api.classificationCalls[0].p_idempotency_key)).toMatch(/^[0-9a-f-]{36}$/i)
  expect(api.classificationCalls[1].p_request_id).toBe(api.classificationCalls[0].p_request_id)
  expect(api.classificationCalls[1].p_idempotency_key).toBe(api.classificationCalls[0].p_idempotency_key)
  expect(api.purchase.purchase_currency_code).toBe('MMK')
  expect(api.purchase.grand_total).toBe(100)
  expect(api.purchase.items_total).toBe(100)
})

test('Committed classification remains visible when the follow-up list refresh fails', async ({ page }) => {
  const api = await installPurchaseApi(page, { failRefreshAfterClassify: true, failFirstAttempt: false })
  await login(page, 'owner@currency.test')
  await page.goto('/purchases')

  const row = page.locator('table tbody tr').filter({ hasText: 'PO-LEGACY-E2E-001' })
  await expect(row).toBeVisible()
  await row.getByRole('button', { name: 'Currency သတ်မှတ်', exact: true }).click()
  await expect(page.getByRole('heading', { name: 'Legacy Purchase Currency အတည်ပြုခြင်း' })).toBeVisible()
  await page.locator('.erp-select-trigger').last().click()
  await page.getByRole('option', { name: 'MMK — Myanmar Kyat' }).click()
  await page.getByPlaceholder('Invoice / PO အထောက်အထားအပေါ် အခြေခံ၍...').fill('Verified supplier invoice')
  await page.getByPlaceholder('Invoice No, document reference, verified source...').fill('Supplier invoice INV-E2E-REFRESH')
  await page.getByRole('button', { name: 'အတည်ပြုပြီး သတ်မှတ်မည်' }).click()

  await expect(page.getByRole('heading', { name: 'Legacy Purchase Currency အတည်ပြုခြင်း' })).toHaveCount(0)
  await expect(page.locator('[role="status"]')).toContainText('သတ်မှတ်ပြီးပါပြီ။ စာရင်းအသစ်ပြန်ဖတ်ရန် မအောင်မြင်ပါ')
  await expect(row).toContainText('MMK 100')
  await expect(row.getByRole('button', { name: 'Currency သတ်မှတ်', exact: true })).toHaveCount(0)
  expect(api.purchase.purchase_currency_code).toBe('MMK')
  expect(api.purchase.grand_total).toBe(100)
  expect(api.purchase.items_total).toBe(100)
})

test('Staff with Purchase permission but without classification permission does not see the action', async ({ page }) => {
  await installPurchaseApi(page)
  await login(page, 'staff-purchase@purchase.test')
  await page.goto('/purchases')

  const row = page.locator('table tbody tr').filter({ hasText: 'PO-LEGACY-E2E-001' })
  await expect(row).toBeVisible()
  await expect(row.getByRole('button', { name: 'Currency သတ်မှတ်', exact: true })).toHaveCount(0)
})
