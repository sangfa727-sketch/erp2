import { NextResponse } from 'next/server'
import type { NextRequest } from 'next/server'

const PUBLIC_PATHS = [
  '/',
  '/login',
  '/staff-login',
  '/forgot-password',
  '/reset-password',
  '/signup',
]

export function middleware(request: NextRequest) {
  const { pathname } = request.nextUrl

  // Public paths - skip protected-route checks, but keep auth-page UX behavior reachable.
  if (PUBLIC_PATHS.some(p => pathname === p || pathname.startsWith(p + '/'))) {
    const isAuthPage = ['/login', '/staff-login', '/signup'].includes(pathname)

    // Cookie presence is only a navigation hint; server-side Auth and RLS remain
    // the authorization boundary for protected data and actions.
    const cookies = request.cookies.getAll()
    const hasAdminAuth = cookies.some(c =>
      c.name.includes('auth-token') || c.name.includes('access-token') || c.name.startsWith('sb-')
    )
    if ((pathname === '/login' || pathname === '/staff-login') && hasAdminAuth) {
      return NextResponse.redirect(new URL('/dashboard', request.url))
    }

    const response = NextResponse.next()
    if (isAuthPage) {
      response.headers.set('Cache-Control', 'no-store, no-cache, must-revalidate, max-age=0')
      response.headers.set('Pragma', 'no-cache')
    }
    return response
  }

  // Static files - skip
  if (pathname.startsWith('/_next') || pathname.startsWith('/api') || 
      pathname.includes('.') ) {
    return NextResponse.next()
  }

  // All users, including staff PIN users, must have a Supabase Auth cookie.
  const cookies = request.cookies.getAll()
  const hasAdminAuth = cookies.some(c =>
    c.name.includes('auth-token') ||
    c.name.includes('access-token') ||
    c.name.startsWith('sb-')
  )

  if (!hasAdminAuth) {
    return NextResponse.redirect(new URL('/staff-login', request.url))
  }

  return NextResponse.next()
}

export const config = {
  matcher: ['/((?!_next/static|_next/image|favicon.ico).*)'],
}
