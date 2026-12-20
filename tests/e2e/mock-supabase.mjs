import { createServer } from 'node:http'

let authUserRequests = 0

const server = createServer((request, response) => {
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
    response.writeHead(200, { 'Content-Type': 'application/json' })
      .end(JSON.stringify({ authUserRequests }))
    return
  }

  if (url.pathname === '/__test/reset' && request.method === 'POST') {
    authUserRequests = 0
    response.writeHead(204).end()
    return
  }

  if (url.pathname === '/auth/v1/user') {
    authUserRequests += 1
    response.writeHead(401, { 'Content-Type': 'application/json' })
      .end(JSON.stringify({ code: 'invalid_token', message: 'Invalid or expired token' }))
    return
  }

  if (url.pathname === '/auth/v1/token') {
    response.writeHead(400, { 'Content-Type': 'application/json' })
      .end(JSON.stringify({ code: 'invalid_grant', message: 'Invalid refresh token' }))
    return
  }

  response.writeHead(404, { 'Content-Type': 'application/json' })
    .end(JSON.stringify({ message: 'Not found' }))
})

server.listen(54321, '127.0.0.1')
