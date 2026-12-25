import { readFileSync } from 'node:fs'

const proxy = readFileSync('src/proxy.ts', 'utf8')
const sidebar = readFileSync('src/components/layout/Sidebar.tsx', 'utf8')
const aiExecute = readFileSync('src/app/api/ai/execute/route.ts', 'utf8')
// Strip line-comment prefixes before whitespace normalization so security-gate
// phrases can span adjacent documentation lines without matching "//".
const aiExecuteNormalized = aiExecute.replace(/^\\s*\\/\\/\\s?/gm, '').replace(/\\s+/g, ' ')
const supportRoutes = [
  'src/app/api/support/ai-config/route.ts',
  'src/app/api/support/message/route.ts',
  'src/app/api/support/pending-order/route.ts',
].map(path => readFileSync(path, 'utf8'))
const retiredAutomationRoutes = [
  'src/app/api/voice/gemini-sale/route.ts',
  'src/app/api/voice/commit-sale/route.ts',
  'src/app/api/voice/gemini-transcribe/route.ts',
  'src/app/api/stt/route.ts',
  'src/app/api/ai/tts/route.ts',
].map(path => readFileSync(path, 'utf8'))

const apiBlockIndex = proxy.indexOf('DISABLED_AI_API_PREFIXES.some')
const apiBypassIndex = proxy.indexOf("pathname.startsWith('/api')")
const pageBlockIndex = proxy.indexOf('DISABLED_AI_PAGE_PREFIXES.some')
const supabaseAuthIndex = proxy.indexOf('const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL')

const checks = [
  ['support API namespace is included in the disabled automation prefixes', proxy.includes("const DISABLED_AI_API_PREFIXES = ['/api/ai', '/api/voice', '/api/stt', '/api/support']")],
  ['API deny rule runs before the generic API bypass', apiBlockIndex >= 0 && apiBypassIndex > apiBlockIndex],
  ['disabled API prefixes enforce a path boundary', proxy.includes("normalizedPath === prefix || normalizedPath.startsWith(prefix + '/')")],
  ['disabled API responses are non-cacheable 404s', proxy.includes("status: 404, headers: { 'Cache-Control': 'no-store' }")],
  ['AI configuration and Voice POS pages are blocked before authenticated page routing', proxy.includes("const DISABLED_AI_PAGE_PREFIXES = ['/support/ai-config', '/voice-pos']") && pageBlockIndex >= 0 && pageBlockIndex < supabaseAuthIndex],
  ['AI configuration page is removed from the support navigation', !sidebar.includes("href: '/support/ai-config'")],
  ['AI Execute route independently returns a non-cacheable 404', aiExecute.includes("status: 404") && aiExecute.includes("'Cache-Control': 'no-store'")],
  ['AI Execute route does not parse or execute request payloads', !aiExecute.includes('req.json()') && !aiExecute.includes('.rpc(')],
  ['AI Execute route contains no privileged key, tenant, or actor fallback', !/SUPABASE_SERVICE_ROLE_KEY|COMPANY_ID|DEFAULT_STAFF_ID|staff_id/.test(aiExecute)],
  ['AI Execute route documents the security gates required before re-enablement', ['verified Supabase identity', 'server-derived company/actor context', 'per-action RBAC', 'tenant-scoped data validation', 'database-side authorization'].every(term => aiExecuteNormalized.includes(term))],
  ['support APIs remain covered by the global proxy matcher', proxy.includes("matcher: ['/((?!_next/static|_next/image|favicon.ico).*)']")],
  ['AI config, inbound support message, and pending-order handlers still exist for controlled future re-enablement', supportRoutes.every(source => source.includes('export async function'))],
  ['support handlers independently fail closed with non-cacheable 404 responses', supportRoutes.every(source => source.includes("status: 404") && source.includes("'Cache-Control': 'no-store'"))],
  ['retired support handlers contain no service-role client, database access, or request parsing', supportRoutes.every(source => !/(?:SUPABASE_SERVICE_ROLE_KEY|createClient\\(|\\.from\\(|\\.rpc\\(|req\\.json\\()/.test(source))],
  ['voice and speech handlers independently fail closed with non-cacheable 404 responses', retiredAutomationRoutes.every(source => source.includes('export async function POST()') && source.includes('status: 404') && source.includes("'Cache-Control': 'no-store'"))],
  ['retired voice and speech handlers contain no privileged database or provider credentials', retiredAutomationRoutes.every(source => !/(?:SUPABASE_SERVICE_ROLE_KEY|GEMINI_API_KEY|GOOGLE_AI_API_KEY|GROQ_API_KEY|createClient\\(|\\.from\\(|\\.rpc\\(|req\\.json\\(|req\\.formData\\()/.test(source))],
]

const failed = checks.filter(([, ok]) => !ok)
process.stdout.write(checks.map(([name, ok]) => `${ok ? 'PASS' : 'FAIL'} ${name}`).join(String.fromCharCode(10)) + String.fromCharCode(10))
if (failed.length) process.exit(1)
