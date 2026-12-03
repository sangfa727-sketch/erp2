import { createServerClient, type CookieOptions } from '@supabase/ssr'
import { NextRequest, NextResponse } from 'next/server'

export const runtime = 'nodejs'

function json(data: unknown, status = 200) {
  return NextResponse.json(data, {
    status,
    headers: { 'Cache-Control': 'no-store, max-age=0', Pragma: 'no-cache' },
  })
}

function logAuthFailure(stage: string, error: unknown) {
  const value = error as { code?: unknown; status?: unknown; name?: unknown } | null
  console.error('[staff-session] failed:', {
    stage,
    code: typeof value?.code === 'string' ? value.code : 'unknown',
    status: typeof value?.status === 'number' ? value.status : undefined,
    name: typeof value?.name === 'string' ? value.name : 'AuthError',
  })
}

export async function POST(request: NextRequest) {
  const origin = request.headers.get('origin')
  if (origin && new URL(origin).origin !== request.nextUrl.origin) {
    return json({ error: 'Invalid request origin' }, 403)
  }
  if (!request.headers.get('content-type')?.toLowerCase().includes('application/json')) {
    return json({ error: 'Invalid request' }, 415)
  }

  let body: any
  try {
    body = await request.json()
  } catch {
    return json({ error: 'Invalid request' }, 400)
  }

  const tokenHash = typeof body?.tokenHash === 'string' ? body.tokenHash : ''
  if (!tokenHash || tokenHash.length > 1024) {
    return json({ error: 'Invalid session token' }, 400)
  }

  const url = process.env.NEXT_PUBLIC_SUPABASE_URL
  const key = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY
  if (!url || !key) return json({ error: 'Authentication service is unavailable' }, 503)

  const response = json({ success: true })
  const supabase = createServerClient(url, key, {
    cookies: {
      getAll() {
        return request.cookies.getAll()
      },
      setAll(cookiesToSet: { name: string; value: string; options: CookieOptions }[]) {
        cookiesToSet.forEach(({ name, value, options }) => {
          response.cookies.set(name, value, options)
        })
      },
    },
  })

  const { data: otpData, error: otpError } = await supabase.auth.verifyOtp({
    token_hash: tokenHash,
    type: 'magiclink',
  })
  if (otpError || !otpData.session) {
    logAuthFailure('verifyOtp', otpError)
    return json({ error: 'Secure session could not be established' }, 401)
  }

  // Verify the JWT directly because queued response cookies are not visible
  // through the incoming request cookie adapter during this same request.
  const { data: userData, error: userError } = await supabase.auth.getUser(otpData.session.access_token)
  if (userError || !userData.user || userData.user.id !== otpData.session.user.id) {
    logAuthFailure('getUser', userError)
    return json({ error: 'Secure session could not be verified' }, 401)
  }

  return response
}