import { expect, test, type Page } from '@playwright/test'

const baseUrl = process.env.ERP2_PRODUCTION_BASE_URL || 'https://erp2-seven.vercel.app'

type Cashier = {
  label: string
  companyEmail: string
  username: string
  pin: string
}

const hasProductionSecrets = [
  'ERP2_CASHIER_001_COMPANY_EMAIL',
  'ERP2_CASHIER_001_USERNAME',
  'ERP2_CASHIER_001_PIN',
  'ERP2_CASHIER_MGMG_COMPANY_EMAIL',
  'ERP2_CASHIER_MGMG_USERNAME',
  'ERP2_CASHIER_MGMG_PIN',
].every((name) => Boolean(process.env[name]))

const cashiers: Record<'001' | 'mgmg', Cashier> = {
  '001': {
    label: 'Cashier 001',
    companyEmail: process.env.ERP2_CASHIER_001_COMPANY_EMAIL || '',
    username: process.env.ERP2_CASHIER_001_USERNAME || '',
    pin: process.env.ERP2_CASHIER_001_PIN || '',
  },
  mgmg: {
    label: 'Cashier mgmg',
    companyEmail: process.env.ERP2_CASHIER_MGMG_COMPANY_EMAIL || '',
    username: process.env.ERP2_CASHIER_MGMG_USERNAME || '',
    pin: process.env.ERP2_CASHIER_MGMG_PIN || '',
  },
}

const protectedReads: Record<string, string> = {
  products: '/rest/v1/rpc/rpc_admin_products_page_v1',
  inventory: '/rest/v1/rpc/rpc_inventory_products_page',
  shipments: '/rest/v1/rpc/rpc_shipments_page_v1',
  employees: '/rest/v1/employees',
  salesReport: '/rest/v1/transactions',
}

async function loginAsCashier(page: Page, cashier: Cashier) {
  await page.goto('/staff-login', { waitUntil: 'domcontentloaded' })
  await page.getByPlaceholder('company name or owner@company.com').fill(cashier.companyEmail)
  await page.getByRole('button', { name: /ဆက်လက်ဆောင်ရွက်မည်/ }).click()

  // Company identity is resolved from email and shown automatically on screen two.
  await expect(page.getByRole('heading', { name: 'Star light', exact: true })).toBeVisible()
  await page.getByPlaceholder('ဝန်ထမ်း နာမည် / Username').fill(cashier.username)

  for (const digit of cashier.pin) {
    await page.getByRole('button', { name: digit, exact: true }).click()
  }

  await expect(page).toHaveURL(/\/dashboard(?:\?.*)?$/, { timeout: 30_000 })
}

async function expectDashboardAccess(
  page: Page,
  allowedRoutes: string[],
  deniedRoutes: string[],
  expectedKpis: { products: boolean; reports: boolean; expenses: boolean },
) {
  await page.goto('/dashboard', { waitUntil: 'domcontentloaded' })
  await page.waitForFunction(
    () =>
      sessionStorage.getItem('stailla_dashboard_ready') === '1' &&
      sessionStorage.getItem('stailla_sidebar_ready') === '1',
    null,
    { timeout: 30_000 },
  )

  const sidebar = page.locator('#erp-sidebar nav')
  await expect(sidebar).toBeVisible()
  for (const route of allowedRoutes) {
    await expect(sidebar.locator(`a[href="${route}"]`), `expected dashboard menu route ${route}`).toHaveCount(1)
  }
  for (const route of deniedRoutes) {
    await expect(sidebar.locator(`a[href="${route}"]`), `unexpected dashboard menu route ${route}`).toHaveCount(0)
  }

  const dashboard = page.locator('main').first()
  for (const [permission, expected] of Object.entries(expectedKpis)) {
    const route = permission === 'products' ? '/admin/products' : permission === 'reports' ? '/reports/sales' : '/expenses'
    const links = dashboard.locator(`a[href="${route}"]`)
    if (expected) await expect.poll(() => links.count(), { message: `expected ${permission} dashboard KPI/action` }).toBeGreaterThan(0)
    else await expect(links, `unexpected ${permission} dashboard KPI/action`).toHaveCount(0)
  }
}

async function expectDeniedWithoutProtectedRead(page: Page, route: string, readPath: string) {
  const unexpectedReads: string[] = []
  const listener = (request: { url(): string }) => {
    if (request.url().includes(readPath)) unexpectedReads.push(request.url())
  }
  page.on('request', listener)
  try {
    await page.goto(route, { waitUntil: 'domcontentloaded' })
    await expect(page).toHaveURL(/\/unauthorized$/, { timeout: 20_000 })
    await expect(page.getByRole('heading', { name: 'လုပ်ပိုင်ခွင့် မရှိပါ' })).toBeVisible()
    expect(unexpectedReads, `protected data request started for denied route ${route}`).toEqual([])
  } finally {
    page.off('request', listener)
  }
}

async function expectAllowedRoute(page: Page, route: string, expectedReadPath: string) {
  const unexpectedWrites: string[] = []
  const matchingRequests: string[] = []
  const matchingResponses: string[] = []
  const requestListener = (request: { url(): string; method(): string }) => {
    const url = new URL(request.url())
    const method = request.method().toUpperCase()
    if (url.pathname.includes(expectedReadPath)) matchingRequests.push(method + ' ' + url.pathname)
    if (!url.pathname.startsWith('/rest/v1/')) return
    const isRpc = url.pathname.includes('/rpc/')
    const rpcName = url.pathname.split('/rpc/')[1] || ''
    const mutatingRpc = /^rpc_(record|post|create|update|delete|void|cancel|adjust|receive|complete|approve|reverse)_/i.test(rpcName)
    if ((!isRpc && ['POST', 'PATCH', 'PUT', 'DELETE'].includes(method)) || (isRpc && mutatingRpc && method !== 'GET')) {
      unexpectedWrites.push(method + ' ' + url.pathname)
    }
  }
  const responseListener = (response: { url(): string; status(): number }) => {
    if (response.url().includes(expectedReadPath)) matchingResponses.push(String(response.status()))
  }
  page.on('request', requestListener)
  page.on('response', responseListener)
  try {
    await page.goto(route, { waitUntil: 'domcontentloaded' })
    await expect(page).not.toHaveURL(/\/unauthorized$/)
    await expect(page).not.toHaveURL(/\/staff-login$/)
    await expect(page.locator('main').first()).toBeVisible()
    try {
      await expect.poll(
        () => matchingResponses.some((status) => Number(status) >= 200 && Number(status) < 400),
        { timeout: 15_000, message: 'expected successful allowed page read: ' + expectedReadPath },
      ).toBe(true)
    } catch {
      const pageAlert = await page.getByRole('alert').allTextContents().catch(() => [])
      throw new Error(
        'Allowed route read diagnostic: ' + JSON.stringify({
          route,
          expectedReadPath,
          matchingRequests,
          matchingResponseStatuses: matchingResponses,
          pageAlerts: pageAlert,
          finalUrl: page.url(),
        }),
      )
    }
    expect(unexpectedWrites, 'business data write attempted while opening read-only route ' + route).toEqual([])
  } finally {
    page.off('request', requestListener)
    page.off('response', responseListener)
  }
}

test.describe('Production Cashier permission audit', () => {
  test.skip(!hasProductionSecrets, 'Production Cashier credentials are only available in the dedicated protected workflow')

  test('Cashier 001: Products allowed; Inventory, Shipments and Employees denied', async ({ page }) => {
    await loginAsCashier(page, cashiers['001'])
    await expectDashboardAccess(
      page,
      ['/dashboard', '/pos', '/admin/products', '/customers'],
      ['/inventory', '/shipments', '/employees', '/grn', '/expenses', '/sales-return', '/reports/sales'],
      { products: true, reports: false, expenses: false },
    )
    await expectAllowedRoute(page, '/admin/products', '/rest/v1/rpc/rpc_admin_products_page_v1')
    await expectAllowedRoute(page, '/pos', '/rest/v1/rpc/rpc_pos_products_search_v1')
    await expectAllowedRoute(page, '/customers', '/rest/v1/rpc/rpc_contacts_page_v1')
    await expectDeniedWithoutProtectedRead(page, '/reports/sales', protectedReads.salesReport)
    await expectDeniedWithoutProtectedRead(page, '/inventory', protectedReads.inventory)
    await expectDeniedWithoutProtectedRead(page, '/shipments', protectedReads.shipments)
    await expectDeniedWithoutProtectedRead(page, '/employees', protectedReads.employees)
  })

  test('Cashier mgmg: Products, Inventory, Shipments and Employees denied', async ({ page }) => {
    await loginAsCashier(page, cashiers.mgmg)
    await expectDashboardAccess(
      page,
      ['/dashboard', '/pos', '/grn', '/customers', '/expenses', '/sales-return', '/reports/sales'],
      ['/admin/products', '/inventory', '/shipments', '/employees'],
      { products: false, reports: true, expenses: true },
    )
    await expectDeniedWithoutProtectedRead(page, '/admin/products', protectedReads.products)
    await expectDeniedWithoutProtectedRead(page, '/inventory', protectedReads.inventory)
    await expectDeniedWithoutProtectedRead(page, '/shipments', protectedReads.shipments)
    await expectDeniedWithoutProtectedRead(page, '/employees', protectedReads.employees)
    await expectAllowedRoute(page, '/pos', '/rest/v1/rpc/rpc_pos_products_search_v1')
    await expectAllowedRoute(page, '/customers', '/rest/v1/rpc/rpc_contacts_page_v1')
    await expectAllowedRoute(page, '/grn', '/rest/v1/rpc/rpc_grn_page_v1')
    await expectAllowedRoute(page, '/expenses', '/rest/v1/expenses')
    await expectAllowedRoute(page, '/sales-return', '/rest/v1/rpc/rpc_sales_returns_page_v1')
    await expectAllowedRoute(page, '/reports/sales', '/rest/v1/transactions')
  })
})
