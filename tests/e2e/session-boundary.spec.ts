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
    { name: 'staff_session', value: legacyContext, url: 'http://127.0.0.1:3000' },
    { name: 'sb-127-auth-token', value: forgedAuth, url: 'http://127.0.0.1:3000' },
  ])

  await page.goto('/dashboard')
  expect(new URL(page.url()).pathname).toBe('/login')

  const authRequests = await request.get(`${supabaseMock}/__test/requests`).then(response => response.json())
  expect(authRequests.authUserRequests).toBeGreaterThan(0)
})

test('cross-origin Admin session creation is rejected before authentication', async ({ request }) => {
  const response = await request.post('http://127.0.0.1:3000/api/auth/session', {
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
  const response = await request.post('http://127.0.0.1:3000/api/staff-login/session', {
    headers: { 'content-type': 'application/json' },
    data: { tokenHash: malformedToken },
  })

  expect(response.status()).toBe(400)
  expect(await response.json()).toMatchObject({ error: 'Invalid session token' })
})

test('valid Staff OTP is verified server-side and issues an Auth cookie', async ({ request }) => {
  await request.post(`${supabaseMock}/__test/enable-valid-otp`)

  const response = await request.post('http://127.0.0.1:3000/api/staff-login/session', {
    headers: { 'content-type': 'application/json' },
    data: { tokenHash: 'ci-valid-staff-otp' },
  })

  expect(response.status()).toBe(200)
  expect(await response.json()).toEqual({ success: true })
  const setCookie = response.headers()['set-cookie'] || ''
  expect(setCookie).toContain('sb-127-auth-token')
  expect(setCookie).not.toContain('staff_session=')
  expect(setCookie).toContain('HttpOnly')

  const authRequests = await request.get(`${supabaseMock}/__test/requests`).then(result => result.json())
  expect(authRequests.authUserRequests).toBe(1)
})
