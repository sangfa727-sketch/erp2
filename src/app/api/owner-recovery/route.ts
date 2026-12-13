import { createServerClient, type CookieOptions } from '@supabase/ssr'
import { NextRequest, NextResponse } from 'next/server'

export const runtime = 'nodejs'
export const dynamic = 'force-dynamic'

const OPERATOR_AUTH_ID = '29d00970-86e9-476e-bf30-939d0de22a20'
const OPERATOR_EMAIL = 'sangfa727@gmail.com'
const TARGET_EMAILS = new Set([
  'hnin08576@gmail.com',
  'jnsaiifa@gmail.com',
  'kolynn.mdy@gmail.com',
  'thureinwin051796@gmail.com',
  'khin1988@gmail.com',
])

function json(body: unknown, status = 200) {
  return NextResponse.json(body, {
    status,
    headers: { 'Cache-Control': 'private, no-store, max-age=0', Pragma: 'no-cache', Vary: 'Cookie' },
  })
}

export async function POST(request: NextRequest) {
  const origin = request.headers.get('origin')
  if (!origin) return json({ error: 'Request origin is required' }, 403)
  if (origin) {
    try {
      if (new URL(origin).origin !== request.nextUrl.origin) return json({ error: 'Invalid request origin' }, 403)
    } catch {
      return json({ error: 'Invalid request origin' }, 403)
    }
  }

  if (!request.headers.get('content-type')?.toLowerCase().includes('application/json')) {
    return json({ error: 'Invalid request' }, 415)
  }
  const length = Number(request.headers.get('content-length') || 0)
  if (length > 2048) return json({ error: 'Request too large' }, 413)

  let parsedBody: unknown
  try {
    const raw = await request.text()
    if (raw.length > 2048) return json({ error: 'Request too large' }, 413)
    parsedBody = JSON.parse(raw)
  } catch {
    return json({ error: 'Invalid JSON body' }, 400)
  }
  if (!parsedBody || typeof parsedBody !== 'object' || Array.isArray(parsedBody)) {
    return json({ error: 'Invalid request body' }, 400)
  }
  const targetEmail = (parsedBody as { target_email?: unknown }).target_email
  const email = typeof targetEmail === 'string' ? targetEmail.trim().toLowerCase() : ''
  if (!TARGET_EMAILS.has(email)) return json({ error: 'Target is not in the approved list' }, 400)

  const url = process.env.NEXT_PUBLIC_SUPABASE_URL
  const anonKey = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY
  if (!url || !anonKey) return json({ error: 'Authentication service unavailable' }, 503)

  const supabase = createServerClient(url, anonKey, {
    cookies: {
      get(name: string) { return request.cookies.get(name)?.value },
      set(_name: string, _value: string, _options: CookieOptions) {},
      remove(_name: string, _options: CookieOptions) {},
    },
  })

  const { data: { user }, error: userError } = await supabase.auth.getUser()
  if (userError || !user || user.id !== OPERATOR_AUTH_ID ||
      user.email?.toLowerCase() !== OPERATOR_EMAIL) {
    return json({ error: 'Operator account is not authorized' }, 403)
  }
  const { data: { session }, error: sessionError } = await supabase.auth.getSession()
  if (sessionError || !session?.access_token) return json({ error: 'Active login session required' }, 401)

  try {
    const response = await fetch(`${url}/functions/v1/trusted-owner-promotion`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${session.access_token}`,
        apikey: anonKey,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({ target_email: email }),
      cache: 'no-store',
    })
    const result = await response.json().catch(() => ({}))
    return json(result, response.status)
  } catch {
    return json({ error: 'Owner recovery service could not be reached' }, 502)
  }
}
