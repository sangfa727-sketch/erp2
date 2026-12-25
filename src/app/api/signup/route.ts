import { createHash } from 'crypto'
import { isIP } from 'net'
import { NextRequest, NextResponse } from 'next/server'
import { createClient } from '@supabase/supabase-js'
import { readBoundedRequestBody } from '@/lib/read-bounded-request-body'

export const runtime = 'nodejs'
export const dynamic = 'force-dynamic'

function getAdminClient() {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL
  const key = process.env.SUPABASE_SERVICE_ROLE_KEY
  if (!url || !key) return null
  return createClient(url, key, {
    auth: { autoRefreshToken: false, persistSession: false },
  })
}

function hashKey(value: string) {
  return createHash('sha256').update(value).digest('hex')
}

function getClientIp(req: NextRequest): string | null {
  // Never trust forwarding headers unless the deployment explicitly guarantees
  // that its edge/reverse proxy strips client-supplied values and overwrites x-real-ip.
  const trustedProxy =
    process.env.VERCEL === '1' || process.env.ERP2_TRUSTED_PROXY_HEADERS === 'true'
  if (!trustedProxy) return null
  const candidate = req.headers.get('x-real-ip')?.trim() || ''
  return isIP(candidate) ? candidate : null
}

function isValidEmail(value: string) {
  if (!value || value.length > 254 || /[\u0000-\u0020\u007F]/.test(value)) return false
  const parts = value.split('@')
  if (parts.length !== 2) return false
  const [local, domain] = parts
  if (
    !local ||
    local.length > 64 ||
    local.startsWith('.') ||
    local.endsWith('.') ||
    local.includes('..') ||
    !/^[a-z0-9.!#$%&'*+/=?^`{|}~_-]+$/i.test(local)
  ) return false
  if (!domain || domain.length > 253) return false
  const labels = domain.split('.')
  if (labels.length < 2 || labels.some(label =>
    !label || label.length > 63 ||
    !/^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$/i.test(label)
  )) return false
  return labels[labels.length - 1].length >= 2
}

function isDuplicateAuthIdentityError(error: any) {
  return error?.code === 'email_exists'
    || /already (?:been )?registered|already exists/i.test(String(error?.message || ''))
}

function json(data: unknown, status = 200) {
  return NextResponse.json(data, {
    status,
    headers: { 'Cache-Control': 'no-store, max-age=0', Pragma: 'no-cache' },
  })
}

async function removeAuthUser(admin: ReturnType<typeof getAdminClient>, userId: string) {
  if (!admin) return
  const { error } = await admin.auth.admin.deleteUser(userId)
  if (error) console.error('[signup] Auth cleanup failed:', error.code || 'unknown')
}

export async function POST(req: NextRequest) {
  try {
    const origin = req.headers.get('origin')
    if (origin) {
      try {
        if (new URL(origin).origin !== req.nextUrl.origin) {
          return json({ error: 'Invalid request origin' }, 403)
        }
      } catch {
        return json({ error: 'Invalid request origin' }, 403)
      }
    }

    if (!req.headers.get('content-type')?.toLowerCase().includes('application/json')) {
      return json({ error: 'Invalid request' }, 415)
    }

    const contentLength = Number(req.headers.get('content-length') || 0)
    if (!Number.isFinite(contentLength) || contentLength > 4096) {
      return json({ error: 'Invalid request size' }, 413)
    }

    const rawBody = await readBoundedRequestBody(req, 4096)
    if (rawBody === null) return json({ error: 'Invalid request size' }, 413)
    if (!rawBody) return json({ error: 'Invalid request' }, 400)

    let body: any
    try {
      body = JSON.parse(rawBody)
    } catch {
      return json({ error: 'Invalid request' }, 400)
    }
    if (!body || typeof body !== 'object' || Array.isArray(body)) {
      return json({ error: 'Invalid request' }, 400)
    }

    const email = typeof body.email === 'string' ? body.email.trim().toLowerCase() : ''
    const password = typeof body.password === 'string' ? body.password : ''
    const companyName = typeof body.companyName === 'string' ? body.companyName.trim() : ''
    const ownerUsername = typeof body.ownerUsername === 'string' ? body.ownerUsername.trim().toLowerCase() : ''

    if (!/^[a-z0-9][a-z0-9._-]{0,49}$/.test(ownerUsername)) {
      return json({ error: 'Owner Username မမှန်ပါ။ အင်္ဂလိပ်အက္ခရာ၊ ဂဏန်း၊ dot, underscore, hyphen များဖြင့် ၁ မှ ၅၀ လုံး ထည့်ပါ' }, 400)
    }
    if (!isValidEmail(email)) {
      return json({ error: 'Email လိပ်စာ မမှန်ပါ။ name@gmail.com သို့မဟုတ် name@company.com ပုံစံဖြင့် ပြန်စစ်ပါ' }, 400)
    }
    if (password.length < 6 || password.length > 128) {
      return json({ error: 'Password ကို အနည်းဆုံး ၆ လုံးနှင့် အများဆုံး ၁၂၈ လုံး ထည့်ပါ' }, 400)
    }
    if (
      companyName.length < 2 ||
      companyName.length > 120 ||
      /[\u0000-\u001F\u007F]/.test(companyName)
    ) {
      return json({ error: 'Company နာမည်ကို အနည်းဆုံး ၂ လုံး၊ အများဆုံး ၁၂၀ လုံး ထည့်ပါ' }, 400)
    }

    const admin = getAdminClient()
    if (!admin) {
      console.error('[signup] server configuration missing: service-role credentials')
      return json({ error: 'Signup ဝန်ဆောင်မှုကို ယခုမရရှိနိုင်ပါ' }, 503)
    }

    const ip = getClientIp(req)
    // Production signup must have a verified client IP so rotating email addresses
    // cannot bypass the endpoint-wide network rate limit. Self-hosted deployments
    // must set ERP2_TRUSTED_PROXY_HEADERS=true only behind a proxy that overwrites x-real-ip.
    if (process.env.NODE_ENV === 'production' && !ip) {
      console.error('[signup] trusted client IP unavailable; refusing public signup')
      return json({ error: 'Signup ဝန်ဆောင်မှုကို လုံခြုံစွာ အတည်ပြု၍မရပါ' }, 503)
    }
    const rateKeys = [hashKey('company-signup-email:' + email)]
    if (ip) rateKeys.push(hashKey('company-signup-ip:' + ip))

    const { data: limit, error: limitError } = await admin.rpc('rpc_staff_login_rate_limit', {
      p_keys: rateKeys,
      p_max_attempts: 6,
      p_window_seconds: 900,
    })
    if (limitError) {
      console.error('[signup] rate limiter unavailable:', limitError.code || 'unknown')
      return json({ error: 'Signup ဝန်ဆောင်မှုကို ယခုမရရှိနိုင်ပါ' }, 503)
    }
    if (limit?.allowed === false) {
      return json({
        error: 'ကြိုးစားမှုများလွန်းသည်။ ၁၅ မိနစ်ခန့်စောင့်ပြီး ပြန်ကြိုးစားပါ',
        retryAfter: limit.retry_after || 900,
      }, 429)
    }

    // Create the Auth identity first; the trusted server path below creates
    // the company and Owner profile. The app_metadata marker prevents a
    // future attached Auth trigger from creating a duplicate default company.
    const { data: authData, error: authError } = await admin.auth.admin.createUser({
      email,
      password,
      email_confirm: true,
      user_metadata: { full_name: companyName + ' Owner' },
      app_metadata: { erp2_signup_flow: 'api' },
    })

    if (authError || !authData?.user) {
      if (isDuplicateAuthIdentityError(authError)) {
        return json({ error: 'ဤ Email ဖြင့် အကောင့်ရှိပြီးသားဖြစ်သည်။ Login ဝင်ပါ သို့မဟုတ် Password ပြန်သတ်မှတ်ပါ' }, 409)
      }
      console.error('[signup] Auth user creation failed:', authError?.code || 'unknown')
      return json({ error: 'Auth အကောင့်ဖန်တီး၍မရပါ။ ပြန်ကြိုးစားပါ' }, 503)
    }

    // Company + Owner profile must commit in one database transaction.
    const { data: companyId, error: provisionError } = await admin.rpc('fn_signup_create_company', {
      p_auth_user_id: authData.user.id,
      p_company_name: companyName,
      p_full_name: companyName + ' Owner',
      p_owner_username: ownerUsername,
    })

    if (provisionError || !companyId) {
      await removeAuthUser(admin, authData.user.id)
      console.error('[signup] atomic company/Owner provisioning failed:', provisionError?.code || 'unknown')
      return json({ error: 'Owner အကောင့်ကို ပြီးစီးအောင် ဖန်တီး၍မရပါ။ ပြန်ကြိုးစားပါ' }, 503)
    }

    return json({
      success: true,
      company_id: companyId,
      user_id: authData.user.id,
    })
  } catch (error) {
    console.error('[signup] request failed:', error instanceof Error ? error.message : 'unknown')
    return json({ error: 'Signup မအောင်မြင်ပါ။ ပြန်ကြိုးစားပါ' }, 500)
  }
}
