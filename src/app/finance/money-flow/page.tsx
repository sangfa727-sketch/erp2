'use client'

import ERPDatePicker from '@/components/ui/ERPDatePicker'
import { useEffect, useMemo, useRef, useState } from 'react'
import { createClient } from '@/lib/supabase'
import { getCompanyId } from '@/lib/getCompanyId'
import AppLayout from '@/components/layout/AppLayout'

type Entry = {
  id: string
  date: string
  source: string
  direction: 'in' | 'out'
  amount: number
  account: string
  reference: string
  note: string
}

const money = (n:number) => `K ${Number(n || 0).toLocaleString()}`
const nextDateISO = (value: string) => {
  const [year, month, day] = value.split('-').map(Number)
  return new Date(Date.UTC(year, month - 1, day + 1)).toISOString().slice(0, 10)
}
const localDateISO = (date = new Date()) => {
  const year = date.getFullYear()
  const month = String(date.getMonth() + 1).padStart(2, '0')
  const day = String(date.getDate()).padStart(2, '0')
  return `${year}-${month}-${day}`
}

export default function MoneyFlowLedgerPage() {
  const supabase = createClient()
  const [entries, setEntries] = useState<Entry[]>([])
  const [loading, setLoading] = useState(true)
  const [filter, setFilter] = useState<'all'|'in'|'out'>('all')
  const [source, setSource] = useState('all')
  const [from, setFrom] = useState(() => localDateISO().slice(0,7) + '-01')
  const [to, setTo] = useState(() => localDateISO())
  const loadSequence = useRef(0)
  const [openingBalances, setOpeningBalances] = useState<Record<string,number>>({})
  const [auditIssues, setAuditIssues] = useState<string[]>([])
  const [integritySummary, setIntegritySummary] = useState<any>(null)
  const [lastRefreshed, setLastRefreshed] = useState<string | null>(null)
  const [issueFilter, setIssueFilter] = useState(false)
  const [resolvedIssues, setResolvedIssues] = useState<Set<string>>(new Set())
  const [ledgerDetails, setLedgerDetails] = useState<any[]>([])
  const [detailGroup, setDetailGroup] = useState<string | null>(null)
  const [bankReconciliation, setBankReconciliation] = useState<any[]>([])

  const load = async () => {
    const requestId = ++loadSequence.current
    setLoading(true)
    if (!from || !to || from > to) {
      setEntries([])
      setOpeningBalances({})
      setBankReconciliation([])
      setIntegritySummary(null)
      setAuditIssues(['Date range is invalid. Select a valid start and end date.'])
      setLastRefreshed(null)
      setLoading(false)
      return
    }
    let companyId: string | null = null
    try {
      companyId = await getCompanyId()
    } catch {
      if (requestId !== loadSequence.current) return
      setEntries([])
      setOpeningBalances({})
      setBankReconciliation([])
      setIntegritySummary(null)
      setAuditIssues(['Company context could not be loaded. Money Flow data is hidden until access is restored.'])
      setLastRefreshed(null)
      setLoading(false)
      return
    }
    if (requestId !== loadSequence.current) return
    if (!companyId) {
      setEntries([])
      setOpeningBalances({})
      setBankReconciliation([])
      setIntegritySummary(null)
      setAuditIssues(['Company context is unavailable. Money Flow data is hidden.'])
      setLastRefreshed(null)
      setLoading(false)
      return
    }

    const [sales, ar, ap, expenses, returns, banks, ledger] = await Promise.all([
      supabase.from('transactions').select('id,total_amount,amount_received,created_at,trans_no,is_posted,is_reversed,ledger_entry_group_id,payment_type,bank_account_id').eq('company_id', companyId).eq('is_posted', true).gte('created_at', from+'T00:00:00').lt('created_at', nextDateISO(to)+'T00:00:00'),
      supabase.from('ar_payments').select('id,amount,payment_date,payment_method,transaction_id,bank_account_id').eq('company_id', companyId).gte('payment_date', from).lte('payment_date', to),
      supabase.from('ap_payments').select('id,amount,payment_date,payment_method,purchase_id,bank_account_id').eq('company_id', companyId).gte('payment_date', from).lte('payment_date', to),
      supabase.from('expenses').select('id,amount,expense_date,category,paid_by,bank_account_id,ref_id').eq('company_id', companyId).eq('is_voided', false).gte('expense_date', from).lte('expense_date', to),
      supabase.from('sales_returns').select('id,total_amount,return_date,refund_method,bank_account_id,reason').eq('company_id', companyId).eq('is_voided', false).gte('return_date', from).lte('return_date', to),
      supabase.from('bank_accounts').select('id,account_name,opening_balance,current_balance').eq('company_id', companyId).eq('is_deleted', false),
      supabase.from('ledger').select('id,entry_group_id,debit,credit,ref_id,description,created_at,reversal_of_entry_group_id,bank_account_id').eq('company_id', companyId).gte('created_at', from+'T00:00:00').lt('created_at', nextDateISO(to)+'T00:00:00'),
    ])

    // Include reversed POS sales only when their reversal journal is in the selected period.
    // This preserves the original receipt date while showing the reversal as a separate outflow.
    const reversalOriginalGroups = Array.from(new Set(
      (ledger.data || []).map((x:any) => x.reversal_of_entry_group_id).filter(Boolean)
    )) as string[]
    const reversedSales = reversalOriginalGroups.length
      ? await supabase.from('transactions')
        .select('id,total_amount,amount_received,created_at,trans_no,is_posted,is_reversed,ledger_entry_group_id,payment_type,bank_account_id')
        .eq('company_id', companyId)
        .eq('is_reversed', true)
        .in('ledger_entry_group_id', reversalOriginalGroups)
      : { data: [] as any[], error: null }

    if (requestId !== loadSequence.current) return
    const bankLedgerResult = await supabase.from('ledger').select('bank_account_id,debit,credit').eq('company_id', companyId).not('bank_account_id','is',null)
    if (requestId !== loadSequence.current) return
    const bankLedger = bankLedgerResult.data
    const bankFlow = new Map<string, number>()
    ;(bankLedger || []).forEach((x:any) => bankFlow.set(x.bank_account_id, (bankFlow.get(x.bank_account_id) || 0) + Number(x.debit || 0) - Number(x.credit || 0)))
    setBankReconciliation((banks.data || []).map((b:any) => {
      const opening = Number(b.opening_balance || 0)
      const current = Number(b.current_balance || 0)
      const ledgerNet = Number(bankFlow.get(b.id) || 0)
      const expected = opening + ledgerNet
      return { id:b.id, name:b.account_name, opening, current, ledgerNet, expected, difference:current-expected, status:Math.abs(current-expected) <= 0.005 ? 'reconciled' : 'legacy' }
    }))
    const queryResults = [sales, reversedSales, ar, ap, expenses, returns, banks, ledger, bankLedgerResult]
    const queryNames = ['POS Sales','Reversed POS Sales','AR Payments','AP Payments','Expenses','Sales Returns','Bank Accounts','Ledger','Bank Ledger Reconciliation']
    const failedQueries = queryResults.flatMap((result:any, i:number) => result.error ? [queryNames[i] + ' data could not be loaded: ' + (result.error.message || 'query error')] : [])
    if (failedQueries.length) {
      setEntries([])
      setOpeningBalances({})
      setBankReconciliation([])
      setIntegritySummary(null)
      setAuditIssues(failedQueries)
      setLastRefreshed(null)
      setLoading(false)
      return
    }
    const issues: string[] = []
    const bankMap = new Map((banks.data || []).map((b:any) => [b.id, b.account_name]))
    const reversalDateByOriginalGroup = new Map<string,string>()
    ;(ledger.data || []).forEach((x:any) => {
      if (!x.reversal_of_entry_group_id) return
      const prior = reversalDateByOriginalGroup.get(x.reversal_of_entry_group_id)
      if (!prior || new Date(x.created_at).getTime() < new Date(prior).getTime()) {
        reversalDateByOriginalGroup.set(x.reversal_of_entry_group_id, x.created_at)
      }
    })
    const salesById = new Map<string,any>((sales.data || []).map((x:any) => [x.id,x]))
    ;(reversedSales.data || []).forEach((x:any) => {
      const reversalDate = x.ledger_entry_group_id ? reversalDateByOriginalGroup.get(x.ledger_entry_group_id) : null
      if (reversalDate && reversalDate.slice(0,10) >= from && reversalDate.slice(0,10) <= to) {
        salesById.set(x.id,x)
      }
    })
    const salesRows = Array.from(salesById.values())
    ;(ar.data || []).forEach((x:any) => { if (x.bank_account_id && !bankMap.has(x.bank_account_id)) issues.push('AR Payment ' + x.id.slice(0,8) + ' has a missing bank account mapping') })
    ;(ap.data || []).forEach((x:any) => { if (x.bank_account_id && !bankMap.has(x.bank_account_id)) issues.push('AP Payment ' + x.id.slice(0,8) + ' has a missing bank account mapping') })
    ;(returns.data || []).forEach((x:any) => { if (x.refund_method !== 'credit' && x.bank_account_id && !bankMap.has(x.bank_account_id)) issues.push('Sales Return ' + x.id.slice(0,8) + ' has a missing bank account mapping') })
    ;salesRows.forEach((x:any) => { if (x.payment_type === 'bank' && !x.bank_account_id) issues.push('POS Sale ' + (x.trans_no || x.id.slice(0,8)) + ' uses Bank payment but has no bank account mapping') })
    ;(expenses.data || []).forEach((x:any) => { if (x.paid_by === 'bank' && !x.bank_account_id) issues.push('Expense ' + x.id.slice(0,8) + ' is marked Bank but has no bank account mapping') })
    const postedWithoutLedger = salesRows.filter((x:any) => x.is_posted === true && !x.ledger_entry_group_id)
    postedWithoutLedger.slice(0,20).forEach((x:any) => issues.push('POS Sale ' + (x.trans_no || x.id.slice(0,8)) + ' is posted but has no ledger entry group'))

    const ledgerGroups = new Map<string,{debit:number,credit:number,rows:number,ref_id:string|null,reversal:boolean}>()
    ;(ledger.data || []).forEach((x:any) => {
      const g = ledgerGroups.get(x.entry_group_id) || {debit:0,credit:0,rows:0,ref_id:x.ref_id || null,reversal:false}
      g.debit += Number(x.debit || 0); g.credit += Number(x.credit || 0); g.rows += 1
      g.reversal = g.reversal || String(x.description || '').startsWith('REVERSAL:')
      ledgerGroups.set(x.entry_group_id, g)
    })
    Array.from(ledgerGroups.entries()).forEach(([group,g]) => {
      if (Math.abs(g.debit - g.credit) > 0.005 && !g.reversal) issues.push('Ledger group ' + group + ' is unbalanced: debit ' + money(g.debit) + ' vs credit ' + money(g.credit))
    })

    setOpeningBalances(Object.fromEntries((banks.data || []).map((b:any) => [b.account_name, Number(b.current_balance || 0)])))
    const rows: Entry[] = []

    ;salesRows.forEach((x:any) => {
      const received = Number(x.amount_received || 0)
      const total = Number(x.total_amount || 0)
      if (received < 0) issues.push('POS Sale ' + (x.trans_no || x.id.slice(0,8)) + ' has a negative received amount')
      if (total >= 0 && received > total) issues.push('POS Sale ' + (x.trans_no || x.id.slice(0,8)) + ' received amount exceeds total amount')
      if (x.is_reversed) {
        const reversalDate = x.ledger_entry_group_id ? reversalDateByOriginalGroup.get(x.ledger_entry_group_id) : null
        const originalDateInRange = String(x.created_at).slice(0,10) >= from && String(x.created_at).slice(0,10) <= to
        const reversalDateInRange = Boolean(reversalDate && reversalDate.slice(0,10) >= from && reversalDate.slice(0,10) <= to)
        if (received > 0 && originalDateInRange) rows.push({ id:'sale-'+x.id, date:x.created_at, source:'POS Sale', direction:'in', amount:received, account:x.bank_account_id ? (bankMap.get(x.bank_account_id) || 'Bank Account') : 'Cash / POS', reference:x.trans_no || x.id.slice(0,8), note:'Original sale receipt (later reversed)' })
        if (received > 0 && reversalDateInRange) rows.push({ id:'sale-reversal-'+x.id, date:reversalDate!, source:'POS Sale Reversal', direction:'out', amount:received, account:x.bank_account_id ? (bankMap.get(x.bank_account_id) || 'Bank Account') : 'Cash / POS', reference:x.trans_no || x.id.slice(0,8), note:'Reversed POS receipt' })
        return
      }
      if (received > 0) rows.push({ id:'sale-'+x.id, date:x.created_at, source:'POS Sale', direction:'in', amount:received, account:x.bank_account_id ? (bankMap.get(x.bank_account_id) || 'Bank Account') : 'Cash / POS', reference:x.trans_no || x.id.slice(0,8), note:'Sale payment received' })
    })
    ;(ar.data || []).forEach((x:any) => {
      const amount = Number(x.amount || 0)
      if (amount <= 0) issues.push('AR Payment ' + x.id.slice(0,8) + ' has a non-positive amount')
      if (x.payment_method === 'bank' && !x.bank_account_id) issues.push('AR Payment ' + x.id.slice(0,8) + ' uses Bank payment but has no bank account selected')
      rows.push({ id:'ar-'+x.id, date:x.payment_date, source:'AR Payment', direction:'in', amount:Number(x.amount || 0), account:x.bank_account_id ? (bankMap.get(x.bank_account_id) || 'Bank Account') : 'Cash', reference:x.transaction_id ? x.transaction_id.slice(0,8) : x.id.slice(0,8), note:'Customer receivable collected' })
    })
    ;(ap.data || []).forEach((x:any) => {
      const amount = Number(x.amount || 0)
      if (amount <= 0) issues.push('AP Payment ' + x.id.slice(0,8) + ' has a non-positive amount')
      if (x.payment_method === 'bank' && !x.bank_account_id) issues.push('AP Payment ' + x.id.slice(0,8) + ' uses Bank payment but has no bank account selected')
      rows.push({ id:'ap-'+x.id, date:x.payment_date, source:'AP Payment', direction:'out', amount:Number(x.amount || 0), account:x.bank_account_id ? (bankMap.get(x.bank_account_id) || 'Bank Account') : 'Cash', reference:x.purchase_id ? x.purchase_id.slice(0,8) : x.id.slice(0,8), note:'Supplier payable paid' })
    })
    ;(expenses.data || []).forEach((x:any) => {
      const amount = Number(x.amount || 0)
      if (amount <= 0) issues.push('Expense ' + x.id.slice(0,8) + ' has a non-positive amount')
      rows.push({ id:'expense-'+x.id, date:x.expense_date, source:'Expense', direction:'out', amount:Number(x.amount || 0), account:x.bank_account_id ? (bankMap.get(x.bank_account_id) || 'Bank Account') : 'Cash', reference:x.ref_id ? x.ref_id.slice(0,8) : x.id.slice(0,8), note:x.category || 'Expense' })
    })
    ;(returns.data || []).forEach((x:any) => {
      if (x.refund_method === 'credit') return
      const amount = Number(x.total_amount || 0)
      if (amount <= 0) issues.push('Sales Return ' + x.id.slice(0,8) + ' has a non-positive refund amount')
      if (x.refund_method === 'cash' && !x.bank_account_id) issues.push('Sales Return ' + x.id.slice(0,8) + ' uses cash refund route without an account mapping; review cash handling')
      rows.push({ id:'return-'+x.id, date:x.return_date, source:'Sales Return', direction:'out', amount:Number(x.total_amount || 0), account:x.bank_account_id ? (bankMap.get(x.bank_account_id) || 'Bank Account') : 'Cash', reference:x.id.slice(0,8), note:x.reason || 'Customer refund' })
    })

    rows.sort((a,b) => new Date(b.date).getTime() - new Date(a.date).getTime())
    const seen = new Set<string>()
    rows.forEach(x => {
      const key = x.source + '|' + x.reference + '|' + x.amount + '|' + String(x.date).slice(0,10)
      if (seen.has(key)) issues.push('Potential duplicate ledger row for ' + x.source + ' ' + x.reference + ' — review matching date, amount and reference')
      seen.add(key)
    })
    const { data: integrity, error: integrityError } = await supabase.rpc('rpc_reconcile_company_money_flow')
    if (requestId !== loadSequence.current) return
    if (integrityError) {
      setIntegritySummary(null)
      issues.push('Accounting integrity summary could not be loaded: ' + (integrityError.message || 'RPC error'))
    } else {
      setIntegritySummary(integrity)
    }
    if (integrity?.transactions_ledger_link_missing_but_source_ledger_exists) issues.push('Legacy Sales: ledger exists but source ledger link is missing — candidate for source-level repair')
    if (integrity?.purchases_ledger_link_missing_but_exact_single_group) issues.push('Legacy Purchases: exact single ledger group detected — safely linked historical records')
    if (integrity?.purchases_ledger_link_missing_but_source_ledger_exists) issues.push('Legacy Purchases: source ledger exists but requires manual reconciliation')
    if (integrity?.posted_sales_without_ledger) issues.push('Legacy Sales: posted sales without ledger remain for manual review')
    if (integrity?.purchases_received_without_ledger) issues.push('Legacy Purchases: received purchases without ledger remain for manual review')
    setAuditIssues(Array.from(new Set(issues)))
    setEntries(rows)
    setLastRefreshed(new Date().toLocaleString())
    setLoading(false)
  }

  useEffect(() => {
    void load()
    return () => { loadSequence.current += 1 }
  }, [from, to])

  const filtered = useMemo(() => entries.filter(x => (filter === 'all' || x.direction === filter) && (source === 'all' || x.source === source) && (!issueFilter || auditIssues.some(i => i.toLowerCase().includes(x.source.toLowerCase()) || i.includes(x.reference) || i.includes(x.id.slice(0,8))))), [entries, filter, source, issueFilter, auditIssues])
  const totalIn = filtered.filter(x=>x.direction==='in').reduce((s,x)=>s+x.amount,0)
  const totalOut = filtered.filter(x=>x.direction==='out').reduce((s,x)=>s+x.amount,0)
  const sources = Array.from(new Set(entries.map(x=>x.source)))
  const accountSummary = Array.from(new Set(entries.map(x=>x.account))).map(account => ({
    account,
    in: entries.filter(x=>x.account===account && x.direction==='in').reduce((s,x)=>s+x.amount,0),
    out: entries.filter(x=>x.account===account && x.direction==='out').reduce((s,x)=>s+x.amount,0),
    current: openingBalances[account] ?? null,
  })).sort((a,b)=>(b.in-b.out)-(a.in-a.out))

  const accountReconciliation = accountSummary.map(a => ({...a, net:a.in-a.out, expected:a.current === null ? null : a.current-a.in+a.out}))

  const issueMeta = (issue: string) => {
    const source = ['POS Sale','AR Payment','AP Payment','Expense','Sales Return'].find(s => issue.startsWith(s))
    const href: Record<string,string> = {
      'POS Sale':'/reports/sales',
      'AR Payment':'/finance/ar',
      'AP Payment':'/finance/ap',
      'Expense':'/expenses',
      'Sales Return':'/sales-return',
    }
    const type = issue.includes('could not be loaded') ? 'DATA' : issue.includes('mapping') || issue.includes('selected') ? 'MAPPING' : issue.includes('Duplicate') ? 'DUPLICATE' : 'AMOUNT'
    const severity = issue.includes('could not be loaded') || issue.includes('exceeds') || issue.includes('non-positive') ? 'HIGH' : issue.includes('Potential duplicate') ? 'REVIEW' : 'REVIEW'
    return { source, href: source ? href[source] : undefined, type, severity }
  }

  const openLedgerGroup = async (group: string) => {
    if (!group) return
    const companyId = await getCompanyId()
    if (!companyId) {
      setLedgerDetails([])
      setDetailGroup(null)
      setAuditIssues(prev => [...prev, 'Company context is unavailable; ledger detail was not opened.'])
      return
    }
    const { data, error } = await supabase
      .from('ledger')
      .select('id,entry_group_id,account_code,debit,credit,ref_id,description,created_at,reversal_of_entry_group_id,bank_account_id')
      .eq('company_id', companyId)
      .eq('entry_group_id', group)
      .order('created_at')
    if (error) {
      setLedgerDetails([])
      setDetailGroup(null)
      setAuditIssues(prev => [...prev, 'Ledger group detail could not be loaded: ' + (error.message || 'query error')])
      return
    }
    setLedgerDetails(data || [])
    setDetailGroup(group)
  }

  const openEntry = (x: Entry) => {
    const routes: Record<string,string> = {
      'POS Sale':'/reports/sales',
      'AR Payment':'/finance/ar',
      'AP Payment':'/finance/ap',
      'Expense':'/expenses',
      'Sales Return':'/sales-return',
    }
    window.location.href = routes[x.source] || '/finance/money-flow'
  }

  return (
    <AppLayout>
      <div className="p-4 md:p-6 max-w-6xl mx-auto">
        <div className="flex flex-col md:flex-row md:items-end md:justify-between gap-4 mb-6">
          <div>
            <p className="text-xs font-semibold uppercase tracking-widest text-blue-600">Finance • Audit</p>
            <h1 className="text-2xl md:text-3xl font-bold" style={{color:'var(--color-text)'}}>ငွေစီးဆင်းမှု</h1>
            <p className="text-sm mt-1" style={{color:'var(--color-text-secondary)'}}>ငွေဝင် / ငွေထွက်ကို source တစ်ခုတည်းကနေ audit လုပ်ရန်</p>
          </div>
          <button onClick={load} className="px-4 py-2.5 rounded-xl text-sm font-semibold bg-blue-600 text-white active:scale-95">↻ Refresh</button>
        </div>

        <div className="grid grid-cols-1 md:grid-cols-2 gap-3 mb-4">
          <div className="material-control rounded-2xl p-4" style={{background:'var(--color-card)',border:'1px solid var(--color-border)'}}>
            <label className="text-xs font-semibold" style={{color:'var(--color-text-secondary)'}}>From</label>
            <ERPDatePicker value={from} onChange={e=>setFrom(e.target.value)} className="w-full mt-2 p-2.5 rounded-xl" style={{background:'var(--color-bg)',color:'var(--color-text)',border:'1px solid var(--color-border)'}}/>
          </div>
          <div className="material-control rounded-2xl p-4" style={{background:'var(--color-card)',border:'1px solid var(--color-border)'}}>
            <label className="text-xs font-semibold" style={{color:'var(--color-text-secondary)'}}>To</label>
            <ERPDatePicker value={to} onChange={e=>setTo(e.target.value)} className="w-full mt-2 p-2.5 rounded-xl" style={{background:'var(--color-bg)',color:'var(--color-text)',border:'1px solid var(--color-border)'}}/>
          </div>
        </div>

        {integritySummary && (
          <div className="rounded-2xl p-4 mb-4" style={{background:'var(--color-card)',border:'1px solid var(--color-border)'}}>
            <div className="flex items-center justify-between mb-3">
              <div><div className="font-bold" style={{color:'var(--color-text)'}}>🧾 Legacy Accounting Status</div><div className="text-xs mt-1" style={{color:'var(--color-text-secondary)'}}>Historical records are classified from source/ledger evidence; nothing is silently reconstructed.</div></div>
            </div>
            <div className="grid grid-cols-2 md:grid-cols-4 gap-2">
              <div className="rounded-xl p-3" style={{background:'var(--color-bg)'}}><div className="text-[10px]" style={{color:'var(--color-text-secondary)'}}>Sales · manual</div><div className="text-lg font-bold">{integritySummary.posted_sales_without_ledger ?? 0}</div></div>
              <div className="rounded-xl p-3" style={{background:'var(--color-bg)'}}><div className="text-[10px]" style={{color:'var(--color-text-secondary)'}}>Sales · repair candidate</div><div className="text-lg font-bold">{integritySummary.transactions_ledger_link_missing_but_source_ledger_exists ?? 0}</div></div>
              <div className="rounded-xl p-3" style={{background:'var(--color-bg)'}}><div className="text-[10px]" style={{color:'var(--color-text-secondary)'}}>Purchases · manual</div><div className="text-lg font-bold">{integritySummary.purchases_received_without_ledger ?? 0}</div></div>
              <div className="rounded-xl p-3" style={{background:'var(--color-bg)'}}><div className="text-[10px]" style={{color:'var(--color-text-secondary)'}}>Bank · mismatch</div><div className="text-lg font-bold">{integritySummary.bank_balance_mismatch ?? 0}</div></div>
            </div>
          </div>
        )}

        <div className="rounded-2xl p-4 mb-4" style={{background:'var(--color-card)',border:'1px solid var(--color-border)'}}>
          <div className="flex items-center justify-between gap-3">
            <div>
              <div className="font-bold" style={{color:'var(--color-text)'}}>⚠️ Audit Issues</div>
              <div className="text-xs mt-1" style={{color:'var(--color-text-secondary)'}}>Data mapping / loading anomalies that need review — not a claim of accounting error.</div>
            </div>
            <button onClick={()=>setIssueFilter(v=>!v)} className={`px-2.5 py-1 rounded-full text-xs font-bold ${auditIssues.length ? 'bg-orange-100 text-orange-700' : 'bg-green-100 text-green-700'}`}>{auditIssues.filter(i=>!resolvedIssues.has(i)).length ? auditIssues.filter(i=>!resolvedIssues.has(i)).length + ' review' : '✓ Clear'}</button>
          </div>
          {auditIssues.length > 0 && <div className="mt-3 space-y-1.5">
            {auditIssues.filter(issue => !resolvedIssues.has(issue)).slice(0,6).map((issue,i)=>{
              const meta = issueMeta(issue)
              return <div key={issue} className="rounded-lg px-3 py-2 bg-orange-50 text-orange-800">
                <div className="flex items-start gap-2">
                  <span className="shrink-0 px-1.5 py-0.5 rounded text-[9px] font-bold bg-white/70">{meta.severity}</span>
                  <span className="shrink-0 px-1.5 py-0.5 rounded text-[9px] font-bold bg-white/70">{meta.type}</span>
                  <span className="text-xs flex-1">{issue}</span>
                </div>
                <div className="mt-2 flex items-center gap-2">
                  {meta.href && <button onClick={()=>{ if(meta.href) window.location.href=meta.href }} className="text-[10px] font-semibold underline">Review {meta.source}</button>}
                  {issue.startsWith('Ledger group ') && <button onClick={()=>openLedgerGroup(issue.match(/Ledger group ([0-9a-f-]{36})/)?.[1] || '')} className="text-[10px] font-semibold underline">View ledger rows</button>}
                  <button onClick={()=>setResolvedIssues(prev=>new Set(prev).add(issue))} className="text-[10px] font-semibold opacity-70 hover:opacity-100">Mark reviewed</button>
                </div>
              </div>
            })}
            {issueFilter && auditIssues.length > 0 && <div className="mt-2 text-xs font-semibold text-blue-600">Filtered to records associated with review issues</div>}
            {auditIssues.filter(issue => !resolvedIssues.has(issue)).length > 6 && <div className="text-[10px]" style={{color:'var(--color-text-secondary)'}}>+{auditIssues.filter(issue => !resolvedIssues.has(issue)).length-6} more issues</div>}
          </div>}
          {lastRefreshed && <div className="mt-2 text-[10px]" style={{color:'var(--color-text-secondary)'}}>Last refreshed: {lastRefreshed}</div>}
          {detailGroup && (
            <div className="mt-3 rounded-xl p-3" style={{background:'var(--color-bg)',border:'1px solid var(--color-border)'}}>
              <div className="flex items-center justify-between mb-2"><div className="text-xs font-bold">Ledger group detail</div><button onClick={()=>setDetailGroup(null)} className="text-xs underline">Close</button></div>
              <div className="text-[10px] mb-2 font-mono break-all">{detailGroup}</div>
              <div className="space-y-1">{ledgerDetails.map((l:any)=><div key={l.id} className="grid grid-cols-[1fr_auto_auto] gap-2 text-[10px]">
                <span>{l.account_code} · {l.description}</span><span>Dr {money(l.debit)}</span><span>Cr {money(l.credit)}</span>
              </div>)}</div>
            </div>
          )}
        </div>

        {bankReconciliation.some((b:any) => b.status === 'legacy') && (
          <div className="rounded-2xl p-4 mb-4" style={{background:'var(--color-card)',border:'1px solid #f59e0b'}}>
            <div className="flex items-start justify-between gap-3">
              <div>
                <div className="font-bold" style={{color:'var(--color-text)'}}>🏦 Bank Reconciliation Status</div>
                <div className="text-xs mt-1" style={{color:'var(--color-text-secondary)'}}>Historical balance differences are shown for review only. ERP2 will not silently overwrite or reset bank balances.</div>
              </div>
              <span className="px-2 py-1 rounded-full text-[10px] font-bold bg-orange-100 text-orange-700">LEGACY REVIEW</span>
            </div>
            <div className="mt-3 space-y-2">
              {bankReconciliation.filter((b:any)=>b.status==='legacy').map((b:any)=><div key={b.id} className="rounded-xl p-3" style={{background:'var(--color-bg)'}}>
                <div className="flex items-center justify-between gap-3"><span className="text-sm font-semibold">{b.name}</span><span className="text-xs font-bold text-orange-700">Difference {money(b.difference)}</span></div>
                <div className="grid grid-cols-2 md:grid-cols-4 gap-2 mt-2 text-[10px]" style={{color:'var(--color-text-secondary)'}}>
                  <span>Opening {money(b.opening)}</span><span>Ledger net {money(b.ledgerNet)}</span><span>Expected {money(b.expected)}</span><span>Recorded {money(b.current)}</span>
                </div>
              </div>)}
            </div>
          </div>
        )}

        <div className="grid grid-cols-2 gap-3 mb-4">
          <button onClick={()=>setFilter(filter==='in'?'all':'in')} className="rounded-2xl p-4 text-left border transition-all" style={{background:'linear-gradient(135deg,#f0fdf4,#dcfce7)',borderColor:'#86efac'}}>
            <div className="text-xs font-semibold text-green-700">Money In</div><div className="text-xl md:text-2xl font-bold text-green-700">{money(totalIn)}</div>
          </button>
          <button onClick={()=>setFilter(filter==='out'?'all':'out')} className="rounded-2xl p-4 text-left border transition-all" style={{background:'linear-gradient(135deg,#fff7ed,#ffedd5)',borderColor:'#fdba74'}}>
            <div className="text-xs font-semibold text-orange-700">Money Out</div><div className="text-xl md:text-2xl font-bold text-orange-700">{money(totalOut)}</div>
          </button>
        </div>

        <div className="flex gap-2 overflow-x-auto pb-2 mb-4">
          <button onClick={()=>setSource('all')} className={`px-3 py-2 rounded-full text-xs font-semibold whitespace-nowrap ${source==='all'?'bg-blue-600 text-white':'bg-gray-100 text-gray-600'}`}>All Sources</button>
          {sources.map(s=><button key={s} onClick={()=>setSource(s)} className={`px-3 py-2 rounded-full text-xs font-semibold whitespace-nowrap ${source===s?'bg-blue-600 text-white':'bg-gray-100 text-gray-600'}`}>{s}</button>)}
        </div>

        <div className="rounded-2xl p-4 mb-4" style={{background:'var(--color-card)',border:'1px solid var(--color-border)'}}>
          <div className="flex items-center justify-between mb-3">
            <div><div className="font-bold" style={{color:'var(--color-text)'}}>🏦 Account Reconciliation</div><div className="text-xs" style={{color:'var(--color-text-secondary)'}}>ရွေးထားသောကာလအတွင်း account တစ်ခုချင်းစီ၏ recorded flow ကို စစ်ရန်</div></div>
          </div>
          <div className="space-y-2">
            {accountReconciliation.map(a => <div key={a.account} className="rounded-xl px-3 py-2" style={{background:'var(--color-bg)'}}>
              <div className="flex items-center justify-between gap-3"><span className="text-sm font-semibold truncate">{a.account}</span><span className="text-xs whitespace-nowrap"><span className="text-green-600">+{money(a.in)}</span> · <span className="text-orange-600">-{money(a.out)}</span> · <b>Net {money(a.net)}</b></span></div>
              {a.current !== null && <div className="mt-1 text-[10px] flex justify-between" style={{color:'var(--color-text-secondary)'}}><span>Current recorded: {money(a.current)}</span><span>Derived before period: {money(a.expected!)}</span></div>}
            </div>)}
          </div>
        </div>

        <div className="rounded-2xl overflow-hidden" style={{background:'var(--color-card)',border:'1px solid var(--color-border)'}}>
          {loading ? <div className="p-12 text-center" style={{color:'var(--color-text-secondary)'}}>Loading ledger…</div> : filtered.length===0 ? <div className="p-12 text-center" style={{color:'var(--color-text-secondary)'}}>📭 ဒီကာလအတွင်း Money Flow record မရှိပါ</div> : (
            <div className="overflow-x-auto">
              <table className="w-full text-sm">
                <thead style={{background:'var(--color-bg)'}}><tr>
                  {['Date','Source','Flow','Amount','Account','Reference'].map(h=><th key={h} className="p-3 text-left text-xs font-semibold" style={{color:'var(--color-text-secondary)'}}>{h}</th>)}
                </tr></thead>
                <tbody>{filtered.map(x=><tr key={x.id} className="border-t" style={{borderColor:'var(--color-border)'}}>
                  <td className="p-3 whitespace-nowrap">{new Date(x.date).toLocaleString()}</td>
                  <td className="p-3 font-semibold whitespace-nowrap">{x.source}<div className="text-[10px] font-normal" style={{color:'var(--color-text-secondary)'}}>{x.note}</div></td>
                  <td className={`p-3 font-bold ${x.direction==='in'?'text-green-600':'text-orange-600'}`}>{x.direction==='in'?'IN':'OUT'}</td>
                  <td className="p-3 text-right font-bold whitespace-nowrap">{money(x.amount)}</td>
                  <td className="p-3 whitespace-nowrap">{x.account}</td>
                  <td className="p-3 font-mono text-xs"><button onClick={()=>openEntry(x)} className="underline underline-offset-2 hover:opacity-70">{x.reference}</button></td>
                </tr>)}</tbody>
              </table>
            </div>
          )}
        </div>
      </div>
    </AppLayout>
  )
}
