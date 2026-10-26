// Resolve company context from the active session. Never reuse a company ID
// across accounts: a module-global 30-minute cache caused stale tenant context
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

export async function getCompanyId(): Promise<string> {
  if (typeof window === 'undefined') return ''

  // Staff sessions carry their own tenant context. Validate expiry and key the
  // cache by the exact session so a different staff login cannot inherit it.
  const staffSession = localStorage.getItem('staff_session')
  if (staffSession) {
    try {
      const sess = JSON.parse(staffSession)
      if (sess.expiresAt && Date.now() >= Number(sess.expiresAt)) {
        localStorage.removeItem('staff_session')
        document.cookie = 'staff_session=; path=/; max-age=0'
      } else if (typeof sess.company_id === 'string' && sess.company_id) {
        const sessionKey = 'staff:' + String(sess.auth_user_id || sess.user_id || sess.username || sess.company_id)
        if (cachedCompanyId && cachedSessionKey === sessionKey && Date.now() - cacheTs < CACHE_TTL) {
          return cachedCompanyId
        }
        cachedCompanyId = sess.company_id
        cachedSessionKey = sessionKey
        cacheTs = Date.now()
        return sess.company_id
      }
    } catch {
      localStorage.removeItem('staff_session')
      document.cookie = 'staff_session=; path=/; max-age=0'
    }
  }

  // Admin auth: resolve tenant from the authenticated user's profile every
  // time the session identity changes; do not silently swallow lookup errors
  // into a previously cached company's ID.
  try {
    const { createClient } = await import('@/lib/supabase')
    const supabase = createClient()
    const { data: { user }, error: authError } = await supabase.auth.getUser()
    if (authError || !user) {
      clearCache()
      return ''
    }

    const sessionKey = 'admin:' + user.id
    if (cachedCompanyId && cachedSessionKey === sessionKey && Date.now() - cacheTs < CACHE_TTL) {
      return cachedCompanyId
    }

    const { data, error } = await supabase
      .from('profiles')
      .select('company_id')
      .eq('auth_user_id', user.id)
      .eq('is_deleted', false)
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
