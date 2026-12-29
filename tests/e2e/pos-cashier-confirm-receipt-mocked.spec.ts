import { expect, test, type Page } from '@playwright/test'

const supabaseMock = 'http://127.0.0.1:54321'
const companyId = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'
const customerId = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd'
const bankId = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee'
const authUserId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'

async function loginAsCashier(page: Page) {
  await page.addInitScript(() => {
    localStorage.setItem('staff_company_email', 'owner@example.invalid')
    localStorage.setItem('staff_company_name', 'Synthetic Test Company')
  })
  await page.goto('/staff-login')
  await expect(page.getByRole('heading', { name: 'Synthetic Test Company' })).toBeVisible()
  await page.getByPlaceholder('ဝန်ထမ်း နာမည် / Username').fill('Q')
  for (const digit of ['1', '2', '3', '4']) {
    await page.getByRole('button', { name: digit, exact: true }).click()
  }
  await expect(page).toHaveURL(/\/dashboard(?:\?.*)?$/, { timeout: 20_000 })
}

async function installPosFixtures(page: Page, scenario: string) {
  let postingCalls = 0
  let postedPayload: any = null
  const writes: string[] = []

  await page.route('**/rest/v1/rpc/rpc_pos_products_search_v1', async route => {
    await route.fulfill({
      status: 200,
      contentType: 'application/json',
      body: JSON.stringify({
        products: [{
          id: '11111111-1111-4111-8111-111111111111',
          name: 'E2E Mock Product',
          sku: 'E2E-POS-001',
          stock_qty: 20,
          selling_price: 1000,
          base_cost: 600,
        }],
        total_count: 1,
      }),
    })
  })

  await page.route('**/rest/v1/bank_accounts**', async route => {
    if (route.request().method() !== 'GET') {
      writes.push(route.request().method() + ' ' + new URL(route.request().url()).pathname)
      await route.fulfill({ status: 405, body: '{"message":"Unexpected bank write"}' })
      return
    }
    await route.fulfill({
      status: 200,
      contentType: 'application/json',
      headers: { 'content-range': '0-0/1' },
      body: JSON.stringify([{ id: bankId, account_name: 'E2E Mock Bank', current_balance: 5000 }]),
    })
  })

  await page.route('**/rest/v1/contacts**', async route => {
    const method = route.request().method().toUpperCase()
    if (method !== 'GET') {
      writes.push(method + ' ' + new URL(route.request().url()).pathname)
      await route.fulfill({ status: 405, body: '{"message":"Unexpected contact write"}' })
      return
    }
    const url = new URL(route.request().url())
    const select = url.searchParams.get('select') || ''
    const body = select.includes('is_blacklisted')
      ? { id: customerId, contact_type: 'Customer', is_blacklisted: false, credit_limit: 0, current_balance: 0 }
      : [{ id: customerId, contact_name: 'E2E Mock Customer', phone: '09000000000' }]
    await route.fulfill({
      status: 200,
      contentType: 'application/json',
      headers: { 'content-range': '0-0/1' },
      body: JSON.stringify(body),
    })
  })

  await page.route('**/rest/v1/rpc/rpc_post_pos_sale_from_draft_v2', async route => {
    postingCalls += 1
    postedPayload = route.request().postDataJSON()
    await route.fulfill({
      status: 200,
      contentType: 'application/json',
      body: JSON.stringify({
        status: 'POSTED',
        transaction_id: 'TX-MOCK-' + scenario.toUpperCase(),
      }),
    })
  })

  // Receipt recovery runs in the newly opened popup. A page-scoped route
  // on the checkout tab does not intercept requests from that popup.
  const context = page.context()
  const receiptRoute = async (route: any) => {
    await route.fulfill({
      status: 200,
      contentType: 'application/json',
      body: JSON.stringify({
        status: 'POSTED',
        transactionId: 'TX-MOCK-' + scenario.toUpperCase(),
        companyId,
        authUserId,
        companyName: 'Currency E2E Company',
        items: [{ name: 'E2E Mock Product', quantity: 1, unit_price: 1000, subtotal: 1000 }],
        totalAmount: 1000,
        amountPaid: scenario === 'credit' ? 0 : scenario === 'split' ? 500 : 1000,
        customerName: scenario === 'credit' || scenario === 'split' ? 'E2E Mock Customer' : '',
        paymentType: scenario === 'bank' ? 'bank' : scenario,
        createdAt: new Date().toISOString(),
        createdAtMs: Date.now(),
      }),
    })
  }
  await context.route('**/rest/v1/rpc/rpc_get_pos_receipt_v1', receiptRoute)

  const onRequest = (request: { url(): string; method(): string }) => {
    const url = new URL(request.url())
    if (!url.pathname.startsWith('/rest/v1/')) return
    const method = request.method().toUpperCase()
    if (method === 'GET' || method === 'HEAD' || method === 'OPTIONS') return
    // PostgREST invokes read-only SQL RPCs with POST. These functions were
    // audited against their deployed definitions: they perform permission
    // checks and SELECT-only reconciliation reads, with no business DML.
    const readOnlyRpcPaths = [
      '/rest/v1/rpc/fn_is_initial_owner_pin_change_required',
      '/rest/v1/rpc/rpc_ap_reconciliation_v1',
      '/rest/v1/rpc/rpc_ar_reconciliation_v1',
    ]
    if (readOnlyRpcPaths.includes(url.pathname)) return
    if (['/rest/v1/rpc/rpc_post_pos_sale_from_draft_v2', '/rest/v1/rpc/rpc_get_pos_receipt_v1', '/rest/v1/rpc/rpc_pos_products_search_v1'].includes(url.pathname)) return
    writes.push(request.method().toUpperCase() + ' ' + url.pathname)
  }
  // Listen at BrowserContext level so requests from the receipt popup are
  // included in the business-write audit as well as the checkout page.
  context.on('request', onRequest)

  return {
    get postingCalls() { return postingCalls },
    get postedPayload() { return postedPayload },
    writes,
    stop: async () => {
      context.off('request', onRequest)
      await context.unroute('**/rest/v1/rpc/rpc_get_pos_receipt_v1', receiptRoute)
    },
  }
}

async function prepareCartAndPayment(page: Page) {
  await page.goto('/pos')
  // The POS renders the same fixture in more than one product-card region;
  // select one deterministic matching card instead of asserting uniqueness.
  const product = page.locator('.pos-product-card').filter({ hasText: 'E2E Mock Product' }).first()
  await expect(product).toBeVisible({ timeout: 20_000 })
  await product.click()
  const cart = page.locator('.erp-pos-cart').first()
  await expect(cart.getByText('E2E Mock Product', { exact: true })).toBeVisible()
  await cart.locator('button.shadow-md').click()
  const modal = page.locator('.payment-task')
  await expect(modal).toBeVisible()
  return modal
}

async function selectCustomer(modal: ReturnType<Page['locator']>) {
  await modal.getByRole('button', { name: /Customer ရွေးရန် နှိပ်ပါ/ }).click()
  const customer = modal.locator('.max-h-40 button').filter({ hasText: 'E2E Mock Customer' })
  await expect(customer).toBeVisible()
  await customer.click()
  await expect(modal.getByText('E2E Mock Customer', { exact: true }).first()).toBeVisible()
}

const scenarios = [
  { name: 'Cash', mode: 'cash' },
  { name: 'Bank Transfer', mode: 'bank' },
  { name: 'Credit', mode: 'credit' },
  { name: 'Split', mode: 'split' },
] as const

test('Cashier mocked Cash, Bank, Credit and Split Confirm to Receipt flows', async ({ page, request }) => {
  // The shared mock server is stateful; reset and enable only the exact login path
  // before a single login, then reuse that isolated browser session for all modes.
  await request.post(supabaseMock + '/__test/reset')
  await request.post(supabaseMock + '/__test/enable-valid-staff-login')
  await request.post(supabaseMock + '/__test/enable-valid-otp')
  await loginAsCashier(page)

  for (const scenario of scenarios) {
    const audit = await installPosFixtures(page, scenario.mode)
    try {
      const modal = await prepareCartAndPayment(page)

      if (scenario.mode === 'bank') {
        const bankMethod = modal.locator('fieldset button').filter({ hasText: /ဘဏ်|Bank/i }).first()
        await expect(bankMethod).toBeVisible()
        await bankMethod.click()
        const bankOption = modal.locator('button:has(p.font-medium.text-sm)').filter({ hasText: 'E2E Mock Bank' })
        await expect(bankOption).toBeVisible()
        await bankOption.click()
      } else if (scenario.mode === 'credit') {
        await modal.locator('.grid.grid-cols-3 button').nth(1).click()
        await selectCustomer(modal)
      } else if (scenario.mode === 'split') {
        await modal.locator('.grid.grid-cols-3 button').nth(2).click()
        await selectCustomer(modal)
        await modal.locator('input[placeholder="0"]').fill('500')
      }

      const popupPromise = page.waitForEvent('popup')
      await modal.locator('button.bg-green-600').click()
      const receiptPage = await popupPromise
      await receiptPage.waitForLoadState('domcontentloaded')
      await expect(receiptPage.getByText('TX-MOCK-' + scenario.mode.toUpperCase())).toBeVisible()
      await expect(receiptPage.getByText('E2E Mock Product', { exact: true })).toBeVisible()
      await expect(receiptPage.getByText('K 1,000', { exact: true }).first()).toBeVisible()

      expect(audit.postingCalls, 'one mocked POS posting RPC must be called').toBe(1)
      expect(audit.writes, 'no other business write may occur in the browser flow').toEqual([])
      expect(audit.postedPayload?.p_draft?.parties?.customer_id || '', 'customer binding must be explicit').toBe(
        scenario.mode === 'credit' || scenario.mode === 'split' ? customerId : '',
      )
      const expectedAmountPaid = scenario.mode === 'credit' ? 0 : scenario.mode === 'split' ? 500 : 1000
      const expectedPaymentType = scenario.mode === 'bank' ? 'bank' : scenario.mode

      expect(audit.postedPayload?.p_draft?.totals?.grand_total).toBe(1000)
      expect(audit.postedPayload?.p_draft?.totals?.amount_paid).toBe(expectedAmountPaid)
      expect(audit.postedPayload?.p_draft?.payment?.payment_type).toBe(expectedPaymentType)
      expect(audit.postedPayload?.p_draft?.payment?.bank_account_id).toBe(
        scenario.mode === 'bank' ? bankId : '',
      )

      const receiptStorage = await page.evaluate(() => JSON.parse(localStorage.getItem('pos_last_receipt') || 'null'))
      expect(receiptStorage).toMatchObject({
        transactionId: 'TX-MOCK-' + scenario.mode.toUpperCase(),
        companyId,
        authUserId,
        totalAmount: 1000,
        amountPaid: expectedAmountPaid,
        paymentType: expectedPaymentType,
        items: [{ name: 'E2E Mock Product', quantity: 1, unit_price: 1000, subtotal: 1000 }],
      })
      expect(await page.evaluate(() => sessionStorage.getItem('erp2:pos:pending'))).toContain('"requests":[]')
      expect(await page.evaluate(({ authUserId, companyId }) => localStorage.getItem('pos_pending_receipt:' + authUserId + ':' + companyId), { authUserId, companyId })).not.toBeNull()
      await receiptPage.close()
    } finally {
      await audit.stop()
    }
  }
})
