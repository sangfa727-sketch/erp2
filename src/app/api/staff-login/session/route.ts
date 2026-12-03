import { createServerClient, type CookieOptions } from '@supabase/ssr'
import { NextRequest, NextResponse } from 'next/server'
import { readBoundedRequestBody } from '@/lib/read-bounded-request-body'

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
  if (origin) {
    try {
      if (new URL(origin).origin !== request.nextUrl.origin) {
        return json({ error: 'Invalid request origin' }, 403)
      }
    } catch {
      return json({ error: 'Invalid request origin' }, 403)
    }
  }
  if (!request.headers.get('content-type')?.toLowerCase().includes('application/json')) {
    return json({ error: 'Invalid request' }, 415)
  }

  // Bound the request before parsing it; Content-Length alone is not trusted
  // because chunked requests may omit that header.
  const contentLengthHeader = request.headers.get('content-length')
  if (contentLengthHeader !== null) {
    const contentLength = Number(contentLengthHeader)
    if (!Number.isFinite(contentLength) || contentLength > 2048) {
      return json({ error: 'Invalid request size' }, 413)
    }
  }

  let body: unknown
  try {
    const rawBody = await readBoundedRequestBody(request, 2048)
    if (rawBody === null || !rawBody) {
      return json({ error: 'Invalid request size' }, 413)
    }
    body = JSON.parse(rawBody)
  } catch {
    return json({ error: 'Invalid request' }, 400)
  }

  const tokenHash =
    body && typeof body === 'object' && 'tokenHash' in body && typeof body.tokenHash === 'string'
      ? body.tokenHash
      : ''
  if (!tokenHash || tokenHash.length > 1024 || Array.from(tokenHash).some(char => {
    const code = char.charCodeAt(0)
    return code < 32 || code === 127
  })) {
    return json({ error: 'Invalid session token' }, 400)
  }

  const url = process.env.NEXT_PUBLIC_SUPABASE_URL
  const key = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY
  if (!url || !key) return json({ error: 'Authentication service is unavailable' }, 503)

  const response = json({ success: true })
  const supabase = createServerClient(url, key, {
    cookies: {
      // @supabase/ssr 0.3.x requires the legacy get/set/remove adapter.
      get(name: string) {
        return request.cookies.get(name)?.value
      },
      set(name: string, value: string, options: CookieOptions) {
        response.cookies.set(name, value, options)
      },
      remove(name: string, options: CookieOptions) {
        response.cookies.set(name, '', { ...options, maxAge: 0 })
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

  // Verify the access token against Supabase Auth directly. The request cookie
  // adapter only reads incoming cookies and cannot observe cookies queued on
  // this response; using the Auth REST endpoint avoids relying on that adapter.
  let verifiedUser: { id?: string } | null = null
  try {
    const verifyResponse = await fetch(`${url}/auth/v1/user`, {
      method: 'GET',
      headers: {
        apikey: key,
        Authorization: `Bearer ${otpData.session.access_token}`,
      },
      cache: 'no-store',
    })
    if (verifyResponse.ok) verifiedUser = await verifyResponse.json()
    else {
      console.error('[staff-session] token verification rejected:', {
        status: verifyResponse.status,
      })
    }
  } catch (error) {
    logAuthFailure('verifyToken', error)
    return json({ error: 'Secure session could not be verified' }, 503)
  }
  if (!verifiedUser?.id || verifiedUser.id !== otpData.session.user.id) {
    return json({ error: 'Secure session could not be verified' }, 401)
  }

  return response
}