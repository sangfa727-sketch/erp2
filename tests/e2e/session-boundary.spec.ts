import { expect, test } from '@playwright/test'

const supabaseMock = 'http://127.0.0.1:54321'

test.beforeEach(async ({ request }) => {
  await request.post(`${supabaseMock}/__test/reset`)
})

test('legacy staff cookie and localStorage cannot establish a tenant session', async ({ page, context, request }) => {
  await page.addInitScript(() => {
    localStorage.setItem('staff_session', JSON.stringify({
      company_id: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
      profile_id: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
      role: 'owner',
      permissions: ['all'],
    }))
  })

  const legacyContext = encodeURIComponent(JSON.stringify({
    company_id: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
    profile_id: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
    role: 'owner',
    permissions: ['all'],
  }))
  const sessionPayload = btoa(JSON.stringify({
    access_token: 'forged.access.token',
    refresh_token: 'forged-refresh-token',
    token_type: 'bearer',
    expires_in: 3600,
    expires_at: Math.floor(Date.now() / 1000) + 3600,
  })).replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '')
  const forgedAuth = 'base64-' + sessionPayload

  await context.addCookies([
    { name: 'staff_session', value: legacyContext, url: 'http://localhost:3000' },
    { name: 'sb-127-auth-token', value: forgedAuth, url: 'http://localhost:3000' },
  ])

  await page.goto('/dashboard')
  expect(new URL(page.url()).pathname).toBe('/login')

  const authRequests = await request.get(`${supabaseMock}/__test/requests`).then(response => response.json())
  expect(authRequests.authUserRequests).toBeGreaterThan(0)
})

test('cross-origin Admin session creation is rejected before authentication', async ({ request }) => {
  const response = await request.post('http://localhost:3000/api/auth/session', {
    headers: {
      origin: 'https://attacker.invalid',
      'content-type': 'application/json',
    },
    data: { email: 'attacker@example.invalid', password: 'not-a-real-password' },
  })

  expect(response.status()).toBe(403)
  expect(await response.json()).toMatchObject({ error: 'Invalid request origin' })
})

test('malformed Staff OTP token cannot establish a session', async ({ request }) => {
  const malformedToken = 'bad' + String.fromCharCode(10) + 'forged-token'
  const response = await request.post('http://localhost:3000/api/staff-login/session', {
    headers: { 'content-type': 'application/json' },
    data: { tokenHash: malformedToken },
  })

  expect(response.status()).toBe(400)
  expect(await response.json()).toMatchObject({ error: 'Invalid session token' })
})

test('valid Staff OTP is verified server-side and issues an Auth cookie', async ({ request }) => {
  await request.post(`${supabaseMock}/__test/enable-valid-otp`)

  const response = await request.post('http://localhost:3000/api/staff-login/session', {
    headers: { 'content-type': 'application/json' },
    data: { tokenHash: 'ci-valid-staff-otp' },
  })

  expect(response.status()).toBe(200)
  expect(await response.json()).toEqual({ success: true })
  const setCookie = response.headers()['set-cookie'] || ''
  expect(setCookie).toContain('sb-127-auth-token')
  expect(setCookie).not.toContain('staff_session=')

  const authRequests = await request.get(`${supabaseMock}/__test/requests`).then(result => result.json())
  expect(authRequests.authUserRequests).toBe(1)
})



test('concurrent first Staff logins provision one identity and link only the matching tenant profile', async ({ request }) => {
  await request.post(`${supabaseMock}/__test/enable-concurrent-first-login`)

  const login = () => request.post('http://localhost:3000/api/staff-login', {
    headers: { 'content-type': 'application/json' },
    data: {
      action: 'login',
      adminEmail: 'owner@example.invalid',
      username: 'Q',
      pin: '1234',
    },
  })

  const [first, second] = await Promise.all([login(), login()])
  expect([first.status(), second.status()]).toEqual([200, 200])

  const firstBody = await first.json()
  const secondBody = await second.json()
  for (const body of [firstBody, secondBody]) {
    expect(body.success).toBe(true)
    expect(body.profile).toMatchObject({
      id: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
      company_id: 'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
    })
    expect(body.tokenHash).toBe('ci-valid-staff-otp')
  }

  const state = await request.get(`${supabaseMock}/__test/requests`).then(response => response.json())
  expect(state.concurrentCreateRequests).toBe(2)
  expect(state.concurrentCreatedUserCount).toBe(1)
  expect(state.concurrentLinkedAuthUserId).toBe('dddddddd-dddd-4ddd-8ddd-dddddddddddd')
  expect(state.concurrentCompanyId).toBe('cccccccc-cccc-4ccc-8ccc-cccccccccccc')
})

test('Staff Username + PIN login verifies credentials, calls PIN upgrade, and establishes a browser session', async ({ page, request }) => {
  await request.post(`${supabaseMock}/__test/enable-valid-staff-login`)
  await request.post(`${supabaseMock}/__test/enable-valid-otp`)

  await page.addInitScript(() => {
    localStorage.setItem('staff_company_email', 'owner@example.invalid')
    localStorage.setItem('staff_company_name', 'Synthetic Test Company')
  })

  await page.goto('/staff-login')
  await expect(page.getByRole('heading', { name: 'Synthetic Test Company' })).toBeVisible()
  await page.getByPlaceholder('ဝန်ထမ်း နာမည် / Username').fill('Q')

  for (const digit of ['9', '9', '9']) {
    await page.getByRole('button', { name: digit, exact: true }).click()
  }
  const invalidLoginResponsePromise = page.waitForResponse(response => {
    if (response.url() !== 'http://localhost:3000/api/staff-login' || response.request().method() !== 'POST') return false
    try {
      const body = response.request().postDataJSON()
      return body?.action === 'login' && body?.pin === '9999'
    } catch {
      return false
    }
  })
  await page.getByRole('button', { name: '9', exact: true }).click()
  const invalidLoginResponse = await invalidLoginResponsePromise
  expect(invalidLoginResponse.status()).toBe(401)
  await expect(invalidLoginResponse.json()).resolves.toMatchObject({
    error: 'Username သို့မဟုတ် PIN မှားနေသည်',
  })
  await expect(page.getByText('Username သို့မဟုတ် PIN မှားနေသည်')).toBeVisible()

  const validLoginResponsePromise = page.waitForResponse(response => {
    if (response.url() !== 'http://localhost:3000/api/staff-login' || response.request().method() !== 'POST') return false
    try {
      const body = response.request().postDataJSON()
      return body?.action === 'login' && body?.pin === '1234'
    } catch {
      return false
    }
  })
  // Register both response waiters before the final PIN action: the login
  // handler can immediately exchange the OTP and navigate after the session response.
  const sessionResponsePromise = page.waitForResponse(response =>
    response.url() === 'http://localhost:3000/api/staff-login/session' &&
    response.request().method() === 'POST'
  )
  for (const digit of ['1', '2', '3', '4']) {
    await page.getByRole('button', { name: digit, exact: true }).click()
  }
  const validLoginResponse = await validLoginResponsePromise
  expect(validLoginResponse.status()).toBe(200)
  const sessionResponse = await sessionResponsePromise
  expect(sessionResponse.status()).toBe(200)

  await expect(page).toHaveURL('http://localhost:3000/dashboard')
  const cookies = await page.context().cookies('http://localhost:3000')
  expect(cookies.some(cookie => cookie.name === 'sb-127-auth-token')).toBe(true)
  expect(cookies.some(cookie => cookie.name === 'staff_session')).toBe(false)

  const requests = await request.get(`${supabaseMock}/__test/requests`).then(result => result.json())
  expect(requests.loginVerifierRequests).toBe(2)
  expect(requests.pinUpgradeRequests).toBe(1)
  expect(requests.authUserRequests).toBeGreaterThan(0)
})
