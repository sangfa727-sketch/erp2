import { readFileSync } from 'node:fs'
import assert from 'node:assert/strict'

const route = readFileSync(new URL('../src/app/api/voice/parse/route.ts', import.meta.url), 'utf8')
const voicePos = readFileSync(new URL('../src/app/voice-pos/page.tsx', import.meta.url), 'utf8')

assert.match(route, /export async function POST\(\)/, 'Retired voice parse route must expose only the retired handler')
assert.match(route, /status:\s*410/, 'Retired voice parse route must return HTTP 410')
assert.match(route, /ENDPOINT_RETIRED/, 'Retired voice parse route must return a stable retirement code')
assert.match(route, /Cache-Control['"]:\s*'private, no-store, max-age=0'/, 'Retired endpoint responses must not be cached')

for (const forbidden of [
  'SUPABASE_SERVICE_ROLE_KEY',
  '@supabase/supabase-js',
  'createClient(',
  'parseSaleFromTranscript',
  'company_id',
  'req.json(',
  'request.json(',
]) {
  assert.ok(!route.includes(forbidden), `Retired route must not contain privileged access or caller-controlled tenant input: ${forbidden}`)
}

assert.match(voicePos, /\/api\/voice\/gemini-sale/, 'Active Voice POS flow must continue using the authenticated Gemini sale route')
assert.match(voicePos, /\/api\/voice\/commit-sale/, 'Active Voice POS flow must continue using the authenticated sale commit route')

console.log('PASS: legacy voice parse endpoint fails closed without service-role access; active Voice POS flow remains wired to its authenticated endpoints')
