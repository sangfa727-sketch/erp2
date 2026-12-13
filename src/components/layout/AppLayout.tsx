'use client'
import { createContext, useCallback, useContext, useEffect, useRef, useState } from 'react'
import { usePathname } from 'next/navigation'
import Link from 'next/link'
import Sidebar from './Sidebar'
import LangSwitcher from '@/components/ui/LangSwitcher'
import { startSupabasePing } from '@/lib/keepalive'
import { createClient } from '@/lib/supabase'
import { Lock, BarChart3, Headphones } from 'lucide-react'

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

  // ── Workspace owns the viewport ───────────────────────────────────────────
  // Root cause of the disappearing topbar/sidebar on mobile (and tablets):
  // the shell was `h-screen` (100vh = LARGE viewport). While the mobile
  // browser URL bar is shown, the visible viewport is shorter than 100vh,
  // so the 100vh shell was taller than the screen and `document.body`
  // became scrollable by the browser-chrome height (~48-56px). The topbar
  // sits at the top of that container, so a body scroll of ~48px pushed
  // it fully above the viewport — and the hamburger (the only way to open
  // the mobile sidebar drawer) lives in the topbar, so the sidebar went
  // with it. Nothing ever reset window scroll (only <main> scrollTop was
  // reset on route change), so the topbar stayed hidden until a
  // navigation reset window scroll — exactly the "phone back key restores
  // it" symptom. Triggered by keyboard open/close in the add-card modal
  // and AI chat input, or any swipe that scrolled the body.
  // Fix: (1) shell height tracks the DYNAMIC viewport (100dvh, see
  // .erp-workspace-shell in globals.css) so the shell never exceeds the
  // visible area; (2) lock body scroll while the shell is mounted — an
  // app shell scrolls inside <main>, never the document. Standalone
  // routes (login, landing) never mount this shell, so their document
  // scroll is unaffected. Same save/restore pattern as ERPModal/drawer.
  useEffect(() => {
    const previousOverflow = document.body.style.overflow
    document.body.style.overflow = 'hidden'
    return () => {
      document.body.style.overflow = previousOverflow
    }
  }, [])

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

  // Tell the AI bubble layer when the mobile sidebar drawer opens/closes
  // so it can drop below the drawer instead of floating over the menu.
  useEffect(() => {
    try {
      window.dispatchEvent(
        new CustomEvent('erp_sidebar_drawer_change', { detail: { open: sidebarOpen } }),
      )
    } catch {}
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
    // Recovery: if the document was scrolled before the shell's body
    // scroll-lock (e.g. keyboard open/close on mobile), reset it so the
    // topbar can never stay pushed off-screen after a navigation.
    window.scrollTo(0, 0)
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
      // Page transition follows the single motion token (200ms, P1).
      { duration: 200, easing: 'cubic-bezier(.2,.8,.2,1)' },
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
        <div className="fixed inset-0 z-[200] flex items-center justify-center bg-[rgba(15,23,42,0.95)] backdrop-blur-[8px]"
         >
          <div className="bg-surface-1 rounded-3xl p-8 w-full max-w-xs shadow-2xl text-center">
            <div className="relative inline-flex items-center justify-center w-16 h-16 mb-4">
              <div className="absolute inset-0 bg-blue-100 rounded-full animate-ping opacity-30" />
              <div className="relative w-16 h-16 bg-gradient-to-br from-blue-500 to-blue-700 rounded-full flex items-center justify-center shadow-lg">
                <Lock className="w-7 h-7 text-ink-muted" />
              </div>
            </div>
            <h2 className="font-bold text-lg text-ink mb-1">Screen Locked</h2>
            <p className="text-xs text-ink-muted mb-5">PIN ၄ လုံး ရိုက်ပါ</p>

            <div className="flex justify-center gap-3 mb-5">
              {[0,1,2,3].map(i => (
                <div key={i} className={`w-4 h-4 rounded-full border-2 transition-all duration-200 ${
                  pinInput.length > i ? 'bg-[var(--color-primary)] border-[var(--color-primary)] scale-110' : 'border-line'
                }`} />
              ))}
            </div>

            {pinError && (
              <div className="mb-4 text-sm text-danger bg-danger-bg py-2 px-3 rounded-lg">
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
                    k === '⌫' ? 'bg-warning-bg hover:bg-warning-bg text-warning' :
                    'bg-surface-3 hover:bg-info-bg hover:text-info text-ink'
                  } disabled:opacity-40`}>
                  {k}
                </button>
              ))}
            </div>

            <button onClick={handlePinUnlock}
              disabled={pinInput.length !== 4 || pinUnlocking}
              className={`w-full py-3 rounded-xl font-medium text-sm mb-3 transition-all flex items-center justify-center gap-2 disabled:opacity-50 ${pinInput.length === 4 ? 'bg-primary text-white' : 'bg-surface-3 text-ink-muted'}`}>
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
                  const { error } = await supabase.auth.signOut()
                  if (error) await supabase.auth.signOut({ scope: 'local' })
                } finally {
                  // Keep the marker until /login mounts so SIGNED_OUT cannot trigger PIN lock.
                  window.location.replace('/login')
                }
              }}
              className="text-xs text-ink-muted hover:text-ink-muted transition-colors">
              အကောင့်ပြောင်းမည်
            </button>
          </div>
        </div>
      )}

      {/* ── Main Layout ── */}
      <div className="erp-workspace-shell flex overflow-hidden">

        {/* Mobile overlay backdrop */}
        <div
          aria-hidden={!sidebarOpen}
          className={'fixed inset-0 z-[229] bg-black/50 transition-opacity duration-200 md:hidden ' + (sidebarOpen ? 'opacity-100' : 'opacity-0 pointer-events-none')}
          onClick={() => setSidebarOpen(false)}
        />

        {/* CSS breakpoints keep the mobile drawer off-canvas before hydration. */}
        <div className={`erp-mobile-sidebar-drawer ${sidebarOpen ? 'is-open' : ''}`}>
          <Sidebar onClose={() => setSidebarOpen(false)} />
        </div>

                {/* Main content area */}
        <div className="flex-1 flex flex-col overflow-hidden min-w-0">

          {/* Topbar */}
          <div
            className="erp-topbar flex items-center justify-between px-4 py-2 border-b flex-shrink-0 bg-surface-1 border-line min-h-12 relative z-40"
           >

            {/* Left: hamburger (mobile only) */}
            <div className="flex items-center gap-3 w-10 md:hidden">
              <button
                onClick={() => setSidebarOpen(true)}
                aria-label="မီနူးဖွင့်ရန်"
                aria-expanded={sidebarOpen}
                aria-controls="erp-sidebar"
                className="material-control p-2 rounded-xl transition-colors md:hidden text-ink min-h-11 min-w-11"
               >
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
                    ? 'bg-[var(--color-primary)] text-white shadow-sm'
                    : 'text-ink-muted hover:bg-surface-3'
                }`}>
                <BarChart3 className="inline w-3.5 h-3.5 mr-1" />Stailla
              </Link>
              <Link
                href="/support/chat"
                onClick={() => { if (pathname !== '/support/chat') window.dispatchEvent(new Event('erp_navigation_start')) }}
                className={`px-3 py-1.5 rounded-md text-xs font-medium transition-colors ${
                  pathname.startsWith('/support')
                    ? 'bg-purple-600 text-white shadow-sm'
                    : 'text-ink-muted hover:bg-surface-3'
                }`}>
                <Headphones className="inline w-3.5 h-3.5 mr-1" />Support
              </Link>
            </div>

            {/* Right: Language switcher */}
            <LangSwitcher />
          </div>

          {/* Page content */}
          <main
            ref={mainRef}
            aria-busy={navigationPending}
            className="erp-page-content relative flex-1 overflow-auto bg-canvas"
           >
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

      {/* Full-workspace sign-out transition: retain the shell, block interaction,
          and mask account data until Supabase confirms sign-out and navigation starts. */}
      {isLoggingOut && (
        <div
          className="fixed inset-0 z-[250] flex items-center justify-center p-6 bg-[rgba(10,15,28,0.94)] backdrop-blur-[14px] backdrop-blur-[14px]"
          role="status"
          aria-live="polite"
          aria-label="Signing out"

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
            <p className="mt-2 text-sm leading-6 text-ink-muted">သင့်အကောင့်ကို လုံခြုံစွာ ပိတ်နေပါသည်။ ခဏစောင့်ပေးပါ။</p>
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
