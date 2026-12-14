import { createClient } from '@/lib/supabase'

export type AuthProfileContext = {
  userId: string
  companyId: string
  fullName: string
  role: string
  roleId: string | null
  permissions: string[]
  assignedPermissions: string[]
  permissionCeiling: string[]
  isAdmin: boolean
  isOwner: boolean
}

const CACHE_TTL_MS = 15_000

let cachedContext: { userId: string; value: AuthProfileContext; expiresAt: number } | null = null
let pendingContext: Promise<AuthProfileContext | null> | null = null
let pendingUserId: string | null = null
let generation = 0
let authListenerAttached = false
let permissionEventAttached = false

export function invalidateAuthProfileContext() {
  generation += 1
  cachedContext = null
  pendingContext = null
  pendingUserId = null
}

function attachInvalidationListeners(supabase: ReturnType<typeof createClient>) {
  if (!authListenerAttached) {
    supabase.auth.onAuthStateChange((event) => {
      if (event === 'SIGNED_IN' || event === 'SIGNED_OUT' || event === 'USER_UPDATED' || event === 'PASSWORD_RECOVERY') {
        invalidateAuthProfileContext()
      }
    })
    authListenerAttached = true
  }

  if (!permissionEventAttached && typeof window !== 'undefined') {
    window.addEventListener('permissions-updated', invalidateAuthProfileContext)
    permissionEventAttached = true
  }
}

/**
 * Resolve the authenticated user's company and effective permissions once for
 * the shared Sidebar, Dashboard and company-context helpers. Requests are
 * deduplicated and the short cache is keyed by the active Supabase user ID.
 *
 * This cache is for client rendering/data minimization only. Middleware, RLS,
 * RPCs and server-side authorization remain the security boundary.
 */
export async function getAuthProfileContext(force = false): Promise<AuthProfileContext | null> {
  const supabase = createClient()
  attachInvalidationListeners(supabase)

  try {
    const { data: { session }, error: sessionError } = await supabase.auth.getSession()
    const sessionUserId = session?.user?.id || null

    if (sessionError || !sessionUserId) {
      invalidateAuthProfileContext()
      return null
    }

    if (
      !force &&
      cachedContext &&
      cachedContext.userId === sessionUserId &&
      cachedContext.expiresAt > Date.now()
    ) {
      return cachedContext.value
    }

    if (pendingContext && pendingUserId === sessionUserId) return pendingContext

    const requestGeneration = generation
    const request = (async (): Promise<AuthProfileContext | null> => {
      const { data: { user }, error: userError } = await supabase.auth.getUser()
      if (userError || !user || user.id !== sessionUserId) return null

      const { data: profile, error: profileError } = await supabase
        .from('profiles')
        .select('company_id,full_name,role,role_id,permissions')
        .eq('auth_user_id', user.id)
        .eq('is_deleted', false)
        .eq('is_active', true)
        .order('created_at', { ascending: true })
        .order('id', { ascending: true })
        .limit(1)
        .maybeSingle()

      if (profileError || !profile?.company_id) return null
      const { data: pinChangeRequired, error: pinGateError } = await supabase.rpc('fn_is_initial_owner_pin_change_required')
      if (pinGateError || pinChangeRequired === true) return null

      const role = String(profile.role || '').trim().toLowerCase()
      const isOwner = role === 'owner'
      const isAdmin = role === 'admin'
      let permissions: string[] = []
      let assignedPermissions: string[] = []
      let permissionCeiling: string[] = []

      if (isOwner) {
        permissions = ['all']
        assignedPermissions = ['all']
        permissionCeiling = ['all']
      } else {
        let ceiling: string[] = []
        if (isAdmin) {
          const { data: company, error: companyError } = await supabase
            .from('companies')
            .select('admin_permission_ceiling')
            .eq('id', profile.company_id)
            .maybeSingle()
          if (companyError || !Array.isArray(company?.admin_permission_ceiling)) return null
          ceiling = company.admin_permission_ceiling.filter((value: unknown): value is string => typeof value === 'string' && value !== 'all' && value !== 'dashboard')
        }
        permissionCeiling = ceiling
        assignedPermissions = []
        if (Array.isArray(profile.permissions)) {
          assignedPermissions = profile.permissions.filter((value: unknown): value is string => typeof value === 'string')
        } else if (profile.role_id) {
          const { data: assignedRole, error: roleError } = await supabase
            .from('roles')
            .select('permissions')
            .eq('id', profile.role_id)
            .or(`company_id.eq.${profile.company_id},company_id.is.null`)
            .maybeSingle()
          if (roleError) return null
          if (Array.isArray(assignedRole?.permissions)) {
            assignedPermissions = assignedRole.permissions.filter((value: unknown): value is string => typeof value === 'string')
          }
        }
        permissions = isAdmin
          ? ['dashboard', ...assignedPermissions.filter(permission => ceiling.includes(permission))]
          : ['dashboard', ...assignedPermissions]
      }

      return {
        userId: user.id,
        companyId: profile.company_id,
        fullName: profile.full_name || '',
        role,
        roleId: profile.role_id || null,
        permissions,
        assignedPermissions,
        permissionCeiling,
        isAdmin,
        isOwner,
      }
    })()

    pendingContext = request
    pendingUserId = sessionUserId

    try {
      const value = await request
      if (requestGeneration === generation && value) {
        cachedContext = {
          userId: sessionUserId,
          value,
          expiresAt: Date.now() + CACHE_TTL_MS,
        }
      }
      return value
    } finally {
      if (pendingContext === request) {
        pendingContext = null
        pendingUserId = null
      }
    }
  } catch (error) {
    console.error('[AuthProfileContext] lookup failed:', error)
    return null
  }
}
