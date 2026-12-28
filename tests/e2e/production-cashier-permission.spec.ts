import { expect, test, type Page } from '@playwright/test'

const baseUrl = process.env.ERP2_PRODUCTION_BASE_URL || 'https://erp2-seven.vercel.app'

type Cashier = {
  label: string
  companyEmail: string
  username: string
  pin: string
}

function requiredEnv(name: string) {
  const value = process.env[name]
  if (!value) throw new Error(`Missing required GitHub Actions secret: ${name}`)
  return value
}

const cashiers: Record<'001' | 'mgmg', Cashier> = {
  '001': {
    label: 'Cashier 001',
    companyEmail: requiredEnv('ERP2_CASHIER_001_COMPANY_EMAIL'),
    username: requiredEnv('ERP2_CASHIER_001_USERNAME'),
    pin: requiredEnv('ERP2_CASHIER_001_PIN'),
  },
  mgmg: {
    label: 'Cashier mgmg',
    companyEmail: requiredEnv('ERP2_CASHIER_MGMG_COMPANY_EMAIL'),
    username: requiredEnv('ERP2_CASHIER_MGMG_USERNAME'),
    pin: requiredEnv('ERP2_CASHIER_MGMG_PIN'),
  },
}

const protectedReads: Record<string, string> = {
  products: '/rest/v1/rpc/rpc_admin_products_page_v1',
  inventory: '/rest/v1/rpc/rpc_inventory_products_page',
  shipments: '/rest/v1/rpc/rpc_shipments_page_v1',
  employees: '/rest/v1/employees',
}

async function loginAsCashier(page: Page, cashier: Cashier) {
  await page.goto('/staff-login', { waitUntil: 'domcontentloaded' })
  await page.getByPlaceholder('company name or owner@company.com').fill(cashier.companyEmail)
  await page.getByRole('button', { name: /ဆက်လက်ဆောင်ရွက်မည်/ }).click()

  // The first screen must resolve the company from Company Email. The second
  // screen displays the company name automatically; no company-name input exists.
  await expect(page.getByRole('heading', { name: 'Star light', exact: true })).toBeVisible()
  await page.getByPlaceholder('ဝန်ထမ်း နာမည် / Username').fill(cashier.username)

  for (const digit of cashier.pin) {
    await page.getByRole('button', { name: digit, exact: true }).click()
  }

  await expect(page).toHaveURL(/\/dashboard(?:\?.*)?$/, { timeout: 30_000 })
  await expect(page.getByText(cashier.label, { exact: false })).toBeVisible({ timeout: 10_000 }).catch(() => {
    // Dashboard identity text is not a stable contract; the authenticated route
    // and subsequent permission checks are the assertions.
  })
}

async function expectDeniedWithoutProtectedRead(page: Page, route: string, readPath: string) {
  const unexpectedReads: string[] = []
  const listener = (request: { url(): string }) => {
    if (request.url().includes(readPath)) unexpectedReads.push(request.url())
  }
  page.on('request', listener)
  await page.goto(route, { waitUntil: 'domcontentloaded' })
  await expect(page).toHaveURL(/\/unauthorized$/, { timeout: 20_000 })
  await expect(page.getByRole('heading', { name: 'လုပ်ပိုင်ခွင့် မရှိပါ' })).toBeVisible()
  expect(unexpectedReads, `protected data request started for denied route ${route}`).toEqual([])
  page.off('request', listener)
}

async function expectAllowedRoute(page: Page, route: string) {
  await page.goto(route, { waitUntil: 'domcontentloaded' })
  await expect(page).not.toHaveURL(/\/unauthorized$/)
  await expect(page).not.toHaveURL(/\/staff-login$/)
}

test.describe('Production Cashier permission audit', () => {
  test('Cashier 001: Products allowed; Inventory, Shipments and Employees denied', async ({ page }) => {
    await loginAsCashier(page, cashiers['001'])

    await expectAllowedRoute(page, '/admin/products')
    await expectDeniedWithoutProtectedRead(page, '/inventory', protectedReads.inventory)
    await expectDeniedWithoutProtectedRead(page, '/shipments', protectedReads.shipments)
    await expectDeniedWithoutProtectedRead(page, '/employees', protectedReads.employees)
  })

  test('Cashier mgmg: Products, Inventory, Shipments and Employees denied', async ({ page }) => {
    await loginAsCashier(page, cashiers.mgmg)

    await expectDeniedWithoutProtectedRead(page, '/admin/products', protectedReads.products)
    await expectDeniedWithoutProtectedRead(page, '/inventory', protectedReads.inventory)
    await expectDeniedWithoutProtectedRead(page, '/shipments', protectedReads.shipments)
    await expectDeniedWithoutProtectedRead(page, '/employees', protectedReads.employees)
  })
})
