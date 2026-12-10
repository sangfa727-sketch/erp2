'use client'
import dynamic from 'next/dynamic'
import { useEffect, useState } from 'react'
import { usePathname } from 'next/navigation'
import { createClient } from '@/lib/supabase'

// P1: the 1,800-line ChatBubble (voice + AI) is code-split — it only loads
// after the gate confirms a session on a non-public route, instead of being
// bundled into every page through the root layout.
const ChatBubble = dynamic(() => import('./ChatBubble'), { ssr: false })

// Public / pre-auth routes: the bubble must never appear here, even with
// a session (e.g. a logged-in user visiting a landing page, or the auth
// pages themselves). The bubble only belongs inside the authenticated app.
const PUBLIC_ROUTES = ['/login', '/signup', '/forgot-password', '/reset-password', '/staff-login', '/landing', '/premium', '/classic', '/unauthorized', '/']

export default function ChatBubbleGate() {
  const pathname = usePathname() || ''
  const [hasSession, setHasSession] = useState<boolean | null>(null)
  // True while the App Router is showing a route loading fallback
  // (src/app/loading.tsx, marked with data-app-loading): the user is
  // not inside the system yet, so the bubble stays hidden until the
  // page has actually rendered. This covers the login → dashboard
  // handoff, where the pathname is already /dashboard while the
  // loading skeleton is still on screen.
  const [isAppLoading, setIsAppLoading] = useState(false)

  useEffect(() => {
    const supabase = createClient()
    supabase.auth.getSession().then(({ data: { session } }) => {
      setHasSession(!!session)
    })
    const { data: { subscription } } = supabase.auth.onAuthStateChange((_event, session) => {
      setHasSession(!!session)
    })
    return () => subscription.unsubscribe()
  }, [])

  useEffect(() => {
    // The loading fallback mounts/unmounts with navigation; observe the
    // DOM for it instead of guessing from the pathname (which updates
    // before the new page has rendered). setState with an unchanged
    // value is a no-op, so frequent mutations don't re-render.
    const check = () => {
      setIsAppLoading(!!document.querySelector('[data-app-loading]'))
    }
    check()
    const observer = new MutationObserver(check)
    observer.observe(document.body, { childList: true, subtree: true })
    return () => observer.disconnect()
  }, [])

  const isPublic = PUBLIC_ROUTES.some(r => pathname === r || pathname.startsWith(r + '/'))
  if (isPublic) return null
  if (hasSession !== true) return null
  if (isAppLoading) return null

  return <ChatBubble />
}
