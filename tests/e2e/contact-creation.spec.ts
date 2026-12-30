import { expect, test, type Page } from '@playwright/test'

const mockUrl = 'http://127.0.0.1:54321'
const password = 'Currency-E2E-Only!'
const companyId = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'

type Contact = {
  id: string
  contact_name: string
  contact_type: 'Customer' | 'Supplier'
  phone: string | null
  address: string | null
  current_balance: number
  credit_limit: number
  credit_days: number
  internal_remarks: string | null
  is_blacklisted: boolean
  is_deleted: boolean
}

async function login(page: Page) {
  await page.goto('/login')
  await page.getByPlaceholder('admin@company.com').fill('owner@currency.test')
  await page.getByPlaceholder('••••••••').fill(password)
  await page.getByRole('button', { name: /ဝင်မည်/ }).click()
  await expect(page).toHaveURL(/\/dashboard$/)
  await page.locator('[data-stailla-transition="true"]').waitFor({ state: 'detached', timeout: 20000 })
}

async function installContactApi(page: Page, initial: Contact[] = [], failFirstCreate = false) {
  const records = [...initial]
  const requests: Record<string, unknown>[] = []
  const idempotency = new Map<string, { payload: string; contact: Contact }>()
  let shouldFailFirst = failFirstCreate

  await page.route('**/rest/v1/rpc/rpc_contacts_page_v1', async route => {
    const body = route.request().postDataJSON()
    const type = body?.p_contact_type
    const contacts = records.filter(contact =>
      contact.contact_type === type &&
      !contact.is_deleted &&
      contact.contact_name.toLowerCase().includes(String(body?.p_search || '').toLowerCase())
    )
    await route.fulfill({
      status: 200,
      contentType: 'application/json',
      body: JSON.stringify({
        contacts,
        total_count: contacts.length,
        total_balance: contacts.reduce((sum, contact) => sum + contact.current_balance, 0),
        total_with_debt: contacts.filter(contact => contact.current_balance > 0).length,
      }),
    })
  })

  await page.route('**/rest/v1/rpc/rpc_create_contact_v1', async route => {
    const body = route.request().postDataJSON() as Record<string, unknown>
    requests.push(body)
    const key = String(body.p_idempotency_key || '')
    const payload = JSON.stringify({
      contact_name: body.p_contact_name,
      contact_type: body.p_contact_type,
      phone: body.p_phone,
      address: body.p_address,
      credit_limit: body.p_credit_limit,
      credit_days: body.p_credit_days,
      internal_remarks: body.p_internal_remarks,
    })
    const previous = idempotency.get(key)
    if (previous && previous.payload !== payload) {
      await route.fulfill({ status: 409, contentType: 'application/json', body: JSON.stringify({ message: 'Idempotency payload mismatch' }) })
      return
    }
    const contact = previous?.contact || {
      id: `synthetic-${records.length + 1}`,
      contact_name: String(body.p_contact_name),
      contact_type: body.p_contact_type as Contact['contact_type'],
      phone: body.p_phone as string | null,
      address: body.p_address as string | null,
      current_balance: 0,
      credit_limit: Number(body.p_credit_limit || 0),
      credit_days: Number(body.p_credit_days || 0),
      internal_remarks: body.p_internal_remarks as string | null,
      is_blacklisted: false,
      is_deleted: false,
    }
    if (!previous) {
      idempotency.set(key, { payload, contact })
      records.push(contact)
    }
    // Simulate a committed transaction whose HTTP response was lost.
    // The browser must retry with the same idempotency key and receive the
    // original record rather than creating a duplicate.
    if (shouldFailFirst) {
      shouldFailFirst = false
      await route.fulfill({ status: 503, contentType: 'application/json', body: JSON.stringify({ message: 'Synthetic response interruption after commit' }) })
      return
    }
    await route.fulfill({
      status: 200,
      contentType: 'application/json',
      body: JSON.stringify({ success: true, contact }),
    })
  })

  await page.route('**/rest/v1/contacts?*', async route => {
    if (route.request().method() === 'PATCH') {
      const body = route.request().postDataJSON() as Record<string, unknown>
      const url = new URL(route.request().url())
      const id = url.searchParams.get('id')?.replace(/^eq\./, '')
      const contact = records.find(item => item.id === id && item.contact_type === 'Customer')
      if (contact) Object.assign(contact, body)
      await route.fulfill({ status: 204, body: '' })
      return
    }
    await route.continue()
  })

  return { records, requests }
}

async function openCreateForm(page: Page) {
  await page.getByRole('button', { name: 'ထည့်မည်', exact: true }).first().click()
  await expect(page.locator('.payment-task')).toBeVisible()
}

async function fillContactForm(page: Page, name: string) {
  await page.locator('.payment-task input[type="text"]').first().fill(name)
}

async function saveContact(page: Page) {
  await page.locator('.payment-task').getByRole('button', { name: /သိမ်းမည်/ }).click()
}

test.beforeEach(async ({ request }) => {
  await request.post(`${mockUrl}/__test/reset`)
})

test('Customer create survives a lost response and retry without creating a duplicate', async ({ page }) => {
  const api = await installContactApi(page, [], true)
  await login(page)
  await page.goto('/customers')
  await expect(page.getByText('ဖောက်သည် စီမံခန့်ခွဲမှု')).toBeVisible()
  await openCreateForm(page)
  await fillContactForm(page, 'E2E Retry Customer')

  await saveContact(page)
  await expect(page.locator('.payment-task')).toBeVisible()
  await expect(page.getByText('Customer အချက်အလက် သိမ်းဆည်း၍မရပါ။ ပြန်လည်ကြိုးစားပါ။')).toBeVisible()

  await saveContact(page)
  await expect(page.locator('.payment-task')).toHaveCount(0)
  await expect(page.getByRole('cell', { name: 'E2E Retry Customer' })).toBeVisible()
  expect(api.requests).toHaveLength(2)
  expect(api.requests[0].p_idempotency_key).toBeTruthy()
  expect(api.requests[1].p_idempotency_key).toBe(api.requests[0].p_idempotency_key)
  expect(api.requests[0].p_contact_type).toBe('Customer')
  expect(api.requests[0]).not.toHaveProperty('p_company_id')
  expect(api.records.filter(contact => contact.contact_name === 'E2E Retry Customer')).toHaveLength(1)
  expect(api.records[0]).toMatchObject({ current_balance: 0, is_blacklisted: false, is_deleted: false })
})

test('Supplier create uses the secure RPC and does not send a browser-controlled company id', async ({ page }) => {
  const api = await installContactApi(page)
  await login(page)
  await page.goto('/suppliers')
  await expect(page.getByText('ပေးသွင်းသူ စီမံခန့်ခွဲမှု')).toBeVisible()
  await openCreateForm(page)
  await fillContactForm(page, 'E2E Retry Supplier')
  await saveContact(page)

  await expect(page.locator('.payment-task')).toHaveCount(0)
  await expect(page.getByRole('cell', { name: 'E2E Retry Supplier' })).toBeVisible()
  expect(api.requests).toHaveLength(1)
  expect(api.requests[0].p_contact_type).toBe('Supplier')
  expect(api.requests[0]).not.toHaveProperty('p_company_id')
  expect(api.records.filter(contact => contact.contact_name === 'E2E Retry Supplier')).toHaveLength(1)
})

test('Customer edit uses the permission-checked finance update RPC', async ({ page }) => {
  const initial: Contact = {
    id: 'existing-customer-1',
    contact_name: 'Existing E2E Customer',
    contact_type: 'Customer',
    phone: '0912345678',
    address: null,
    current_balance: 0,
    credit_limit: 0,
    credit_days: 0,
    internal_remarks: null,
    is_blacklisted: false,
    is_deleted: false,
  }
  await installContactApi(page, [initial])
  let updateBody: Record<string, unknown> = {}
  await page.route('**/rest/v1/rpc/rpc_update_customer_v1', async route => {
    updateBody = route.request().postDataJSON() as Record<string, unknown>
    const contact = initial
    contact.contact_name = String(updateBody.p_contact_name)
    await route.fulfill({
      status: 200,
      contentType: 'application/json',
      body: JSON.stringify({ success: true, contact_id: contact.id }),
    })
  })
  await login(page)
  await page.goto('/customers')
  await expect(page.getByRole('cell', { name: 'Existing E2E Customer' })).toBeVisible()
  await page.getByRole('button', { name: 'ပြင်ဆင်', exact: true }).first().click()
  await expect(page.locator('.payment-task')).toBeVisible()
  await page.locator('.payment-task input[type="text"]').first().fill('Edited E2E Customer')
  await saveContact(page)
  await expect(page.locator('.payment-task')).toHaveCount(0)
  expect(updateBody.p_contact_id).toBe('existing-customer-1')
  expect(updateBody.p_contact_name).toBe('Edited E2E Customer')
  expect(updateBody.p_credit_limit).toBe(0)
  expect(updateBody.p_is_blacklisted).toBe(false)
})
