'use client'

import { usePathname } from 'next/navigation'
import { useEffect } from 'react'
import { createClient } from '@/lib/supabase'
import { PersistentShellContext, WorkspaceShell } from './AppLayout'
import StaillaTransitionGate from './StaillaTransitionGate'

const STANDALONE_ROUTES = new Set([
  '/',
  '/premium',
  '/login',
  '/staff-login',
  '/signup',
  '/forgot-password',
  '/reset-password',
  '/unauthorized',
  '/change-pin',
  '/pos/receipt',
])

export default function AppShell({ children }: { children: React.ReactNode }) {
  const pathname = usePathname()
  const isStandalone = STANDALONE_ROUTES.has(pathname) || pathname.startsWith('/reset-password/')

  // Browsers may restore a protected workspace from the back-forward cache
  // after logout. Revalidate the Supabase session before allowing that snapshot
  // to remain visible; server proxy/RLS remain the authorization boundary.
  useEffect(() => {
    const handlePageShow = (event: PageTransitionEvent) => {
      if (!event.persisted || STANDALONE_ROUTES.has(window.location.pathname)) return
      void createClient().auth.getSession().then(({ data, error }) => {
        if (error || !data.session) window.location.replace('/login')
      }).catch(() => window.location.replace('/login'))
    }
    window.addEventListener('pageshow', handlePageShow)
    return () => window.removeEventListener('pageshow', handlePageShow)
  }, [pathname])

  return (
    <PersistentShellContext.Provider value>
      {isStandalone ? children : <WorkspaceShell>{children}</WorkspaceShell>}
      <StaillaTransitionGate />
    </PersistentShellContext.Provider>
  )
}
