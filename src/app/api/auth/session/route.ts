import { createServerClient, type CookieOptions } from '@supabase/ssr'
import { createClient as createSupabaseClient } from '@supabase/supabase-js'
import { NextRequest, NextResponse } from 'next/server'
import { readBoundedRequestBody } from '@/lib/read-bounded-request-body'

export const runtime = 'nodejs'

function json(data: unknown, status = 200) {
  return NextResponse.json(data, {
    status,
    headers: {
      'Cache-Control': 'private, no-store, max-age=0',
      Pragma: 'no-cache',
      Vary: 'Cookie',
    },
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

  const contentLengthHeader = request.headers.get('content-length')
  if (contentLengthHeader !== null) {
    const contentLength = Number(contentLengthHeader)
    if (!Number.isFinite(contentLength) || contentLength > 4096) {
      return json({ error: 'Invalid request size' }, 413)
    }
  }

  let body: { email?: unknown; password?: unknown }
  try {
    const rawBody = await readBoundedRequestBody(request, 4096)
    if (rawBody === null || !rawBody) return json({ error: 'Invalid request size' }, 413)
    body = JSON.parse(rawBody)
  } catch {
    return json({ error: 'Invalid request' }, 400)
  }

  const email = typeof body?.email === 'string' ? body.email.trim().toLowerCase() : ''
  const password = typeof body?.password === 'string' ? body.password : ''
  if (
    !email ||
    email.length > 254 ||
    /[\u0000-\u001F\u007F]/.test(email) ||
    !password ||
    password.length > 1024
  ) {
    return json({ error: 'Email သို့မဟုတ် Password မမှန်ကန်ပါ' }, 400)
  }

  const url = process.env.NEXT_PUBLIC_SUPABASE_URL
  const key = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY
  if (!url || !key) return json({ error: 'Authentication service is unavailable' }, 503)

  // Authenticate only on the server. Do not create a competing browser session
  // that can race the SSR cookie refresh-token rotation.
  const authClient = createSupabaseClient(url, key, {
    auth: {
      persistSession: false,
      autoRefreshToken: false,
      detectSessionInUrl: false,
    },
  })

  const { data: authData, error: authError } = await authClient.auth.signInWithPassword({
    email,
    password,
  })
  if (authError || !authData.session || !authData.user) {
    logAuthFailure('signInWithPassword', authError)
    return json({ error: 'Email သို့မဟုတ် Password မှားနေသည်' }, 401)
  }

  const response = json({ success: true })
  const sessionClient = createServerClient(url, key, {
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

  const { data: sessionData, error: sessionError } = await sessionClient.auth.setSession({
    access_token: authData.session.access_token,
    refresh_token: authData.session.refresh_token,
  })
  if (sessionError || !sessionData.session || sessionData.session.user.id !== authData.user.id) {
    logAuthFailure('setSession', sessionError)
    return json({ error: 'Secure session မတည်ဆောက်နိုင်ပါ။ ပြန်ကြိုးစားပါ။' }, 503)
  }

  return response
}
