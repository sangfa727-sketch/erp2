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
import Button from '@/components/ui/Button'
import Card, { CardBody, CardHeader } from '@/components/ui/Card'
import Badge from '@/components/ui/Badge'
import SalesTrendChart, { type TrendPoint } from '@/components/ui/SalesTrendChart'
import { useCachedFetch } from '@/lib/cache'
import {
  ArrowDownRight, ArrowRight, ArrowUpRight, Banknote, CircleCheck, Inbox, Landmark,
  Mail, Package, Receipt, Send, ShoppingCart, Sparkles, TrendingUp,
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
  ar: number; arReview: number; ap: number; apReviewCount: number; apCommitment: number; bankBalance: number; activeAccounts: number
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
  ar: 0, arReview: 0, ap: 0, apReviewCount: 0, apCommitment: 0, bankBalance: 0, activeAccounts: 0,
  topProducts: [], lowStockItems: [], trend: [], profitSeries: [], expenseSeries: [],
}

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
  // Like-for-like (N1): month-to-date vs the same elapsed days last month
  // (e.g. Dec 1–10 vs Nov 1–10), not vs the full previous month, which made
  // the delta systematically negative early in the month. Clamped to `start`
  // so a short previous month never spills into the current month.
  const prevEnd = new Date(Math.min(startOfDay(addDays(prevStart, now.getDate())).getTime(), start.getTime()))
  return { start, end: now, prevStart, prevEnd, bucket: 'day' }
}

/** Percent change vs the previous period. Null means "new": there was no
    previous baseline, so showing a fake +100% would be misleading. */
function pctChange(current: number, previous: number): number | null {
  if (previous > 0) return ((current - previous) / previous) * 100
  if (current > 0) return null
  return 0
}

export default function DashboardPage() {
  const [range, setRange] = useState<DateRange>('today')
  const [permissions, setPermissions] = useState<string[]>([])
  const [companyId, setCompanyId] = useState('')
  const [isAdmin, setIsAdmin] = useState(false)
  const [isOwner, setIsOwner] = useState(false)
  const [permissionsReady, setPermissionsReady] = useState(false)
  const [permissionRevision, setPermissionRevision] = useState(0)
  const supabase = createClient()
  const { t, lang } = useI18n()
  const canView = (key: string) =>
    isOwner || permissions.includes('all') || permissions.includes(key)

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
      setIsOwner(false)
      try {
        // A stalled profile lookup must not leave the dashboard skeleton active forever.
        // Resolve to a safe no-context state; a full reload retries session/profile resolution.
        const context = await Promise.race([
          getAuthProfileContext(),
          new Promise<null>(resolve => window.setTimeout(() => resolve(null), 12_000)),
        ])
        if (cancelled || requestId !== permissionRequest) return
        if (!context) {
          activeAuthUserId = null
          setPermissions([])
          setIsAdmin(false)
          setIsOwner(false)
          setCompanyId('')
          return
        }
        activeAuthUserId = context.userId
        setPermissions(context.permissions)
        setIsAdmin(context.isAdmin)
        setIsOwner(context.isOwner)
        setCompanyId(context.companyId)
      } catch (error) {
        if (!cancelled && requestId === permissionRequest) {
          console.error('[Dashboard] permission lookup failed:', error)
          setPermissions([])
          setIsAdmin(false)
        }
      } finally {
        if (!cancelled && requestId === permissionRequest) setPermissionsReady(true)
      }
    }

    void loadPermissions()
    const handlePermissionsUpdated = () => {
      // Revoke the dashboard's cached capability immediately while the
      // authoritative profile/grants are reloaded.
      permissionRequest += 1
      setPermissions([])
      setIsAdmin(false)
      setIsOwner(false)
      setCompanyId('')
      setPermissionsReady(false)
      setPermissionRevision(value => value + 1)
      if (authReloadTimer) clearTimeout(authReloadTimer)
      authReloadTimer = setTimeout(() => { void loadPermissions() }, 0)
    }
    window.addEventListener('permissions-updated', handlePermissionsUpdated)
    const { data: { subscription: authSubscription } } = supabase.auth.onAuthStateChange((event, session) => {
      if (event !== 'SIGNED_IN' && event !== 'SIGNED_OUT') return
      const nextUserId = session?.user?.id || null
      if (nextUserId === activeAuthUserId) return
      activeAuthUserId = nextUserId
      permissionRequest += 1
      setPermissions([])
      setIsAdmin(false)
      setIsOwner(false)
      setCompanyId('')
      setPermissionsReady(false)
      if (authReloadTimer) clearTimeout(authReloadTimer)
      authReloadTimer = setTimeout(() => { void loadPermissions() }, 0)
    })
    return () => {
      cancelled = true
      authSubscription.unsubscribe()
      window.removeEventListener('permissions-updated', handlePermissionsUpdated)
      if (authReloadTimer) clearTimeout(authReloadTimer)
    }
  }, [])

  const permKey = permissions.slice().sort().join(',')
  const cacheKey = permissionsReady && companyId
    ? `dashboard:${companyId}:${range}:${isOwner ? 'owner' : isAdmin ? 'admin' : 'staff'}:${permKey}:revision-${permissionRevision}`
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
      const localDateKey = (date: Date) => `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, '0')}-${String(date.getDate()).padStart(2, '0')}`
      const startDate = localDateKey(start)
      const endDate = localDateKey(end)
      const prevStartDate = localDateKey(prevStart)
      const prevEndDate = localDateKey(prevEnd)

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
      // Supabase's REST row cap can silently truncate dashboard totals. Page
      // every detail query in stable ID order so accounting figures use all rows.
      const paged = (build: (from: number, to: number) => any) => (async () => {
        const rows: any[] = []
        const pageSize = 1000
        for (let from = 0; ; from += pageSize) {
          const { data: page, error } = await build(from, from + pageSize - 1)
          if (error) return { data: null, error, count: null }
          const batch = page || []
          rows.push(...batch)
          if (batch.length < pageSize) break
        }
        return { data: rows, error: null, count: rows.length }
      })()
      const results = await withTimeout(Promise.all([
        canReports ? paged((from, to) => scoped('transactions').select('id,total_amount,created_at').eq('company_id', cid).eq('is_posted', true).eq('is_reversed', false).gte('created_at', startIso).lt('created_at', endIso).order('created_at').order('id').range(from, to)) : empty,
        canReports ? paged((from, to) => scoped('transactions').select('id,total_amount').eq('company_id', cid).eq('is_posted', true).eq('is_reversed', false).gte('created_at', prevStartIso).lt('created_at', prevEndIso).order('id').range(from, to)) : empty,
        canReports ? paged((from, to) => scoped('transaction_items').select('id,product_id,quantity,unit_price,cost_at_sale,products(name),transactions!inner(company_id,created_at,is_posted,is_reversed)').eq('transactions.company_id', cid).eq('transactions.is_posted', true).eq('transactions.is_reversed', false).gte('transactions.created_at', startIso).lt('transactions.created_at', endIso).order('id').range(from, to)) : empty,
        canReports ? paged((from, to) => scoped('transaction_items').select('id,quantity,cost_at_sale,transactions!inner(company_id,created_at,is_posted,is_reversed)').eq('transactions.company_id', cid).eq('transactions.is_posted', true).eq('transactions.is_reversed', false).gte('transactions.created_at', prevStartIso).lt('transactions.created_at', prevEndIso).order('id').range(from, to)) : empty,
        canProducts ? scoped('products').select('id', { count: 'exact', head: true }).eq('company_id', cid).eq('is_deleted', false) : empty,
        canInventory ? paged((from, to) => scoped('products').select('id,stock_qty,reorder_level').eq('company_id', cid).eq('is_deleted', false).order('id').range(from, to)) : empty,
        canInventory ? scoped('products').select('id,name,stock_qty,reorder_level').eq('company_id', cid).eq('is_deleted', false).lt('stock_qty', 10).order('stock_qty').order('id').limit(5) : empty,
        canAR ? client.rpc('rpc_ar_reconciliation_v1', { p_limit: 1000, p_offset: 0 }) : Promise.resolve({ data: null, error: null }),
        canAP ? (async () => {
          const purchases: any[] = []
          const pageSize = 1000
          for (let offset = 0; ; ) {
            const { data, error } = await client.rpc('rpc_ap_reconciliation_v1', { p_limit: pageSize, p_offset: offset })
            if (error) return { data: null, error }
            const batch = ((data as any)?.purchases || []) as any[]
            purchases.push(...batch)
            if (!(data as any)?.has_more || batch.length === 0) break
            offset += batch.length
          }
          return { data: { purchases }, error: null }
        })() : Promise.resolve({ data: null, error: null }),
        canExpenses ? paged((from, to) => scoped('expenses').select('id,amount,expense_date').eq('company_id', cid).eq('is_voided', false).gte('expense_date', startDate).lte('expense_date', endDate).order('id').range(from, to)) : empty,
        canExpenses ? paged((from, to) => scoped('expenses').select('id,amount').eq('company_id', cid).eq('is_voided', false).gte('expense_date', prevStartDate).lt('expense_date', prevEndDate).order('id').range(from, to)) : empty,
        canBankAccounts ? paged((from, to) => scoped('bank_accounts').select('id,current_balance,is_active,is_deleted').eq('company_id', cid).order('id').range(from, to)) : empty,
      ]), 12_000, 'Dashboard data request timed out')

      const failed = results.find((result: any) => result.error)
      if (failed?.error) throw failed.error

      const [
        { data: rangeTxns }, { data: prevTxns }, { data: rangeItems }, { data: prevItems },
        { count: productCount }, { data: inventoryProducts }, { data: lowProds },
        { data: arReconciliation }, { data: apReconciliation }, { data: rangeExpenses }, { data: prevExpenses },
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
      const arSummary = (arReconciliation as any)?.summary || {}
      const ar = canAR ? Number(arSummary.verified_receivable || 0) : 0
      const arReview = canAR ? Number(arSummary.review_receivable || 0) : 0
      const apPurchases = canAP ? (((apReconciliation as any)?.purchases || []) as any[]) : []
      const ap = apPurchases.reduce((sum, purchase) => sum + Number(purchase.payable_amount || 0), 0)
      const apReviewCount = apPurchases.filter(purchase => purchase.source_status === 'unresolved_legacy' || purchase.source_status === 'payment_integrity_review').length
      const apCommitment = apPurchases.reduce((sum, purchase) => sum + Number(purchase.open_commitment_balance || 0), 0)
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
        return addDays(start, i).toLocaleDateString(lang === 'my' ? 'my-MM' : lang === 'th' ? 'th-TH' : 'en-GB', { day: 'numeric', month: 'short' })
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
        if (!e.expense_date) return
        const idx = bucketKey(`${e.expense_date}T00:00:00`)
        if (idx >= 0 && idx < bucketCount) expenseBuckets[idx] += Number(e.amount)
      })
      const trend: TrendPoint[] = salesBuckets.map((value, i) => ({ label: bucketLabel(i), value }))

      return {
        rangeSales, rangeCount, prevSales, prevCount,
        rangeProfit, prevProfit,
        rangeExpenses: rangeExp, prevExpenses: prevExp,
        totalProducts, lowStock,
        ar, arReview, ap, apReviewCount, apCommitment, bankBalance, activeAccounts: activeBankAccounts.length,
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
    const timer = window.setTimeout(() => {
      try { sessionStorage.setItem('stailla_dashboard_ready', '1') } catch {}
      window.dispatchEvent(new Event('stailla_dashboard_ready'))
    }, 0)
    return () => window.clearTimeout(timer)
  }, [permissionsReady, dashLoading])

  const now = new Date()
  const dateStr = now.toLocaleDateString(lang === 'my' ? 'my-MM' : lang === 'th' ? 'th-TH' : 'en-GB', { weekday: 'long', day: 'numeric', month: 'long', year: 'numeric' })
  const rangeLabel = range === 'today' ? t.range_today : range === '7d' ? t.range_7d : range === '30d' ? t.range_30d : t.range_month
  const avgOrder = dashData.rangeCount > 0 ? dashData.rangeSales / dashData.rangeCount : 0
  const prevAvgOrder = dashData.prevCount > 0 ? dashData.prevSales / dashData.prevCount : 0

  // KPI Cards — the previously dead kpiCards definition, now actually rendered
  // through the shared KpiCard (lucide icon + delta vs previous period + sparkline).
  // Deltas computed once so each KPI can show "New" when there is no baseline.
  const salesDelta = pctChange(dashData.rangeSales, dashData.prevSales)
  const profitDelta = pctChange(dashData.rangeProfit, dashData.prevProfit)
  const expenseDelta = pctChange(dashData.rangeExpenses, dashData.prevExpenses)
  const avgOrderDelta = pctChange(avgOrder, prevAvgOrder)

  const kpiCards: { label: string; sub: string; value: string; icon: LucideIcon; tone: KpiTone; delta: number | null; deltaText?: string; deltaLabel: string; deltaGood?: boolean; sparkline?: number[]; href: string; permission: string }[] = [
    {
      label: range === 'today' ? t.today_revenue : range === 'month' ? t.monthly_sales : t.dash_range_sales,
      sub: `${dashData.rangeCount} ${t.transactions}`,
      value: `K ${dashData.rangeSales.toLocaleString()}`,
      icon: Banknote, tone: 'accent',
      delta: salesDelta, deltaText: salesDelta === null ? t.dash_new : undefined, deltaLabel: `${t.dash_vs_prev} (${rangeLabel})`,
      sparkline: dashData.trend.map(p => p.value),
      href: '/reports/sales', permission: 'reports',
    },
    {
      label: t.gross_profit,
      sub: 'After COGS',
      value: `K ${dashData.rangeProfit.toLocaleString()}`,
      icon: TrendingUp, tone: dashData.rangeProfit >= 0 ? 'success' : 'danger',
      delta: profitDelta, deltaText: profitDelta === null ? t.dash_new : undefined, deltaLabel: `${t.dash_vs_prev} (${rangeLabel})`,
      sparkline: dashData.profitSeries,
      href: '/reports/sales', permission: 'reports',
    },
    {
      label: t.expenses_label,
      sub: rangeLabel,
      value: `K ${dashData.rangeExpenses.toLocaleString()}`,
      icon: Receipt, tone: 'warning',
      delta: expenseDelta, deltaText: expenseDelta === null ? t.dash_new : undefined, deltaLabel: `${t.dash_vs_prev} (${rangeLabel})`,
      deltaGood: dashData.rangeExpenses <= dashData.prevExpenses,
      sparkline: dashData.expenseSeries,
      href: '/expenses', permission: 'expenses',
    },
    {
      label: t.dash_avg_order,
      sub: rangeLabel,
      value: `K ${Math.round(avgOrder).toLocaleString()}`,
      icon: ShoppingCart, tone: 'info',
      delta: avgOrderDelta, deltaText: avgOrderDelta === null ? t.dash_new : undefined, deltaLabel: `${t.dash_vs_prev} (${rangeLabel})`,
      href: '/reports/sales', permission: 'reports',
    },
    {
      label: t.receivables,
      sub: `${t.dash_verified_ar} · ${t.dash_review_ar}: K ${dashData.arReview.toLocaleString()}`,
      value: `K ${dashData.ar.toLocaleString()}`,
      icon: Mail, tone: 'neutral', delta: null, deltaLabel: '',
      href: '/finance/ar', permission: 'ar',
    },
    {
      label: t.payables,
      sub: `${t.dash_verified_ap} · ${t.dash_ap_review_count}: ${dashData.apReviewCount} · ${t.dash_open_commitment}: K ${dashData.apCommitment.toLocaleString()}`,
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

  // Compact action bar (replaces the old quick-action cards). One deduped
  // action set: the former cards and the money-flow card's nav links pointed
  // at the same destinations, so each destination appears exactly once here.
  const quickActions: { href: string; icon: LucideIcon; title: string; permission: string; primary?: boolean }[] = [
    { href: '/pos', icon: ShoppingCart, title: t.pos, permission: 'pos', primary: true },
    { href: '/inventory', icon: Package, title: t.inventory, permission: 'inventory' },
    { href: '/expenses', icon: Receipt, title: t.expenses, permission: 'expenses' },
    { href: '/finance/ar', icon: ArrowUpRight, title: t.ar, permission: 'ar' },
    { href: '/finance/ap', icon: ArrowDownRight, title: t.ap, permission: 'ap' },
    { href: '/finance/bank-accounts', icon: Landmark, title: t.bank_accounts, permission: 'bank_accounts' },
    { href: '/finance/money-flow', icon: Banknote, title: t.money_flow_title, permission: 'money_flow' },
  ]

  const rangeOptions: { value: DateRange; label: string }[] = [
    { value: 'today', label: t.range_today },
    { value: '7d', label: t.range_7d },
    { value: '30d', label: t.range_30d },
    { value: 'month', label: t.range_month },
  ]

  return (
    <AppLayout>
      <div className="min-h-screen p-4 md:p-6 bg-canvas">

        <header className="mb-4 md:mb-5">
          <div className="flex flex-wrap items-end justify-between gap-3">
            <div>
              <p className="text-xs font-semibold uppercase tracking-[0.16em] text-ink-secondary">Stailla • {dateStr}</p>
              <h1 className="mt-1 text-2xl md:text-3xl font-bold tracking-tight text-ink">{t.dash_title}</h1>
            </div>
            <div className="flex flex-wrap items-center gap-2">
              <div role="group" aria-label={t.dash_date_range} className="flex rounded-full p-1 bg-surface-2 border border-line">
                {rangeOptions.map(option => (
                  <button
                    key={option.value}
                    type="button"
                    onClick={() => setRange(option.value)}
                    aria-pressed={range === option.value}
                    className="rounded-full px-4 min-h-[44px] text-xs font-semibold transition-colors hover:bg-surface-2 active:scale-95"
                    style={range === option.value
                      ? { background: 'var(--color-primary)', color: '#FFFFFF' }
                      : { background: 'transparent', color: 'var(--color-text-secondary)' }}
                  >
                    {option.label}
                  </button>
                ))}
              </div>
              <div className="hidden sm:flex items-center gap-2 rounded-full px-3 min-h-[44px] text-xs font-semibold bg-surface-1 border border-line text-ink-secondary">
                <span className="h-2 w-2 rounded-full bg-emerald-500 animate-pulse" />{t.live}
              </div>
            </div>
          </div>
        </header>

        <section aria-label="Quick actions" className="mb-5">
          <div className="erp-stagger flex flex-wrap gap-2">
            {quickActions.filter(item => canView(item.permission)).map(({ href, icon: Icon, title, primary }) => (
              <Link
                key={href}
                href={href}
                className={`material-control inline-flex min-h-[44px] items-center gap-2 rounded-full border px-4 text-sm font-semibold transition-transform duration-micro ease-erp hover:-translate-y-px active:scale-95 ${primary ? 'bg-primary border-primary text-white' : 'bg-surface-1 border-line text-ink'}`}
              >
                <Icon size={16} aria-hidden="true" className={primary ? undefined : 'text-ink-secondary'} />
                {title}
              </Link>
            ))}
          </div>
          {!isAdmin && permissionsReady && !permissions.includes('all') && !['pos', 'inventory', 'products', 'expenses', 'ar', 'ap', 'bank_accounts', 'money_flow', 'reports'].some(key => permissions.includes(key)) && (
            <p role="status" className="mt-3 rounded-xl px-4 py-3 text-sm bg-surface-1 border border-line text-ink-secondary">
              Dashboard မှာ ကြည့်ရှုနိုင်တဲ့ Feature ခွင့်ပြုချက် မရရှိသေးပါ။ Admin ထံမှ လိုအပ်တဲ့ Permission ကို တောင်းခံပါ။
            </p>
          )}
          {isAdmin && <div className="mt-3 rounded-xl px-4 py-3 flex items-center gap-3 bg-info-bg border border-info-border">
            <span className="flex items-center justify-center text-info"><Sparkles size={18} aria-hidden="true" /></span>
            <div className="min-w-0 flex-1">
              <p className="text-sm font-semibold text-ink">မသိတာရှိရင် AI ကို မေးပါ</p>
              <p className="text-xs leading-5 truncate text-ink-secondary">“ဒီနေ့ sales ဘယ်လောက်လဲ?” “Stock နည်းတာ ဘာတွေရှိလဲ?”</p>
            </div>
            <span className="inline-flex items-center gap-1 text-xs font-semibold whitespace-nowrap text-[var(--color-primary)]">AI <ArrowRight size={12} aria-hidden="true" /></span>
          </div>}
        </section>

        {dashLoading ? (
          <div className="grid grid-cols-2 lg:grid-cols-4 gap-4">
            {[...Array(8)].map((_, i) => (
              <div key={i} className="h-32 rounded-2xl animate-pulse bg-[color:var(--color-border)]" />
            ))}
          </div>
        ) : loadError ? (
          <div role="alert" className="rounded-2xl border p-6 text-center bg-surface-1 border-line">
            <p className="font-semibold text-ink">{loadError}</p>
            <Button variant="primary" size="md" onClick={() => {
              if (!companyId) window.location.reload()
              else void refresh()
            }} className="mt-4">
              ပြန်ကြိုးစားရန်
            </Button>
          </div>
        ) : (
          <>
            {(canView('bank_accounts') || canView('money_flow')) && (
              <section className="mb-5">
                <MoneyFlowOverview
                  totalBalance={dashData.bankBalance}
                  activeAccounts={dashData.activeAccounts}
                />
              </section>
            )}

            {kpiCards.some(card => canView(card.permission)) && (
              <section className="erp-stagger grid grid-cols-2 lg:grid-cols-4 gap-2.5 md:gap-3 mb-5">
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
                    deltaText={card.deltaText}
                    deltaLabel={card.deltaLabel}
                    deltaGood={card.deltaGood}
                    sparkline={card.sparkline}
                  />
                ))}
              </section>
            )}

            {canView('reports') && (
              <Card className="mb-5">
                <CardHeader>
                  <div className="flex items-center justify-between">
                    <h2 className="font-bold text-ink">{t.dash_trend}</h2>
                    <Badge tone="info">{rangeLabel}</Badge>
                  </div>
                </CardHeader>
                <CardBody>
                  {dashData.trend.every(p => p.value <= 0) ? (
                    <div className="flex flex-col items-center justify-center gap-2 py-8 text-center text-ink-secondary">
                      <TrendingUp size={28} aria-hidden="true" />
                      <p className="text-sm">{t.dash_no_trend}</p>
                    </div>
                  ) : (
                    <SalesTrendChart data={dashData.trend} ariaLabel={`${t.dash_trend} — ${rangeLabel}`} />
                  )}
                </CardBody>
              </Card>
            )}

            {/* Bottom Panels */}
            {(canView('reports') || canView('inventory')) && (
              <div className="grid grid-cols-1 md:grid-cols-2 gap-4">

                {/* Top Products */}
                {canView('reports') && <Card>
                  <CardHeader>
                    <div className="flex items-center justify-between">
                      <h2 className="font-bold flex items-center gap-2 text-ink"><Trophy size={16} aria-hidden="true" /> {t.top_products}</h2>
                      <Badge tone="info">{rangeLabel}</Badge>
                    </div>
                  </CardHeader>
                  <CardBody>
                    {dashData.topProducts.length === 0 ? (
                      <div className="flex flex-col items-center justify-center gap-2 py-10 text-center text-ink-secondary">
                        <Inbox size={28} aria-hidden="true" />
                        <p className="text-sm">{(t as any).dash_no_sales || 'No sales data yet'}</p>
                      </div>
                    ) : (
                      <div className="space-y-4">
                        {dashData.topProducts.map((p, i) => {
                          // N8: guard divide-by-zero — if the top product has
                          // zero revenue (all revenues 0), pct would be NaN.
                          const topRevenue = (dashData.topProducts[0] as TopProduct).revenue || 0
                          const pct = topRevenue > 0 ? Math.round((p.revenue / topRevenue) * 100) : 0
                          return (
                            <div key={i} className="rounded-xl p-3 bg-surface-2 border border-line">
                              <div className="flex items-center justify-between mb-2">
                                <div className="flex items-center gap-2">
                                  <span className={`w-6 h-6 rounded-full flex items-center justify-center text-xs font-bold ${i === 0 ? 'bg-primary text-white' : 'bg-surface-3 text-ink-secondary'}`}>
                                    {i + 1}
                                  </span>
                                  <span className="text-sm font-semibold truncate max-w-[140px] text-ink">
                                    {p.name}
                                  </span>
                                </div>
                                <div className="text-right">
                                  <div className="text-sm font-bold text-ink">K {Number(p.revenue).toLocaleString()}</div>
                                  <div className="text-xs text-ink-secondary">{p.qty} {(t as any).dash_units || 'units'}</div>
                                </div>
                              </div>
                              <div className="w-full rounded-full h-1.5 overflow-hidden bg-surface-3">
                                <div className="h-full rounded-full transition-[width] duration-page ease-erp"
                                  style={{ width: `${pct}%`, backgroundColor: 'var(--color-primary)' }} />
                              </div>
                            </div>
                          )
                        })}
                      </div>
                    )}
                  </CardBody>
                </Card>}

                {/* Stock Alerts */}
                {canView('inventory') && <Card>
                  <CardHeader>
                    <div className="flex items-center justify-between">
                      <h2 className="font-bold flex items-center gap-2 text-ink"><Package size={16} aria-hidden="true" /> {t.stock_alerts}</h2>
                      <Link href="/inventory" className="transition-transform duration-micro ease-erp hover:scale-105 active:scale-95">
                        <Badge tone="info">{(t as any).dash_view_all || 'View all'}</Badge>
                      </Link>
                    </div>
                  </CardHeader>
                  <CardBody>
                    {dashData.lowStockItems.length === 0 ? (
                      <div className="flex flex-col items-center justify-center py-8 gap-3 rounded-xl bg-success-bg border border-success-border">
                        <div className="w-14 h-14 rounded-full flex items-center justify-center bg-surface-1 border-2 border-success-border text-success"
                         >
                          <CircleCheck size={26} aria-hidden="true" />
                        </div>
                        <p className="font-semibold text-sm text-success">{(t as any).dash_stock_healthy || 'All stock levels healthy'}</p>
                      </div>
                    ) : (
                      <div className="space-y-2">
                        {dashData.lowStockItems.map((p) => {
                          const isOut = Number(p.stock_qty) <= 0
                          return (
                            <Link key={p.id} href="/inventory">
                              <div className={`flex items-center justify-between px-4 py-3 rounded-xl cursor-pointer transition-transform duration-micro ease-erp hover:scale-[1.01] active:scale-[0.99] border ${isOut ? 'bg-danger-bg border-danger-border' : 'bg-warning-bg border-warning-border'}`}>
                                <div className="flex items-center gap-2">
                                  <TriangleAlert size={18} aria-hidden="true" className={isOut ? 'text-danger' : 'text-warning'} />
                                  <span className={`text-sm font-medium truncate ${isOut ? 'text-danger' : 'text-warning'}`}>
                                    {p.name}
                                  </span>
                                </div>
                                <span className={`text-xs font-bold px-3 py-1 rounded-full text-white ${isOut ? 'bg-danger' : 'bg-warning'}`}>
                                  {isOut ? 'OUT' : `${p.stock_qty} left`}
                                </span>
                              </div>
                            </Link>
                          )
                        })}
                      </div>
                    )}
                  </CardBody>
                </Card>}

              </div>
            )}
          </>
        )}
      </div>
    </AppLayout>
  )
}
