'use client'

import { usePathname } from 'next/navigation'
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
  '/pos/receipt',
])

export default function AppShell({ children }: { children: React.ReactNode }) {
  const pathname = usePathname()
  const isStandalone = STANDALONE_ROUTES.has(pathname) || pathname.startsWith('/reset-password/')

  return (
    <PersistentShellContext.Provider value>
      {isStandalone ? children : <WorkspaceShell>{children}</WorkspaceShell>}
      <StaillaTransitionGate />
    </PersistentShellContext.Provider>
  )
}
