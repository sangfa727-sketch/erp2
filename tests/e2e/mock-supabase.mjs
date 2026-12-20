import { createServer } from 'node:http'

let authUserRequests = 0
let allowValidOtp = false

const staffUser = {
  id: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  aud: 'authenticated',
  role: 'authenticated',
  email: 'staff-test@staff.erp2.invalid',
  app_metadata: { erp2_staff_login: true },
  user_metadata: { erp2_staff_profile_id: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb' },
}

function sendJson(response, status, body) {
  response.writeHead(status, { 'Content-Type': 'application/json' })
    .end(JSON.stringify(body))
}

const server = createServer(async (request, response) => {
  const url = new URL(request.url || '/', 'http://127.0.0.1:54321')
  response.setHeader('Cache-Control', 'no-store')
  response.setHeader('Access-Control-Allow-Origin', '*')
  response.setHeader('Access-Control-Allow-Headers', 'apikey, authorization, content-type')
  response.setHeader('Access-Control-Allow-Methods', 'GET, POST, OPTIONS')

  if (request.method === 'OPTIONS') {
    response.writeHead(204).end()
    return
  }

  if (url.pathname === '/health') {
    response.writeHead(200, { 'Content-Type': 'text/plain' }).end('ok')
    return
  }

  if (url.pathname === '/__test/requests') {
    sendJson(response, 200, { authUserRequests })
    return
  }

  if (url.pathname === '/__test/reset' && request.method === 'POST') {
    authUserRequests = 0
    allowValidOtp = false
    response.writeHead(204).end()
    return
  }

  if (url.pathname === '/__test/enable-valid-otp' && request.method === 'POST') {
    allowValidOtp = true
    response.writeHead(204).end()
    return
  }

  if (url.pathname === '/auth/v1/verify' && request.method === 'POST') {
    let body = ''
    for await (const chunk of request) body += chunk
    let payload = null
    try { payload = JSON.parse(body) } catch {}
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
    if (request.headers.get?.('authorization') === 'Bearer ci-staff-access-token' ||
        request.headers.authorization === 'Bearer ci-staff-access-token') {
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

  sendJson(response, 404, { message: 'Not found' })
})

server.listen(54321, '127.0.0.1')
