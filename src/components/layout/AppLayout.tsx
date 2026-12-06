'use client'
import { createContext, useCallback, useContext, useEffect, useRef, useState } from 'react'
import { usePathname } from 'next/navigation'
import Link from 'next/link'
import Sidebar from './Sidebar'
import LangSwitcher from '@/components/ui/LangSwitcher'
import { startSupabasePing } from '@/lib/keepalive'
import { createClient } from '@/lib/supabase'

// Helper: notify ChatBubble (and anyone else) when lock state changes
function dispatchLockChange(locked: boolean) {
  try {
    window.dispatchEvent(
      new CustomEvent('pin_lock_change', { detail: { locked } })
    )
  } catch {}
}

export const PersistentShellContext = createContext(false)

export function WorkspaceShell({ children }: { children: React.ReactNode }) {
  const pathname = usePathname()
  const [sidebarOpen, setSidebarOpen] = useState(false)
  const [isWorkspaceBooting, setIsWorkspaceBooting] = useState(false)
  const [isLoggingOut, setIsLoggingOut] = useState(false)
  const [navigationPending, setNavigationPending] = useState(false)
  const navigationTimer = useRef<ReturnType<typeof setTimeout> | null>(null)
  const mainRef = useRef<HTMLElement | null>(null)
  const [showPinLock, setShowPinLock] = useState(false)
  const [pinLoading, setPinLoading] = useState(false)
  const [pinUnlocking, setPinUnlocking] = useState(false)
  const [pinInput, setPinInput] = useState('')
  const [pinError, setPinError] = useState('')
  const inactivityTimer = useRef<NodeJS.Timeout | null>(null)
  const INACTIVITY_MINUTES = 15

  const lockNow = useCallback(() => {
    if (localStorage.getItem('erp_manual_logout') === '1') return
    localStorage.setItem('pin_lock_active', '1')
    setShowPinLock(true)
    dispatchLockChange(true)
  }, [])

  const unlockNow = useCallback(() => {
    localStorage.removeItem('pin_lock_active')
    setShowPinLock(false)
    setPinInput('')
    setPinError('')
    setPinLoading(false)
    setPinUnlocking(false)
    dispatchLockChange(false)
  }, [])

  const resetTimer = useCallback(() => {
    if (inactivityTimer.current) clearTimeout(inactivityTimer.current)
    inactivityTimer.current = setTimeout(() => {
      lockNow()
    }, INACTIVITY_MINUTES * 60 * 1000)
  }, [lockNow])

  // ── PIN Unlock ──────────────────────────────────────────────────────────────
  const handlePinUnlock = async () => {
    setPinError('')
    setPinLoading(true)
    setPinUnlocking(true)
    const supabase = createClient()

    // Normal PIN verify via RPC
    try {
      const { data: { session } } = await supabase.auth.getSession()
      if (!session?.user) {
        setPinError('Session ပြတ်သွားပြီ — ပြန် login လုပ်ပါ')
        setPinInput('')
        setPinLoading(false)
        setPinUnlocking(false)
        return
      }
      const { data: profile } = await supabase
        .from('profiles')
        .select('id')
        .eq('auth_user_id', session.user.id)
        .maybeSingle()

      if (!profile) {
        setPinError('Profile မရှိပါ')
        setPinInput('')
        setPinLoading(false)
        setPinUnlocking(false)
        return
      }

      const { data: v, error: vErr } = await supabase.rpc('verify_staff_pin', {
        p_profile_id: profile.id,
        p_pin: pinInput,
      })

      if (!vErr && v?.success === true) {
        unlockNow()
        resetTimer()
        return
      }
    } catch (e) {
      console.error('[PIN] verify exception:', e)
    }

    setPinError('PIN မှားသည်')
    setPinInput('')
    setPinLoading(false)
    setPinUnlocking(false)
  }

  // ── Inactivity timer ────────────────────────────────────────────────────────
  useEffect(() => {
    if (showPinLock) return
    resetTimer()
    const events = ['mousedown', 'keydown', 'scroll', 'touchstart']
    events.forEach(e => window.addEventListener(e, resetTimer))
    return () => {
      if (inactivityTimer.current) clearTimeout(inactivityTimer.current)
      events.forEach(e => window.removeEventListener(e, resetTimer))
    }
  }, [resetTimer, showPinLock])

  // ── Page-load PIN lock check ────────────────────────────────────────────────
  // If pin_lock_active=1 but no session, clear the stale flag (user can't unlock
  // anyway without a session — let auth flow handle redirect to login).
  useEffect(() => {
    if (localStorage.getItem('pin_lock_active') !== '1') return
    const supabase = createClient()
    let cancelled = false
    ;(async () => {
      try {
        const { data: { session } } = await supabase.auth.getSession()
        if (cancelled) return
        if (!session?.user) {
          // Stale lock without session — clear it
          localStorage.removeItem('pin_lock_active')
          dispatchLockChange(false)
          return
        }
        setShowPinLock(true)
        dispatchLockChange(true)
      } catch {
        // On any error, clear stale lock to avoid trapping user
        localStorage.removeItem('pin_lock_active')
        dispatchLockChange(false)
      }
    })()
    return () => {
      cancelled = true
    }
  }, [])

  // ── Explicit logout transition ────────────────────────────────────────────
  useEffect(() => {
    const beginLogout = () => {
      setIsLoggingOut(true)
      setShowPinLock(false)
      setPinInput('')
      setPinError('')
      if (inactivityTimer.current) clearTimeout(inactivityTimer.current)
      dispatchLockChange(false)
    }
    const cancelLogout = () => {
      setIsLoggingOut(false)
      setShowPinLock(false)
      dispatchLockChange(false)
    }
    window.addEventListener('erp_manual_logout_started', beginLogout)
    window.addEventListener('erp_manual_logout_failed', cancelLogout)
    return () => {
      window.removeEventListener('erp_manual_logout_started', beginLogout)
      window.removeEventListener('erp_manual_logout_failed', cancelLogout)
    }
  }, [])

  // ── Defensive auth listener — JWT failure → PIN lock fallback ──────────────
  // Catches Supabase auth state changes (signed out, token refresh failed).
  // When admin auth fails, trigger PIN lock so user sees graceful re-entry UI
  // instead of raw error toasts on pages. Staff sessions (localStorage 8h)
  // are honored — if staff session still valid, don't lock for admin events.
  useEffect(() => {
    const supabase = createClient()
    const { data: { subscription } } = supabase.auth.onAuthStateChange(
      (event, session) => {
        // SIGNED_OUT or TOKEN_REFRESHED without session = admin auth failed
        const authFailed =
          event === 'SIGNED_OUT' ||
          (event === 'TOKEN_REFRESHED' && !session)
        if (!authFailed) return
        // Sidebar owns this marker until Supabase sign-out settles. Never turn
        // an explicit logout into a PIN-lock transition.
        if (localStorage.getItem('erp_manual_logout') === '1') return

        // Every ERP user, including PIN-login staff, now has a real Auth session.
        lockNow()
      }
    )
    return () => {
      subscription.unsubscribe()
    }
  }, [lockNow])

  // ── Periodic JWT health check (backup safety net) ──────────────────────────
  // Runs every 60s + on tab visibility change (catches wake-from-sleep,
  // background → foreground). If JWT is about to expire, forces a refresh;
  // if refresh fails or session is gone, triggers PIN lock.
  useEffect(() => {
    const supabase = createClient()
    const HEALTH_CHECK_MS = 60_000

    const check = async () => {
      // Explicit logout takes precedence over lock recovery.
      if (localStorage.getItem('erp_manual_logout') === '1') return
      if (localStorage.getItem('pin_lock_active') === '1') return

      try {
        const { data: { session }, error } = await supabase.auth.getSession()
        if (error) {
          console.warn('[AuthHealth] getSession error:', error.message)
          return
        }
        if (!session) {
          // No authenticated user session: lock the workspace.
          lockNow()
          return
        }

        // Check JWT expiry (Supabase exposes expires_at as unix seconds)
        if (typeof session.expires_at === 'number') {
          const expiresInMs = session.expires_at * 1000 - Date.now()
          if (expiresInMs < 30_000 && expiresInMs > -60_000) {
            // About to expire — force refresh now
            const { error: refreshErr } = await supabase.auth.refreshSession()
            if (refreshErr) {
              console.warn('[AuthHealth] refresh failed:', refreshErr.message)
              lockNow()
            }
          } else if (expiresInMs < -60_000) {
            // Already expired by >60s — refresh definitely missed, lock
            console.warn('[AuthHealth] JWT expired by', Math.abs(expiresInMs / 1000), 'seconds')
            lockNow()
          }
        }
      } catch (err) {
        console.warn('[AuthHealth] check threw:', err)
      }
    }

    const interval = setInterval(check, HEALTH_CHECK_MS)
    // Immediate check on mount (catches wake-from-sleep on page load)
    void check()

    // Check on tab visibility change (catches background → foreground)
    const onVisibility = () => {
      if (document.visibilityState === 'visible') void check()
    }
    document.addEventListener('visibilitychange', onVisibility)

    return () => {
      clearInterval(interval)
      document.removeEventListener('visibilitychange', onVisibility)
    }
  }, [lockNow])

  // Theme palette is owned by ThemeApplier. Do not duplicate it here:
  // a second restore path previously overwrote light-sidebar text with low-contrast colors.

  // ── Keepalive ───────────────────────────────────────────────────────────────
  useEffect(() => { startSupabasePing() }, [])

  useEffect(() => {
    const startNavigation = () => {
      setNavigationPending(true)
      if (navigationTimer.current) clearTimeout(navigationTimer.current)
      navigationTimer.current = setTimeout(() => setNavigationPending(false), 15000)
    }
    window.addEventListener('erp_navigation_start', startNavigation)
    return () => {
      window.removeEventListener('erp_navigation_start', startNavigation)
      if (navigationTimer.current) clearTimeout(navigationTimer.current)
    }
  }, [])

  // Hold a branded transition until the first sidebar and dashboard loads complete.
  useEffect(() => {
    if (sessionStorage.getItem('stailla_workspace_boot') !== '1') return
    setIsWorkspaceBooting(true)
    let sidebarReady = false
    let dashboardReady = false
    let finished = false
    const startedAt = Date.now()
    const finishIfReady = () => {
      if (finished || !sidebarReady || !dashboardReady) return
      finished = true
      window.setTimeout(() => {
        sessionStorage.removeItem('stailla_workspace_boot')
        setIsWorkspaceBooting(false)
      }, Math.max(0, 900 - (Date.now() - startedAt)))
    }
    const onSidebarReady = () => { sidebarReady = true; finishIfReady() }
    const onDashboardReady = () => { dashboardReady = true; finishIfReady() }
    window.addEventListener('stailla_sidebar_ready', onSidebarReady)
    window.addEventListener('stailla_dashboard_ready', onDashboardReady)
    return () => {
      window.removeEventListener('stailla_sidebar_ready', onSidebarReady)
      window.removeEventListener('stailla_dashboard_ready', onDashboardReady)
    }
  }, [])

  // Mobile drawer behavior: lock background scroll and support Escape dismissal.
  useEffect(() => {
    if (!sidebarOpen) return
    const previousOverflow = document.body.style.overflow
    document.body.style.overflow = 'hidden'
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === 'Escape') setSidebarOpen(false)
    }
    window.addEventListener('keydown', onKeyDown)
    return () => {
      document.body.style.overflow = previousOverflow
      window.removeEventListener('keydown', onKeyDown)
    }
  }, [sidebarOpen])

  // Close sidebar on route change (mobile)
  // Also signal ChatBubble to stop voice
  useEffect(() => {
    setSidebarOpen(false)
    setNavigationPending(false)
    if (navigationTimer.current) clearTimeout(navigationTimer.current)
    if (mainRef.current) {
      mainRef.current.scrollTop = 0
      mainRef.current.scrollLeft = 0
    }
    window.dispatchEvent(new CustomEvent("routeChange"))
  }, [pathname])

  // Animate only the content surface. Do not key/remount page children: their
  // form state, pending work, and data subscriptions must survive navigation.
  useEffect(() => {
    const main = mainRef.current
    if (!main || typeof main.animate !== 'function' || window.matchMedia('(prefers-reduced-motion: reduce)').matches) return
    const animation = main.animate(
      [
        { opacity: 0.88, transform: 'translateY(5px)' },
        { opacity: 1, transform: 'translateY(0)' },
      ],
      { duration: 180, easing: 'cubic-bezier(0.2, 0.8, 0.2, 1)' },
    )
    return () => animation.cancel()
  }, [pathname])

  return (
    <>
      {navigationPending && (
        <div className="fixed inset-x-0 top-0 z-[300] h-1 pointer-events-none" role="status" aria-label="စာမျက်နှာပြောင်းနေသည်">
          <div className="h-full w-full bg-blue-500 animate-pulse" />
        </div>
      )}
      {/* ── PIN Lock Overlay ── */}
      {!isLoggingOut && showPinLock && (
        <div className="fixed inset-0 z-[200] flex items-center justify-center"
          style={{ backgroundColor: 'rgba(15,23,42,0.95)', backdropFilter: 'blur(8px)' }}>
          <div className="bg-white rounded-3xl p-8 w-full max-w-xs shadow-2xl text-center">
            <div className="relative inline-flex items-center justify-center w-16 h-16 mb-4">
              <div className="absolute inset-0 bg-blue-100 rounded-full animate-ping opacity-30" />
              <div className="relative w-16 h-16 bg-gradient-to-br from-blue-500 to-blue-700 rounded-full flex items-center justify-center shadow-lg">
                <span className="text-2xl">🔒</span>
              </div>
            </div>
            <h2 className="font-bold text-lg text-gray-800 mb-1">Screen Locked</h2>
            <p className="text-xs text-gray-400 mb-5">PIN ၄ လုံး ရိုက်ပါ</p>

            <div className="flex justify-center gap-3 mb-5">
              {[0,1,2,3].map(i => (
                <div key={i} className={`w-4 h-4 rounded-full border-2 transition-all duration-200 ${
                  pinInput.length > i ? 'bg-blue-600 border-blue-600 scale-110' : 'border-gray-300'
                }`} />
              ))}
            </div>

            {pinError && (
              <div className="mb-4 text-sm text-red-500 bg-red-50 py-2 px-3 rounded-lg">
                {pinError}
              </div>
            )}

            <div className="grid grid-cols-3 gap-2.5 mb-4">
              {['1','2','3','4','5','6','7','8','9','','0','⌫'].map((k, i) => (
                <button key={i}
                  onClick={() => {
                    if (k === '') return
                    if (k === '⌫') { setPinInput(p => p.slice(0,-1)); setPinError(''); return }
                    if (pinInput.length < 4) setPinInput(p => p + k)
                  }}
                  disabled={k === ''}
                  className={`h-14 rounded-xl font-semibold text-lg transition-all ${
                    k === '' ? 'invisible' :
                    k === '⌫' ? 'bg-orange-50 hover:bg-orange-100 text-orange-500' :
                    'bg-gray-100 hover:bg-blue-50 hover:text-blue-700 text-gray-800'
                  } disabled:opacity-40`}>
                  {k}
                </button>
              ))}
            </div>

            <button onClick={handlePinUnlock}
              disabled={pinInput.length !== 4 || pinUnlocking}
              className="w-full py-3 rounded-xl font-medium text-sm mb-3 transition-all flex items-center justify-center gap-2"
              style={{
                backgroundColor: pinInput.length === 4 ? '#2563eb' : '#e5e7eb',
                color: pinInput.length === 4 ? '#ffffff' : '#9ca3af',
              }}>
              {pinUnlocking ? (
                <>
                  <span className="w-4 h-4 border-2 border-white border-t-transparent rounded-full animate-spin" />
                  စစ်ဆေးနေသည်...
                </>
              ) : 'Unlock'}
            </button>

            <button
              onClick={async () => {
                // Clear lock flag BEFORE redirecting to login (prevents getting trapped)
                localStorage.removeItem('pin_lock_active')
                dispatchLockChange(false)
                const supabase = createClient()
                localStorage.setItem('erp_manual_logout', '1')
                try {
                  await supabase.auth.signOut()
                } finally {
                  localStorage.removeItem('erp_manual_logout')
                  window.location.replace('/login')
                }
              }}
              className="text-xs text-gray-400 hover:text-gray-600 transition-colors">
              အကောင့်ပြောင်းမည်
            </button>
          </div>
        </div>
      )}

      {/* ── Main Layout ── */}
      <div className="flex h-screen overflow-hidden">

        {/* Mobile overlay backdrop */}
        <div
          aria-hidden={!sidebarOpen}
          className={'fixed inset-0 z-[229] bg-black/50 transition-opacity duration-200 md:hidden ' + (sidebarOpen ? 'opacity-100' : 'opacity-0 pointer-events-none')}
          onClick={() => setSidebarOpen(false)}
        />

        {/* CSS breakpoints keep the mobile drawer off-canvas before hydration. */}
        <div className={`fixed inset-y-0 left-0 z-[230] isolate [backface-visibility:hidden] transition-transform duration-200 ease-out ${sidebarOpen ? 'translate-x-0' : '-translate-x-full'} md:relative md:inset-auto md:z-auto md:translate-x-0 md:transform-none md:will-change-auto md:transition-none md:flex-shrink-0`}>
          <Sidebar onClose={() => setSidebarOpen(false)} />
        </div>

                {/* Main content area */}
        <div className="flex-1 flex flex-col overflow-hidden min-w-0">

          {/* Topbar */}
          <div
            className="erp-topbar flex items-center justify-between px-4 py-2 border-b sticky top-0 flex-shrink-0"
            style={{
              backgroundColor: 'var(--color-card)',
              borderColor: 'var(--color-border)',
              minHeight: '48px',
              zIndex: 30,
            }}>

            {/* Left: hamburger (mobile only) */}
            <div className="flex items-center gap-3 w-10">
              <button
                onClick={() => setSidebarOpen(true)}
                aria-label="မီနူးဖွင့်ရန်"
                aria-expanded={sidebarOpen}
                aria-controls="erp-sidebar"
                className="material-control p-2 rounded-xl transition-colors md:hidden"
                style={{ color: 'var(--color-text)' }}>
                <svg width="20" height="20" fill="none" stroke="currentColor" strokeWidth="2">
                  <line x1="2" y1="5" x2="18" y2="5" />
                  <line x1="2" y1="10" x2="18" y2="10" />
                  <line x1="2" y1="15" x2="18" y2="15" />
                </svg>
              </button>
            </div>

            {/* Center: ERP / Support mode switcher */}
            <div className="mode-switcher flex gap-2 p-1 rounded-lg">
              <Link
                href="/dashboard"
                onClick={() => { if (pathname !== '/dashboard') window.dispatchEvent(new Event('erp_navigation_start')) }}
                className={`material-control px-3 py-1.5 rounded-md text-xs font-medium transition-colors ${
                  !pathname.startsWith('/support')
                    ? 'bg-blue-600 text-white shadow-sm'
                    : 'text-gray-600 hover:bg-gray-200'
                }`}>
                📊 Stailla
              </Link>
              <Link
                href="/support/chat"
                onClick={() => { if (pathname !== '/support/chat') window.dispatchEvent(new Event('erp_navigation_start')) }}
                className={`px-3 py-1.5 rounded-md text-xs font-medium transition-colors ${
                  pathname.startsWith('/support')
                    ? 'bg-purple-600 text-white shadow-sm'
                    : 'text-gray-600 hover:bg-gray-200'
                }`}>
                🎧 Support
              </Link>
            </div>

            {/* Right: Language switcher */}
            <LangSwitcher />
          </div>

          {/* Page content */}
          <main
            ref={mainRef}
            aria-busy={navigationPending}
            className="erp-page-content relative flex-1 overflow-auto"
            style={{ backgroundColor: 'var(--color-bg)' }}>
            {navigationPending && (
              <div className="erp-navigation-skeleton" role="status" aria-live="polite">
                <div className="erp-navigation-skeleton-inner">
                  <div className="erp-navigation-skeleton-title" />
                  <div className="erp-navigation-skeleton-cards">
                    {Array.from({ length: 4 }, (_, index) => <div key={index} className="erp-navigation-skeleton-card" />)}
                  </div>
                  <div className="erp-navigation-skeleton-row" />
                  <div className="erp-navigation-skeleton-row" />
                  <div className="erp-navigation-skeleton-row" />
                  <span className="erp-navigation-skeleton-label">စာမျက်နှာဖွင့်နေသည်...</span>
                </div>
              </div>
            )}
            {children}
          </main>
        </div>

      </div>

      {isWorkspaceBooting && (
        <div className="fixed inset-0 z-[400] flex items-center justify-center overflow-hidden px-6" role="status" aria-live="polite" aria-label="Workspace is loading" style={{ background: 'radial-gradient(circle at 50% 35%, #1e3a8a 0%, #111827 48%, #080d18 100%)' }}>
          <div className="absolute inset-0 opacity-20" style={{ backgroundImage: 'linear-gradient(rgba(148,163,184,.16) 1px, transparent 1px), linear-gradient(90deg, rgba(148,163,184,.16) 1px, transparent 1px)', backgroundSize: '36px 36px' }} />
          <div className="relative w-full max-w-sm rounded-[28px] border px-8 py-9 text-center shadow-2xl" style={{ background: 'rgba(15,23,42,.78)', borderColor: 'rgba(148,163,184,.22)', backdropFilter: 'blur(18px)', WebkitBackdropFilter: 'blur(18px)' }}>
            <div className="mx-auto mb-5 flex h-16 w-16 items-center justify-center rounded-2xl text-2xl font-black text-white shadow-xl" style={{ background: 'linear-gradient(135deg,#2563eb,#7c3aed)', boxShadow: '0 12px 36px rgba(59,130,246,.35)' }}>S</div>
            <p className="text-xs font-semibold uppercase tracking-[.28em] text-blue-300">STAILLA ACCOUNTING CONTROL</p>
            <h2 className="mt-3 text-xl font-semibold text-white">Workspace ပြင်ဆင်နေသည်</h2>
            <p className="mt-2 text-sm text-slate-400">ကုမ္ပဏီအချက်အလက်နှင့် Dashboard ကို လုံခြုံစွာ ရယူနေပါသည်။</p>
            <div className="mx-auto mt-7 h-1.5 w-full overflow-hidden rounded-full bg-slate-700/80"><div className="h-full w-2/5 rounded-full" style={{ background: 'linear-gradient(90deg,#60a5fa,#a78bfa)', animation: 'stailla-boot-progress 1.35s ease-in-out infinite alternate' }} /></div>
            <div className="mt-4 flex items-center justify-center gap-2 text-xs text-slate-400"><span className="h-2 w-2 animate-pulse rounded-full bg-emerald-400" /> Securely loading your workspace</div>
          </div>
          <style jsx>{`@keyframes stailla-boot-progress { from { transform: translateX(-35%); } to { transform: translateX(190%); } } @media (prefers-reduced-motion: reduce) { .animate-pulse { animation: none !important; } }`}</style>
        </div>
      )}

      {/* Full-workspace sign-out transition: retain the shell, block interaction,
          and mask account data until Supabase confirms sign-out and navigation starts. */}
      {isLoggingOut && (
        <div
          className="fixed inset-0 z-[250] flex items-center justify-center p-6"
          role="status"
          aria-live="polite"
          aria-label="Signing out"
          style={{
            background: 'rgba(10, 15, 28, 0.94)',
            backdropFilter: 'blur(14px)',
            WebkitBackdropFilter: 'blur(14px)',
          }}
        >
          <div
            className="w-full max-w-sm rounded-3xl px-8 py-9 text-center shadow-2xl"
            style={{
              background: 'linear-gradient(145deg, rgba(30,41,59,0.98), rgba(15,23,42,0.98))',
              border: '1px solid rgba(148,163,184,0.2)',
              boxShadow: '0 24px 80px rgba(0,0,0,0.38)',
            }}
          >
            <div className="mx-auto mb-5 flex h-14 w-14 items-center justify-center rounded-2xl"
              style={{ background: 'linear-gradient(135deg, #2563eb, #4f46e5)', boxShadow: '0 8px 28px rgba(37,99,235,0.35)' }}>
              <svg width="26" height="26" viewBox="0 0 24 24" fill="none" stroke="white" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
                <path d="M10 17l5-5-5-5" />
                <path d="M15 12H3" />
                <path d="M12 3h5a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2h-5" />
              </svg>
            </div>
            <div className="mx-auto mb-4 h-6 w-6 animate-spin rounded-full border-2 border-blue-400/30 border-t-blue-400" />
            <h2 className="text-base font-semibold tracking-wide text-white">အကောင့်မှ ထွက်နေသည်</h2>
            <p className="mt-2 text-sm leading-6 text-slate-400">သင့်အကောင့်ကို လုံခြုံစွာ ပိတ်နေပါသည်။ ခဏစောင့်ပေးပါ။</p>
          </div>
        </div>
      )}
    </>
  )
}

// Page-level wrappers remain backward-compatible, while the real workspace shell
// is mounted once by the root layout and survives App Router page transitions.
export default function AppLayout({ children }: { children: React.ReactNode }) {
  const isInsidePersistentShell = useContext(PersistentShellContext)
  if (isInsidePersistentShell) return <>{children}</>
  return <WorkspaceShell>{children}</WorkspaceShell>
}
