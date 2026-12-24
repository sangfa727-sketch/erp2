'use client'
import { usePathname } from 'next/navigation'
import { useEffect, useState } from 'react'
import Link from 'next/link'
import Image from 'next/image'
import { createClient } from '@/lib/supabase'
import { getAuthProfileContext } from '@/lib/auth-profile-context'
import { useI18n } from '@/lib/i18n'
import {
  Banknote, Building2, ClipboardList, Headphones, Hourglass, Landmark, LayoutDashboard,
  Mail, MessageCircle, Package, PackageCheck, Receipt, RotateCcw, Send, Settings,
  ShoppingBag, ShoppingCart, Store, Ticket, Trash2, TrendingUp, Truck, User, Users, Warehouse, X,
  Bot, ShieldCheck,
} from 'lucide-react'

// ─── ERP Menu Groups ───────────────────────────────────────────────────────────
const ERP_MENU_GROUPS = [
  {
    groupKey: null,
    items: [
      { href: '/dashboard',             icon: LayoutDashboard, key: 'dashboard' },
      { href: '/pos',                   icon: ShoppingCart, key: 'pos' },
      { href: '/support/chat',          icon: Headphones, key: 'support_chat', label: 'Support' },
    ],
  },
  {
    groupKey: 'stock',
    items: [
      { href: '/admin/products',        icon: Package, key: 'products' },
      { href: '/inventory',             icon: Warehouse, key: 'inventory' },
      { href: '/grn',                   icon: PackageCheck, key: 'grn' },
    ],
  },
  {
    groupKey: 'contacts',
    items: [
      { href: '/customers',             icon: User, key: 'customers' },
      { href: '/suppliers',             icon: Store, key: 'suppliers' },
      { href: '/employees',             icon: Users, key: 'employees' },
    ],
  },
  {
    groupKey: 'ops',
    items: [
      { href: '/purchases',             icon: ShoppingBag, key: 'purchases' },
      { href: '/shipments',             icon: Truck, key: 'shipments' },
      { href: '/damaged-stock',         icon: Trash2, key: 'damaged_stock' },
    ],
  },
  {
    groupKey: 'finance',
    items: [
      { href: '/finance/bank-accounts', icon: Landmark, key: 'bank_accounts' },
      { href: '/finance/money-flow',    icon: Banknote, key: 'money_flow' },
      { href: '/finance/ar',            icon: Mail, key: 'ar' },
      { href: '/finance/ap',            icon: Send, key: 'ap' },
      { href: '/expenses',              icon: Receipt, key: 'expenses' },
    ],
  },
  {
    groupKey: null,
    items: [
      { href: '/sales-return',          icon: RotateCcw, key: 'sales_return' },
      { href: '/reports/sales',         icon: TrendingUp, key: 'reports' },
      { href: '/audit',                 icon: ShieldCheck, key: 'audit_trail' },
      { href: '/purchase-reconciliation', icon: ClipboardList, key: 'purchase_reconciliation' },
      { href: '/settings',              icon: Settings, key: 'settings' },
    ],
  },
]

// ─── Support Menu Groups ───────────────────────────────────────────────────────
const SUPPORT_MENU_GROUPS = [
  {
    groupKey: null,
    items: [
      { href: '/dashboard',              icon: LayoutDashboard, key: 'dashboard',      label: 'Back to ERP' },
      { href: '/support/chat',           icon: MessageCircle, key: 'support_chat',     label: 'Live Chat' },
      { href: '/support/tickets',        icon: Ticket, key: 'support_tickets',  label: 'Tickets' },
      { href: '/support/pending-orders', icon: Hourglass, key: 'support_orders',   label: 'Pending Orders' },
    ],
  },
  {
    groupKey: 'config',
    items: [
      { href: '/support/contacts',       icon: ClipboardList, key: 'support_contacts', label: 'Contacts' },
    ],
  },
  {
    groupKey: null,
    items: [
      { href: '/settings',               icon: Settings, key: 'settings',         label: 'Settings' },
    ],
  },
]

export default function Sidebar({ onClose }: { onClose?: () => void }) {
  const pathname  = usePathname()
  const { t }     = useI18n()
  const tAny      = t as any

  const [collapsed,      setCollapsed]      = useState(() => { try { return localStorage.getItem('erp_sidebar_collapsed') === '1' } catch { return false } })
  const [permissions,    setPermissions]    = useState<string[]>([])
  const [isAdmin,        setIsAdmin]        = useState(false)
  const [isOwner,        setIsOwner]        = useState(false)
  const [permissionsReady, setPermissionsReady] = useState(false)
  const [staffName,      setStaffName]      = useState('')
  const [companyName,    setCompanyName]    = useState('')
  const [companyReady,   setCompanyReady]   = useState(false)
  const [companyLogo,    setCompanyLogo]    = useState('')
  const [hiddenMenuKeys, setHiddenMenuKeys] = useState<string[]>([])
  const [pendingCount,   setPendingCount]   = useState(0)
  const [isLoggingOut,   setIsLoggingOut]   = useState(false)

  const isSupportMode = pathname.startsWith('/support')
  const MENU_GROUPS   = isSupportMode ? SUPPORT_MENU_GROUPS : ERP_MENU_GROUPS

  // Load permissions, hidden menus, company info
  useEffect(() => {
    const supabase = createClient()

    let activeAuthUserId: string | null = null
    let permissionRequest = 0
    let authReloadTimer: ReturnType<typeof setTimeout> | null = null
    let reloadCompanyInfo: (() => Promise<void>) | null = null
    const loadPerms = async () => {
      const requestId = ++permissionRequest
      try {
        const context = await getAuthProfileContext()
        if (requestId !== permissionRequest) return
        if (!context) {
          activeAuthUserId = null
          setPermissions([])
          setIsAdmin(false)
          setIsOwner(false)
          setStaffName('')
          return
        }

        activeAuthUserId = context.userId
        setStaffName(context.fullName)
        setPermissions(context.permissions)
        setIsAdmin(context.isAdmin)
        setIsOwner(context.isOwner)
      } catch (error) {
        if (requestId === permissionRequest) {
          console.error('[Sidebar] permission lookup failed:', error)
          setPermissions([])
          setIsAdmin(false)
          setStaffName('')
        }
      } finally {
        if (requestId === permissionRequest) setPermissionsReady(true)
      }
    }
    void loadPerms()
    const refreshPermissions = () => {
      setPermissionsReady(false)
      void loadPerms()
    }
    window.addEventListener('permissions-updated', refreshPermissions)
    const { data: { subscription: authSubscription } } = supabase.auth.onAuthStateChange((event, session) => {
      if (event !== 'SIGNED_IN' && event !== 'SIGNED_OUT') return
      const nextUserId = session?.user?.id || null
      if (nextUserId === activeAuthUserId) return
      activeAuthUserId = nextUserId
      permissionRequest += 1
      setPermissionsReady(false)
      setCompanyReady(false)
      setPermissions([])
      setIsAdmin(false)
      setIsOwner(false)
      setStaffName('')
      setCompanyName('')
      setCompanyLogo('')
      if (authReloadTimer) clearTimeout(authReloadTimer)
      authReloadTimer = setTimeout(() => {
        void loadPerms()
        if (reloadCompanyInfo) void reloadCompanyInfo()
      }, 0)
    })

    const loadHidden = () => {
      try {
        const h = localStorage.getItem('hidden_menus')
        if (h) setHiddenMenuKeys(JSON.parse(h))
      } catch {}
    }
    loadHidden()
    window.addEventListener('menu-updated', loadHidden)

    const fetchCompany = async () => {
      try {
        const { getCompanyId } = await import('@/lib/getCompanyId')
        const companyId = await getCompanyId()
        if (!companyId) return

        const cacheKey = 'company_info:' + companyId
        const cached = sessionStorage.getItem(cacheKey)
        if (cached) {
          const c = JSON.parse(cached)
          setCompanyName(c.name || 'Workspace')
          setCompanyLogo(c.logo_url || '')
          return
        }

        const { data } = await supabase
          .from('companies')
          .select('name,logo_url')
          .eq('id', companyId)
          .maybeSingle()
        setCompanyName(data?.name || 'Workspace')
        setCompanyLogo(data?.logo_url || '')
        if (data) sessionStorage.setItem(cacheKey, JSON.stringify(data))
      } catch (error) {
        console.error('[Sidebar] company lookup failed:', error)
      } finally {
        setCompanyReady(true)
      }
    }
    reloadCompanyInfo = fetchCompany
    fetchCompany()

    // ── Refresh the exact per-company cache when settings are updated ──
    const clearCompanyCache = () => {
      for (let index = sessionStorage.length - 1; index >= 0; index -= 1) {
        const key = sessionStorage.key(index)
        if (key?.startsWith('company_info:')) sessionStorage.removeItem(key)
      }
      void fetchCompany()
    }
    window.addEventListener('company-updated', clearCompanyCache)

    return () => {
      window.removeEventListener('menu-updated', loadHidden)
      window.removeEventListener('permissions-updated', refreshPermissions)
      window.removeEventListener('company-updated', clearCompanyCache)
      authSubscription.unsubscribe()
      if (authReloadTimer) clearTimeout(authReloadTimer)
    }
  }, [])

  useEffect(() => {
    if (!permissionsReady || !companyReady) return
    const timer = window.setTimeout(() => {
      try { sessionStorage.setItem('stailla_sidebar_ready', '1') } catch {}
      window.dispatchEvent(new Event('stailla_sidebar_ready'))
    }, 0)
    return () => window.clearTimeout(timer)
  }, [permissionsReady, companyReady])

  // Support pending orders count
  useEffect(() => {
    if (!isSupportMode) return
    const fetchPendingCount = async () => {
      try {
        const supabase = createClient()
        const { count } = await supabase
          .from('support_pending_orders')
          .select('*', { count: 'exact', head: true })
          .eq('status', 'pending')
        setPendingCount(count || 0)
      } catch {}
    }
    fetchPendingCount()
    const interval = setInterval(fetchPendingCount, 30000)
    return () => clearInterval(interval)
  }, [isSupportMode])

  // Dashboard is the authenticated landing page for every role; module permissions
  // control operational pages, not access to the workspace home screen.
  // Fail closed while the authenticated role and permissions are loading.
  // A transient loading state must never render every Staff menu item.
  const can = (key: string) =>
    key === 'dashboard' ||
    (permissionsReady &&
      (isOwner || permissions.includes('all') || (key === 'purchase_reconciliation' ? (permissions.includes('purchase_reconciliation_prepare') || permissions.includes('purchase_reconciliation_review')) : permissions.includes(key)) || (key === 'settings' && isAdmin && (permissions.includes('employees') || permissions.includes('finance')))) &&
      !hiddenMenuKeys.includes(key))

  const GROUP_LABELS: Record<string, string> = {
    stock:    tAny['inventory']  || 'Stock',
    contacts: tAny['customers']  || 'Contacts',
    ops:      tAny['purchases']  || 'Operations',
    finance:  tAny['finance']    || 'Finance',
    config:   'Config',
  }

  const getLabel = (item: any) => {
    if (isSupportMode) return item.label || item.key
    return item.label || tAny[item.key] || item.key
  }

  const logout = async () => {
    if (isLoggingOut) return
    // Lock the whole workspace with AppLayout's sign-out overlay.
    // Keep the existing shell stable until navigation completes; the overlay
    // prevents interaction and masks account-specific content during sign-out.
    setIsLoggingOut(true)
    localStorage.removeItem('staff_session')
    localStorage.removeItem('pin_lock_active')
    localStorage.setItem('erp_manual_logout', '1')
    window.dispatchEvent(new CustomEvent('erp_manual_logout_started'))
    try {
      const { createClient: cc } = await import('@/lib/supabase')
      const client = cc()
      const { error: globalSignOutError } = await client.auth.signOut()
      if (globalSignOutError) {
        // If remote revocation is unavailable, still clear this browser's session.
        const { error: localSignOutError } = await client.auth.signOut({ scope: 'local' })
        if (localSignOutError) throw localSignOutError
      }
      // Keep the explicit-logout marker until the login page mounts. This prevents
      // the persistent shell's SIGNED_OUT listener from converting logout into PIN lock.
      window.location.replace('/login')
    } catch (error) {
      console.error('[Sidebar] sign-out failed:', error)
      localStorage.removeItem('erp_manual_logout')
      setIsLoggingOut(false)
      window.dispatchEvent(new CustomEvent('erp_manual_logout_failed'))
      window.alert('အကောင့်ထွက်ခြင်း မအောင်မြင်ပါ။ အင်တာနက်ချိတ်ဆက်မှုကို စစ်ဆေးပြီး ထပ်မံကြိုးစားပါ။')
    }
  }

  return (
    <div
      id="erp-sidebar"
      className={`${collapsed && !isSupportMode ? 'w-16' : 'w-56'} erp-sidebar h-[100dvh] min-h-0 flex flex-col transition-[width] duration-page ease-erp`}
      style={{
        backgroundColor: isSupportMode ? '#4C1D95' : 'var(--color-sidebar, #111827)',
        boxSizing: 'border-box',
        overflow: 'hidden',
        paddingBottom: 0,
      }}
    >
      {/* ── Header ── */}
      <div
        className="flex items-center justify-between px-3 pt-4 pb-3 flex-shrink-0 sidebar-header"
        style={{ borderBottom: `1px solid ${isSupportMode ? 'rgba(255,255,255,0.15)' : 'var(--sidebar-border, #1f2937)'}` }}
      >
        {isSupportMode ? (
          <div className="flex items-center gap-2 flex-1 min-w-0">
            <div className="w-8 h-8 rounded-lg flex items-center justify-center text-base flex-shrink-0 bg-[rgba(255,255,255,0.15)]"
             >
              <Headphones size={16} aria-hidden="true" />
            </div>
            <div className="min-w-0">
              <div className="font-bold text-sm text-white truncate">SUPPORT HUB</div>
              <div className="text-xs text-purple-200 uppercase tracking-wide">Customer Service</div>
            </div>
          </div>
        ) : (
          <>
            {!collapsed ? (
              <div className="flex items-center gap-2 flex-1 min-w-0">
                {companyLogo ? (
                  <Image src={companyLogo} alt="logo" width={32} height={32} unoptimized className="w-8 h-8 rounded-lg object-contain bg-surface-1 p-0.5 shadow flex-shrink-0" />
                ) : (
                  <div className="w-8 h-8 rounded-lg flex items-center justify-center text-base flex-shrink-0 bg-[color:var(--sidebar-hover-bg)]"
                   ><Building2 size={16} aria-hidden="true" /></div>
                )}
                <span className="font-bold text-sm truncate sidebar-title text-[color:var(--sidebar-title)]">
                  {companyName || (companyReady ? 'Workspace unavailable' : 'Loading workspace…')}
                </span>
              </div>
            ) : (
              <div className="w-8 h-8 rounded-lg flex items-center justify-center mx-auto bg-[color:var(--sidebar-hover-bg)]"
               >
                {companyLogo
                  ? <Image src={companyLogo} alt="logo" width={24} height={24} unoptimized className="w-6 h-6 object-contain rounded" />
                  : <span className="flex items-center justify-center"><Building2 size={14} aria-hidden="true" /></span>
                }
              </div>
            )}
          </>
        )}

        {/* Mobile close button */}
        {onClose && (
          <button onClick={onClose}
            aria-label="မီနူးပိတ်ရန်"
            className="material-control w-8 h-8 rounded-lg flex items-center justify-center flex-shrink-0 ml-2 md:hidden transition-colors"
            style={{
              color: isSupportMode ? 'rgba(255,255,255,0.8)' : 'var(--sidebar-icon, #9CA3AF)',
              backgroundColor: isSupportMode ? 'rgba(255,255,255,0.1)' : 'var(--sidebar-hover-bg, #1f2937)',
            }}>
            <span className="flex items-center justify-center"><X size={16} aria-hidden="true" /></span>
          </button>
        )}

        {/* Desktop collapse toggle (ERP only) */}
        {!isSupportMode && (
          <button onClick={() => setCollapsed(prev => { const next = !prev; try { localStorage.setItem('erp_sidebar_collapsed', next ? '1' : '0') } catch {} try { window.dispatchEvent(new CustomEvent('erp_sidebar_collapsed_change', { detail: { collapsed: next } })) } catch {} return next })}
            aria-label={collapsed ? 'Expand sidebar' : 'Collapse sidebar'}
            aria-expanded={!collapsed}
            className="material-control w-6 h-6 rounded-md items-center justify-center flex-shrink-0 ml-1 hidden md:flex transition-colors text-[color:var(--sidebar-icon)]"
           >
            <span className="text-xs">{collapsed ? '▶' : '◀'}</span>
          </button>
        )}
      </div>

      {/* ── Navigation ── */}
      <nav
        className="flex-1 min-h-0 py-3 overflow-y-auto px-2"
        style={{
          scrollbarWidth: 'thin',
          scrollbarColor: isSupportMode ? 'rgba(255,255,255,0.2) transparent' : 'var(--sidebar-border) transparent',
          WebkitOverflowScrolling: 'touch',
        } as React.CSSProperties}
      >
        {!permissionsReady ? (
          <div className="space-y-3 px-2 py-2" aria-hidden="true">
            <div className="px-3 pb-2 text-xs font-semibold uppercase tracking-[.18em] text-[color:var(--sidebar-group-text)]">Preparing workspace</div>
            {Array.from({ length: 7 }, (_, index) => (
              <div key={index} className="flex h-10 items-center gap-3 rounded-xl px-3 bg-[color:var(--sidebar-hover-bg)]">
                <span className="h-5 w-5 rounded-md animate-pulse bg-[rgba(100,116,139,.28)]" />
                <span className="h-2.5 flex-1 rounded-full animate-pulse" style={{ background: 'rgba(100,116,139,.24)', maxWidth: `${48 + (index % 3) * 13}%` }} />
              </div>
            ))}
          </div>
        ) : MENU_GROUPS.map((group, gi) => {
          const visibleItems = group.items.filter(item => can(item.key))
          if (visibleItems.length === 0) return null

          return (
            <div key={gi} className={gi > 0 ? 'mt-2' : ''}>
              {group.groupKey && !collapsed && (
                <p className="px-3 pt-3 pb-2 text-xs font-semibold uppercase tracking-widest select-none"
                  style={{ color: isSupportMode ? 'rgba(255,255,255,0.5)' : 'var(--sidebar-group-text, #6B7280)' }}>
                  {GROUP_LABELS[group.groupKey] || group.groupKey}
                </p>
              )}
              {group.groupKey && collapsed && !isSupportMode && (
                <div className="my-2 mx-3 h-px bg-[color:var(--sidebar-border)]" />
              )}

              {visibleItems.map((item: any) => {
                const active    = pathname === item.href || pathname.startsWith(item.href + '/')
                const label     = getLabel(item)
                const showBadge = item.href === '/support/pending-orders' && pendingCount > 0

                return (
                  <Link
                    key={item.href}
                    href={item.href}
                    aria-current={active ? 'page' : undefined}
                    title={collapsed && !isSupportMode ? label : undefined}
                    onClick={() => {
                      if (pathname !== item.href) window.dispatchEvent(new Event('erp_navigation_start'))
                      onClose?.()
                    }}
                    className="sidebar-item material-control flex items-center rounded-xl mb-1 transition-all duration-150 active:scale-[0.98]"
                    style={{
                      padding:         collapsed && !isSupportMode ? '10px' : '10px 12px',
                      justifyContent:  collapsed && !isSupportMode ? 'center' : 'flex-start',
                      gap:             collapsed && !isSupportMode ? '0' : '10px',
                      backgroundColor: active
                        ? (isSupportMode ? 'rgba(255,255,255,0.2)' : 'var(--sidebar-active-bg, #2563eb)')
                        : 'transparent',
                      color: active
                        ? (isSupportMode ? '#FFFFFF' : 'var(--sidebar-active-text, #FFFFFF)')
                        : (isSupportMode ? 'rgba(255,255,255,0.85)' : 'var(--sidebar-text, #9CA3AF)'),
                      fontWeight: active ? '600' : '400',
                      fontSize: '14px',
                    }}
                    onMouseEnter={e => {
                      if (!active) {
                        const el = e.currentTarget as HTMLElement
                        el.style.backgroundColor = isSupportMode ? 'rgba(255,255,255,0.1)' : 'var(--sidebar-hover-bg, #1f2937)'
                        el.style.color = isSupportMode ? '#FFFFFF' : 'var(--sidebar-hover-text, #FFFFFF)'
                      }
                    }}
                    onMouseLeave={e => {
                      if (!active) {
                        const el = e.currentTarget as HTMLElement
                        el.style.backgroundColor = 'transparent'
                        el.style.color = isSupportMode ? 'rgba(255,255,255,0.85)' : 'var(--sidebar-text, #9CA3AF)'
                      }
                    }}
                  >
                    <span className="flex shrink-0 items-center justify-center w-4 h-4">
                      {(() => { const ItemIcon = item.icon as any; return <ItemIcon size={16} aria-hidden="true" /> })()}
                    </span>
                    {(!collapsed || isSupportMode) && (
                      <span className="truncate flex-1">{label}</span>
                    )}
                    {showBadge && (
                      <span className="ml-auto bg-red-500 text-white text-xs font-bold px-2 py-0.5 rounded-full flex-shrink-0">
                        {pendingCount}
                      </span>
                    )}
                  </Link>
                )
              })}
            </div>
          )
        })}
        <div className="h-4 md:h-0" />
      </nav>

      {/* ── Footer: User & Logout ── */}
      <div
        className="sidebar-footer px-2 py-3 flex-shrink-0"
        style={{
          borderTop: `1px solid ${isSupportMode ? 'rgba(255,255,255,0.15)' : 'var(--sidebar-border, #1f2937)'}`,
          paddingBottom: 'calc(12px + env(safe-area-inset-bottom))',
        }}
      >
        {!collapsed || isSupportMode ? (
          <div className="flex items-center justify-between px-2 py-1.5 rounded-xl"
            style={{ backgroundColor: isSupportMode ? 'rgba(255,255,255,0.1)' : 'var(--sidebar-hover-bg, #1f2937)' }}>
            <div className="flex items-center gap-2 min-w-0 flex-1">
              <div className="w-7 h-7 rounded-full flex items-center justify-center text-xs font-semibold flex-shrink-0"
                style={{
                  background: 'linear-gradient(135deg, #3B82F6 0%, #8B5CF6 100%)',
                  color: '#FFFFFF',
                  boxShadow: '0 2px 8px rgba(59,130,246,0.3)',
                }}>
                {staffName ? staffName.charAt(0).toUpperCase() : 'A'}
              </div>
              <span className="text-xs font-medium truncate"
                style={{ color: isSupportMode ? '#FFFFFF' : 'var(--sidebar-title, #FFFFFF)' }}>
                {staffName || (permissionsReady ? 'Account unavailable' : 'Loading account…')}
              </span>
            </div>
            <button
              onClick={logout}
              disabled={isLoggingOut}
              title={tAny['logout'] || 'Logout'}
              aria-label={tAny['logout'] || 'Logout'}
              className="h-9 px-2.5 rounded-lg flex items-center justify-center gap-2 transition-all duration-200 active:scale-[0.92] hover:shadow-lg flex-shrink-0 disabled:opacity-50"
              style={{
                background: 'linear-gradient(135deg, #EF4444 0%, #DC2626 100%)',
                boxShadow: '0 2px 8px rgba(239,68,68,0.25)',
              }}>
              <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="white" strokeWidth="2.5" strokeLinecap="round" strokeLinejoin="round">
                <path d="M9 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h4" />
                <polyline points="16 17 21 12 16 7" />
                <line x1="21" y1="12" x2="9" y2="12" />
              </svg>
              <span className="text-xs font-semibold text-white">{tAny['logout'] || 'Logout'}</span>
            </button>
          </div>
        ) : (
          <div className="flex flex-col items-center gap-2">
            <div className="w-8 h-8 rounded-full flex items-center justify-center text-xs font-semibold"
              style={{
                background: 'linear-gradient(135deg, #3B82F6 0%, #8B5CF6 100%)',
                color: '#FFFFFF',
                boxShadow: '0 2px 8px rgba(59,130,246,0.3)',
              }}>
              {staffName ? staffName.charAt(0).toUpperCase() : 'A'}
            </div>
            <button
              onClick={logout}
              disabled={isLoggingOut}
              title={tAny['logout'] || 'Logout'}
              className="w-8 h-8 rounded-lg flex items-center justify-center transition-all duration-200 active:scale-[0.92] hover:shadow-lg disabled:opacity-50" aria-label={tAny['logout'] || 'Logout'}
              style={{
                background: 'linear-gradient(135deg, #EF4444 0%, #DC2626 100%)',
                boxShadow: '0 2px 8px rgba(239,68,68,0.25)',
              }}>
              <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="white" strokeWidth="2.5" strokeLinecap="round" strokeLinejoin="round">
                <path d="M9 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h4" />
                <polyline points="16 17 21 12 16 7" />
                <line x1="21" y1="12" x2="9" y2="12" />
              </svg>
            </button>
          </div>
        )}
      </div>
    </div>
  )
}
