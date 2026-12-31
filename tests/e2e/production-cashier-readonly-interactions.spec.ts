import { expect, test, type Page } from '@playwright/test'

type Cashier = {
  label: string
  companyEmail: string
  username: string
  pin: string
}

const hasSecrets = [
  'ERP2_CASHIER_001_COMPANY_EMAIL',
  'ERP2_CASHIER_001_USERNAME',
  'ERP2_CASHIER_001_PIN',
  'ERP2_CASHIER_MGMG_COMPANY_EMAIL',
  'ERP2_CASHIER_MGMG_USERNAME',
  'ERP2_CASHIER_MGMG_PIN',
].every((key) => Boolean(process.env[key]))

const cashier001: Cashier = {
  label: 'Cashier 001',
  companyEmail: process.env.ERP2_CASHIER_001_COMPANY_EMAIL || '',
  username: process.env.ERP2_CASHIER_001_USERNAME || '',
  pin: process.env.ERP2_CASHIER_001_PIN || '',
}
const cashierMgmg: Cashier = {
  label: 'Cashier mgmg',
  companyEmail: process.env.ERP2_CASHIER_MGMG_COMPANY_EMAIL || '',
  username: process.env.ERP2_CASHIER_MGMG_USERNAME || '',
  pin: process.env.ERP2_CASHIER_MGMG_PIN || '',
}

async function login(page: Page, cashier: Cashier) {
  await page.goto('/staff-login', { waitUntil: 'domcontentloaded' })
  await page.getByPlaceholder('company name or owner@company.com').fill(cashier.companyEmail)
  await page.getByRole('button', { name: /ဆက်လက်ဆောင်ရွက်မည်/ }).click()
  await expect(page.getByRole('heading', { name: 'Star light', exact: true })).toBeVisible()
  await page.getByPlaceholder('ဝန်ထမ်း နာမည် / Username').fill(cashier.username)
  for (const digit of cashier.pin) {
    await page.getByRole('button', { name: digit, exact: true }).click()
  }
  await expect(page).toHaveURL(/\/dashboard(?:\?.*)?$/, { timeout: 30_000 })
}

async function expectReadOnlyInteraction(
  page: Page,
  expectedPath: string,
  action: () => Promise<void>,
) {
  const writes: string[] = []
  const onRequest = (request: { url(): string; method(): string }) => {
    const url = new URL(request.url())
    if (!url.pathname.startsWith('/rest/v1/')) return
    const method = request.method().toUpperCase()
    const isRpc = url.pathname.includes('/rpc/')
    const rpcName = url.pathname.split('/rpc/')[1] || ''
    const mutatingRpc = /^rpc_(record|post|create|update|delete|void|cancel|adjust|receive|complete|approve|reverse)_/i.test(rpcName)
    if ((!isRpc && ['POST', 'PATCH', 'PUT', 'DELETE'].includes(method)) || (isRpc && mutatingRpc && method !== 'GET')) {
      writes.push(method + ' ' + url.pathname)
    }
  }
  page.on('request', onRequest)
  try {
    await Promise.all([
      page.waitForResponse(response =>
        response.url().includes(expectedPath) && response.status() >= 200 && response.status() < 400,
      { timeout: 20_000 }),
      action(),
    ])
    expect(writes, 'read-only filter/search must not issue business-data writes').toEqual([])
  } finally {
    page.off('request', onRequest)
  }
}

test.describe('Production Cashier read-only workflow interactions', () => {
  test.skip(!hasSecrets, 'Production Cashier credentials are only available in the dedicated protected workflow')

  test('Cashier 001: POS product search and Customer search', async ({ page }) => {
    await login(page, cashier001)

    await page.goto('/pos', { waitUntil: 'domcontentloaded' })
    await expect(page.locator('.pos-task-bar input').first()).toBeVisible()
    await expectReadOnlyInteraction(page, '/rest/v1/rpc/rpc_pos_products_search_v1', async () => {
      await page.locator('.pos-task-bar input').first().fill('E2E-readonly-no-match')
    })

    await page.goto('/customers', { waitUntil: 'domcontentloaded' })
    const customerSearch = page.locator('input.pos-search').first()
    await expect(customerSearch).toBeVisible()
    await expectReadOnlyInteraction(page, '/rest/v1/rpc/rpc_contacts_page_v1', async () => {
      await customerSearch.fill('E2E-readonly-no-match')
    })
  })

  test('Cashier mgmg: GRN, Expenses, Sales Return and Sales Report filters', async ({ page }) => {
    await login(page, cashierMgmg)

    await page.goto('/grn', { waitUntil: 'domcontentloaded' })
    const grnSearch = page.getByPlaceholder('GRN No / Supplier / PO')
    await expect(grnSearch).toBeVisible()
    await expectReadOnlyInteraction(page, '/rest/v1/rpc/rpc_grn_page_v1', async () => {
      await grnSearch.fill('E2E-readonly-no-match')
    })

    await page.goto('/expenses', { waitUntil: 'domcontentloaded' })
    const monthPicker = page.locator('.erp-date-trigger').first()
    await expect(monthPicker).toBeVisible()
    await expectReadOnlyInteraction(page, '/rest/v1/expenses', async () => {
      await monthPicker.click()
      const monthChoice = page.locator('[role="dialog"] .erp-picker-month:not([aria-pressed="true"])').first()
      await expect(monthChoice).toBeVisible()
      await monthChoice.click()
    })

    await page.goto('/sales-return', { waitUntil: 'domcontentloaded' })
    const returnSearch = page.getByRole('textbox', { name: 'Search Sales Returns' })
    await expect(returnSearch).toBeVisible()
    await expectReadOnlyInteraction(page, '/rest/v1/rpc/rpc_sales_returns_page_v1', async () => {
      await returnSearch.fill('E2E-readonly-no-match')
    })

    await page.goto('/reports/sales', { waitUntil: 'domcontentloaded' })
    const datePicker = page.locator('.erp-date-trigger').first()
    await expect(datePicker).toBeVisible()
    await expectReadOnlyInteraction(page, '/rest/v1/transactions', async () => {
      await datePicker.click()
      const dateChoice = page.locator('[role="dialog"] .erp-picker-day:not([aria-current="date"])').first()
      await expect(dateChoice).toBeVisible()
      await dateChoice.click()
    })
  })

  test('Cashier 001: POS cart add, quantity change and remove stay client-side', async ({ page }) => {
    await login(page, cashier001)
    await page.goto('/pos', { waitUntil: 'domcontentloaded' })

    const firstProduct = page.locator('.pos-product-card').first()
    await expect(firstProduct).toBeVisible({ timeout: 20_000 })
    const productName = (await firstProduct.locator('p').first().innerText()).trim()
    const businessWrites: string[] = []
    const onRequest = (request: { url(): string; method(): string }) => {
      const url = new URL(request.url())
      if (!url.pathname.startsWith('/rest/v1/')) return
      const method = request.method().toUpperCase()
      const isRpc = url.pathname.includes('/rpc/')
      const rpcName = url.pathname.split('/rpc/')[1] || ''
      const mutatingRpc = /^rpc_(record|post|create|update|delete|void|cancel|adjust|receive|complete|approve|reverse)_/i.test(rpcName)
      if ((!isRpc && ['POST', 'PATCH', 'PUT', 'DELETE'].includes(method)) || (isRpc && mutatingRpc && method !== 'GET')) {
        businessWrites.push(method + ' ' + url.pathname)
      }
    }
    page.on('request', onRequest)
    try {
      await firstProduct.click()
      const cart = page.locator('.erp-pos-cart').first()
      await expect(cart.getByText(productName, { exact: true })).toBeVisible()
      await expect(cart.locator('span.w-9')).toHaveText('1')

      await cart.getByRole('button', { name: 'တိုးမည်' }).click()
      await expect(cart.locator('span.w-9')).toHaveText('2')

      await cart.getByRole('button', { name: 'Remove' }).click()
      await expect(cart.getByText(productName, { exact: true })).toHaveCount(0)
      expect(businessWrites, 'POS cart state changes must not write business data').toEqual([])
    } finally {
      page.off('request', onRequest)
    }
  })

  async function auditPaymentModal(page: Page, cashier: Cashier) {
    const businessWrites: string[] = []
    const onRequest = (request: { url(): string; method(): string }) => {
      const url = new URL(request.url())
      if (!url.pathname.startsWith('/rest/v1/')) return
      const method = request.method().toUpperCase()
      const isRpc = url.pathname.includes('/rpc/')
      const rpcName = url.pathname.split('/rpc/')[1] || ''
      const mutatingRpc = /^rpc_(record|post|create|update|delete|void|cancel|adjust|receive|complete|approve|reverse)_/i.test(rpcName)
      if ((!isRpc && ['POST', 'PATCH', 'PUT', 'DELETE'].includes(method)) || (isRpc && mutatingRpc && method !== 'GET')) {
        businessWrites.push(method + ' ' + url.pathname)
      }
    }
    const onDialog = (dialog: { dismiss(): Promise<void> }) => dialog.dismiss()
    page.on('request', onRequest)
    page.on('dialog', onDialog)
    try {
      await page.goto('/pos', { waitUntil: 'domcontentloaded' })
      const product = page.locator('.pos-product-card').first()
      await expect(product).toBeVisible({ timeout: 20_000 })
      await product.click()
      const cart = page.locator('.erp-pos-cart')
      await expect(cart.locator('button.shadow-md')).toBeVisible()
      await cart.locator('button.shadow-md').click()

      const modal = page.locator('.payment-task')
      await expect(modal).toBeVisible()
      const modes = modal.locator('.grid.grid-cols-3 button')
      await expect(modes).toHaveCount(3)

      // Customer list is read-only. Never use the Add New Customer action.
      await modes.nth(1).click()
      await modal.getByText('Customer ရွေးရန် နှိပ်ပါ').click()
      const customerOptions = modal.locator('.max-h-40 button')
      await expect(customerOptions.first()).toBeVisible({ timeout: 15_000 })
      const selectedCustomer = (await customerOptions.first().locator('span').first().innerText()).trim()
      await customerOptions.first().click()
      await expect(modal.getByText(selectedCustomer, { exact: true }).first()).toBeVisible()

      await modes.nth(0).click()
      await expect(modes.nth(0)).toHaveAttribute('aria-pressed', 'true')
      await modes.nth(1).click()
      await expect(modes.nth(1)).toHaveAttribute('aria-pressed', 'true')
      await expect(modal.getByText(/ကြွေးစာရင်းသွင်းမည်/)).toBeVisible()
      await modes.nth(2).click()
      await expect(modes.nth(2)).toHaveAttribute('aria-pressed', 'true')
      await expect(modal.locator('input[placeholder="0"]')).toBeVisible()

      // Cash -> Bank Transfer: select an existing company bank account only.
      await modes.nth(0).click()
      const bankMethod = modal.locator('fieldset button').filter({ hasText: /ဘဏ်|Bank/i }).first()
      await expect(bankMethod).toBeVisible()
      await bankMethod.click()
      const firstBankAccount = modal.locator('button:has(p.font-medium.text-sm)').first()
      if (await firstBankAccount.count()) {
        const bankName = (await firstBankAccount.locator('p.font-medium.text-sm').innerText()).trim()
        await firstBankAccount.click()
        await expect(modal.locator('section').filter({ hasText: bankName }).first()).toBeVisible()
      } else {
        // No active bank account is a valid data condition; the selector must
        // remain visible and no account can be selected.
        expect(await modal.getByText(/ဘဏ်အကောင့် မရှိ|No bank accounts/i).count()).toBeGreaterThan(0)
      }

      // Split -> Bank: selecting an existing account remains local UI state.
      await modes.nth(2).click()
      await expect(modal.locator('input[placeholder="0"]')).toBeVisible()
      await modal.locator('input[placeholder="0"]').fill('1')
      await modal.getByRole('button').filter({ hasText: /ဘဏ်|Bank/i }).last().click()
      const splitBankOption = modal.locator('div.border-t button:has(span.font-medium)').last()
      if (await splitBankOption.count()) {
        const splitBankName = (await splitBankOption.locator('span.font-medium').first().innerText()).trim()
        await splitBankOption.click()
        await expect(splitBankOption).toHaveClass(/bg-success-bg/)
        await expect(splitBankOption.getByText(splitBankName, { exact: true })).toBeVisible()
      }

      // Intentionally stop before Confirm: no POS posting, no customer creation.
      expect(businessWrites, cashier.label + ' Payment Modal interactions must remain read-only').toEqual([])
    } finally {
      page.off('request', onRequest)
      page.off('dialog', onDialog)
    }
  }

  test('Cashier 001: Customer selection and Cash/Credit/Split modal stay read-only', async ({ page }) => {
    await login(page, cashier001)
    await auditPaymentModal(page, cashier001)
  })

  test('Cashier mgmg: Customer selection and Cash/Credit/Split modal stay read-only', async ({ page }) => {
    await login(page, cashierMgmg)
    await auditPaymentModal(page, cashierMgmg)
  })


  async function openCashierPaymentModal(page: Page, cashier: Cashier) {
    const writes: string[] = []
    const onRequest = (request: { url(): string; method(): string }) => {
      const url = new URL(request.url())
      if (!url.pathname.startsWith('/rest/v1/')) return
      const method = request.method().toUpperCase()
      const isRpc = url.pathname.includes('/rpc/')
      const rpcName = url.pathname.split('/rpc/')[1] || ''
      const mutatingRpc = /^rpc_(record|post|create|update|delete|void|cancel|adjust|receive|complete|approve|reverse)_/i.test(rpcName)
      if ((!isRpc && ['POST', 'PATCH', 'PUT', 'DELETE'].includes(method)) || (isRpc && mutatingRpc && method !== 'GET')) {
        writes.push(method + ' ' + url.pathname)
      }
    }
    page.on('request', onRequest)
    await page.goto('/pos', { waitUntil: 'domcontentloaded' })
    const product = page.locator('.pos-product-card').first()
    await expect(product).toBeVisible({ timeout: 20_000 })
    await product.click()
    const cart = page.locator('.erp-pos-cart').first()
    await expect(cart.locator('button.shadow-md')).toBeVisible()
    await cart.locator('button.shadow-md').click()
    const modal = page.locator('.payment-task')
    await expect(modal).toBeVisible()
    return {
      modal,
      writes,
      stopMonitoring: () => page.off('request', onRequest),
    }
  }

  test('Cashier 001: empty bank account state is handled without Production data changes', async ({ page }) => {
    // Install the route before authentication/navigation so an early PaymentModal
    // mount or company-data preload cannot race the mocked empty-bank response.
    let interceptedBankReads = 0
    const observedBankRequests: string[] = []
    const onBankRequest = (request: { url(): string; method(): string }) => {
      const requestUrl = new URL(request.url())
      if (requestUrl.pathname.includes('/bank_accounts')) {
        observedBankRequests.push(request.method().toUpperCase() + ' ' + requestUrl.origin + requestUrl.pathname)
      }
    }
    page.on('request', onBankRequest)
    await page.context().route('**/rest/v1/bank_accounts**', async route => {
      const request = route.request()
      if (request.method() !== 'GET') {
        await route.continue()
        return
      }
      interceptedBankReads += 1
      await route.fulfill({
        status: 200,
        contentType: 'application/json',
        headers: { 'content-range': '*/0' },
        body: '[]',
      })
    })

    await login(page, cashier001)
    const audit = await openCashierPaymentModal(page, cashier001)
    try {
      const { modal, writes } = audit
      expect(
        interceptedBankReads,
        'the browser must receive the mocked empty bank-account result; observed bank requests: ' +
          (observedBankRequests.join(' | ') || '(none)'),
      ).toBeGreaterThan(0)

      const bankMethod = modal.locator('fieldset button').filter({ hasText: /ဘဏ်|Bank/i }).first()
      await expect(bankMethod).toBeVisible()
      await bankMethod.click()

      const emptyState = modal.locator('p.bg-canvas.text-ink-secondary').first()
      await expect(emptyState).toBeVisible()
      await expect(emptyState).not.toBeEmpty()

      const confirm = modal.locator('.flex.gap-2 button').last()
      await confirm.click()
      await expect(modal.locator('p.bg-danger-bg')).toContainText('Bank account ရွေးပါ')

      await modal.locator('.grid.grid-cols-3 button').nth(2).click()
      await modal.locator('input[placeholder="0"]').fill('1')
      await modal.getByRole('button').filter({ hasText: /ဘဏ်|Bank/i }).last().click()
      await expect(modal.locator('div.border-t button')).toHaveCount(0)

      expect(writes, 'mocked empty-bank validation must not issue business-data writes').toEqual([])
    } finally {
      audit.stopMonitoring()
      page.off('request', onBankRequest)
      await page.context().unroute('**/rest/v1/bank_accounts**')
    }
  })

  test('Cashier 001: invalid Bank Transfer, Credit and Split inputs are rejected locally', async ({ page }) => {
    await login(page, cashier001)
    const audit = await openCashierPaymentModal(page, cashier001)
    try {
      const { modal, writes } = audit
      const confirm = modal.locator('.flex.gap-2 button').last()

      // Bank Transfer without selecting an account.
      const bankMethod = modal.locator('fieldset button').filter({ hasText: /ဘဏ်|Bank/i }).first()
      await expect(bankMethod).toBeVisible()
      await bankMethod.click()
      await confirm.click()
      await expect(modal.locator('p.bg-danger-bg')).toContainText('Bank account ရွေးပါ')

      // Credit without a customer.
      await modal.locator('.grid.grid-cols-3 button').nth(1).click()
      await confirm.click()
      await expect(modal.locator('p.bg-danger-bg')).toBeVisible()

      // Split without a customer.
      await modal.locator('.grid.grid-cols-3 button').nth(2).click()
      await confirm.click()
      await expect(modal.locator('p.bg-danger-bg')).toBeVisible()

      // Split with an existing customer but zero cash amount.
      await modal.getByText('Customer ရွေးရန် နှိပ်ပါ').click()
      const customerOptions = modal.locator('.max-h-40 button')
      await expect(customerOptions.first()).toBeVisible({ timeout: 15_000 })
      await customerOptions.first().click()
      await confirm.click()
      await expect(modal.locator('p.bg-danger-bg')).toBeVisible()

      expect(writes, 'all invalid payment attempts must remain local and produce no business writes').toEqual([])
    } finally {
      audit.stopMonitoring()
    }
  })

})