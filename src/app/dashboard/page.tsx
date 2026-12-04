'use client'
import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase'
import { getDb } from '@/lib/db'
import { getCompanyId } from '@/lib/getCompanyId'
import AppLayout from '@/components/layout/AppLayout'
import Link from 'next/link'
import { useI18n } from '@/lib/i18n'
import { MoneyFlowOverview } from '@/components/finance/MoneyFlowUX'

export default function DashboardPage() {
  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState('')
  const [reloadKey, setReloadKey] = useState(0)
  const [permissions, setPermissions] = useState<string[]>([])
  const [isAdmin, setIsAdmin] = useState(false)
  const [permissionsReady, setPermissionsReady] = useState(false)
  const [stats, setStats] = useState({
    todaySales: 0, todayCount: 0,
    monthSales: 0, monthProfit: 0,
    totalProducts: 0, lowStock: 0,
    ar: 0, ap: 0, monthExpenses: 0, bankBalance: 0, activeAccounts: 0,
  })
  const [topProducts, setTopProducts] = useState<any[]>([])
  const [lowStockItems, setLowStockItems] = useState<any[]>([])
  const supabase = createClient()
  const { t } = useI18n()
  const canView = (key: string) =>
    isAdmin || permissions.includes('all') || permissions.includes(key)

  // Resolve the same company-scoped permission source used by route authorization.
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
        const { data: { user }, error: authError } = await supabase.auth.getUser()
        if (authError || !user) {
          activeAuthUserId = null
          setPermissions([])
          setIsAdmin(false)
          return
        }
        activeAuthUserId = user.id
        if (cancelled || requestId !== permissionRequest) return

        const { data: profile, error } = await supabase
          .from('profiles')
          .select('company_id,role,role_id,permissions')
          .eq('auth_user_id', user.id)
          .eq('is_deleted', false)
          .eq('is_active', true)
          .order('created_at', { ascending: true })
          .order('id', { ascending: true })
          .limit(1)
          .maybeSingle()

        if (cancelled || requestId !== permissionRequest) return
        if (error || !profile) {
          setPermissions([])
          setIsAdmin(false)
          return
        }

        const role = String(profile.role || '').trim().toLowerCase()
        if (role === 'admin' || role === 'owner') {
          setIsAdmin(true)
          setPermissions([])
          return
        }

        setIsAdmin(false)
        if (Array.isArray(profile.permissions)) {
          setPermissions(profile.permissions.filter((value: unknown): value is string => typeof value === 'string'))
          return
        }

        if (profile.role_id) {
          const { data: assignedRole, error: roleError } = await supabase
            .from('roles')
            .select('permissions')
            .eq('id', profile.role_id)
            .or(`company_id.eq.${profile.company_id},company_id.is.null`)
            .maybeSingle()

          if (cancelled || requestId !== permissionRequest) return
          if (!roleError && Array.isArray(assignedRole?.permissions)) {
            setPermissions(assignedRole.permissions.filter((value: unknown): value is string => typeof value === 'string'))
            return
          }
        }

        setPermissions([])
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
    const { data: { subscription: authSubscription } } = supabase.auth.onAuthStateChange((event, session) => {
      if (event !== 'SIGNED_IN' && event !== 'SIGNED_OUT') return
      const nextUserId = session?.user?.id || null
      if (nextUserId === activeAuthUserId) return
      activeAuthUserId = nextUserId
      permissionRequest += 1
      setPermissions([])
      setIsAdmin(false)
      setPermissionsReady(false)
      setLoading(true)
      if (authReloadTimer) clearTimeout(authReloadTimer)
      authReloadTimer = setTimeout(() => { void loadPermissions() }, 0)
    })
    return () => {
      cancelled = true
      authSubscription.unsubscribe()
      if (authReloadTimer) clearTimeout(authReloadTimer)
    }
  }, [])

  useEffect(() => {
    if (!permissionsReady) return
    const canReports = canView('reports')
    const canProducts = canView('products')
    const canInventory = canView('inventory')
    const canAR = canView('ar')
    const canAP = canView('ap')
    const canExpenses = canView('expenses')
    const canBankAccounts = canView('bank_accounts') || canView('money_flow')
    let cancelled = false

    const withTimeout = <T,>(promise: Promise<T>, ms: number, message: string) =>
      new Promise<T>((resolve, reject) => {
        const timer = window.setTimeout(() => reject(new Error(message)), ms)
        promise.then(
          value => { window.clearTimeout(timer); resolve(value) },
          error => { window.clearTimeout(timer); reject(error) },
        )
      })

    const load = async () => {
      setLoading(true)
      setLoadError('')
      try {
        const today = new Date().toISOString().split('T')[0]
        const monthStart = new Date(new Date().getFullYear(), new Date().getMonth(), 1).toISOString()
        const cid = await withTimeout(getCompanyId(), 15000, 'Company context lookup timed out')
        if (!cid) throw new Error('Authenticated company context is unavailable')

        // Never issue dashboard queries without an authenticated tenant scope.
        // Also avoid fetching data for modules this Staff account cannot view.
        const scoped = (table: string) => supabase.from(table)
        const empty = Promise.resolve({ data: [], error: null, count: 0 })
        const results = await withTimeout(Promise.all([
          canReports ? scoped('transactions').select('total_amount').eq('company_id', cid).gte('created_at', today) : empty,
          canReports ? scoped('transactions').select('total_amount').eq('company_id', cid).gte('created_at', monthStart) : empty,
          canReports ? scoped('transaction_items').select('product_id,quantity,unit_price,cost_at_sale,products(name),transactions!inner(company_id,created_at)').eq('transactions.company_id', cid).gte('transactions.created_at', monthStart) : empty,
          canProducts ? scoped('products').select('id', { count: 'exact', head: true }).eq('company_id', cid).eq('is_deleted', false) : empty,
          canInventory ? scoped('products').select('stock_qty,reorder_level').eq('company_id', cid).eq('is_deleted', false) : empty,
          canInventory ? scoped('products').select('id,name,stock_qty,reorder_level').eq('company_id', cid).eq('is_deleted', false).lt('stock_qty', 10).order('stock_qty').limit(5) : empty,
          canAR ? scoped('contacts').select('current_balance').eq('company_id', cid).eq('is_deleted', false).in('contact_type', ['Customer', 'Both']) : empty,
          canAP ? scoped('contacts').select('current_balance').eq('company_id', cid).eq('is_deleted', false).in('contact_type', ['Supplier', 'Both']) : empty,
          canExpenses ? scoped('expenses').select('amount').eq('company_id', cid).gte('created_at', monthStart) : empty,
          canBankAccounts ? scoped('bank_accounts').select('current_balance,is_active,is_deleted').eq('company_id', cid) : empty,
        ]), 20000, 'Dashboard data request timed out')

        const failed = results.find((result: any) => result.error)
        if (failed?.error) throw failed.error

        const [
          { data: todayTxns }, { data: monthTxns }, { data: monthItems },
          { count: productCount }, { data: inventoryProducts }, { data: lowProds },
          { data: arContacts }, { data: apContacts }, { data: expenses }, { data: bankAccounts },
        ] = results

        const todaySales = canReports ? (todayTxns||[]).reduce((s:number,t:any)=>s+Number(t.total_amount),0) : 0
        const todayCount = canReports ? (todayTxns||[]).length : 0
        const monthSales = canReports ? (monthTxns||[]).reduce((s:number,t:any)=>s+Number(t.total_amount),0) : 0
        const monthExpenses = canExpenses ? (expenses||[]).reduce((s:number,e:any)=>s+Number(e.amount),0) : 0
        const cogs = canReports ? (monthItems||[]).reduce((s:number,i:any)=>s+(Number(i.cost_at_sale)*Number(i.quantity)),0) : 0
        const monthProfit = canReports ? monthSales - cogs : 0
        const totalProducts = canProducts ? Number(productCount || 0) : 0
        const lowStock = canInventory ? (inventoryProducts||[]).filter((p:any)=>Number(p.stock_qty)<=Number(p.reorder_level||5)).length : 0
        const ar = canAR ? (arContacts||[]).reduce((s:number,c:any)=>s+Number(c.current_balance||0),0) : 0
        const ap = canAP ? (apContacts||[]).reduce((s:number,c:any)=>s+Number(c.current_balance||0),0) : 0
        const activeBankAccounts = canBankAccounts ? (bankAccounts||[]).filter((b:any)=>b.is_active !== false && b.is_deleted !== true) : []
        const bankBalance = activeBankAccounts.reduce((s:number,b:any)=>s+Number(b.current_balance||0),0)
        const prodMap: any = {}
        ;(monthItems||[]).forEach((i:any)=>{
          const pid = i.product_id
          if(!prodMap[pid]) prodMap[pid]={name:i.products?.name||pid,qty:0,revenue:0}
          prodMap[pid].qty+=Number(i.quantity)
          prodMap[pid].revenue+=Number(i.unit_price)*Number(i.quantity)
        })
        const top5 = Object.values(prodMap).sort((a:any,b:any)=>b.revenue-a.revenue).slice(0,5)

        if (cancelled) return
        setStats({todaySales,todayCount,monthSales,monthProfit,totalProducts,lowStock,ar,ap,monthExpenses,bankBalance,activeAccounts:activeBankAccounts.length})
        setTopProducts(canReports ? top5 : [])
        setLowStockItems(canInventory ? lowProds||[] : [])
      } catch (error) {
        console.error('[Dashboard] data load failed:', error)
        if (!cancelled) setLoadError('Dashboard အချက်အလက်များကို မရယူနိုင်သေးပါ။ အင်တာနက်၊ Login Session နှင့် Company အချက်အလက်များကို စစ်ဆေးပြီး ပြန်ကြိုးစားပါ။')
      } finally {
        if (!cancelled) setLoading(false)
      }
    }

    void load()
    return () => { cancelled = true }
  }, [reloadKey, permissionsReady, isAdmin, permissions])

  const now = new Date()
  const dateStr = now.toLocaleDateString('en-GB',{weekday:'long',day:'numeric',month:'long',year:'numeric'})

  // KPI Cards with gradient backgrounds
  const kpiCards = [
    { 
      label: t.today_revenue, 
      sub: `${stats.todayCount} ${t.transactions}`, 
      value: `K ${stats.todaySales.toLocaleString()}`, 
      icon: '💰',
      gradient: 'linear-gradient(135deg, #ecfdf5 0%, #d1fae5 100%)',
      border: '#a7f3d0',
      textColor: '#065f46',
      href: '/reports/sales' 
    },
    { 
      label: t.monthly_sales, 
      sub: t.this_month, 
      value: `K ${stats.monthSales.toLocaleString()}`, 
      icon: '📈',
      gradient: 'linear-gradient(135deg, #eff6ff 0%, #dbeafe 100%)',
      border: '#93c5fd',
      textColor: '#1e40af',
      href: '/reports/sales' 
    },
    { 
      label: t.gross_profit, 
      sub: 'After COGS', 
      value: `K ${stats.monthProfit.toLocaleString()}`, 
      icon: stats.monthProfit >= 0 ? '✨' : '📉',
      gradient: stats.monthProfit >= 0 ? 'linear-gradient(135deg, #ecfdf5 0%, #d1fae5 100%)' : 'linear-gradient(135deg, #fef2f2 0%, #fecaca 100%)',
      border: stats.monthProfit >= 0 ? '#a7f3d0' : '#fca5a5',
      textColor: stats.monthProfit >= 0 ? '#065f46' : '#991b1b',
      href: '/reports/sales' 
    },
    { 
      label: t.expenses_label, 
      sub: t.this_month, 
      value: `K ${stats.monthExpenses.toLocaleString()}`, 
      icon: '💸',
      gradient: 'linear-gradient(135deg, #fffbeb 0%, #fef3c7 100%)',
      border: '#fcd34d',
      textColor: '#92400e',
      href: '/expenses' 
    },
    { 
      label: t.receivables, 
      sub: (t as any).dash_cust_owe || 'Customers owe', 
      value: `K ${stats.ar.toLocaleString()}`, 
      icon: '📨',
      gradient: 'linear-gradient(135deg, #fff7ed 0%, #ffedd5 100%)',
      border: '#fdba74',
      textColor: '#c2410c',
      href: '/finance/ar' 
    },
    { 
      label: t.payables, 
      sub: (t as any).dash_supp_owe || 'Owe suppliers', 
      value: `K ${stats.ap.toLocaleString()}`, 
      icon: '📤',
      gradient: 'linear-gradient(135deg, #fdf4ff 0%, #fae8ff 100%)',
      border: '#e879f9',
      textColor: '#86198f',
      href: '/finance/ap' 
    },
    { 
      label: t.total_products, 
      sub: (t as any).dash_active_sku || 'Active SKUs', 
      value: stats.totalProducts.toString(), 
      icon: '🛒',
      gradient: 'linear-gradient(135deg, #f5f3ff 0%, #ede9fe 100%)',
      border: '#c4b5fd',
      textColor: '#5b21b6',
      href: '/admin/products' 
    },
    { 
      label: t.low_stock, 
      sub: (t as any).dash_needs_reorder || 'Needs reorder', 
      value: stats.lowStock > 0 ? `${stats.lowStock} items` : (t as any).dash_all_clear || 'All clear', 
      icon: stats.lowStock > 0 ? '⚠️' : '✅',
      gradient: stats.lowStock > 0 ? 'linear-gradient(135deg, #fef2f2 0%, #fecaca 100%)' : 'linear-gradient(135deg, #ecfdf5 0%, #d1fae5 100%)',
      border: stats.lowStock > 0 ? '#fca5a5' : '#a7f3d0',
      textColor: stats.lowStock > 0 ? '#991b1b' : '#065f46',
      href: '/inventory' 
    },
  ]

  return (
    <AppLayout>
      <div className="min-h-screen p-4 md:p-6" style={{backgroundColor:'var(--color-bg)'}}>

        <header className="mb-4 md:mb-5">
          <div className="flex items-end justify-between gap-3">
            <div>
              <p className="text-xs font-semibold uppercase tracking-[0.16em]" style={{color:'var(--color-text-secondary)'}}>ERP2 • {dateStr}</p>
              <h1 className="mt-1 text-2xl md:text-3xl font-bold tracking-tight" style={{color:'var(--color-text)'}}>ဒီနေ့ ဘာလုပ်မလဲ?</h1>
            </div>
            <div className="hidden sm:flex items-center gap-2 rounded-full px-3 py-1.5 text-xs font-semibold" style={{background:'var(--surface-1)',border:'1px solid var(--color-border)',color:'var(--color-text-secondary)'}}>
              <span className="h-2 w-2 rounded-full bg-emerald-500 animate-pulse" />{t.live}
            </div>
          </div>
        </header>

        <section aria-label="Quick actions" className="mb-5">
          <div className="grid grid-cols-2 md:grid-cols-4 gap-2.5 md:gap-3">
            {[
              ['/pos','＋','ရောင်းချမယ်','POS ကို တန်းဖွင့်ပြီး စရောင်းပါ','pos'],
              ['/inventory','▣','Stock စစ်မယ်','လက်ကျန်နဲ့ reorder ကို တစ်ချက်ကြည့်ပါ','inventory'],
              ['/expenses','−','Expense မှတ်မယ်','အသုံးစရိတ်ကို အလွယ်တကူ မှတ်ပါ','expenses'],
              ['/finance/ar','₿','အကြွေးစစ်မယ်','Customer ရရန်ငွေကို စစ်ပါ','ar'],
              ['/finance/ap','↘','ပေးရန်ရှိ စစ်မယ်','Supplier ပေးရန်ငွေကို စစ်ပါ','ap'],
              ['/finance/bank-accounts','🏦','Bank Account','ငွေစာရင်းအကောင့်များကို ကြည့်ပါ','bank_accounts'],
              ['/finance/money-flow','💰','Money Flow','ငွေဝင်ငွေထွက်ကို ကြည့်ပါ','money_flow'],
            ].filter(item => canView(item[4])).map(([href,icon,title,hint], i) => (
              <Link key={href} href={href} className="material-control group min-h-[104px] md:min-h-[116px] rounded-xl p-4 flex flex-col justify-between" style={{background:i===0?'var(--surface-1)':'var(--surface-2)',borderColor:i===0?'var(--color-primary)':'var(--color-border)'}}>
                <div className="flex items-center justify-between">
                  <span className="text-xl font-semibold" style={{color:i===0?'var(--color-primary)':'var(--color-text)'}}>{icon}</span>
                  <span className="text-xs opacity-50 group-hover:opacity-100">→</span>
                </div>
                <div>
                  <div className="text-sm font-bold" style={{color:'var(--color-text)'}}>{title}</div>
                  <div className="mt-0.5 text-[11px] leading-4 line-clamp-1" style={{color:'var(--color-text-secondary)'}}>{hint}</div>
                </div>
              </Link>
            ))}
          </div>
          {!isAdmin && permissionsReady && !permissions.includes('all') && !['pos', 'inventory', 'products', 'expenses', 'ar', 'ap', 'bank_accounts', 'money_flow', 'reports'].some(key => permissions.includes(key)) && (
            <p role="status" className="mt-3 rounded-xl px-4 py-3 text-sm" style={{background:'var(--surface-1)',border:'1px solid var(--color-border)',color:'var(--color-text-secondary)'}}>
              Dashboard မှာ ကြည့်ရှုနိုင်တဲ့ Feature ခွင့်ပြုချက် မရရှိသေးပါ။ Admin ထံမှ လိုအပ်တဲ့ Permission ကို တောင်းခံပါ။
            </p>
          )}
          {isAdmin && <div className="mt-3 rounded-xl px-4 py-3 flex items-center gap-3" style={{background:'linear-gradient(135deg,rgba(59,130,246,.08),rgba(99,102,241,.04))',border:'1px solid var(--color-border)'}}>
            <span className="text-lg">✦</span>
            <div className="min-w-0 flex-1">
              <p className="text-sm font-semibold" style={{color:'var(--color-text)'}}>မသိတာရှိရင် AI ကို မေးပါ</p>
              <p className="text-xs truncate" style={{color:'var(--color-text-secondary)'}}>“ဒီနေ့ sales ဘယ်လောက်လဲ?” “Stock နည်းတာ ဘာတွေရှိလဲ?”</p>
            </div>
            <span className="text-xs font-semibold whitespace-nowrap" style={{color:'var(--color-primary)'}}>AI →</span>
          </div>}
        </section>

        {loading ? (
          <div className="grid grid-cols-2 md:grid-cols-4 gap-4">
            {[...Array(8)].map((_,i)=>(
              <div key={i} className="h-32 rounded-2xl animate-pulse" style={{backgroundColor:'var(--color-border)'}}/>
            ))}
          </div>
        ) : loadError ? (
          <div role="alert" className="rounded-2xl border p-6 text-center" style={{background:'var(--color-card)',borderColor:'var(--color-border)'}}>
            <p className="font-semibold" style={{color:'var(--color-text)'}}>{loadError}</p>
            <button type="button" onClick={() => setReloadKey(key => key + 1)} className="mt-4 rounded-xl px-5 py-2.5 text-sm font-semibold text-white" style={{background:'var(--color-primary)'}}>
              ပြန်ကြိုးစားရန်
            </button>
          </div>
        ) : (
          <>
            {(canView('bank_accounts') || canView('money_flow') || canView('ar') || canView('ap') || canView('expenses')) && (
              <section className="mb-5">
                {(canView('bank_accounts') || canView('money_flow')) && (
                  <MoneyFlowOverview
                    totalBalance={stats.bankBalance}
                    activeAccounts={stats.activeAccounts}
                  />
                )}
                <div className="mt-2 flex flex-wrap gap-2 text-[11px]" style={{color:'var(--color-text-secondary)'}}>
                  {canView('bank_accounts') && <Link href="/finance/bank-accounts" className="material-control rounded-full px-3 py-1.5">🏦 Accounts</Link>}
                  {canView('money_flow') && <Link href="/finance/money-flow" className="material-control rounded-full px-3 py-1.5">💰 Money Flow</Link>}
                  {canView('ar') && <Link href="/finance/ar" className="material-control rounded-full px-3 py-1.5">↗ AR Money In</Link>}
                  {canView('ap') && <Link href="/finance/ap" className="material-control rounded-full px-3 py-1.5">↘ AP Money Out</Link>}
                  {canView('expenses') && <Link href="/expenses" className="material-control rounded-full px-3 py-1.5">− Expenses</Link>}
                </div>
              </section>
            )}

            {((canView('reports') || canView('expenses') || canView('ar') || canView('ap') || canView('products') || canView('inventory')) && (
              <section className="grid grid-cols-2 md:grid-cols-4 gap-2.5 md:gap-3 mb-5">
                {[
                  { label: t.today_revenue, value: 'K ' + stats.todaySales.toLocaleString(), sub: stats.todayCount + ' ' + t.transactions, href: '/reports/sales', permission: 'reports' },
                  { label: t.monthly_sales, value: 'K ' + stats.monthSales.toLocaleString(), sub: t.this_month, href: '/reports/sales', permission: 'reports' },
                  { label: t.gross_profit, value: 'K ' + stats.monthProfit.toLocaleString(), sub: 'After COGS', href: '/reports/sales', permission: 'reports' },
                  { label: t.expenses_label, value: 'K ' + stats.monthExpenses.toLocaleString(), sub: t.this_month, href: '/expenses', permission: 'expenses' },
                  { label: t.receivables, value: 'K ' + stats.ar.toLocaleString(), sub: (t as any).dash_cust_owe || 'Customers owe', href: '/finance/ar', permission: 'ar' },
                  { label: t.payables, value: 'K ' + stats.ap.toLocaleString(), sub: (t as any).dash_supp_owe || 'Owe suppliers', href: '/finance/ap', permission: 'ap' },
                  { label: t.total_products, value: stats.totalProducts.toString(), sub: (t as any).dash_active_sku || 'Active SKUs', href: '/admin/products', permission: 'products' },
                  { label: t.low_stock, value: stats.lowStock > 0 ? `${stats.lowStock} items` : (t as any).dash_all_clear || 'All clear', sub: (t as any).dash_needs_reorder || 'Needs reorder', href: '/inventory', permission: 'inventory' },
                ].filter(item => canView(item.permission)).map(({label,value,sub,href}, index) => (
                  <Link key={`${href}-${index}`} href={href} className="material-control rounded-xl p-3.5 md:p-4" style={{background:'var(--surface-1)',borderColor:'var(--color-border)'}}>
                    <div className="text-[11px] font-semibold uppercase tracking-wide" style={{color:'var(--color-text-secondary)'}}>{label}</div>
                    <div className="mt-1 text-lg md:text-xl font-bold truncate" style={{color:'var(--color-text)'}}>{value}</div>
                    <div className="mt-0.5 text-[11px]" style={{color:'var(--color-text-secondary)'}}>{sub}</div>
                  </Link>
                ))}
              </section>
            ))}

            {/* Bottom Panels */}
            {(canView('reports') || canView('inventory')) && (
            <div className="grid grid-cols-1 md:grid-cols-2 gap-4">

              {/* Top Products - Floating Style */}
              {canView('reports') && <div className="rounded-2xl overflow-hidden" style={{
                background: 'var(--color-card)',
                border: '1px solid var(--color-border)',
                boxShadow: '0 4px 20px rgba(0,0,0,0.06)'
              }}>
                <div className="p-4 border-b" style={{background:'var(--color-bg)', borderColor:'var(--color-border)'}}>
                  <div className="flex items-center justify-between">
                    <h2 className="font-bold" style={{color:'var(--color-text)'}}>🏆 {t.top_products}</h2>
                    <span className="text-xs px-3 py-1 rounded-full" style={{
                      background: 'linear-gradient(135deg, #eff6ff 0%, #dbeafe 100%)',
                      border: '1px solid #93c5fd',
                      color: '#1e40af'
                    }}>
                      {(t as any).dash_this_month || 'This month'}
                    </span>
                  </div>
                </div>
                <div className="p-4">
                  {topProducts.length === 0 ? (
                    <div className="text-center py-10" style={{color:'var(--color-text-secondary)'}}>
                      <span className="text-3xl mb-2 block">📭</span>
                      <p className="text-sm">{(t as any).dash_no_sales || 'No sales data yet'}</p>
                    </div>
                  ) : (
                    <div className="space-y-4">
                      {(topProducts as any[]).map((p:any, i:number) => {
                        const pct = Math.round((p.revenue / (topProducts[0] as any).revenue) * 100)
                        const gradients = [
                          { bg: 'linear-gradient(135deg, #fef3c7 0%, #fde68a 100%)', color: '#92400e', border: '#fcd34d' },
                          { bg: 'linear-gradient(135deg, #e2e8f0 0%, #cbd5e1 100%)', color: '#475569', border: '#94a3b8' },
                          { bg: 'linear-gradient(135deg, #fed7aa 0%, #fdba74 100%)', color: '#c2410c', border: '#fb923c' },
                          { bg: 'linear-gradient(135deg, #f1f5f9 0%, #e2e8f0 100%)', color: '#64748b', border: '#94a3b8' },
                          { bg: 'linear-gradient(135deg, #f1f5f9 0%, #e2e8f0 100%)', color: '#64748b', border: '#94a3b8' },
                        ]
                        const style = gradients[i]
                        return (
                          <div key={i} className="rounded-xl p-3" style={{
                            background: style.bg,
                            border: `1px solid ${style.border}`
                          }}>
                            <div className="flex items-center justify-between mb-2">
                              <div className="flex items-center gap-2">
                                <span className="w-6 h-6 rounded-full flex items-center justify-center text-xs font-bold text-white"
                                  style={{backgroundColor: style.color}}>
                                  {i+1}
                                </span>
                                <span className="text-sm font-semibold truncate max-w-[140px]" style={{color: style.color}}>
                                  {p.name}
                                </span>
                              </div>
                              <div className="text-right">
                                <div className="text-sm font-bold" style={{color: style.color}}>K {Number(p.revenue).toLocaleString()}</div>
                                <div className="text-xs" style={{color: style.color, opacity: 0.7}}>{p.qty} {(t as any).dash_units || 'units'}</div>
                              </div>
                            </div>
                            <div className="w-full rounded-full h-1.5 overflow-hidden" style={{backgroundColor: 'rgba(255,255,255,0.6)'}}>
                              <div className="h-full rounded-full transition-all duration-500"
                                style={{width:`${pct}%`, backgroundColor: style.color}}/>
                            </div>
                          </div>
                        )
                      })}
                    </div>
                  )}
                </div>
              </div>}

              {/* Stock Alerts - Floating Style */}
              {canView('inventory') && <div className="rounded-2xl overflow-hidden" style={{
                background: 'var(--color-card)',
                border: '1px solid var(--color-border)',
                boxShadow: '0 4px 20px rgba(0,0,0,0.06)'
              }}>
                <div className="p-4 border-b" style={{background:'var(--color-bg)', borderColor:'var(--color-border)'}}>
                  <div className="flex items-center justify-between">
                    <h2 className="font-bold" style={{color:'var(--color-text)'}}>📦 {t.stock_alerts}</h2>
                    <Link href="/inventory"
                      className="text-xs font-medium px-3 py-1 rounded-full transition-all hover:scale-105"
                      style={{
                        background: 'linear-gradient(135deg, #eff6ff 0%, #dbeafe 100%)',
                        border: '1px solid #93c5fd',
                        color: '#1e40af'
                      }}>
                      {(t as any).dash_view_all || 'View all'}
                    </Link>
                  </div>
                </div>
                <div className="p-4">
                  {lowStockItems.length === 0 ? (
                    <div className="flex flex-col items-center justify-center py-8 gap-3 rounded-xl" style={{
                      background: 'linear-gradient(135deg, #ecfdf5 0%, #d1fae5 100%)',
                      border: '1px solid #a7f3d0'
                    }}>
                      <div className="w-14 h-14 rounded-full flex items-center justify-center text-2xl"
                        style={{backgroundColor:'rgba(255,255,255,0.8)', border:'2px solid #6ee7b7'}}>
                        ✅
                      </div>
                      <p className="text-emerald-700 font-semibold text-sm">{(t as any).dash_stock_healthy || 'All stock levels healthy'}</p>
                    </div>
                  ) : (
                    <div className="space-y-2">
                      {lowStockItems.map((p:any) => {
                        const isOut = Number(p.stock_qty) <= 0
                        return (
                          <Link key={p.id} href="/inventory">
                            <div className="flex items-center justify-between px-4 py-3 rounded-xl cursor-pointer transition-all hover:scale-[1.01]"
                              style={{
                                background: isOut 
                                  ? 'linear-gradient(135deg, #fef2f2 0%, #fecaca 100%)' 
                                  : 'linear-gradient(135deg, #fffbeb 0%, #fef3c7 100%)',
                                border: `1px solid ${isOut ? '#fca5a5' : '#fcd34d'}`,
                              }}>
                              <div className="flex items-center gap-2">
                                <span className="text-lg">{isOut ? '🚨' : '⚠️'}</span>
                                <span className="text-sm font-medium truncate" style={{color: isOut ? '#991b1b' : '#92400e'}}>
                                  {p.name}
                                </span>
                              </div>
                              <span className="text-xs font-bold px-3 py-1 rounded-full text-white"
                                style={{backgroundColor: isOut ? '#ef4444' : '#f59e0b'}}>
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
            ) }
          </>
        )}
      </div>
    </AppLayout>
  )
}
