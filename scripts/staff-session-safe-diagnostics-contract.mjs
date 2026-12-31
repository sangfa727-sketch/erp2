import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const session = readFileSync('src/app/api/staff-login/session/route.ts', 'utf8')

assert.match(session, /function safeErrorCategory/,
  'Auth failures must be mapped to fixed, non-sensitive diagnostic categories')
assert.match(session, /category: safeErrorCategory\(value\?\.message\)/,
  'Error messages must never be logged verbatim')
assert.match(session, /cause_category: safeErrorCategory\(cause\?\.message\)/,
  'Nested cause messages must never be logged verbatim')
assert.match(session, /cause_code: safeErrorCode\(cause\?\.code\)/,
  'Safe cause codes should be captured for network diagnosis')
assert.match(session, /duration_ms:/,
  'Auth exchange duration must be captured')
assert.match(session, /performance\.now\(\)/,
  'Timing must use a monotonic clock')
assert.doesNotMatch(session, /console\.error\([^\n]*(?:tokenHash|access_token|refresh_token|email|pin)/i,
  'Auth diagnostics must not log tokens, email addresses, or PINs')
assert.doesNotMatch(session, /message:\s*value\?\.message|cause_message:\s*cause\?\.message/,
  'Raw Auth or network error messages must never be logged')
assert.match(session, /logAuthFailure\('verifyOtp', otpError \?\? \{ name: 'MissingSession' \}, verifyStartedAt\)/,
  'Missing session responses must be distinguishable from explicit Auth errors')

console.log('Staff session safe diagnostics contract: PASS')
