'use client'
import dynamic from 'next/dynamic'
import { useEffect, useState } from 'react'
import { usePathname } from 'next/navigation'
import { createClient } from '@/lib/supabase'

// AI remains disabled while Stailla ships manual-first.
const AI_FEATURES_ENABLED = false

// Keep the voice/AI bundle out of public and pre-auth pages.
const ChatBubble = dynamic(() => import('./ChatBubble'), { ssr: false })

const PUBLIC_ROUTES = ['/login', '/signup', '/forgot-password', '/reset-password', '/staff-login', '/landing', '/premium', '/classic', '/unauthorized', '/']

export default function ChatBubbleGate() {
  if (!AI_FEATURES_ENABLED) return null
  return <EnabledChatBubbleGate />
}

function EnabledChatBubbleGate() {
  const pathname = usePathname() || ''
  const [hasSession, setHasSession] = useState<boolean | null>(null)
  const [isAppLoading, setIsAppLoading] = useState(false)
  const [isTransitionActive, setIsTransitionActive] = useState(false)

  useEffect(() => {
    const supabase = createClient()
    let alive = true
    supabase.auth.getSession().then(({ data: { session } }) => {
      if (alive) setHasSession(!!session)
    }).catch(() => {
      if (alive) setHasSession(false)
    })
    const { data: { subscription } } = supabase.auth.onAuthStateChange((_event, session) => {
      setHasSession(!!session)
    })
    return () => {
      alive = false
      subscription.unsubscribe()
    }
  }, [])

  useEffect(() => {
    const readTransitionState = () => {
      let bootPending = false
      try {
        bootPending = sessionStorage.getItem('stailla_workspace_boot') === '1'
      } catch {
        // If session storage is unavailable, the live transition marker still
        // prevents the bubble from rendering over the branded loading screen.
      }
      setIsTransitionActive(bootPending || !!document.querySelector('[data-stailla-transition]'))
    }
    const checkRouteLoading = () => {
      setIsAppLoading(!!document.querySelector('[data-app-loading]'))
      readTransitionState()
    }
    const onLoginSucceeded = () => setIsTransitionActive(true)
    const onWorkspaceReady = () => setIsTransitionActive(false)
    const onAuthFailed = () => setIsTransitionActive(false)

    checkRouteLoading()
    const observer = new MutationObserver(checkRouteLoading)
    observer.observe(document.body, { childList: true, subtree: true })
    window.addEventListener('stailla_login_succeeded', onLoginSucceeded)
    window.addEventListener('stailla_workspace_ready', onWorkspaceReady)
    window.addEventListener('stailla_auth_failed', onAuthFailed)
    return () => {
      observer.disconnect()
      window.removeEventListener('stailla_login_succeeded', onLoginSucceeded)
      window.removeEventListener('stailla_workspace_ready', onWorkspaceReady)
      window.removeEventListener('stailla_auth_failed', onAuthFailed)
    }
  }, [])

  const isPublic = PUBLIC_ROUTES.some(route => pathname === route || pathname.startsWith(route + '/'))
  if (isPublic || hasSession !== true || isAppLoading || isTransitionActive) return null

  return <ChatBubble />
}
