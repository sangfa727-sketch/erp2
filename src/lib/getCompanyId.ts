// Resolve company context from the active session. Never reuse a company ID
// across accounts: a module-global cache can otherwise leak stale tenant context
// after logout/login or switching between staff and admin sessions.
let cachedCompanyId: string | null = null
let cachedSessionKey: string | null = null
let cacheTs = 0
const CACHE_TTL = 60 * 1000 // short-lived, session-scoped cache only

function clearCache() {
  cachedCompanyId = null
  cachedSessionKey = null
  cacheTs = 0
}

function clearInvalidStaffSession() {
  localStorage.removeItem('staff_session')
  document.cookie = 'staff_session=; path=/; max-age=0; SameSite=Lax'
  clearCache()
}

export async function getCompanyId(): Promise<string> {
  if (typeof window === 'undefined') return ''

  // Tenant identity comes only from the verified Supabase Auth user.
  // localStorage staff_session is display metadata and is never an authorization source.
  // Admin auth: resolve tenant from the authenticated user's profile. Never
  // silently fall back to a previously cached tenant when lookup fails.
  try {
    const { createClient } = await import('@/lib/supabase')
    const supabase = createClient()
    const { data: { user }, error: authError } = await supabase.auth.getUser()
    if (authError || !user) {
      clearCache()
      return ''
    }

    const sessionKey = 'auth:' + user.id
    if (cachedCompanyId && cachedSessionKey === sessionKey && Date.now() - cacheTs < CACHE_TTL) {
      return cachedCompanyId
    }

    const { data, error } = await supabase
      .from('profiles')
      .select('company_id')
      .eq('auth_user_id', user.id)
      .eq('is_deleted', false)
      .eq('is_active', true)
      .maybeSingle()

    if (error || !data?.company_id) {
      clearCache()
      if (error) console.error('[CompanyContext] profile lookup failed:', error.message)
      return ''
    }

    cachedCompanyId = data.company_id
    cachedSessionKey = sessionKey
    cacheTs = Date.now()
    return data.company_id
  } catch (error) {
    clearCache()
    console.error('[CompanyContext] unable to resolve company context:', error)
    return ''
  }
}

export function clearCompanyIdCache() {
  clearCache()
}
