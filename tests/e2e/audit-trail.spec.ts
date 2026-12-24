import { expect, test, type Page } from '@playwright/test'

const mockUrl = 'http://127.0.0.1:54321'
const password = 'Currency-E2E-Only!'

async function login(page: Page, email = 'owner@currency.test') {
  await page.goto('/login')
  await page.getByPlaceholder('admin@company.com').fill(email)
  await page.getByPlaceholder('••••••••').fill(password)
  await page.getByRole('button', { name: /ဝင်မည်/ }).click()
  await expect(page).toHaveURL(/\/dashboard$/)
  await page.locator('[data-stailla-transition="true"]').waitFor({ state: 'detached', timeout: 20000 })
}

test.beforeEach(async ({ request }) => {
  await request.post(`${mockUrl}/__test/reset`)
})

test('Owner can inspect read-only audit evidence', async ({ page }) => {
  const rpcCalls: Record<string, unknown>[] = []
  await page.route('**/rest/v1/rpc/rpc_list_audit_trail', async route => {
    rpcCalls.push(route.request().postDataJSON() as Record<string, unknown>)
    await route.continue()
  })
  await login(page)
  await page.goto('/audit')
  await expect(page.getByText('POS_SALE_POSTED', { exact: true }).first()).toBeVisible()
  await page.getByLabel(/Search|ရှာဖွေ/).fill('sale')
  await page.getByRole('button', { name: /Apply filters|စစ်ထုတ်မည်/ }).click()
  await expect.poll(() => rpcCalls.length).toBeGreaterThanOrEqual(2)
  expect(rpcCalls.at(-1)).toMatchObject({ p_search: 'sale', p_limit: 50, p_offset: 0 })
  await page.getByRole('button', { name: /POS_SALE_POSTED/ }).first().click()
  await expect(page.getByText('E2E audit evidence', { exact: true }).first()).toBeVisible()
  await expect(page.getByText('TR-E2E-001', { exact: true })).toBeVisible()
  await expect(page.getByText('Asia/Yangon')).toBeVisible()
  await expect(page.getByText(/Archived records|သိမ်းဆည်းပြီးမှတ်တမ်းများ/)).toBeVisible()
  await expect(page.getByText(/Reason|လုပ်ဆောင်ရသည့်အကြောင်းရင်း/)).toBeVisible()
  await expect(page.getByRole('definition').filter({ hasText: /^Test Owner · owner$/ })).toBeVisible()
  await expect(page.getByText(/Read only|ဖတ်ရှုရန်သာ/)).toBeVisible()
})

test('Admin without audit_trail grant cannot open Audit Trail', async ({ page }) => {
  await login(page, 'limited@currency.test')
  await page.goto('/audit')
  await expect(page).toHaveURL(/\/unauthorized$/)
})
