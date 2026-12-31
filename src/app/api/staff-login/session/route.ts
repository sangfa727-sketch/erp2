import { createServerClient } from '@supabase/ssr'
import { NextRequest, NextResponse } from 'next/server'
import { readBoundedRequestBody } from '@/lib/read-bounded-request-body'

export const runtime = 'nodejs'

function json(data: unknown, status = 200) {
  return NextResponse.json(data, {
    status,
    headers: { 'Cache-Control': 'no-store, max-age=0', Pragma: 'no-cache' },
  })
}

function safeErrorCategory(message: unknown) {
  if (typeof message !== 'string') return 'unavailable'
  const value = message.toLowerCase()
  if (/fetch failed|network error|failed to fetch/.test(value)) return 'network'
  if (/timeout|timed out|aborted/.test(value)) return 'timeout'
  if (/enotfound|dns/.test(value)) return 'dns'
  if (/econnreset|connection reset|econnrefused/.test(value)) return 'connection'
  if (/expired/.test(value)) return 'expired'
  if (/invalid.*(otp|token)|otp.*invalid/.test(value)) return 'invalid_token'
  return 'other'
}

function safeErrorCode(value: unknown) {
  return typeof value === 'string' && /^[A-Za-z0-9_-]{1,40}$/.test(value)
    ? value
    : 'unknown'
}

function logAuthFailure(stage: string, error: unknown, startedAt: number) {
  const value = error && typeof error === 'object'
    ? error as { code?: unknown; status?: unknown; name?: unknown; message?: unknown; cause?: unknown }
    : null
  const cause = value?.cause && typeof value.cause === 'object'
    ? value.cause as { code?: unknown; name?: unknown; message?: unknown }
    : null
  console.error('[staff-session] failed:', {
    stage,
    code: safeErrorCode(value?.code),
    status: typeof value?.status === 'number' ? value.status : undefined,
    name: typeof value?.name === 'string' && /^[A-Za-z0-9_-]{1,40}$/.test(value.name)
      ? value.name
      : 'AuthError',
    category: safeErrorCategory(value?.message),
    cause_code: safeErrorCode(cause?.code),
    cause_name: typeof cause?.name === 'string' && /^[A-Za-z0-9_-]{1,40}$/.test(cause.name)
      ? cause.name
      : 'unknown',
    cause_category: safeErrorCategory(cause?.message),
    duration_ms: Math.max(0, Math.round(performance.now() - startedAt)),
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
      getAll() {
        return request.cookies.getAll()
      },
      setAll(cookiesToSet, headers) {
        cookiesToSet.forEach(({ name, value, options }) => response.cookies.set(name, value, options))
        Object.entries(headers ?? {}).forEach(([name, value]) => response.headers.set(name, value))
      },
    },
  })

  const verifyStartedAt = performance.now()
  let otpResult: Awaited<ReturnType<typeof supabase.auth.verifyOtp>>
  try {
    otpResult = await supabase.auth.verifyOtp({
      token_hash: tokenHash,
      type: 'magiclink',
    })
  } catch (error) {
    logAuthFailure('verifyOtp', error, verifyStartedAt)
    return json({ error: 'Secure session could not be established' }, 503)
  }
  const { data: otpData, error: otpError } = otpResult
  if (otpError || !otpData.session) {
    logAuthFailure('verifyOtp', otpError ?? { name: 'MissingSession' }, verifyStartedAt)
    return json({ error: 'Secure session could not be established' }, 401)
  }

  // Verify the access token against Supabase Auth directly. The request cookie
  // adapter only reads incoming cookies and cannot observe cookies queued on
  // this response; using the Auth REST endpoint avoids relying on that adapter.
  let verifiedUser: { id?: string } | null = null
  const tokenVerifyStartedAt = performance.now()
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
    logAuthFailure('verifyToken', error, tokenVerifyStartedAt)
    return json({ error: 'Secure session could not be verified' }, 503)
  }
  if (!verifiedUser?.id || verifiedUser.id !== otpData.session.user.id) {
    return json({ error: 'Secure session could not be verified' }, 401)
  }

  return response
}
