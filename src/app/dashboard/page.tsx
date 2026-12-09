'use client'
import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase'
import { getDb } from '@/lib/db'
import { getAuthProfileContext } from '@/lib/auth-profile-context'
import AppLayout from '@/components/layout/AppLayout'
import Link from 'next/link'
import { useI18n } from '@/lib/i18n'
import { MoneyFlowOverview } from '@/components/finance/MoneyFlowUX'
import KpiCard, { type KpiTone } from '@/components/ui/KpiCard'
import SalesTrendChart, { type TrendPoint } from '@/components/ui/SalesTrendChart'
import { useCachedFetch } from '@/lib/cache'
import {
  ArrowDownRight, ArrowRight, ArrowUpRight, Banknote, CircleCheck, Inbox, Landmark,
  Mail, Package, Plus, Receipt, Send, ShoppingCart, Sparkles, TrendingUp,
  TriangleAlert, Trophy, type LucideIcon,
} from 'lucide-react'

type DateRange = 'today' | '7d' | '30d' | 'month'

interface TopProduct { name: string; qty: number; revenue: number }
interface LowStockItem { id: string; name: string; stock_qty: number; reorder_level: number }

interface DashboardData {
  rangeSales: number; rangeCount: number; prevSales: number; prevCount: number
  rangeProfit: number; prevProfit: number
  rangeExpenses: number; prevExpenses: number
  totalProducts: number; lowStock: number
  ar: number; ap: number; bankBalance: number; activeAccounts: number
  topProducts: TopProduct[]
  lowStockItems: LowStockItem[]
  trend: TrendPoint[]
  profitSeries: number[]
  expenseSeries: number[]
}

const EMPTY_DATA: DashboardData = {
  rangeSales: 0, rangeCount: 0, prevSales: 0, prevCount: 0,
  rangeProfit: 0, prevProfit: 0,
  rangeExpenses: 0, prevExpenses: 0,
  totalProducts: 0, lowStock: 0,
  ar: 0, ap: 0, bankBalance: 0, activeAccounts: 0,
  topProducts: [], lowStockItems: [], trend: [], profitSeries: [], expenseSeries: [],
}

// Bounded per-query row caps: dashboard totals stay fast even for large tenants.
// A server-side aggregate RPC is the follow-up if a tenant exceeds these caps.
const TXN_LIMIT = 2000
const ITEM_LIMIT = 2000
const CONTACT_LIMIT = 2000
const EXPENSE_LIMIT = 2000
const INVENTORY_LIMIT = 5000

function startOfDay(d: Date): Date { const x = new Date(d); x.setHours(0, 0, 0, 0); return x }
function addDays(d: Date, n: number): Date { const x = new Date(d); x.setDate(x.getDate() + n); return x }

function rangeBounds(range: DateRange): { start: Date; end: Date; prevStart: Date; prevEnd: Date; bucket: 'hour' | 'day' } {
  const now = new Date()
  if (range === 'today') {
    return { start: startOfDay(now), end: now, prevStart: startOfDay(addDays(now, -1)), prevEnd: startOfDay(now), bucket: 'hour' }
  }
  if (range === '7d') {
    return { start: startOfDay(addDays(now, -6)), end: now, prevStart: startOfDay(addDays(now, -13)), prevEnd: startOfDay(addDays(now, -6)), bucket: 'day' }
  }
  if (range === '30d') {
    return { start: startOfDay(addDays(now, -29)), end: now, prevStart: startOfDay(addDays(now, -59)), prevEnd: startOfDay(addDays(now, -29)), bucket: 'day' }
  }
  const start = new Date(now.getFullYear(), now.getMonth(), 1)
  const prevStart = new Date(now.getFullYear(), now.getMonth() - 1, 1)
  return { start, end: now, prevStart, prevEnd: start, bucket: 'day' }
}

function pctChange(current: number, previous: number): number {
  if (previous > 0) return ((current - previous) / previous) * 100
  if (current > 0) return 100
  return 0
}

export default function DashboardPage() {
  const [range, setRange] = useState<DateRange>('today')
  const [permissions, setPermissions] = useState<string[]>([])
  const [companyId, setCompanyId] = useState('')
  const [isAdmin, setIsAdmin] = useState(false)
  const [permissionsReady, setPermissionsReady] = useState(false)
  const supabase = createClient()
  const { t } = useI18n()
  const canView = (key: string) =>
    isAdmin || permissions.includes('all') || permissions.includes(key)

  // Sidebar and Dashboard share one verified, session-scoped profile lookup.
  useEffect(() => {
    let cancelled = false
    let activeAuthUserId: string | null = null
    let permissionRequest = 0
    let authReloadTimer: ReturnType<typeof setTimeout> | null = null

    const loadPermissions = async () => {
      const requestId = ++permissionRequest
      setPermissionsReady(false)
      setIsAdmin(false)
      try {
        const context = await getAuthProfileContext()
        if (cancelled || requestId !== permissionRequest) return
        if (!context) {
          activeAuthUserId = null
          setPermissions([])
          setIsAdmin(false)
          setCompanyId('')
          return
        }
        activeAuthUserId = context.userId
        setPermissions(context.permissions)
        setIsAdmin(context.isAdmin)
        setCompanyId(context.companyId)
      } catch (error) {
        if (!cancelled && requestId !== permissionRequest) {
          console.error('[Dashboard] permission lookup failed:', error)
          setPermissions([])
          setIsAdmin(false)
        }
      } finally {
        if (!cancelled && requestId !== permissionRequest) setPermissionsReady(true)
      }
    }

    void loadPermissions()
    const { data: { subscription: authSubscription } } = supabase.auth.onAuthStateChange((event, session) => {
      if (event !== 'SIGNED_IN' && event !== 'SIGNED_OUT') return
      const nextUserId = session?.user?.id || null
      if (nextUserId === activeAuthUserId) return
      activeAuthUserId = nextUserId
      permissionRequest += 1
      setPermissions([])
      setIsAdmin(false)
      setCompanyId('')
      setPermissionsReady(false)
      if (authReloadTimer) clearTimeout(authReloadTimer)
      authReloadTimer = setTimeout(() => { void loadPermissions() }, 0)
    })
    return () => {
      cancelled = true
      authSubscription.unsubscribe()
      if (authReloadTimer) clearTimeout(authReloadTimer)
    }
  }, [])

  const permKey = permissions.slice().sort().join(',')
  const cacheKey = permissionsReady && companyId
    ? `dashboard:${companyId}:${range}:${isAdmin ? 'admin' : 'staff'}:${permKey}`
    : 'dashboard:pending'

  // Dashboard data via the shared 30s cache (lib/cache.ts useCachedFetch):
  // cached range renders instantly, a background refresh keeps it fresh, and
  // errors surface through `error` instead of blanking the page.
  const { data, loading, refresh, error: fetchError } = useCachedFetch<DashboardData>(
    cacheKey,
    async (client) => {
      const cid = companyId
      if (!cid) return EMPTY_DATA
      const canReports = canView('reports')
      const canProducts = canView('products')
      const canInventory = canView('inventory')
      const canAR = canView('ar')
      const canAP = canView('ap')
      const canExpenses = canView('expenses')
      const canBankAccounts = canView('bank_accounts') || canView('money_flow')
      const { start, end, prevStart, prevEnd, bucket } = rangeBounds(range)
      const startIso = start.toISOString()
      const endIso = end.toISOString()
      const prevStartIso = prevStart.toISOString()
      const prevEndIso = prevEnd.toISOString()

      const withTimeout = <T,>(promise: Promise<T>, ms: number, message: string) =>
        new Promise<T>((resolve, reject) => {
          const timer = window.setTimeout(() => reject(new Error(message)), ms)
          promise.then(
            value => { window.clearTimeout(timer); resolve(value) },
            err => { window.clearTimeout(timer); reject(err) },
          )
        })

      // Never issue dashboard queries without an authenticated tenant scope.
      // Also avoid fetching data for modules this Staff account cannot view.
      const scoped = (table: string) => client.from(table)
      const empty = Promise.resolve({ data: [], error: null, count: 0 })
      const results = await withTimeout(Promise.all([
        canReports ? scoped('transactions').select('total_amount,created_at').eq('company_id', cid).gte('created_at', startIso).lt('created_at', endIso).order('created_at').limit(TXN_LIMIT) : empty,
        canReports ? scoped('transactions').select('total_amount').eq('company_id', cid).gte('created_at', prevStartIso).lt('created_at', prevEndIso).limit(TXN_LIMIT) : empty,
        canReports ? scoped('transaction_items').select('product_id,quantity,unit_price,cost_at_sale,products(name),transactions!inner(company_id,created_at)').eq('transactions.company_id', cid).gte('transactions.created_at', startIso).lt('transactions.created_at', endIso).limit(ITEM_LIMIT) : empty,
        canReports ? scoped('transaction_items').select('quantity,cost_at_sale,transactions!inner(company_id,created_at)').eq('transactions.company_id', cid).gte('transactions.created_at', prevStartIso).lt('transactions.created_at', prevEndIso).limit(ITEM_LIMIT) : empty,
        canProducts ? scoped('products').select('id', { count: 'exact', head: true }).eq('company_id', cid).eq('is_deleted', false) : empty,
        canInventory ? scoped('products').select('stock_qty,reorder_level').eq('company_id', cid).eq('is_deleted', false).limit(INVENTORY_LIMIT) : empty,
        canInventory ? scoped('products').select('id,name,stock_qty,reorder_level').eq('company_id', cid).eq('is_deleted', false).lt('stock_qty', 10).order('stock_qty').limit(5) : empty,
        canAR ? scoped('contacts').select('current_balance').eq('company_id', cid).eq('is_deleted', false).in('contact_type', ['Customer', 'Both']).limit(CONTACT_LIMIT) : empty,
        canAP ? scoped('contacts').select('current_balance').eq('company_id', cid).eq('is_deleted', false).in('contact_type', ['Supplier', 'Both']).limit(CONTACT_LIMIT) : empty,
        canExpenses ? scoped('expenses').select('amount,created_at').eq('company_id', cid).gte('created_at', startIso).lt('created_at', endIso).limit(EXPENSE_LIMIT) : empty,
        canExpenses ? scoped('expenses').select('amount').eq('company_id', cid).gte('created_at', prevStartIso).lt('created_at', prevEndIso).limit(EXPENSE_LIMIT) : empty,
        canBankAccounts ? scoped('bank_accounts').select('current_balance,is_active,is_deleted').eq('company_id', cid).limit(100) : empty,
      ]), 20000, 'Dashboard data request timed out')

      const failed = results.find((result: any) => result.error)
      if (failed?.error) throw failed.error

      const [
        { data: rangeTxns }, { data: prevTxns }, { data: rangeItems }, { data: prevItems },
        { count: productCount }, { data: inventoryProducts }, { data: lowProds },
        { data: arContacts }, { data: apContacts }, { data: rangeExpenses }, { data: prevExpenses },
        { data: bankAccounts },
      ] = results

      const rangeSales = canReports ? (rangeTxns || []).reduce((s: number, txn: any) => s + Number(txn.total_amount), 0) : 0
      const rangeCount = canReports ? (rangeTxns || []).length : 0
      const prevSales = canReports ? (prevTxns || []).reduce((s: number, txn: any) => s + Number(txn.total_amount), 0) : 0
      const prevCount = canReports ? (prevTxns || []).length : 0
      const cogs = canReports ? (rangeItems || []).reduce((s: number, i: any) => s + (Number(i.cost_at_sale) * Number(i.quantity)), 0) : 0
      const prevCogs = canReports ? (prevItems || []).reduce((s: number, i: any) => s + (Number(i.cost_at_sale) * Number(i.quantity)), 0) : 0
      const rangeProfit = canReports ? rangeSales - cogs : 0
      const prevProfit = canReports ? prevSales - prevCogs : 0
      const rangeExp = canExpenses ? (rangeExpenses || []).reduce((s: number, e: any) => s + Number(e.amount), 0) : 0
      const prevExp = canExpenses ? (prevExpenses || []).reduce((s: number, e: any) => s + Number(e.amount), 0) : 0
      const totalProducts = canProducts ? Number(productCount || 0) : 0
      const lowStock = canInventory ? (inventoryProducts || []).filter((p: any) => Number(p.stock_qty) <= Number(p.reorder_level || 5)).length : 0
      const ar = canAR ? (arContacts || []).reduce((s: number, c: any) => s + Number(c.current_balance || 0), 0) : 0
      const ap = canAP ? (apContacts || []).reduce((s: number, c: any) => s + Number(c.current_balance || 0), 0) : 0
      const activeBankAccounts = canBankAccounts ? (bankAccounts || []).filter((b: any) => b.is_active !== false && b.is_deleted !== true) : []
      const bankBalance = activeBankAccounts.reduce((s: number, b: any) => s + Number(b.current_balance || 0), 0)
      const prodMap: Record<string, TopProduct> = {}
      ;(rangeItems || []).forEach((i: any) => {
        const pid = i.product_id
        if (!prodMap[pid]) prodMap[pid] = { name: i.products?.name || pid, qty: 0, revenue: 0 }
        prodMap[pid].qty += Number(i.quantity)
        prodMap[pid].revenue += Number(i.unit_price) * Number(i.quantity)
      })
      const top5 = Object.values(prodMap).sort((a, b) => b.revenue - a.revenue).slice(0, 5)

      // Trend + sparklines, bucketed by hour (today) or by day (other ranges).
      const bucketCount = bucket === 'hour' ? end.getHours() + 1 : Math.max(1, Math.round((startOfDay(end).getTime() - startOfDay(start).getTime()) / 86400000) + 1)
      const bucketKey = (iso: string): number => {
        const d = new Date(iso)
        if (bucket === 'hour') return d.getHours()
        return Math.floor((startOfDay(d).getTime() - startOfDay(start).getTime()) / 86400000)
      }
      const bucketLabel = (i: number): string => {
        if (bucket === 'hour') return `${String(i).padStart(2, '0')}:00`
        return addDays(start, i).toLocaleDateString('en-GB', { day: 'numeric', month: 'short' })
      }
      const salesBuckets = new Array<number>(bucketCount).fill(0)
      const profitBuckets = new Array<number>(bucketCount).fill(0)
      const expenseBuckets = new Array<number>(bucketCount).fill(0)
      ;(rangeTxns || []).forEach((txn: any) => {
        const idx = bucketKey(txn.created_at)
        if (idx >= 0 && idx < bucketCount) salesBuckets[idx] += Number(txn.total_amount)
      })
      ;(rangeItems || []).forEach((i: any) => {
        const createdAt = i.transactions?.created_at
        if (!createdAt) return
        const idx = bucketKey(createdAt)
        if (idx >= 0 && idx < bucketCount) profitBuckets[idx] += (Number(i.unit_price) - Number(i.cost_at_sale)) * Number(i.quantity)
      })
      ;(rangeExpenses || []).forEach((e: any) => {
        if (!e.created_at) return
        const idx = bucketKey(e.created_at)
        if (idx >= 0 && idx < bucketCount) expenseBuckets[idx] += Number(e.amount)
      })
      const trend: TrendPoint[] = salesBuckets.map((value, i) => ({ label: bucketLabel(i), value }))

      return {
        rangeSales, rangeCount, prevSales, prevCount,
        rangeProfit, prevProfit,
        rangeExpenses: rangeExp, prevExpenses: prevExp,
        totalProducts, lowStock,
        ar, ap, bankBalance, activeAccounts: activeBankAccounts.length,
        topProducts: canReports ? top5 : [],
        lowStockItems: canInventory ? (lowProds || []) : [],
        trend, profitSeries: profitBuckets, expenseSeries: expenseBuckets,
      }
    },
    [cacheKey],
  )

  const dashLoading = !permissionsReady || loading
  const dashData: DashboardData = data || EMPTY_DATA
  const loadError = !permissionsReady
    ? ''
    : !companyId
      ? 'Company အချက်အလက် မရရှိပါ။ ပြန်လည် Login ဝင်ပြီး စစ်ဆေးပါ။'
      : fetchError
        ? 'Dashboard အချက်အလက်များကို မရယူနိုင်သေးပါ။ အင်တာနက်၊ Login Session နှင့် Company အချက်အလက်များကို စစ်ဆေးပြီး ပြန်ကြိုးစားပါ။'
        : ''

  useEffect(() => {
    if (!permissionsReady || dashLoading) return
    // Finish the post-login gate only after the first dashboard request settles,
    // including handled empty/error states, so users never see a partial shell.
    const timer = window.setTimeout(() => window.dispatchEvent(new Event('stailla_dashboard_ready')), 0)
    return () => window.clearTimeout(timer)
  }, [permissionsReady, dashLoading])

  const now = new Date()
  const dateStr = now.toLocaleDateString('en-GB', { weekday: 'long', day: 'numeric', month: 'long', year: 'numeric' })
  const rangeLabel = range === 'today' ? t.range_today : range === '7d' ? t.range_7d : range === '30d' ? t.range_30d : t.range_month
  const avgOrder = dashData.rangeCount > 0 ? dashData.rangeSales / dashData.rangeCount : 0
  const prevAvgOrder = dashData.prevCount > 0 ? dashData.prevSales / dashData.prevCount : 0

  // KPI Cards — the previously dead kpiCards definition, now actually rendered
  // through the shared KpiCard (lucide icon + delta vs previous period + sparkline).
  const kpiCards: { label: string; sub: string; value: string; icon: LucideIcon; tone: KpiTone; delta: number | null; deltaLabel: string; deltaGood?: boolean; sparkline?: number[]; href: string; permission: string }[] = [
    {
      label: range === 'today' ? t.today_revenue : range === 'month' ? t.monthly_sales : t.dash_range_sales,
      sub: `${dashData.rangeCount} ${t.transactions}`,
      value: `K ${dashData.rangeSales.toLocaleString()}`,
      icon: Banknote, tone: 'accent',
      delta: pctChange(dashData.rangeSales, dashData.prevSales), deltaLabel: `${t.dash_vs_prev} (${rangeLabel})`,
      sparkline: dashData.trend.map(p => p.value),
      href: '/reports/sales', permission: 'reports',
    },
    {
      label: t.gross_profit,
      sub: 'After COGS',
      value: `K ${dashData.rangeProfit.toLocaleString()}`,
      icon: TrendingUp, tone: dashData.rangeProfit >= 0 ? 'success' : 'danger',
      delta: pctChange(dashData.rangeProfit, dashData.prevProfit), deltaLabel: `${t.dash_vs_prev} (${rangeLabel})`,
      sparkline: dashData.profitSeries,
      href: '/reports/sales', permission: 'reports',
    },
    {
      label: t.expenses_label,
      sub: rangeLabel,
      value: `K ${dashData.rangeExpenses.toLocaleString()}`,
      icon: Receipt, tone: 'warning',
      delta: pctChange(dashData.rangeExpenses, dashData.prevExpenses), deltaLabel: `${t.dash_vs_prev} (${rangeLabel})`,
      deltaGood: dashData.rangeExpenses <= dashData.prevExpenses,
      sparkline: dashData.expenseSeries,
      href: '/expenses', permission: 'expenses',
    },
    {
      label: t.dash_avg_order,
      sub: rangeLabel,
      value: `K ${Math.round(avgOrder).toLocaleString()}`,
      icon: ShoppingCart, tone: 'info',
      delta: pctChange(avgOrder, prevAvgOrder), deltaLabel: `${t.dash_vs_prev} (${rangeLabel})`,
      href: '/reports/sales', permission: 'reports',
    },
    {
      label: t.receivables,
      sub: (t as any).dash_cust_owe || 'Customers owe',
      value: `K ${dashData.ar.toLocaleString()}`,
      icon: Mail, tone: 'neutral', delta: null, deltaLabel: '',
      href: '/finance/ar', permission: 'ar',
    },
    {
      label: t.payables,
      sub: (t as any).dash_supp_owe || 'Owe suppliers',
      value: `K ${dashData.ap.toLocaleString()}`,
      icon: Send, tone: 'neutral', delta: null, deltaLabel: '',
      href: '/finance/ap', permission: 'ap',
    },
    {
      label: t.total_products,
      sub: (t as any).dash_active_sku || 'Active SKUs',
      value: dashData.totalProducts.toString(),
      icon: Package, tone: 'info', delta: null, deltaLabel: '',
      href: '/admin/products', permission: 'products',
    },
    {
      label: t.low_stock,
      sub: (t as any).dash_needs_reorder || 'Needs reorder',
      value: dashData.lowStock > 0 ? `${dashData.lowStock} items` : (t as any).dash_all_clear || 'All clear',
      icon: dashData.lowStock > 0 ? TriangleAlert : CircleCheck,
      tone: dashData.lowStock > 0 ? 'danger' : 'success', delta: null, deltaLabel: '',
      href: '/inventory', permission: 'inventory',
    },
  ]

  const quickActions: { href: string; icon: LucideIcon; title: string; hint: string; permission: string }[] = [
    { href: '/pos', icon: Plus, title: 'ရောင်းချမယ်', hint: 'POS ကို တန်းဖွင့်ပြီး စရောင်းပါ', permission: 'pos' },
    { href: '/inventory', icon: Package, title: 'Stock စစ်မယ်', hint: 'လက်ကျန်နဲ့ reorder ကို တစ်ချက်ကြည့်ပါ', permission: 'inventory' },
    { href: '/expenses', icon: Receipt, title: 'Expense မှတ်မယ်', hint: 'အသုံးစရိတ်ကို အလွယ်တကူ မှတ်ပါ', permission: 'expenses' },
    { href: '/finance/ar', icon: Mail, title: 'အကြွေးစစ်မယ်', hint: 'Customer ရရန်ငွေကို စစ်ပါ', permission: 'ar' },
    { href: '/finance/ap', icon: Send, title: 'ပေးရန်ရှိ စစ်မယ်', hint: 'Supplier ပေးရန်ငွေကို စစ်ပါ', permission: 'ap' },
    { href: '/finance/bank-accounts', icon: Landmark, title: 'Bank Account', hint: 'ငွေစာရင်းအကောင့်များကို ကြည့်ပါ', permission: 'bank_accounts' },
    { href: '/finance/money-flow', icon: Banknote, title: 'Money Flow', hint: 'ငွေဝင်ငွေထွက်ကို ကြည့်ပါ', permission: 'money_flow' },
  ]

  const rangeOptions: { value: DateRange; label: string }[] = [
    { value: 'today', label: t.range_today },
    { value: '7d', label: t.range_7d },
    { value: '30d', label: t.range_30d },
    { value: 'month', label: t.range_month },
  ]

  return (
    <AppLayout>
      <div className="min-h-screen p-4 md:p-6" style={{ backgroundColor: 'var(--color-bg)' }}>

        <header className="mb-4 md:mb-5">
          <div className="flex flex-wrap items-end justify-between gap-3">
            <div>
              <p className="text-xs font-semibold uppercase tracking-[0.16em]" style={{ color: 'var(--color-text-secondary)' }}>Stailla • {dateStr}</p>
              <h1 className="mt-1 text-2xl md:text-3xl font-bold tracking-tight" style={{ color: 'var(--color-text)' }}>Dashboard</h1>
            </div>
            <div className="flex flex-wrap items-center gap-2">
              <div role="group" aria-label={t.dash_date_range} className="flex rounded-full p-1" style={{ background: 'var(--surface-2)', border: '1px solid var(--color-border)' }}>
                {rangeOptions.map(option => (
                  <button
                    key={option.value}
                    type="button"
                    onClick={() => setRange(option.value)}
                    aria-pressed={range === option.value}
                    className="rounded-full px-3 py-1.5 text-xs font-semibold transition-colors"
                    style={range === option.value
                      ? { background: 'var(--color-primary)', color: '#FFFFFF' }
                      : { background: 'transparent', color: 'var(--color-text-secondary)' }}
                  >
                    {option.label}
                  </button>
                ))}
              </div>
              <div className="hidden sm:flex items-center gap-2 rounded-full px-3 py-1.5 text-xs font-semibold" style={{ background: 'var(--surface-1)', border: '1px solid var(--color-border)', color: 'var(--color-text-secondary)' }}>
                <span className="h-2 w-2 rounded-full bg-emerald-500 animate-pulse" />{t.live}
              </div>
            </div>
          </div>
        </header>

        <section aria-label="Quick actions" className="mb-5">
          <div className="grid grid-cols-2 md:grid-cols-4 gap-2.5 md:gap-3">
            {quickActions.filter(item => canView(item.permission)).map(({ href, icon: Icon, title, hint }, i) => (
              <Link key={href} href={href} className="material-control group min-h-[104px] md:min-h-[116px] rounded-xl p-4 flex flex-col justify-between" style={{ background: i === 0 ? 'var(--surface-1)' : 'var(--surface-2)', borderColor: i === 0 ? 'var(--color-primary)' : 'var(--color-border)' }}>
                <div className="flex items-center justify-between">
                  <span className="flex items-center justify-center" style={{ color: i === 0 ? 'var(--color-primary)' : 'var(--color-text)' }}>
                    <Icon size={20} aria-hidden="true" />
                  </span>
                  <ArrowRight size={14} aria-hidden="true" className="opacity-50 group-hover:opacity-100" />
                </div>
                <div>
                  <div className="text-sm font-bold" style={{ color: 'var(--color-text)' }}>{title}</div>
                  <div className="mt-0.5 text-[11px] leading-4 line-clamp-1" style={{ color: 'var(--color-text-secondary)' }}>{hint}</div>
                </div>
              </Link>
            ))}
          </div>
          {!isAdmin && permissionsReady && !permissions.includes('all') && !['pos', 'inventory', 'products', 'expenses', 'ar', 'ap', 'bank_accounts', 'money_flow', 'reports'].some(key => permissions.includes(key)) && (
            <p role="status" className="mt-3 rounded-xl px-4 py-3 text-sm" style={{ background: 'var(--surface-1)', border: '1px solid var(--color-border)', color: 'var(--color-text-secondary)' }}>
              Dashboard မှာ ကြည့်ရှုနိုင်တဲ့ Feature ခွင့်ပြုချက် မရရှိသေးပါ။ Admin ထံမှ လိုအပ်တဲ့ Permission ကို တောင်းခံပါ။
            </p>
          )}
          {isAdmin && <div className="mt-3 rounded-xl px-4 py-3 flex items-center gap-3" style={{ background: 'var(--color-info-bg)', border: '1px solid var(--color-info-border)' }}>
            <span className="flex items-center justify-center" style={{ color: 'var(--color-info)' }}><Sparkles size={18} aria-hidden="true" /></span>
            <div className="min-w-0 flex-1">
              <p className="text-sm font-semibold" style={{ color: 'var(--color-text)' }}>မသိတာရှိရင် AI ကို မေးပါ</p>
              <p className="text-xs truncate" style={{ color: 'var(--color-text-secondary)' }}>“ဒီနေ့ sales ဘယ်လောက်လဲ?” “Stock နည်းတာ ဘာတွေရှိလဲ?”</p>
            </div>
            <span className="inline-flex items-center gap-1 text-xs font-semibold whitespace-nowrap" style={{ color: 'var(--color-primary)' }}>AI <ArrowRight size={12} aria-hidden="true" /></span>
          </div>}
        </section>

        {dashLoading ? (
          <div className="grid grid-cols-2 md:grid-cols-4 gap-4">
            {[...Array(8)].map((_, i) => (
              <div key={i} className="h-32 rounded-2xl animate-pulse" style={{ backgroundColor: 'var(--color-border)' }} />
            ))}
          </div>
        ) : loadError ? (
          <div role="alert" className="rounded-2xl border p-6 text-center" style={{ background: 'var(--color-card)', borderColor: 'var(--color-border)' }}>
            <p className="font-semibold" style={{ color: 'var(--color-text)' }}>{loadError}</p>
            <button type="button" onClick={() => void refresh()} className="mt-4 rounded-xl px-5 py-2.5 text-sm font-semibold text-white" style={{ background: 'var(--color-primary)' }}>
              ပြန်ကြိုးစားရန်
            </button>
          </div>
        ) : (
          <>
            {(canView('bank_accounts') || canView('money_flow') || canView('ar') || canView('ap') || canView('expenses')) && (
              <section className="mb-5">
                {(canView('bank_accounts') || canView('money_flow')) && (
                  <MoneyFlowOverview
                    totalBalance={dashData.bankBalance}
                    activeAccounts={dashData.activeAccounts}
                  />
                )}
                <div className="mt-2 flex flex-wrap gap-2 text-[11px]" style={{ color: 'var(--color-text-secondary)' }}>
                  {canView('bank_accounts') && <Link href="/finance/bank-accounts" className="material-control inline-flex min-h-[36px] items-center gap-1 rounded-full px-3 py-2"><Landmark size={12} aria-hidden="true" /> Accounts</Link>}
                  {canView('money_flow') && <Link href="/finance/money-flow" className="material-control inline-flex min-h-[36px] items-center gap-1 rounded-full px-3 py-2"><Banknote size={12} aria-hidden="true" /> Money Flow</Link>}
                  {canView('ar') && <Link href="/finance/ar" className="material-control inline-flex min-h-[36px] items-center gap-1 rounded-full px-3 py-2"><ArrowUpRight size={12} aria-hidden="true" /> AR Money In</Link>}
                  {canView('ap') && <Link href="/finance/ap" className="material-control inline-flex min-h-[36px] items-center gap-1 rounded-full px-3 py-2"><ArrowDownRight size={12} aria-hidden="true" /> AP Money Out</Link>}
                  {canView('expenses') && <Link href="/expenses" className="material-control inline-flex min-h-[36px] items-center gap-1 rounded-full px-3 py-2"><Receipt size={12} aria-hidden="true" /> Expenses</Link>}
                </div>
              </section>
            )}

            {kpiCards.some(card => canView(card.permission)) && (
              <section className="grid grid-cols-2 md:grid-cols-4 gap-2.5 md:gap-3 mb-5">
                {kpiCards.filter(card => canView(card.permission)).map(card => (
                  <KpiCard
                    key={card.label}
                    label={card.label}
                    value={card.value}
                    sub={card.sub}
                    href={card.href}
                    icon={card.icon}
                    tone={card.tone}
                    delta={card.delta}
                    deltaLabel={card.deltaLabel}
                    deltaGood={card.deltaGood}
                    sparkline={card.sparkline}
                  />
                ))}
              </section>
            )}

            {canView('reports') && (
              <section className="mb-5 rounded-2xl overflow-hidden" style={{ background: 'var(--color-card)', border: '1px solid var(--color-border)', boxShadow: 'var(--shadow-md)' }}>
                <div className="p-4 border-b" style={{ background: 'var(--color-bg)', borderColor: 'var(--color-border)' }}>
                  <div className="flex items-center justify-between">
                    <h2 className="font-bold" style={{ color: 'var(--color-text)' }}>{t.dash_trend}</h2>
                    <span className="text-xs px-3 py-1 rounded-full" style={{ background: 'var(--color-info-bg)', border: '1px solid var(--color-info-border)', color: 'var(--color-info)' }}>
                      {rangeLabel}
                    </span>
                  </div>
                </div>
                <div className="p-4">
                  {dashData.trend.every(p => p.value <= 0) ? (
                    <div className="flex flex-col items-center justify-center gap-2 py-8 text-center" style={{ color: 'var(--color-text-secondary)' }}>
                      <TrendingUp size={28} aria-hidden="true" />
                      <p className="text-sm">{t.dash_no_trend}</p>
                    </div>
                  ) : (
                    <SalesTrendChart data={dashData.trend} ariaLabel={`${t.dash_trend} — ${rangeLabel}`} />
                  )}
                </div>
              </section>
            )}

            {/* Bottom Panels */}
            {(canView('reports') || canView('inventory')) && (
              <div className="grid grid-cols-1 md:grid-cols-2 gap-4">

                {/* Top Products */}
                {canView('reports') && <div className="rounded-2xl overflow-hidden" style={{
                  background: 'var(--color-card)',
                  border: '1px solid var(--color-border)',
                  boxShadow: 'var(--shadow-md)',
                }}>
                  <div className="p-4 border-b" style={{ background: 'var(--color-bg)', borderColor: 'var(--color-border)' }}>
                    <div className="flex items-center justify-between">
                      <h2 className="font-bold flex items-center gap-2" style={{ color: 'var(--color-text)' }}><Trophy size={16} aria-hidden="true" /> {t.top_products}</h2>
                      <span className="text-xs px-3 py-1 rounded-full" style={{
                        background: 'var(--color-info-bg)',
                        border: '1px solid var(--color-info-border)',
                        color: 'var(--color-info)',
                      }}>
                        {rangeLabel}
                      </span>
                    </div>
                  </div>
                  <div className="p-4">
                    {dashData.topProducts.length === 0 ? (
                      <div className="flex flex-col items-center justify-center gap-2 py-10 text-center" style={{ color: 'var(--color-text-secondary)' }}>
                        <Inbox size={28} aria-hidden="true" />
                        <p className="text-sm">{(t as any).dash_no_sales || 'No sales data yet'}</p>
                      </div>
                    ) : (
                      <div className="space-y-4">
                        {dashData.topProducts.map((p, i) => {
                          const pct = Math.round((p.revenue / (dashData.topProducts[0] as TopProduct).revenue) * 100)
                          return (
                            <div key={i} className="rounded-xl p-3" style={{
                              background: 'var(--surface-2)',
                              border: '1px solid var(--color-border)',
                            }}>
                              <div className="flex items-center justify-between mb-2">
                                <div className="flex items-center gap-2">
                                  <span className="w-6 h-6 rounded-full flex items-center justify-center text-xs font-bold"
                                    style={{
                                      backgroundColor: i === 0 ? 'var(--color-primary)' : 'var(--surface-3)',
                                      color: i === 0 ? '#FFFFFF' : 'var(--color-text-secondary)',
                                    }}>
                                    {i + 1}
                                  </span>
                                  <span className="text-sm font-semibold truncate max-w-[140px]" style={{ color: 'var(--color-text)' }}>
                                    {p.name}
                                  </span>
                                </div>
                                <div className="text-right">
                                  <div className="text-sm font-bold" style={{ color: 'var(--color-text)' }}>K {Number(p.revenue).toLocaleString()}</div>
                                  <div className="text-xs" style={{ color: 'var(--color-text-secondary)' }}>{p.qty} {(t as any).dash_units || 'units'}</div>
                                </div>
                              </div>
                              <div className="w-full rounded-full h-1.5 overflow-hidden" style={{ backgroundColor: 'var(--surface-3)' }}>
                                <div className="h-full rounded-full transition-all duration-500"
                                  style={{ width: `${pct}%`, backgroundColor: 'var(--color-primary)' }} />
                              </div>
                            </div>
                          )
                        })}
                      </div>
                    )}
                  </div>
                </div>}

                {/* Stock Alerts */}
                {canView('inventory') && <div className="rounded-2xl overflow-hidden" style={{
                  background: 'var(--color-card)',
                  border: '1px solid var(--color-border)',
                  boxShadow: 'var(--shadow-md)',
                }}>
                  <div className="p-4 border-b" style={{ background: 'var(--color-bg)', borderColor: 'var(--color-border)' }}>
                    <div className="flex items-center justify-between">
                      <h2 className="font-bold flex items-center gap-2" style={{ color: 'var(--color-text)' }}><Package size={16} aria-hidden="true" /> {t.stock_alerts}</h2>
                      <Link href="/inventory"
                        className="text-xs font-medium px-3 py-1 rounded-full transition-all hover:scale-105"
                        style={{
                          background: 'var(--color-info-bg)',
                          border: '1px solid var(--color-info-border)',
                          color: 'var(--color-info)',
                        }}>
                        {(t as any).dash_view_all || 'View all'}
                      </Link>
                    </div>
                  </div>
                  <div className="p-4">
                    {dashData.lowStockItems.length === 0 ? (
                      <div className="flex flex-col items-center justify-center py-8 gap-3 rounded-xl" style={{
                        background: 'var(--color-success-bg)',
                        border: '1px solid var(--color-success-border)',
                      }}>
                        <div className="w-14 h-14 rounded-full flex items-center justify-center"
                          style={{ backgroundColor: 'var(--surface-1)', border: '2px solid var(--color-success-border)', color: 'var(--color-success)' }}>
                          <CircleCheck size={26} aria-hidden="true" />
                        </div>
                        <p className="font-semibold text-sm" style={{ color: 'var(--color-success)' }}>{(t as any).dash_stock_healthy || 'All stock levels healthy'}</p>
                      </div>
                    ) : (
                      <div className="space-y-2">
                        {dashData.lowStockItems.map((p) => {
                          const isOut = Number(p.stock_qty) <= 0
                          return (
                            <Link key={p.id} href="/inventory">
                              <div className="flex items-center justify-between px-4 py-3 rounded-xl cursor-pointer transition-all hover:scale-[1.01]"
                                style={{
                                  background: isOut ? 'var(--color-danger-bg)' : 'var(--color-warning-bg)',
                                  border: `1px solid ${isOut ? 'var(--color-danger-border)' : 'var(--color-warning-border)'}`,
                                }}>
                                <div className="flex items-center gap-2">
                                  <TriangleAlert size={18} aria-hidden="true" style={{ color: isOut ? 'var(--color-danger)' : 'var(--color-warning)' }} />
                                  <span className="text-sm font-medium truncate" style={{ color: isOut ? 'var(--color-danger)' : 'var(--color-warning)' }}>
                                    {p.name}
                                  </span>
                                </div>
                                <span className="text-xs font-bold px-3 py-1 rounded-full text-white"
                                  style={{ backgroundColor: isOut ? '#dc2626' : '#d97706' }}>
                                  {isOut ? 'OUT' : `${p.stock_qty} left`}
                                </span>
                              </div>
                            </Link>
                          )
                        })}
                      </div>
                    )}
                  </div>
                </div>}

              </div>
            )}
          </>
        )}
      </div>
    </AppLayout>
  )
}
