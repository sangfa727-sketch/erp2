import { expect, test, type Page } from '@playwright/test'

const password = 'Currency-E2E-Only!'
const companyId = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'
const ownerAuthUserId = 'aaaaaaaa-1111-4aaa-8aaa-aaaaaaaaaaaa'
const noPosAuthUserId = 'bbbbbbbb-3333-4bbb-8bbb-bbbbbbbbbbbb'

async function loginAs(page: Page, email: string) {
  await page.goto('/login')
  await page.getByPlaceholder('admin@company.com').fill(email)
  await page.getByPlaceholder('••••••••').fill(password)
  await page.getByRole('button', { name: /ဝင်မည်/ }).click()
  await expect(page).toHaveURL(/\/dashboard$/)
  await page.locator('[data-stailla-transition="true"]').waitFor({ state: 'detached', timeout: 20000 })
}

test.beforeEach(async ({ request }) => {
  await request.post('http://127.0.0.1:54321/__test/reset')
})

test('Cashier without POS permission reaches explicit denied states on direct POS and receipt routes', async ({ page }) => {
  let productSearchRequests = 0
  page.on('request', request => {
    if (request.url().includes('/rest/v1/rpc/rpc_pos_products_search_v1')) productSearchRequests += 1
  })

  const permissionResponses: Array<{ url: string; status: number; body: string }> = []
  page.on('response', async response => {
    const url = response.url()
    if (url.includes('/auth/v1/user') || url.includes('/rest/v1/profiles') || url.includes('fn_is_initial_owner_pin_change_required')) {
      let body = ''
      try { body = (await response.text()).slice(0, 1200) } catch {}
      permissionResponses.push({ url, status: response.status(), body })
    }
  })
  page.on('pageerror', error => console.log('[POS permission E2E] pageerror:', error.message))

  await loginAs(page, 'cashier-no-pos@pos.test')

  await page.goto('/pos')
  console.log('[POS permission E2E] denied user diagnostics:', JSON.stringify({
    url: page.url(),
    bodyText: (await page.locator('body').innerText()).slice(0, 3000),
    permissionResponses,
    productSearchRequests,
  }))
  // The server proxy is the first authorization boundary and redirects denied users
  // before the client page can render its defensive permission-denied state.
  await expect(page).toHaveURL(/\/unauthorized$/)
  await expect(page.getByRole('heading', { name: 'လုပ်ပိုင်ခွင့် မရှိပါ' })).toBeVisible()
  await expect(page.locator('.pos-search')).toHaveCount(0)
  expect(productSearchRequests).toBe(0)

  const deniedReceipt = {
    transactionId: 'TR-NO-POS-PRIVATE',
    companyId,
    authUserId: noPosAuthUserId,
    companyName: 'Private E2E Company',
    items: [{ name: 'No POS Private Item', quantity: 1, unit_price: 1000, subtotal: 1000 }],
    totalAmount: 1000,
    amountPaid: 1000,
    customerName: 'No POS Private Customer',
    paymentType: 'cash',
    createdAt: '2026-12-28T00:00:00.000Z',
  }
  await page.evaluate(payload => localStorage.setItem('pos_last_receipt', JSON.stringify(payload)), deniedReceipt)

  await page.goto('/pos/receipt')
  await expect(page).toHaveURL(/\/unauthorized$/)
  await expect(page.getByRole('heading', { name: 'လုပ်ပိုင်ခွင့် မရှိပါ' })).toBeVisible()
  await expect(page.getByText('No POS Private Customer')).toHaveCount(0)
  await expect(page.getByText('No POS Private Item')).toHaveCount(0)
  expect(await page.evaluate(() => localStorage.getItem('pos_last_receipt'))).toBe(JSON.stringify(deniedReceipt))
  expect(productSearchRequests).toBe(0)
})

test('Cashier with POS permission can open the POS route and load its bounded product search', async ({ page }) => {
  let searchPayload: Record<string, unknown> | null = null
  await page.route('**/rest/v1/rpc/rpc_pos_products_search_v1', async route => {
    searchPayload = route.request().postDataJSON() as Record<string, unknown>
    await route.fulfill({
      status: 200,
      contentType: 'application/json',
      body: JSON.stringify({ products: [], total_count: 0 }),
    })
  })

  await loginAs(page, 'cashier@pos.test')
  await page.goto('/pos')
  await expect(page.locator('.pos-search').first()).toBeVisible()
  await expect.poll(() => searchPayload).not.toBeNull()
  expect(searchPayload).toMatchObject({
    p_company_id: companyId,
    p_page: 1,
    p_page_size: 50,
    p_exact_match: false,
  })
})


test('original POS user can recover a committed receipt after a lost browser response', async ({ page }) => {
  let recoveryCalls = 0
  const recoveredReceipt = {
    status: 'POSTED',
    transactionId: '70000000-0000-4000-8000-000000000099',
    companyId,
    authUserId: 'bbbbbbbb-2222-4bbb-8bbb-bbbbbbbbbbbb',
    companyName: 'Currency E2E Company',
    companyAddress: 'Test Address',
    companyPhone: '000000',
    items: [{ name: 'Recovered POS Item', quantity: 2, unit_price: 500, subtotal: 1000 }],
    totalAmount: 1000,
    amountPaid: 1000,
    paymentType: 'cash',
    customerName: '',
    createdAt: '2026-12-28T00:00:00.000Z',
    createdAtMs: 1798416000000,
  }
  await page.route('**/rest/v1/rpc/rpc_get_pos_receipt_v1', async route => {
    recoveryCalls += 1
    expect(route.request().postDataJSON()).toEqual({
      p_request_id: '70000000-0000-4000-8000-000000000099',
    })
    await route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify(recoveredReceipt) })
  })

  await loginAs(page, 'cashier@pos.test')
  await page.evaluate(({ companyId }) => {
    localStorage.setItem('pos_pending_receipt:bbbbbbbb-2222-4bbb-8bbb-bbbbbbbbbbbb:cccccccc-cccc-4ccc-8ccc-cccccccccccc', JSON.stringify({
      authUserId: 'bbbbbbbb-2222-4bbb-8bbb-bbbbbbbbbbbb',
      companyId,
      requestId: '70000000-0000-4000-8000-000000000099',
      createdAt: Date.now(),
    }))
  }, { companyId })

  await page.goto('/pos/receipt')
  await expect(page.getByText('Recovered POS Item')).toBeVisible()
  await expect(page.getByText('Currency E2E Company')).toBeVisible()
  expect(recoveryCalls).toBe(1)
  const retainedPointer = JSON.parse((await page.evaluate(() => localStorage.getItem('pos_pending_receipt:bbbbbbbb-2222-4bbb-8bbb-bbbbbbbbbbbb:cccccccc-cccc-4ccc-8ccc-cccccccccccc'))) || 'null')
  expect(retainedPointer).toMatchObject({
    authUserId: recoveredReceipt.authUserId,
    companyId,
    requestId: '70000000-0000-4000-8000-000000000099',
  })
  const saved = JSON.parse((await page.evaluate(() => localStorage.getItem('pos_last_receipt'))) || 'null')
  expect(saved).toMatchObject({
    transactionId: recoveredReceipt.transactionId,
    authUserId: recoveredReceipt.authUserId,
    companyId,
    totalAmount: 1000,
  })
})


test('uncommitted POS request keeps its recovery pointer for a later receipt check', async ({ page }) => {
  await page.route('**/rest/v1/rpc/rpc_get_pos_receipt_v1', async route => {
    await route.fulfill({
      status: 200,
      contentType: 'application/json',
      body: JSON.stringify({ status: 'NOT_FOUND' }),
    })
  })
  await loginAs(page, 'cashier@pos.test')
  await page.evaluate(({ companyId }) => {
    localStorage.setItem('pos_last_receipt', JSON.stringify({
      transactionId: 'TR-STALE-OLD',
      companyId,
      authUserId: 'bbbbbbbb-2222-4bbb-8bbb-bbbbbbbbbbbb',
      companyName: 'Old Sale Company',
      items: [{ name: 'Old Sale Item', quantity: 1, unit_price: 250, subtotal: 250 }],
      totalAmount: 250,
      amountPaid: 250,
      customerName: 'Old Sale Customer',
      paymentType: 'cash',
      createdAt: '2026-12-27T00:00:00.000Z',
    }))
    localStorage.setItem('pos_pending_receipt:bbbbbbbb-2222-4bbb-8bbb-bbbbbbbbbbbb:cccccccc-cccc-4ccc-8ccc-cccccccccccc', JSON.stringify({
      authUserId: 'bbbbbbbb-2222-4bbb-8bbb-bbbbbbbbbbbb',
      companyId,
      requestId: '70000000-0000-4000-8000-000000000098',
      createdAt: Date.now(),
    }))
  }, { companyId })
  await page.goto('/pos/receipt')
  await expect(page.locator('a[href="/pos"]')).toBeVisible()
  await expect(page.getByText('Old Sale Customer')).toHaveCount(0)
  await expect(page.getByText('Old Sale Item')).toHaveCount(0)
  const pending = JSON.parse((await page.evaluate(() => localStorage.getItem('pos_pending_receipt:bbbbbbbb-2222-4bbb-8bbb-bbbbbbbbbbbb:cccccccc-cccc-4ccc-8ccc-cccccccccccc'))) || 'null')
  expect(pending?.requestId).toBe('70000000-0000-4000-8000-000000000098')
})

test('pending receipt marker from another account is preserved and never queried', async ({ page }) => {
  let recoveryCalls = 0
  page.on('request', request => {
    if (request.url().includes('/rest/v1/rpc/rpc_get_pos_receipt_v1')) recoveryCalls += 1
  })
  await loginAs(page, 'cashier@pos.test')
  await page.evaluate(({ companyId }) => {
    localStorage.setItem('pos_pending_receipt:aaaaaaaa-1111-4aaa-8aaa-aaaaaaaaaaaa:cccccccc-cccc-4ccc-8ccc-cccccccccccc', JSON.stringify({
      authUserId: 'aaaaaaaa-1111-4aaa-8aaa-aaaaaaaaaaaa',
      companyId,
      requestId: '70000000-0000-4000-8000-000000000099',
      createdAt: Date.now(),
    }))
  }, { companyId })
  await page.goto('/pos/receipt')
  await expect(page.locator('a[href="/pos"]')).toBeVisible()
  expect(recoveryCalls).toBe(0)
  const pending = JSON.parse((await page.evaluate(() => localStorage.getItem('pos_pending_receipt:aaaaaaaa-1111-4aaa-8aaa-aaaaaaaaaaaa:cccccccc-cccc-4ccc-8ccc-cccccccccccc'))) || 'null')
  expect(pending?.authUserId).toBe('aaaaaaaa-1111-4aaa-8aaa-aaaaaaaaaaaa')
})

test('Receipt from another POS-enabled account in the same company is not exposed', async ({ page, context }) => {
  await loginAs(page, 'owner@currency.test')
  await page.evaluate(({ companyId, ownerAuthUserId }) => {
    localStorage.setItem('pos_last_receipt', JSON.stringify({
      transactionId: 'TR-OWNER-PRIVATE',
      companyId,
      authUserId: ownerAuthUserId,
      companyName: 'Currency E2E Company',
      items: [{ name: 'Owner Private Item', quantity: 1, unit_price: 1000, subtotal: 1000 }],
      totalAmount: 1000,
      amountPaid: 1000,
      customerName: 'Owner Private Customer',
      paymentType: 'cash',
      createdAt: '2026-12-28T00:00:00.000Z',
      createdAtMs: Date.now(),
    }))
  }, { companyId, ownerAuthUserId })

  await context.clearCookies()
  await page.evaluate(() => {
    for (const key of Object.keys(localStorage)) {
      if (key !== 'pos_last_receipt' && key !== 'print_size') localStorage.removeItem(key)
    }
  })

  await loginAs(page, 'cashier@pos.test')
  await page.goto('/pos/receipt')
  await expect(page.locator('a[href="/pos"]')).toBeVisible()
  await expect(page.getByText('Owner Private Customer')).toHaveCount(0)
  await expect(page.getByText('Owner Private Item')).toHaveCount(0)
  expect(await page.evaluate(() => localStorage.getItem('pos_last_receipt'))).toBeNull()
})
