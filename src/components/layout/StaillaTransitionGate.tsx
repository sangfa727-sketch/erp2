'use client'

import { useEffect, useState } from 'react'
import StaillaLoadingScreen from '@/components/ui/StaillaLoadingScreen'

type Phase = 'auth' | 'workspace' | null

/**
 * Lives in the root AppShell so the same overlay instance survives the
 * /login -> /dashboard client-side route transition.
 */
export default function StaillaTransitionGate() {
  const [phase, setPhase] = useState<Phase>(null)

  useEffect(() => {
    let startedAt = 0
    let sidebarReady = false
    let dashboardReady = false
    let finishTimer: ReturnType<typeof setTimeout> | null = null
    let safetyTimer: ReturnType<typeof setTimeout> | null = null
    let active = false
    let currentPhase: Phase = null

    const clearTimers = () => {
      if (finishTimer) clearTimeout(finishTimer)
      if (safetyTimer) clearTimeout(safetyTimer)
      finishTimer = null
      safetyTimer = null
    }

    const scheduleSafetyTimeout = () => {
      if (safetyTimer) clearTimeout(safetyTimer)
      safetyTimer = setTimeout(() => {
        if (!active) return
        active = false
        currentPhase = null
        clearTimers()
        sessionStorage.removeItem('stailla_workspace_boot')
        setPhase(null)
        window.dispatchEvent(new Event('stailla_workspace_ready'))
      }, 60_000)
    }

    const begin = (nextPhase: Exclude<Phase, null>) => {
      clearTimers()
      active = true
      startedAt = Date.now()
      sidebarReady = false
      dashboardReady = false
      currentPhase = nextPhase
      setPhase(nextPhase)
      scheduleSafetyTimeout()
    }

    const maybeFinish = () => {
      if (!active || currentPhase !== 'workspace' || !sidebarReady || !dashboardReady || finishTimer) return
      const remaining = Math.max(0, 900 - (Date.now() - startedAt))
      finishTimer = setTimeout(() => {
        active = false
        currentPhase = null
        clearTimers()
        sessionStorage.removeItem('stailla_workspace_boot')
        setPhase(null)
        window.dispatchEvent(new Event('stailla_workspace_ready'))
      }, remaining)
    }

    const onAuthStarted = () => begin('auth')
    const onAuthFailed = () => {
      active = false
      currentPhase = null
      clearTimers()
      sessionStorage.removeItem('stailla_workspace_boot')
      setPhase(null)
      window.dispatchEvent(new Event('stailla_workspace_ready'))
    }
    const onLoginSucceeded = () => {
      if (!active) {
        begin('workspace')
      } else {
        // Start the workspace minimum display duration only after authentication
        // succeeds; slow login/network time must not consume the transition window.
        clearTimers()
        active = true
        startedAt = Date.now()
        currentPhase = 'workspace'
        setPhase('workspace')
        scheduleSafetyTimeout()
      }
      sessionStorage.setItem('stailla_workspace_boot', '1')
      maybeFinish()
    }
    const onSidebarReady = () => {
      sidebarReady = true
      maybeFinish()
    }
    const onDashboardReady = () => {
      dashboardReady = true
      maybeFinish()
    }

    window.addEventListener('stailla_auth_started', onAuthStarted)
    window.addEventListener('stailla_auth_failed', onAuthFailed)
    window.addEventListener('stailla_login_succeeded', onLoginSucceeded)
    window.addEventListener('stailla_sidebar_ready', onSidebarReady)
    window.addEventListener('stailla_dashboard_ready', onDashboardReady)

    if (sessionStorage.getItem('stailla_workspace_boot') === '1') begin('workspace')

    return () => {
      active = false
      clearTimers()
      window.removeEventListener('stailla_auth_started', onAuthStarted)
      window.removeEventListener('stailla_auth_failed', onAuthFailed)
      window.removeEventListener('stailla_login_succeeded', onLoginSucceeded)
      window.removeEventListener('stailla_sidebar_ready', onSidebarReady)
      window.removeEventListener('stailla_dashboard_ready', onDashboardReady)
    }
  // The event handlers intentionally own the readiness lifecycle; phase changes
  // must not reinstall listeners or reset the in-flight transition.
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])

  if (!phase) return null
  return <StaillaLoadingScreen phase={phase} />
}
