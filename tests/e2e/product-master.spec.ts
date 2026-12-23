import { expect, test, type Page } from '@playwright/test'

const mockUrl = 'http://127.0.0.1:54321'
const password = 'Currency-E2E-Only!'
type Product = {
  id: string
  name: string
  sku: string
  stock_qty: number
  reorder_level: number
  selling_price: number
  base_cost: number
  landing_cost: number | null
  category_id: number | null
  unit: string
}

async function login(page: Page) {
  await page.goto('/login')
  await page.getByPlaceholder('admin@company.com').fill('owner@currency.test')
  await page.getByPlaceholder('••••••••').fill(password)
  await page.getByRole('button', { name: /ဝင်မည်/ }).click()
  await expect(page).toHaveURL(/\/dashboard$/)
  await page.locator('[data-stailla-transition="true"]').waitFor({ state: 'detached', timeout: 20000 })
}

async function installProductApi(page: Page) {
  const products: Product[] = [{
    id: 'product-e2e-001',
    name: 'E2E Product Original',
    sku: 'E2E-001',
    stock_qty: 0,
    reorder_level: 5,
    selling_price: 1200,
    base_cost: 800,
    landing_cost: null,
    category_id: 1,
    unit: 'ခု',
  }]
  const updateCalls: Record<string, unknown>[] = []
  const archiveCalls: Record<string, unknown>[] = []

  await page.route('**/rest/v1/rpc/rpc_admin_products_page_v1', async route => {
    const body = route.request().postDataJSON()
    const search = String(body?.p_search || '').toLowerCase()
    const visible = products.filter(product => product.name.toLowerCase().includes(search))
    await route.fulfill({
      status: 200,
      contentType: 'application/json',
      body: JSON.stringify({
        products: visible,
        total_count: visible.length,
        total_stock: visible.reduce((sum, product) => sum + product.stock_qty, 0),
        stock_value: visible.reduce((sum, product) => sum + product.stock_qty * (product.landing_cost || 0), 0),
        missing_landed_cost_count: 0,
        low_stock_count: visible.filter(product => product.stock_qty <= product.reorder_level).length,
      }),
    })
  })

  await page.route('**/rest/v1/categories?*', async route => {
    await route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify([{ id: 1, name: 'General' }]) })
  })
  await page.route('**/rest/v1/uom?*', async route => {
    await route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify([{ name: 'ခု' }]) })
  })
  await page.route('**/rest/v1/opening_stock_entries?*', async route => {
    await route.fulfill({ status: 200, contentType: 'application/json', body: '[]' })
  })

  await page.route('**/rest/v1/rpc/rpc_update_product_manual', async route => {
    const body = route.request().postDataJSON() as Record<string, unknown>
    updateCalls.push(body)
    const product = products.find(item => item.id === body.p_product_id)
    if (!product || body.p_company_id !== undefined || !String(body.p_reason || '').trim()) {
      await route.fulfill({ status: 400, contentType: 'application/json', body: JSON.stringify({ message: 'Invalid Product update request' }) })
      return
    }
    product.name = String(body.p_name)
    product.selling_price = Number(body.p_selling_price)
    product.reorder_level = Number(body.p_reorder_level)
    product.category_id = body.p_category_id as number | null
    await route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify({ success: true }) })
  })

  await page.route('**/rest/v1/rpc/rpc_archive_product_manual', async route => {
    const body = route.request().postDataJSON() as Record<string, unknown>
    archiveCalls.push(body)
    const index = products.findIndex(item => item.id === body.p_product_id)
    if (index < 0 || body.p_company_id !== undefined || !String(body.p_reason || '').trim()) {
      await route.fulfill({ status: 400, contentType: 'application/json', body: JSON.stringify({ message: 'Invalid Product archive request' }) })
      return
    }
    products.splice(index, 1)
    await route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify({ success: true }) })
  })

  return { products, updateCalls, archiveCalls }
}

test.beforeEach(async ({ request }) => {
  await request.post(`${mockUrl}/__test/reset`)
})

test('Product Master edit and archive require reasons and call tenant-scoped RPCs', async ({ page }) => {
  const api = await installProductApi(page)
  await login(page)
  await page.goto('/admin/products')

  const row = page.locator('tr[data-vocab-row="product"]')
  await expect(row).toContainText('E2E Product Original')

  await row.getByRole('button', { name: 'ပြင်ဆင်', exact: true }).click()
  await expect(page.locator('.payment-task')).toBeVisible()
  await page.locator('.payment-task input[data-vocab-input="product"]').fill('E2E Product Updated')
  const saveButton = page.locator('.payment-task').getByRole('button', { name: /သိမ်းမည်/ })
  await saveButton.click()
  await expect(page.getByText('အကြောင်းပြချက်ကို စာလုံး ၁ မှ ၅၀၀ အတွင်း မဖြစ်မနေဖြည့်ပါ။')).toBeVisible()
  expect(api.updateCalls).toHaveLength(0)

  await page.locator('.payment-task textarea').fill('  E2E verified correction  ')
  await saveButton.click()

  await expect(page.locator('tr[data-vocab-row="product"]')).toContainText('E2E Product Updated')
  await expect.poll(() => api.updateCalls).toHaveLength(1)
  expect(api.updateCalls[0]).toMatchObject({
    p_product_id: 'product-e2e-001',
    p_name: 'E2E Product Updated',
    p_reason: 'E2E verified correction',
  })
  expect(api.updateCalls[0]).not.toHaveProperty('p_company_id')
  expect(api.updateCalls[0]).not.toHaveProperty('p_base_cost')

  await page.locator('tr[data-vocab-row="product"]').getByRole('button', { name: 'မှတ်တမ်းပိတ်သိမ်းမည်', exact: true }).click()
  await expect(page.getByRole('dialog')).toBeVisible()
  const archiveButton = page.getByRole('button', { name: 'Archive လုပ်မည်', exact: true })
  await expect(archiveButton).toBeDisabled()
  await page.getByRole('dialog').locator('textarea').fill('E2E archive verification')
  await archiveButton.click()

  await expect(page.locator('tr[data-vocab-row="product"]')).toHaveCount(0)
  expect(api.archiveCalls).toHaveLength(1)
  expect(api.archiveCalls[0]).toMatchObject({
    p_product_id: 'product-e2e-001',
    p_reason: 'E2E archive verification',
  })
  expect(api.archiveCalls[0]).not.toHaveProperty('p_company_id')
})
