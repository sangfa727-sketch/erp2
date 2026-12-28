import { createServer } from 'node:http'

let authUserRequests = 0
let allowValidOtp = false
let allowValidStaffLogin = false
let loginVerifierRequests = 0
let pinUpgradeRequests = 0
let currencyConfigured = ''
let fxRates = []
let activeAdmin = null
let concurrentFirstLogin = false
let concurrentCreateRequests = 0
let concurrentCreatedUsers = new Map()
let concurrentCreateBarrierResolve = null
let concurrentCreateBarrier = null
let concurrentProfile = null
const currencyUsers = {
  'owner@currency.test': { id: 'aaaaaaaa-1111-4aaa-8aaa-aaaaaaaaaaaa', profileId: '11111111-1111-4111-8111-111111111111', role: 'owner', permissions: ['all'], name: 'Test Owner' },
  'finance@currency.test': { id: 'dddddddd-dddd-4ddd-8ddd-dddddddddddd', profileId: '22222222-2222-4222-8222-222222222222', role: 'admin', permissions: ['finance'], name: 'Finance Submitter' },
  'reviewer@currency.test': { id: 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee', profileId: '33333333-3333-4333-8333-333333333333', role: 'admin', permissions: ['finance'], name: 'Finance Reviewer' },
  'limited@currency.test': { id: 'ffffffff-ffff-4fff-8fff-ffffffffffff', profileId: '44444444-4444-4444-8444-444444444444', role: 'admin', permissions: ['employees'], name: 'Limited Admin' },
  'cashier@pos.test': { id: 'bbbbbbbb-2222-4bbb-8bbb-bbbbbbbbbbbb', profileId: '77777777-7777-4777-8777-777777777777', role: 'staff', permissions: ['pos', 'customers', 'products'], name: 'POS Cashier' },
  'cashier-no-pos@pos.test': { id: 'bbbbbbbb-3333-4bbb-8bbb-bbbbbbbbbbbb', profileId: '88888888-8888-4888-8888-888888888888', role: 'staff', permissions: ['customers', 'products'], name: 'Cashier without POS' },
  'cashier-mgmg@pos.test': { id: 'bbbbbbbb-4444-4bbb-8bbb-bbbbbbbbbbbb', profileId: '99999999-9999-4999-8999-999999999999', role: 'staff', permissions: ['pos', 'customers', 'reports', 'sales_return', 'expenses', 'grn', 'dashboard'], name: 'Cashier M' },
  'staff-purchase@purchase.test': { id: 'dddddddd-dddd-4ddd-8ddd-ddddddddddd0', profileId: '55555555-5555-4555-8555-555555555555', role: 'staff', permissions: ['purchases'], name: 'Purchase Staff' },
}
const currencyCompanyId = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'
const currencyCatalog = [
  ['MMK', 'Myanmar Kyat', 2], ['USD', 'US Dollar', 2], ['THB', 'Thai Baht', 2],
  ['SGD', 'Singapore Dollar', 2], ['CNY', 'Chinese Yuan', 2], ['EUR', 'Euro', 2],
  ['GBP', 'Pound Sterling', 2], ['JPY', 'Japanese Yen', 0], ['INR', 'Indian Rupee', 2],
  ['MYR', 'Malaysian Ringgit', 2], ['LAK', 'Lao Kip', 2], ['VND', 'Vietnamese Dong', 0],
  ['IDR', 'Indonesian Rupiah', 2], ['AED', 'UAE Dirham', 2], ['KRW', 'South Korean Won', 0],
]
const currencies = currencyCatalog.map(([currency_code, currency_name, minor_unit]) => ({
  currency_code, currency_name, minor_unit, is_active: true,
}))
function currentCurrencyUser(request) {
  const token = request.headers.authorization?.replace(/^Bearer /, '')
  return Object.values(currencyUsers).find(user => token === `ci-${user.role}-${user.id}`) || null
}

const staffProfileId = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
const staffCompanyId = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'
const staffAuthUserId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'

const staffUser = {
  id: staffAuthUserId,
  aud: 'authenticated',
  role: 'authenticated',
  email: 'staff-' + staffProfileId + '@staff.erp2.invalid',
  app_metadata: { erp2_staff_login: true },
  user_metadata: { erp2_staff_profile_id: staffProfileId },
}

const staffProfile = {
  id: staffProfileId,
  auth_user_id: staffAuthUserId,
  company_id: staffCompanyId,
  full_name: 'Q',
  role: 'owner',
  role_id: null,
  permissions: ['all'],
  is_active: true,
  is_deleted: false,
}
concurrentProfile = { ...staffProfile }

async function readJson(request) {
  let body = ''
  for await (const chunk of request) body += chunk
  try { return JSON.parse(body) } catch { return null }
}

function sendJson(response, status, body) {
  response.writeHead(status, { 'Content-Type': 'application/json' })
    .end(JSON.stringify(body))
}

const server = createServer(async (request, response) => {
  const url = new URL(request.url || '/', 'http://127.0.0.1:54321')
  response.setHeader('Cache-Control', 'no-store')
  response.setHeader('Access-Control-Allow-Origin', '*')
  response.setHeader('Access-Control-Allow-Headers', 'apikey, authorization, content-type, prefer, accept, x-client-info, x-supabase-api-version, x-supabase-auth-token, accept-profile, content-profile, range, range-unit')
  response.setHeader('Access-Control-Allow-Methods', 'GET, POST, PATCH, DELETE, HEAD, OPTIONS')
  response.setHeader('Access-Control-Expose-Headers', 'content-range, range, content-type, x-supabase-api-version')

  if (request.method === 'OPTIONS') {
    response.writeHead(204).end()
    return
  }

  if (url.pathname === '/health') {
    response.writeHead(200, { 'Content-Type': 'text/plain' }).end('ok')
    return
  }

  if (url.pathname === '/__test/requests') {
    sendJson(response, 200, { authUserRequests, loginVerifierRequests, pinUpgradeRequests, concurrentCreateRequests, concurrentCreatedUserCount: concurrentCreatedUsers.size, concurrentLinkedAuthUserId: concurrentProfile?.auth_user_id || null, concurrentCompanyId: concurrentProfile?.company_id || null })
    return
  }

  if (url.pathname === '/__test/reset' && request.method === 'POST') {
    authUserRequests = 0
    allowValidOtp = false
    allowValidStaffLogin = false
    loginVerifierRequests = 0
    pinUpgradeRequests = 0
    currencyConfigured = ''
    fxRates = []
    activeAdmin = null
    concurrentFirstLogin = false
    concurrentCreateRequests = 0
    concurrentCreatedUsers = new Map()
    concurrentCreateBarrierResolve = null
    concurrentCreateBarrier = null
    concurrentProfile = { ...staffProfile }
    response.writeHead(204).end()
    return
  }

  if (url.pathname === '/__test/enable-valid-otp' && request.method === 'POST') {
    allowValidOtp = true
    response.writeHead(204).end()
    return
  }

  if (url.pathname === '/__test/enable-valid-staff-login' && request.method === 'POST') {
    allowValidStaffLogin = true
    response.writeHead(204).end()
    return
  }

  if (url.pathname === '/__test/enable-concurrent-first-login' && request.method === 'POST') {
    concurrentFirstLogin = true
    allowValidStaffLogin = true
    concurrentProfile = { ...staffProfile, auth_user_id: null }
    concurrentCreateBarrier = new Promise(resolve => { concurrentCreateBarrierResolve = resolve })
    response.writeHead(204).end()
    return
  }

  if (url.pathname === '/rest/v1/rpc/rpc_staff_login_rate_limit' && request.method === 'POST') {
    sendJson(response, 200, { allowed: true, retry_after: 0 })
    return
  }

  if (url.pathname === '/rest/v1/rpc/verify_staff_by_company' && request.method === 'POST') {
    const payload = await readJson(request)
    loginVerifierRequests += 1
    if (
      !allowValidStaffLogin ||
      payload?.p_admin_email !== 'owner@example.invalid' ||
      payload?.p_username !== 'Q' ||
      payload?.p_pin !== '1234'
    ) {
      sendJson(response, 200, { success: false, error: 'Invalid credentials' })
      return
    }
    sendJson(response, 200, { success: true, id: staffProfileId, company_id: staffCompanyId })
    return
  }

  if (url.pathname === '/rest/v1/rpc/rpc_upgrade_staff_pin_hash' && request.method === 'POST') {
    pinUpgradeRequests += 1
    const payload = await readJson(request)
    if (
      payload?.p_profile_id !== staffProfileId ||
      payload?.p_company_id !== staffCompanyId ||
      payload?.p_pin !== '1234'
    ) {
      sendJson(response, 200, { success: false })
      return
    }
    sendJson(response, 200, { success: true })
    return
  }

  if (url.pathname === '/rest/v1/rpc/rpc_reset_staff_login_rate_limit' && request.method === 'POST') {
    await readJson(request)
    sendJson(response, 200, null)
    return
  }

  if (url.pathname === '/auth/v1/token' && request.method === 'POST' && url.searchParams.get('grant_type') === 'password') {
    const payload = await readJson(request)
    const email = String(payload?.email || '').toLowerCase()
    const user = currencyUsers[email]
    if (!user || payload?.password !== 'Currency-E2E-Only!') {
      sendJson(response, 400, { error: 'invalid_grant', error_description: 'Invalid login credentials' })
      return
    }
    activeAdmin = user
    sendJson(response, 200, { access_token: `ci-${user.role}-${user.id}`, refresh_token: `refresh-${user.id}`, token_type: 'bearer', expires_in: 3600, expires_at: Math.floor(Date.now() / 1000) + 3600, user: { id: user.id, aud: 'authenticated', role: 'authenticated', email, app_metadata: {}, user_metadata: {} } })
    return
  }

  if (url.pathname === '/auth/v1/user') {
    authUserRequests += 1
    const user = currentCurrencyUser(request)
    if (user) {
      sendJson(response, 200, { id: user.id, aud: 'authenticated', role: 'authenticated', email: Object.keys(currencyUsers).find(email => currencyUsers[email] === user), app_metadata: {}, user_metadata: {} })
      return
    }
    if (request.headers.authorization === 'Bearer ci-staff-access-token') {
      sendJson(response, 200, staffUser)
      return
    }
    sendJson(response, 401, { code: 'invalid_token', message: 'Invalid or expired token' })
    return
  }

  if (url.pathname === '/rest/v1/profiles' && request.method === 'GET') {
    const user = currentCurrencyUser(request) || (request.headers.authorization ? activeAdmin : null)
    if (user) {
      sendJson(response, 200, [{ id: user.profileId, auth_user_id: user.id, company_id: currencyCompanyId, full_name: user.name, role: user.role, role_id: null, permissions: user.permissions, is_active: true, is_deleted: false, created_at: '2026-01-01T00:00:00Z' }])
      return
    }
    sendJson(response, 200, concurrentFirstLogin ? concurrentProfile : staffProfile)
    return
  }

  if (url.pathname === '/rest/v1/profiles' && request.method === 'PATCH' && concurrentFirstLogin) {
    const payload = await readJson(request)
    const params = url.searchParams
    const matches = params.get('id') === `eq.${staffProfileId}` &&
      params.get('company_id') === `eq.${staffCompanyId}` &&
      params.get('auth_user_id') === 'is.null' && concurrentProfile.auth_user_id === null
    if (!matches || !payload?.auth_user_id) {
      sendJson(response, 200, [])
      return
    }
    concurrentProfile = { ...concurrentProfile, auth_user_id: payload.auth_user_id }
    sendJson(response, 200, [{ auth_user_id: concurrentProfile.auth_user_id }])
    return
  }

  if (url.pathname === '/rest/v1/companies' && request.method === 'GET') {
    sendJson(response, 200, [{ id: currencyCompanyId, name: 'Currency E2E Company', admin_permission_ceiling: ['finance', 'employees', 'settings'] }])
    return
  }

  if (url.pathname === '/rest/v1/rpc/fn_has_manual_permission' && request.method === 'POST') {
    const user = currentCurrencyUser(request)
    const payload = await readJson(request)
    const required = Array.isArray(payload?.p_required_permissions) ? payload.p_required_permissions.map(String) : []
    const allowed = !!user && required.length > 0 && required.every(permission => {
      if (user.role === 'owner' || user.permissions.includes('all')) return true
      if (user.role === 'admin') {
        return user.permissions.includes(permission) && ['finance', 'employees', 'settings'].includes(permission)
      }
      return user.permissions.includes(permission)
    })
    sendJson(response, 200, allowed)
    return
  }

  if (url.pathname === '/rest/v1/rpc/fn_is_initial_owner_pin_change_required' && request.method === 'POST') {
    sendJson(response, 200, false)
    return
  }
  if (url.pathname === '/rest/v1/rpc/rpc_list_audit_trail' && request.method === 'POST') {
    const user = currentCurrencyUser(request)
    const payload = await readJson(request)
    if (!user || !(user.role === 'owner' || user.permissions.includes('audit_trail'))) {
      sendJson(response, 403, { message: 'Permission denied', code: '42501' })
      return
    }
    const events = [{
      event_id: 'e2e-audit-event-001',
      user_id: user.profileId,
      actor_name: user.name,
      actor_role: user.role,
      actor_auth_user_id: user.id,
      actor_attribution_status: 'recorded',
      request_id: 'e2e-request-001',
      event_name: 'POS_SALE_POSTED',
      payload_json: { transaction_id: 'TR-E2E-001', total_amount: 2500, reason: 'E2E audit evidence' },
      created_at: '2026-12-20T10:00:00.000Z',
      is_archived: false,
      archived_at: null,
      archive_reason: null,
    }]
    sendJson(response, 200, { company_timezone: 'Asia/Yangon', archived_count: 0, total_count: events.length, limit: payload?.p_limit || 50, offset: payload?.p_offset || 0, events })
    return
  }
  if (url.pathname === '/rest/v1/currency_master' && request.method === 'GET') {
    sendJson(response, 200, currencies)
    return
  }
  if (url.pathname === '/rest/v1/company_currency_settings' && request.method === 'GET') {
    sendJson(response, 200, currencyConfigured ? [{ functional_currency_code: currencyConfigured }] : [])
    return
  }
  if (url.pathname === '/rest/v1/fx_rates' && request.method === 'GET') {
    sendJson(response, 200, fxRates)
    return
  }
  if (url.pathname === '/rest/v1/rpc/rpc_owner_set_functional_currency' && request.method === 'POST') {
    const user = currentCurrencyUser(request)
    const payload = await readJson(request)
    if (!user || user.role !== 'owner' || currencyConfigured || !currencies.some(currency => currency.currency_code === payload?.p_currency_code)) {
      sendJson(response, 200, { success: false })
      return
    }
    currencyConfigured = payload.p_currency_code
    sendJson(response, 200, { success: true, functional_currency_code: currencyConfigured })
    return
  }
  if (url.pathname === '/rest/v1/rpc/rpc_submit_fx_rate' && request.method === 'POST') {
    const user = currentCurrencyUser(request)
    const payload = await readJson(request)
    if (!user || !user.permissions.includes('finance') || !currencyConfigured) {
      sendJson(response, 403, { message: 'Finance permission required' })
      return
    }
    const item = { id: `rate-${fxRates.length + 1}`, source_currency_code: payload.p_source_currency_code, functional_currency_code: currencyConfigured, effective_date: payload.p_effective_date, rate: payload.p_rate, rate_source: payload.p_rate_source, source_reference: payload.p_source_reference, status: 'pending', submitted_by: user.profileId, review_reason: null }
    fxRates.unshift(item)
    sendJson(response, 200, { success: true, fx_rate_id: item.id })
    return
  }
  if (url.pathname === '/rest/v1/rpc/rpc_review_fx_rate' && request.method === 'POST') {
    const user = currentCurrencyUser(request)
    const payload = await readJson(request)
    const item = fxRates.find(rate => rate.id === payload.p_fx_rate_id)
    if (!user || !user.permissions.includes('finance') || !item || item.submitted_by === user.profileId || item.status !== 'pending' || !String(payload.p_reason || '').trim()) {
      sendJson(response, 200, { success: false })
      return
    }
    item.status = payload.p_approve ? 'approved' : 'rejected'
    item.review_reason = payload.p_reason
    sendJson(response, 200, { success: true, status: item.status })
    return
  }

  if (url.pathname === '/auth/v1/admin/users' && request.method === 'POST' && concurrentFirstLogin) {
    const payload = await readJson(request)
    concurrentCreateRequests += 1
    if (concurrentCreateRequests === 2) concurrentCreateBarrierResolve?.()
    await concurrentCreateBarrier
    const email = String(payload?.email || '')
    if (concurrentCreatedUsers.has(email)) {
      sendJson(response, 422, { code: 'email_exists', message: 'User with this email address has already been registered' })
      return
    }
    const id = '99999999-9999-4999-8999-999999999999'
    const user = {
      id, aud: 'authenticated', role: 'authenticated', email,
      app_metadata: { erp2_staff_login: true },
      user_metadata: { erp2_staff_profile_id: staffProfileId },
    }
    concurrentCreatedUsers.set(email, user)
    // GoTrue create-user returns the user object directly; auth-js wraps it.
    sendJson(response, 200, user)
    return
  }

  if (url.pathname === '/auth/v1/admin/users/' + staffAuthUserId && request.method === 'GET') {
    sendJson(response, 200, { user: staffUser })
    return
  }
  if (url.pathname.startsWith('/auth/v1/admin/users/') && request.method === 'GET' && concurrentFirstLogin) {
    const id = url.pathname.split('/').pop()
    const user = [...concurrentCreatedUsers.values()].find(item => item.id === id)
    sendJson(response, user ? 200 : 404, user ? { user } : { code: 'user_not_found' })
    return
  }

  if (url.pathname === '/auth/v1/admin/generate_link' && request.method === 'POST') {
    const payload = await readJson(request)
    const generatedUser = concurrentFirstLogin
      ? concurrentCreatedUsers.get(String(payload?.email || ''))
      : staffUser
    if (payload?.type !== 'magiclink' || !generatedUser || (!concurrentFirstLogin && payload?.email !== staffUser.email)) {
      sendJson(response, 400, { message: 'Invalid magic link request' })
      return
    }
    // GoTrue's raw generate_link response is flat; auth-js transforms these
    // fields into data.properties and treats the remaining fields as data.user.
    sendJson(response, 200, {
      action_link: 'http://127.0.0.1:54321/auth/v1/verify?token=ci-valid-staff-otp',
      email_otp: '123456',
      hashed_token: 'ci-valid-staff-otp',
      redirect_to: '',
      verification_type: 'magiclink',
      ...generatedUser,
    })
    return
  }

  if (url.pathname === '/auth/v1/verify' && request.method === 'POST') {
    const payload = await readJson(request)
    if (!allowValidOtp || payload?.token_hash !== 'ci-valid-staff-otp' || payload?.type !== 'magiclink') {
      sendJson(response, 401, { code: 'otp_expired', message: 'Invalid or expired OTP' })
      return
    }
    sendJson(response, 200, {
      access_token: 'ci-staff-access-token',
      refresh_token: 'ci-staff-refresh-token',
      token_type: 'bearer',
      expires_in: 3600,
      expires_at: Math.floor(Date.now() / 1000) + 3600,
      user: staffUser,
    })
    return
  }

  sendJson(response, 404, { message: 'Not found', path: url.pathname })
})

server.listen(54321, '127.0.0.1')
