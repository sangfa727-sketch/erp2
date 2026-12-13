import { readFileSync } from 'node:fs'

const proxy = readFileSync('src/proxy.ts', 'utf8')
const sidebar = readFileSync('src/components/layout/Sidebar.tsx', 'utf8')
const supportRoutes = [
  'src/app/api/support/ai-config/route.ts',
  'src/app/api/support/message/route.ts',
  'src/app/api/support/pending-order/route.ts',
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
  ['support APIs remain covered by the global proxy matcher', proxy.includes("matcher: ['/((?!_next/static|_next/image|favicon.ico).*)']")],
  ['AI config, inbound support message, and pending-order handlers still exist for controlled future re-enablement', supportRoutes.every(source => source.includes('export async function'))],
]

const failed = checks.filter(([, ok]) => !ok)
for (const [name, ok] of checks) process.stdout.write(`${ok ? 'PASS' : 'FAIL'} ${name}\n`)
if (failed.length) process.exit(1)
