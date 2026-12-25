import { createHash, randomBytes } from 'crypto'
import { isIP } from 'net'
import { NextRequest, NextResponse } from 'next/server'
import { createClient } from '@supabase/supabase-js'
import { readBoundedRequestBody } from '@/lib/read-bounded-request-body'

export const runtime = 'nodejs'

function getAdminClient() {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL
  const key = process.env.SUPABASE_SERVICE_ROLE_KEY
  if (!url || !key) return null
  return createClient(url, key, {
    auth: { persistSession: false, autoRefreshToken: false },
  })
}

function hashKey(value: string) {
  return createHash('sha256').update(value).digest('hex')
}

function isAuthUserUuid(value: unknown): value is string {
  return typeof value === 'string'
    && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(value)
}

function isDuplicateAuthIdentityError(error: any) {
  return error?.code === 'email_exists'
    || /already (?:been )?registered|already exists/i.test(String(error?.message || ''))
}

function getClientIp(req: NextRequest): string | null {
  // Forwarding headers are attacker-controlled unless the deployment explicitly
  // confirms that a trusted reverse proxy overwrites them.
  const trustedProxy =
    process.env.VERCEL === '1' || process.env.ERP2_TRUSTED_PROXY_HEADERS === 'true'
  if (!trustedProxy) return null
  const candidate = req.headers.get('x-real-ip')?.trim() || ''
  return isIP(candidate) ? candidate : null
}

function json(data: unknown, status = 200) {
  return NextResponse.json(data, {
    status,
    headers: { 'Cache-Control': 'no-store, max-age=0', Pragma: 'no-cache' },
  })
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

    // This public credential endpoint must reject oversized bodies before JSON parsing.
    const contentLength = Number(req.headers.get('content-length') || 0)
    if (!Number.isFinite(contentLength) || contentLength > 4096) {
      return json({ error: 'Invalid request size' }, 413)
    }

    const rawBody = await readBoundedRequestBody(req, 4096)
    if (rawBody === null || !rawBody) {
      return json({ error: 'Invalid request size' }, 413)
    }
    const body = JSON.parse(rawBody)
    if (!body || typeof body !== 'object' || Array.isArray(body)) {
      return json({ error: 'Invalid request' }, 400)
    }

    const action = typeof body?.action === 'string' ? body.action : ''
    const adminEmail = typeof body?.adminEmail === 'string' ? body.adminEmail.trim().toLowerCase() : ''

    if (!adminEmail || adminEmail.length > 254 || /[\u0000-\u001F\u007F]/.test(adminEmail)) {
      return json({ error: 'အချက်အလက် မမှန်ကန်ပါ' }, 400)
    }

    const admin = getAdminClient()
    if (!admin) {
      console.error('[staff-login] server configuration missing: service-role credentials')
      return json({ error: 'Staff Login ဝန်ဆောင်မှုကို ဒီ Deployment မှာ မဖွင့်ထားသေးပါ။ Admin ကို ဆက်သွယ်ပါ။' }, 503)
    }
    const ip = getClientIp(req)

    if (action === 'lookup') {
      const lookupRateKeys = [hashKey('staff-company-lookup-email:' + adminEmail)]
      if (ip) lookupRateKeys.push(hashKey('staff-company-lookup-ip:' + ip))
      const { data: limit, error: limitError } = await admin.rpc('rpc_staff_login_rate_limit', {
        p_keys: lookupRateKeys, p_max_attempts: 30, p_window_seconds: 900,
      })
      if (limitError) return json({ error: 'Login service မရရှိနိုင်ပါ' }, 503)
      if (limit?.allowed === false) {
        return json({ error: 'ကြိုးစားမှုများလွန်းသည်။ ခဏစောင့်ပြီး ပြန်ကြိုးစားပါ', retryAfter: limit.retry_after }, 429)
      }

      const { data, error } = await admin.rpc('get_company_by_admin_email', { p_email: adminEmail })
      if (error) return json({ error: 'Company ကို စစ်ဆေး၍မရပါ' }, 503)
      if (!data?.found) return json({ found: false }, 404)
      return json({
        found: true,
        companyName: data.company_name || '',
        logoUrl: data.logo_url || '',
      })
    }

    if (action !== 'login') return json({ error: 'Invalid request' }, 400)

    const username = typeof body?.username === 'string' ? body.username.trim() : ''
    const pin = typeof body?.pin === 'string' ? body.pin : ''
    if (!username || username.length > 100 || !/^\d{4}$/.test(pin)) {
      return json({ error: 'Username သို့မဟုတ် PIN မှားနေသည်' }, 400)
    }

    const identityKey = hashKey('staff-login-identity:' + adminEmail + ':' + username.toLowerCase())
    const rateKeys = [identityKey]
    if (ip) rateKeys.push(hashKey('staff-login-ip:' + ip))
    const { data: limit, error: limitError } = await admin.rpc('rpc_staff_login_rate_limit', {
      p_keys: rateKeys, p_max_attempts: 10, p_window_seconds: 900,
    })
    if (limitError) return json({ error: 'Login service မရရှိနိုင်ပါ' }, 503)
    if (limit?.allowed === false) {
      return json({ error: 'ကြိုးစားမှုများလွန်းသည်။ ခဏစောင့်ပြီး ပြန်ကြိုးစားပါ', retryAfter: limit.retry_after }, 429)
    }

    // This SECURITY DEFINER credential verifier is no longer exposed to browser/anon callers.
    const { data: verified, error: verifyError } = await admin.rpc('verify_staff_by_company', {
      p_admin_email: adminEmail,
      p_username: username,
      p_pin: pin,
    })
    if (verifyError) {
      // Do not misreport a database/RPC outage as a bad PIN.
      console.error('[staff-login] verifier unavailable:', verifyError.code || 'unknown')
      return json({ error: 'Login service မရရှိနိုင်ပါ။ ခဏစောင့်ပြီး ပြန်ကြိုးစားပါ' }, 503)
    }
    if (!verified?.success || !verified?.id) {
      if (verified?.error === 'Too many login attempts') {
        return json({
          error: 'ကြိုးစားမှုများလွန်းသည်။ ခဏစောင့်ပြီး ပြန်ကြိုးစားပါ',
          retryAfter: verified.retry_after || 900,
        }, 429)
      }
      return json({ error: 'Username သို့မဟုတ် PIN မှားနေသည်' }, 401)
    }

    // Upgrade a legacy plaintext PIN immediately after successful verification.
    // The database RPC re-checks the credential under a row lock and is service-role only.
    const { data: pinUpgrade, error: pinUpgradeError } = await admin.rpc('rpc_upgrade_staff_pin_hash', {
      p_profile_id: verified.id,
      p_company_id: verified.company_id,
      p_pin: pin,
    })
    if (pinUpgradeError) {
      console.error('[staff-login] PIN hash upgrade unavailable:', pinUpgradeError.code || 'unknown')
      return json({ error: 'PIN လုံခြုံရေးကို အတည်ပြု၍မရပါ။ ပြန်ကြိုးစားပါ' }, 503)
    }
    if (!pinUpgrade?.success) {
      return json({ error: 'Username သို့မဟုတ် PIN မှားနေသည်' }, 401)
    }

    const { data: profile, error: profileError } = await admin
      .from('profiles')
      .select('id, auth_user_id, company_id, full_name, role, role_id, permissions, is_active, is_deleted')
      .eq('id', verified.id)
      .eq('company_id', verified.company_id)
      .maybeSingle()

    if (profileError) {
      console.error('[staff-login] profile lookup unavailable:', profileError.code || 'unknown')
      return json({ error: 'Staff account ကို စစ်ဆေး၍မရပါ။ ပြန်ကြိုးစားပါ' }, 503)
    }
    if (
      !profile ||
      profile.company_id !== verified.company_id ||
      profile.is_active === false ||
      profile.is_deleted === true
    ) {
      return json({ error: 'အကောင့်ကို အသုံးပြု၍မရပါ' }, 403)
    }

    // Owner, Admin, and Staff share the company-email + username + PIN flow.
    // Owner receives unrestricted permissions; Admin remains capped by the Owner ceiling.
    const normalizedRole = String(profile.role || '').trim().toLowerCase()

    let ceiling: string[] = []
    if (normalizedRole === 'admin') {
      const { data: company, error: companyError } = await admin
        .from('companies')
        .select('admin_permission_ceiling')
        .eq('id', profile.company_id)
        .maybeSingle()
      if (companyError || !Array.isArray(company?.admin_permission_ceiling)) {
        return json({ error: 'Permission ကို စစ်ဆေး၍မရပါ' }, 503)
      }
      ceiling = company.admin_permission_ceiling.filter((permission: unknown): permission is string => typeof permission === 'string' && permission !== 'all' && permission !== 'dashboard')
    }
    let assignedPermissions: string[] = []
    if (Array.isArray(profile.permissions)) {
      assignedPermissions = profile.permissions.filter((permission: unknown): permission is string => typeof permission === 'string')
    } else if (profile.role_id) {
      const { data: assignedRole, error: roleError } = await admin
        .from('roles')
        .select('permissions')
        .eq('id', profile.role_id)
        .or(`company_id.eq.${profile.company_id},company_id.is.null`)
        .maybeSingle()
      if (roleError) return json({ error: 'Staff permissions ကို စစ်ဆေး၍မရပါ' }, 503)
      assignedPermissions = Array.isArray(assignedRole?.permissions)
        ? assignedRole.permissions.filter((permission: unknown): permission is string => typeof permission === 'string')
        : []
    }
    const effectivePermissions = normalizedRole === 'owner'
      ? ['all']
      : normalizedRole === 'admin'
        ? ['dashboard', ...assignedPermissions.filter(permission => ceiling.includes(permission))]
        : ['dashboard', ...assignedPermissions]

    // Ensure each active staff profile has its own Supabase Auth identity.
    // Legacy profiles without an auth.users row receive a non-deliverable internal identity.
    let authUserId = profile.auth_user_id
    let authUser: any = null
    if (authUserId && isAuthUserUuid(authUserId)) {
      const { data: existing, error: existingError } = await admin.auth.admin.getUserById(authUserId)
      // Do not replace an existing identity during a transient Auth API failure.
      const missingUser = existingError?.status === 404 || existingError?.code === 'user_not_found'
      if (existingError && !missingUser) {
        return json({ error: 'Auth identity ကို စစ်ဆေး၍မရပါ။ ပြန်ကြိုးစားပါ' }, 503)
      }
      authUser = existing?.user || null
    }
    // Invalid legacy text references are treated as orphaned links, not passed to
    // getUserById (which rejects non-UUID values and previously blocked staff login).

    let preGeneratedMagicLink: any = null
    if (!authUser?.email) {
      const oldAuthUserId = authUserId
      const internalEmail = 'staff-' + profile.id + '@staff.erp2.invalid'
      const temporaryPassword = randomBytes(48).toString('base64url')
      const { data: created, error: createError } = await admin.auth.admin.createUser({
        email: internalEmail,
        password: temporaryPassword,
        email_confirm: true,
        user_metadata: { erp2_staff_profile_id: profile.id },
        app_metadata: { erp2_staff_login: true },
      })

      if (createError || !created?.user) {
        // A concurrent first login may already have provisioned and linked this identity.
        const { data: latestProfile, error: latestProfileError } = await admin
          .from('profiles')
          .select('auth_user_id')
          .eq('id', profile.id)
          .eq('company_id', profile.company_id)
          .maybeSingle()
        if (
          latestProfile?.auth_user_id &&
          latestProfile.auth_user_id !== oldAuthUserId &&
          isAuthUserUuid(latestProfile.auth_user_id)
        ) {
          const { data: latestAuth, error: latestAuthError } = await admin.auth.admin.getUserById(latestProfile.auth_user_id)
          if (!latestAuthError) {
            authUser = latestAuth?.user || null
            authUserId = latestProfile.auth_user_id
          }
        }

        // Recover an Auth user created by a prior/concurrent request that failed
        // before persisting profiles.auth_user_id. Only accept the exact profile
        // metadata written by this trusted provisioning route.
        if (!authUser?.email && isDuplicateAuthIdentityError(createError)) {
          const { data: recoveredLink, error: recoverError } = await admin.auth.admin.generateLink({
            type: 'magiclink',
            email: internalEmail,
          })
          const recoveredUser = recoveredLink?.user
          if (
            !recoverError &&
            recoveredUser?.id &&
            recoveredUser.user_metadata?.erp2_staff_profile_id === profile.id &&
            recoveredUser.app_metadata?.erp2_staff_login === true
          ) {
            const recoveryQuery = admin
              .from('profiles')
              .update({ auth_user_id: recoveredUser.id })
              .eq('id', profile.id)
              .eq('company_id', profile.company_id)
            const guardedRecovery = oldAuthUserId === null
              ? recoveryQuery.is('auth_user_id', null)
              : recoveryQuery.eq('auth_user_id', oldAuthUserId)
            const { data: recoveredProfile } = await guardedRecovery
              .select('auth_user_id')
              .maybeSingle()

            if (recoveredProfile?.auth_user_id === recoveredUser.id) {
              authUser = recoveredUser
              authUserId = recoveredUser.id
              preGeneratedMagicLink = recoveredLink
            } else {
              const { data: latestAfterRecovery, error: latestAfterRecoveryError } = await admin
                .from('profiles')
                .select('auth_user_id')
                .eq('id', profile.id)
                .eq('company_id', profile.company_id)
                .maybeSingle()
              if (latestAfterRecovery?.auth_user_id === recoveredUser.id) {
                authUser = recoveredUser
                authUserId = recoveredUser.id
                preGeneratedMagicLink = recoveredLink
              } else if (
                !latestAfterRecoveryError &&
                latestAfterRecovery?.auth_user_id &&
                isAuthUserUuid(latestAfterRecovery.auth_user_id)
              ) {
                const { data: latestAuth, error: latestAuthError } = await admin.auth.admin.getUserById(latestAfterRecovery.auth_user_id)
                if (!latestAuthError) {
                  authUser = latestAuth?.user || null
                  authUserId = latestAfterRecovery.auth_user_id
                }
              }
            }
          }
        }

        if (!authUser?.email) {
          // A failed read is not evidence that the new Auth user is unlinked;
          // leave it recoverable by the deterministic internal email on retry.
          console.error('[staff-login] identity provisioning recovery pending:', latestProfileError?.code || createError?.code || 'unknown')
          return json({ error: 'Staff Auth identity ဖန်တီး၍မရပါ။ ပြန်ကြိုးစားပါ' }, 503)
        }
      } else {
        const linkQuery = admin
          .from('profiles')
          .update({ auth_user_id: created.user.id })
          .eq('id', profile.id)
          .eq('company_id', profile.company_id)
        // PostgREST requires IS NULL, not EQ NULL, for legacy unlinked profiles.
        const guardedLinkQuery = oldAuthUserId === null
          ? linkQuery.is('auth_user_id', null)
          : linkQuery.eq('auth_user_id', oldAuthUserId)
        const { data: linkedProfile, error: linkError } = await guardedLinkQuery
          .select('auth_user_id')
          .maybeSingle()

        if (linkError || !linkedProfile) {
          const { data: latestProfile, error: latestProfileError } = await admin
            .from('profiles')
            .select('auth_user_id')
            .eq('id', profile.id)
            .eq('company_id', profile.company_id)
            .maybeSingle()

          if (latestProfile?.auth_user_id === created.user.id) {
            // The guarded update committed but its response was lost; keep the linked user.
            authUser = created.user
            authUserId = created.user.id
          } else if (
            latestProfile?.auth_user_id &&
            latestProfile.auth_user_id !== oldAuthUserId &&
            isAuthUserUuid(latestProfile.auth_user_id)
          ) {
            const { data: latestAuth } = await admin.auth.admin.getUserById(latestProfile.auth_user_id)
            authUser = latestAuth?.user || null
            authUserId = latestProfile.auth_user_id
          } else if (!latestProfileError && latestProfile?.auth_user_id === oldAuthUserId) {
            // Retry once when the profile still has the exact legacy link we read earlier.
            const retryQuery = admin
              .from('profiles')
              .update({ auth_user_id: created.user.id })
              .eq('id', profile.id)
              .eq('company_id', profile.company_id)
            const guardedRetry = oldAuthUserId === null
              ? retryQuery.is('auth_user_id', null)
              : retryQuery.eq('auth_user_id', oldAuthUserId)
            const { data: retryLinked } = await guardedRetry.select('auth_user_id').maybeSingle()
            if (retryLinked?.auth_user_id === created.user.id) {
              authUser = created.user
              authUserId = created.user.id
            }
          }

          if (!authUser?.email) {
            // Do not delete the new Auth user if the DB read failed: it may already be linked.
            if (!latestProfileError && latestProfile?.auth_user_id !== created.user.id) {
              await admin.auth.admin.deleteUser(created.user.id)
            }
            return json({ error: 'Staff Auth identity ချိတ်ဆက်၍မရပါ။ ပြန်ကြိုးစားပါ' }, 503)
          }
        } else {
          authUserId = created.user.id
          authUser = created.user
        }
      }
    }

    if (!authUser?.email || (authUser.banned_until && new Date(authUser.banned_until).getTime() > Date.now())) {
      return json({ error: 'အကောင့်ကို အသုံးပြု၍မရပါ' }, 403)
    }

    // When a user carries ERP2 Staff binding metadata, it must identify this exact
    // profile. Keep metadata-free legacy Auth users working until they are migrated,
    // but never accept a partial or mismatched Staff binding.
    const linkedStaffProfileId = authUser.user_metadata?.erp2_staff_profile_id
    const hasStaffBindingMetadata =
      linkedStaffProfileId !== undefined || authUser.app_metadata?.erp2_staff_login !== undefined
    const isInternalStaffIdentity = String(authUser.email).endsWith('@staff.erp2.invalid')
    if (
      (hasStaffBindingMetadata && (
        linkedStaffProfileId !== profile.id || authUser.app_metadata?.erp2_staff_login !== true
      )) ||
      (isInternalStaffIdentity && (
        linkedStaffProfileId !== profile.id || authUser.app_metadata?.erp2_staff_login !== true
      ))
    ) {
      console.error('[staff-login] Auth identity binding mismatch:', { profileId: profile.id })
      return json({ error: 'Staff Auth identity နှင့် Profile ချိတ်ဆက်မှု မမှန်ကန်ပါ' }, 403)
    }
    const { data: link, error: linkError } = preGeneratedMagicLink
      ? { data: preGeneratedMagicLink, error: null }
      : await admin.auth.admin.generateLink({
          type: 'magiclink',
          email: authUser.email,
        })
    const tokenHash = link?.properties?.hashed_token
    if (linkError || !tokenHash) {
      return json({ error: 'Secure session ဖန်တီး၍မရပါ' }, 503)
    }

    // Reset only this identity's counter. Keep the shared IP counter intact so a
    // successful login from one account cannot clear failed attempts by other users.
    await admin.rpc('rpc_reset_staff_login_rate_limit', { p_keys: [identityKey] })

    return json({
      success: true,
      tokenHash,
      tokenType: 'magiclink',
      profile: {
        id: profile.id,
        name: profile.full_name,
        role: profile.role,
        role_id: profile.role_id,
        permissions: effectivePermissions,
        company_id: profile.company_id,
      },
    })
  } catch (error) {
    console.error('[staff-login] request failed:', error instanceof Error ? error.message : 'unknown')
    return json({ error: 'Login မအောင်မြင်ပါ။ ပြန်ကြိုးစားပါ' }, 500)
  }
}
