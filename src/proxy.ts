import { createServerClient } from '@supabase/ssr'
import { NextResponse } from 'next/server'
import type { NextRequest } from 'next/server'

const PUBLIC_PATHS = [
  '/',
  '/login',
  '/staff-login',
  '/forgot-password',
  '/reset-password',
  '/signup',
  '/premium',
  '/classic',
  '/unauthorized',
]

// AI and voice automation remain disabled while Stailla ships manual-first.
const DISABLED_AI_API_PREFIXES = ['/api/ai', '/api/voice', '/api/stt', '/api/support']
const DISABLED_AI_PAGE_PREFIXES = ['/support/ai-config', '/voice-pos']

const ROUTE_PERMISSIONS: Array<[string, string]> = [
  ['/pos', 'pos'],
  ['/admin/products', 'products'],
  ['/inventory', 'inventory'],
  ['/grn', 'grn'],
  ['/customers', 'customers'],
  ['/suppliers', 'suppliers'],
  ['/employees', 'employees'],
  ['/purchases', 'purchases'],
  ['/shipments', 'shipments'],
  ['/damaged-stock', 'damaged_stock'],
  ['/finance/bank-accounts', 'bank_accounts'],
  ['/finance/money-flow', 'money_flow'],
  ['/finance/ar', 'ar'],
  ['/finance/ap', 'ap'],
  ['/expenses', 'expenses'],
  ['/sales-return', 'sales_return'],
  ['/reports/sales', 'reports'],
  ['/audit', 'audit_trail'],
  ['/support/chat', 'support_chat'],
  ['/support/tickets', 'support_tickets'],
  ['/support/pending-orders', 'support_orders'],
  ['/support/contacts', 'support_contacts'],
  ['/settings', 'settings'],
]

function requiredPermission(pathname: string) {
  return ROUTE_PERMISSIONS.find(([path]) =>
    pathname === path || pathname.startsWith(path + '/')
  )?.[1] || null
}

function copyCookies(from: NextResponse, to: NextResponse) {
  from.cookies.getAll().forEach(cookie => to.cookies.set(cookie))
  for (const header of ['Cache-Control', 'Expires', 'Pragma']) {
    const value = from.headers.get(header)
    if (value) to.headers.set(header, value)
  }
  return to
}

export async function proxy(request: NextRequest) {
  const { pathname } = request.nextUrl
  const normalizedPath = pathname.replace(/\/+$/, '') || '/'
  if (DISABLED_AI_API_PREFIXES.some(prefix => normalizedPath === prefix || normalizedPath.startsWith(prefix + '/'))) {
    return NextResponse.json(
      { ok: false, error: 'AI and support automation are currently disabled' },
      { status: 404, headers: { 'Cache-Control': 'no-store' } },
    )
  }
  if (DISABLED_AI_PAGE_PREFIXES.some(prefix => normalizedPath === prefix || normalizedPath.startsWith(prefix + '/'))) {
    return new NextResponse('Not Found', { status: 404, headers: { 'Cache-Control': 'no-store' } })
  }


  // Static files and API routes use their own authorization boundaries.
  if (pathname.startsWith('/_next') || pathname.startsWith('/api') || pathname.includes('.')) {
    return NextResponse.next()
  }

  if (PUBLIC_PATHS.some(path => pathname === path || pathname.startsWith(path + '/'))) {
    const isAuthPage = ['/login', '/staff-login', '/signup'].includes(pathname)
    // Do not redirect based on cookie presence: stale/expired Supabase cookies
    // are not proof of an authenticated session and can create a login redirect loop.
    // Login pages independently check the real Supabase session before redirecting.
    const response = NextResponse.next()
    if (isAuthPage) {
      response.headers.set('Cache-Control', 'no-store, no-cache, must-revalidate, max-age=0')
      response.headers.set('Pragma', 'no-cache')
    }
    return response
  }

  const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL
  const supabaseAnonKey = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY
  if (!supabaseUrl || !supabaseAnonKey) {
    return new NextResponse('Authentication service is unavailable', { status: 503 })
  }

  let response = NextResponse.next({ request })
  const supabase = createServerClient(supabaseUrl, supabaseAnonKey, {
    cookies: {
      getAll() {
        return request.cookies.getAll()
      },
      setAll(cookiesToSet, headers) {
        cookiesToSet.forEach(({ name, value }) => request.cookies.set(name, value))
        const nextResponse = NextResponse.next({ request })
        response.cookies.getAll().forEach(cookie => nextResponse.cookies.set(cookie))
        cookiesToSet.forEach(({ name, value, options }) => nextResponse.cookies.set(name, value, options))
        Object.entries(headers ?? {}).forEach(([name, value]) => nextResponse.headers.set(name, value))
        response = nextResponse
      },
    },
  })

  // Validate the actual Supabase identity; cookie presence alone is not authentication.
  const { data: { user }, error: authError } = await supabase.auth.getUser()
  if (authError || !user) {
    // Admin and Staff share Supabase Auth, but they have separate login entry
    // points. Never send an unauthenticated Admin dashboard request to the
    // Staff company-email lookup screen.
    const redirect = NextResponse.redirect(new URL('/login', request.url))
    return copyCookies(response, redirect)
  }

  // Authenticated workspace pages contain tenant-specific data. Prevent the
  // browser from treating protected HTML as a reusable HTTP cache entry.
  response.headers.set('Cache-Control', 'private, no-store, no-cache, must-revalidate, max-age=0')
  response.headers.set('Pragma', 'no-cache')

  const permissionKey = requiredPermission(pathname)

  const { data: profile, error: profileError } = await supabase
    .from('profiles')
    .select('company_id, role, role_id, permissions')
    .eq('auth_user_id', user.id)
    .eq('is_deleted', false)
    .eq('is_active', true)
    .order('created_at', { ascending: true })
    .order('id', { ascending: true })
    .limit(1)
    .maybeSingle()

  if (profileError || !profile) {
    // A missing/unreadable profile is an authorization/context failure, not a
    // reason to ask for Staff credentials. Keep the two login flows separate.
    const redirect = NextResponse.redirect(new URL('/unauthorized?reason=profile', request.url))
    return copyCookies(response, redirect)
  }

  const role = String(profile.role || '').trim().toLowerCase()
  const { data: pinChangeRequired, error: pinGateError } = await supabase.rpc('fn_is_initial_owner_pin_change_required')
  if (pinGateError) return new NextResponse('Authentication security check is unavailable', { status: 503 })
  if (pinChangeRequired && (role !== 'owner' || normalizedPath !== '/change-pin')) {
    const redirect = NextResponse.redirect(new URL('/change-pin', request.url))
    return copyCookies(response, redirect)
  }
  if (!pinChangeRequired && normalizedPath === '/change-pin') {
    const redirect = NextResponse.redirect(new URL('/dashboard', request.url))
    return copyCookies(response, redirect)
  }
  if (normalizedPath === '/change-pin' || !permissionKey) return response
  if (role === 'owner') return response

  let ceiling: string[] = []
  if (role === 'admin') {
    const { data: company, error: companyError } = await supabase
      .from('companies')
      .select('admin_permission_ceiling')
      .eq('id', profile.company_id)
      .maybeSingle()
    if (companyError || !Array.isArray(company?.admin_permission_ceiling)) {
      return new NextResponse('Permission service is unavailable', { status: 503 })
    }
    ceiling = company.admin_permission_ceiling.filter((permission: unknown): permission is string => typeof permission === 'string' && permission !== 'all' && permission !== 'dashboard')
  }
  let assignedPermissions: string[] = []
  if (Array.isArray(profile.permissions)) {
    assignedPermissions = profile.permissions.filter((permission: unknown): permission is string => typeof permission === 'string')
  } else if (profile.role_id) {
    const { data: assignedRole, error: roleError } = await supabase
      .from('roles')
      .select('permissions')
      .eq('id', profile.role_id)
      .or(`company_id.eq.${profile.company_id},company_id.is.null`)
      .maybeSingle()
    if (roleError) {
      return new NextResponse('Permission service is unavailable', { status: 503 })
    }
    assignedPermissions = Array.isArray(assignedRole?.permissions)
      ? assignedRole.permissions.filter((permission: unknown): permission is string => typeof permission === 'string')
      : []
  }
  const permissions = role === 'admin'
    ? ['dashboard', ...assignedPermissions.filter(permission => ceiling.includes(permission))]
    : ['dashboard', ...assignedPermissions]

  // Settings is available through its own grant. Employees permission opens
  // Staff controls; Finance permission opens the Currency tab only. Sidebar
  // and Settings tab visibility enforce the same role-specific boundaries.
  const hasRequiredPermission = permissions.includes('all')
    || permissions.includes(permissionKey)
    || (role === 'admin' && permissionKey === 'settings' && (permissions.includes('employees') || permissions.includes('finance')))
  if (!hasRequiredPermission) {
    const redirect = NextResponse.redirect(new URL('/unauthorized', request.url))
    return copyCookies(response, redirect)
  }

  return response
}

export const config = {
  matcher: ['/((?!_next/static|_next/image|favicon.ico).*)'],
}
