import { createServer } from 'node:http'

let authUserRequests = 0
let allowValidOtp = false
let allowValidStaffLogin = false
let loginVerifierRequests = 0
let pinUpgradeRequests = 0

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
  response.setHeader('Access-Control-Allow-Headers', 'apikey, authorization, content-type, prefer, accept')
  response.setHeader('Access-Control-Allow-Methods', 'GET, POST, PATCH, OPTIONS')

  if (request.method === 'OPTIONS') {
    response.writeHead(204).end()
    return
  }

  if (url.pathname === '/health') {
    response.writeHead(200, { 'Content-Type': 'text/plain' }).end('ok')
    return
  }

  if (url.pathname === '/__test/requests') {
    sendJson(response, 200, { authUserRequests, loginVerifierRequests, pinUpgradeRequests })
    return
  }

  if (url.pathname === '/__test/reset' && request.method === 'POST') {
    authUserRequests = 0
    allowValidOtp = false
    allowValidStaffLogin = false
    loginVerifierRequests = 0
    pinUpgradeRequests = 0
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

  if (url.pathname === '/rest/v1/profiles' && request.method === 'GET') {
    sendJson(response, 200, staffProfile)
    return
  }

  if (url.pathname === '/auth/v1/admin/users/' + staffAuthUserId && request.method === 'GET') {
    sendJson(response, 200, { user: staffUser })
    return
  }

  if (url.pathname === '/auth/v1/admin/generate_link' && request.method === 'POST') {
    const payload = await readJson(request)
    if (payload?.type !== 'magiclink' || payload?.email !== staffUser.email) {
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
      ...staffUser,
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

  if (url.pathname === '/auth/v1/user') {
    authUserRequests += 1
    if (request.headers.authorization === 'Bearer ci-staff-access-token') {
      sendJson(response, 200, staffUser)
      return
    }
    sendJson(response, 401, { code: 'invalid_token', message: 'Invalid or expired token' })
    return
  }

  if (url.pathname === '/auth/v1/token') {
    sendJson(response, 400, { code: 'invalid_grant', message: 'Invalid refresh token' })
    return
  }

  sendJson(response, 404, { message: 'Not found', path: url.pathname })
})

server.listen(54321, '127.0.0.1')
