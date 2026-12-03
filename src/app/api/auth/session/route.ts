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
  console.error('[auth-session] failed:', {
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

  const accessToken = typeof body?.accessToken === 'string' ? body.accessToken : ''
  const refreshToken = typeof body?.refreshToken === 'string' ? body.refreshToken : ''
  if (!accessToken || !refreshToken || accessToken.length > 16384 || refreshToken.length > 16384) {
    return json({ error: 'Invalid session payload' }, 400)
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

  const { data: sessionData, error: sessionError } = await supabase.auth.setSession({
    access_token: accessToken,
    refresh_token: refreshToken,
  })
  if (sessionError || !sessionData.session) {
    logAuthFailure('setSession', sessionError)
    return json({ error: 'Unable to establish a secure session' }, 401)
  }

  // Verify the access token against Supabase Auth directly. The request cookie
  // adapter only reads incoming cookies and cannot observe cookies queued on
  // this response; using the Auth REST endpoint avoids relying on that adapter.
  let verifiedUser: { id?: string } | null = null
  try {
    const verifyResponse = await fetch(`${url}/auth/v1/user`, {
      method: 'GET',
      headers: { apikey: key, Authorization: `Bearer ${accessToken}` },
      cache: 'no-store',
    })
    if (verifyResponse.ok) verifiedUser = await verifyResponse.json()
    else {
      console.error('[auth-session] token verification rejected:', {
        status: verifyResponse.status,
      })
    }
  } catch (error) {
    logAuthFailure('verifyToken', error)
    return json({ error: 'Unable to verify the authenticated session' }, 503)
  }
  if (!verifiedUser?.id || verifiedUser.id !== sessionData.session.user.id) {
    return json({ error: 'Unable to verify the authenticated session' }, 401)
  }

  return response
}