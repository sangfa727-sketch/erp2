import { readFileSync } from 'node:fs'
import assert from 'node:assert/strict'

const route = readFileSync(new URL('../src/app/api/ai/pos/route.ts', import.meta.url), 'utf8')

assert.match(route, /export async function POST\(\)/, 'Legacy AI POS route must expose only the retired handler')
assert.match(route, /status:\s*410/, 'Legacy AI POS route must fail closed with HTTP 410')
assert.match(route, /ENDPOINT_RETIRED/, 'Legacy AI POS route must return a stable retirement code')
assert.match(route, /Cache-Control['"]:\s*'private, no-store, max-age=0'/, 'Retired endpoint responses must not be cached')
for (const forbidden of [
  'SUPABASE_SERVICE_ROLE_KEY',
  'createClient(',
  'rpc_post_pos_sale_from_draft',
  'set_staff_company',
  'req.json(',
  'company_id',
]) {
  assert.ok(!route.includes(forbidden), `Retired AI POS route must not contain privileged or caller-controlled flow: ${forbidden}`)
}

console.log('AI POS route security contract: PASS')
