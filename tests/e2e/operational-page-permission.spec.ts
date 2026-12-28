import { expect, test, type Page } from '@playwright/test'

const mockUrl = 'http://127.0.0.1:54321'
const password = 'Currency-E2E-Only!'
const protectedReads: Record<string, string> = {
  products: '/rest/v1/rpc/rpc_admin_products_page_v1',
  inventory: '/rest/v1/rpc/rpc_inventory_products_page',
  shipments: '/rest/v1/rpc/rpc_shipments_page_v1',
  employees: '/rest/v1/employees',
}

async function loginAs(page: Page, email: string) {
  await page.goto('/login')
  await page.getByPlaceholder('admin@company.com').fill(email)
  await page.getByPlaceholder('••••••••').fill(password)
  await page.getByRole('button', { name: /ဝင်မည်/ }).click()
  await expect(page).toHaveURL(/\/dashboard$/)
  await page.locator('[data-stailla-transition="true"]').waitFor({ state: 'detached', timeout: 20000 })
}

async function expectDeniedWithoutProtectedRead(page: Page, route: string, readPath: string) {
  let protectedReadCount = 0
  const listener = (request: { url(): string }) => {
    if (request.url().includes(readPath)) protectedReadCount += 1
  }
  page.on('request', listener)
  await page.goto(route)
  await expect(page).toHaveURL(/\/unauthorized$/)
  await expect(page.getByRole('heading', { name: 'လုပ်ပိုင်ခွင့် မရှိပါ' })).toBeVisible()
  expect(protectedReadCount, `unexpected protected read for ${route}`).toBe(0)
  page.off('request', listener)
}

test.beforeEach(async ({ request }) => {
  await request.post(`${mockUrl}/__test/reset`)
})

test('Cashier 001 can open Products but cannot read Inventory, Shipments or Employees', async ({ page }) => {
  let productPageCalls = 0
  await page.route('**/rest/v1/rpc/rpc_admin_products_page_v1', async route => {
    productPageCalls += 1
    await route.fulfill({
      status: 200,
      contentType: 'application/json',
      body: JSON.stringify({
        products: [], total_count: 0, total_stock: 0, stock_value: 0,
        missing_landed_cost_count: 0, low_stock_count: 0,
      }),
    })
  })
  await page.route('**/rest/v1/categories?*', route => route.fulfill({ status: 200, contentType: 'application/json', body: '[]' }))
  await page.route('**/rest/v1/uom?*', route => route.fulfill({ status: 200, contentType: 'application/json', body: '[]' }))
  await loginAs(page, 'cashier@pos.test')

  await page.goto('/admin/products')
  await expect(page).toHaveURL(/\/admin\/products$/)
  await expect.poll(() => productPageCalls).toBeGreaterThan(0)

  await expectDeniedWithoutProtectedRead(page, '/inventory', protectedReads.inventory)
  await expectDeniedWithoutProtectedRead(page, '/shipments', protectedReads.shipments)
  await expectDeniedWithoutProtectedRead(page, '/employees', protectedReads.employees)
})

test('Cashier mgmg can use granted POS/GRN-related permissions but cannot open Products, Inventory, Shipments or Employees', async ({ page }) => {
  await loginAs(page, 'cashier-mgmg@pos.test')

  for (const pageCase of [
    { route: '/admin/products', readPath: protectedReads.products },
    { route: '/inventory', readPath: protectedReads.inventory },
    { route: '/shipments', readPath: protectedReads.shipments },
    { route: '/employees', readPath: protectedReads.employees },
  ]) {
    await expectDeniedWithoutProtectedRead(page, pageCase.route, pageCase.readPath)
  }
})
