'use client'
import { usePagePermission } from '@/lib/use-page-permission'

import ERPDatePicker from '@/components/ui/ERPDatePicker'
import Button from '@/components/ui/Button'
import { RefreshCw, Receipt, TriangleAlert, Landmark, Inbox } from 'lucide-react'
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
  const pageAccess = usePagePermission('money_flow')
  const supabase = createClient()
  const [entries, setEntries] = useState<Entry[]>([])
  const [loading, setLoading] = useState(true)
  const [filter, setFilter] = useState<'all'|'in'|'out'>('all')
  const [source, setSource] = useState('all')
  const [from, setFrom] = useState(() => localDateISO().slice(0,7) + '-01')
  const [to, setTo] = useState(() => localDateISO())
  const loadSequence = useRef(0)
  const caseTimelineSequence = useRef(0)
  const caseActionSequence = useRef(0)
  const [openingBalances, setOpeningBalances] = useState<Record<string,number>>({})
  const [auditIssues, setAuditIssues] = useState<string[]>([])
  const [integritySummary, setIntegritySummary] = useState<any>(null)
  const [lastRefreshed, setLastRefreshed] = useState<string | null>(null)
  const [issueFilter, setIssueFilter] = useState(false)
  const [discrepancyCases, setDiscrepancyCases] = useState<any[]>([])
  const [selectedCaseId, setSelectedCaseId] = useState<string | null>(null)
  const [caseEvents, setCaseEvents] = useState<any[]>([])
  const [caseLoading, setCaseLoading] = useState(false)
  const [caseError, setCaseError] = useState<string | null>(null)
  const [caseEvidenceUploading, setCaseEvidenceUploading] = useState(false)
  const [caseStatusFilter, setCaseStatusFilter] = useState('all')
  const [caseSeverityFilter, setCaseSeverityFilter] = useState('all')
  const [ledgerDetails, setLedgerDetails] = useState<any[]>([])
  const [detailGroup, setDetailGroup] = useState<string | null>(null)
  const [bankReconciliation, setBankReconciliation] = useState<any[]>([])

  const load = async () => {
    if (!pageAccess.ready || !pageAccess.allowed) { setLoading(false); return }
    const requestId = ++loadSequence.current
    setLoading(true)
    setSelectedCaseId(null)
    setCaseEvents([])
    setCaseError(null)
    caseTimelineSequence.current += 1
    caseActionSequence.current += 1
    if (!from || !to || from > to) {
      setEntries([])
      setOpeningBalances({})
      setBankReconciliation([])
      setIntegritySummary(null)
      setAuditIssues(['Date range is invalid. Select a valid start and end date.'])
      setDiscrepancyCases([])
      setSelectedCaseId(null)
      setCaseEvents([])
      setCaseError(null)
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
      setDiscrepancyCases([])
      setSelectedCaseId(null)
      setCaseEvents([])
      setCaseError(null)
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
      setDiscrepancyCases([])
      setSelectedCaseId(null)
      setCaseEvents([])
      setCaseError(null)
      setLastRefreshed(null)
      setLoading(false)
      return
    }

    const hasSourcePermission = (permission: string) => pageAccess.permissions.includes(permission) || pageAccess.permissions.includes('all')
    const emptyResult = { data: [] as any[], error: null as any }
    const [sales, ar, ap, expenses, returns, banks, ledger] = await Promise.all([
      supabase.from('transactions').select('id,total_amount,amount_received,created_at,trans_no,is_posted,is_reversed,ledger_entry_group_id,payment_type,bank_account_id').eq('company_id', companyId).eq('is_posted', true).gte('created_at', from+'T00:00:00').lt('created_at', nextDateISO(to)+'T00:00:00'),
      hasSourcePermission('ar') ? supabase.from('ar_payments').select('id,amount,payment_date,payment_method,transaction_id,bank_account_id').eq('company_id', companyId).gte('payment_date', from).lte('payment_date', to) : Promise.resolve(emptyResult),
      hasSourcePermission('ap') ? supabase.from('ap_payments').select('id,amount,payment_date,payment_method,purchase_id,bank_account_id').eq('company_id', companyId).gte('payment_date', from).lte('payment_date', to) : Promise.resolve(emptyResult),
      hasSourcePermission('expenses') ? supabase.from('expenses').select('id,amount,expense_date,category,paid_by,bank_account_id,ref_id').eq('company_id', companyId).eq('is_voided', false).gte('expense_date', from).lte('expense_date', to) : Promise.resolve(emptyResult),
      hasSourcePermission('sales_return') ? supabase.from('sales_returns').select('id,total_amount,return_date,refund_method,bank_account_id,reason').eq('company_id', companyId).eq('is_voided', false).gte('return_date', from).lte('return_date', to) : Promise.resolve(emptyResult),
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
    const bankReconciliationResult = pageAccess.permissions.includes('bank_accounts') || pageAccess.permissions.includes('all')
      ? await supabase.rpc('rpc_get_bank_reconciliation_v1')
      : { data: { accounts: [] }, error: null }
    if (requestId !== loadSequence.current) return
    const reconciliationAccounts = (bankReconciliationResult.data as any)?.accounts
    const queryResults = [sales, reversedSales, ar, ap, expenses, returns, banks, ledger, bankReconciliationResult]
    const queryNames = ['POS Sales','Reversed POS Sales','AR Payments','AP Payments','Expenses','Sales Returns','Bank Accounts','Ledger','Bank Reconciliation Snapshot']
    const failedQueries = queryResults.flatMap((result:any, i:number) => result.error ? [queryNames[i] + ' data could not be loaded: ' + (result.error.message || 'query error')] : [])
    if (!bankReconciliationResult.error && !Array.isArray(reconciliationAccounts)) {
      failedQueries.push('Bank Reconciliation Snapshot returned an invalid response.')
    }
    if (failedQueries.length) {
      setEntries([])
      setOpeningBalances({})
      setBankReconciliation([])
      setIntegritySummary(null)
      setAuditIssues(failedQueries)
      setDiscrepancyCases([])
      setSelectedCaseId(null)
      setCaseEvents([])
      setCaseError(null)
      setLastRefreshed(null)
      setLoading(false)
      return
    }
    setBankReconciliation(reconciliationAccounts)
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
      if (Math.abs(g.debit - g.credit) > 0.005) issues.push('Ledger group ' + group + ' is unbalanced: debit ' + money(g.debit) + ' vs credit ' + money(g.credit))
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
    const reconciliationPermissions = ['purchases', 'ar', 'ap', 'expenses', 'sales_return', 'bank_accounts']
    const canRunFullReconciliation = reconciliationPermissions.every(permission =>
      pageAccess.permissions.includes(permission) || pageAccess.permissions.includes('all')
    )
    const { data: integrity, error: integrityError } = canRunFullReconciliation
      ? await supabase.rpc('rpc_reconcile_company_money_flow')
      : { data: null, error: null }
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
    const uniqueIssues = Array.from(new Set(issues))
    setCaseError(null)
    setAuditIssues(uniqueIssues)
    // Persist findings only when every source module is visible; partial datasets must never create false reconciliation cases.
    if (canRunFullReconciliation) try {
      for (const issue of uniqueIssues) {
        if (requestId !== loadSequence.current || await getCompanyId() !== companyId) return
        const category = /ledger|journal|debit|credit/i.test(issue) ? 'ledger'
          : /stock|inventory|quantity|cost/i.test(issue) ? 'stock'
          : /bank|cash|account mapping/i.test(issue) ? 'cash_bank'
          : /receivable|\bAR\b/i.test(issue) ? 'ar'
          : /payable|\bAP\b|purchase/i.test(issue) ? 'ap' : 'source_mapping'
        const severity = /unbalanced|exceeds|negative received amount|negative amount/i.test(issue) ? 'critical'
          : /without ledger|non-positive|negative/i.test(issue) ? 'high' : 'warning'
        const sourceMatch = issue.match(/[0-9a-f]{8}-[0-9a-f-]{27,}/i)
        const ledgerGroupMatch = issue.match(/Ledger group ([0-9a-f-]{36})/i)
        const saleCandidates = issue.startsWith('POS Sale ')
          ? salesRows.filter((x:any) => (x.trans_no && issue.startsWith('POS Sale ' + x.trans_no + ' '))
            || issue.includes(x.id.slice(0,8))) : []
        const arCandidates = issue.startsWith('AR Payment ')
          ? (ar.data || []).filter((x:any) => issue.includes(x.id.slice(0,8))) : []
        const apCandidates = issue.startsWith('AP Payment ')
          ? (ap.data || []).filter((x:any) => issue.includes(x.id.slice(0,8))) : []
        const expenseCandidates = issue.startsWith('Expense ')
          ? (expenses.data || []).filter((x:any) => issue.includes(x.id.slice(0,8))) : []
        const returnCandidates = issue.startsWith('Sales Return ')
          ? (returns.data || []).filter((x:any) => issue.includes(x.id.slice(0,8))) : []
        const sourceCandidates = [...saleCandidates, ...arCandidates, ...apCandidates, ...expenseCandidates, ...returnCandidates]
        const sourceRecord = sourceCandidates.length === 1 ? sourceCandidates[0] : null
        const sourceTable = ledgerGroupMatch ? 'ledger'
          : issue.startsWith('POS Sale') ? 'transactions'
            : issue.startsWith('AR Payment') ? 'ar_payments'
              : issue.startsWith('AP Payment') ? 'ap_payments'
                : issue.startsWith('Expense') ? 'expenses'
                  : issue.startsWith('Sales Return') ? 'sales_returns' : null
        const sourceLookupStatus = sourceRecord ? 'captured' : sourceCandidates.length > 1 ? 'ambiguous' : 'unavailable'
        const sourceId = sourceRecord?.id || ledgerGroupMatch?.[1] || sourceMatch?.[0] || null
        const sourceLedgerGroup = ledgerGroupMatch?.[1] || sourceRecord?.ledger_entry_group_id || null
        const sourceFields = sourceRecord ? Object.fromEntries(
          Object.entries(sourceRecord).filter(([key,value]) =>
            ['id','total_amount','amount_received','amount','created_at','payment_date','expense_date',
              'return_date','trans_no','is_posted','is_reversed','ledger_entry_group_id','payment_type',
              'payment_method','refund_method','paid_by','bank_account_id','transaction_id','purchase_id',
              'ref_id','category','reason'].includes(key)
            && (value === null || ['string','number','boolean'].includes(typeof value))
          )
        ) : null
        const linkedLedgerRows = sourceLedgerGroup
          ? (ledger.data || []).filter((x:any) => x.entry_group_id === sourceLedgerGroup).map((x:any) => ({
              id:x.id, entry_group_id:x.entry_group_id, debit:x.debit ?? null,
              credit:x.credit ?? null, ref_id:x.ref_id || null, description:x.description || null,
              created_at:x.created_at, reversal_of_entry_group_id:x.reversal_of_entry_group_id || null,
              bank_account_id:x.bank_account_id || null,
            }))
          : []
        const beforeSnapshot = {
          schema_version: 1,
          capture_status: 'unavailable',
          reason: 'No authoritative historical pre-issue snapshot was recorded; prior state is unknown.',
        }
        const afterSnapshot = {
          schema_version: 1,
          capture_status: sourceRecord || linkedLedgerRows.length ? 'captured' : 'partial',
          reconciliation_window: { from, to },
          source: sourceRecord ? { table:sourceTable, id:sourceRecord.id, capture_status:'captured', fields:sourceFields } : {
            table:sourceTable, id:sourceId, capture_status:sourceLookupStatus,
            reason:sourceLookupStatus === 'ambiguous'
              ? 'Multiple source rows matched the abbreviated reference; no row was selected.'
              : 'No exact source row was available in the reconciliation query.',
          },
          bank_mapping: sourceRecord && 'bank_account_id' in sourceRecord ? {
            bank_account_id:sourceRecord.bank_account_id || null,
            status:!sourceRecord.bank_account_id ? 'not_selected'
              : bankMap.has(sourceRecord.bank_account_id) ? 'mapped' : 'missing',
            account_name:sourceRecord.bank_account_id ? bankMap.get(sourceRecord.bank_account_id) || null : null,
          } : { status:'not_applicable' },
          ledger: sourceLedgerGroup ? {
            capture_status: linkedLedgerRows.length ? 'captured' : 'not_found_in_selected_period',
            entry_group_id:sourceLedgerGroup, rows:linkedLedgerRows,
          } : { capture_status:'not_linked', reason:'No authoritative ledger group link was available.' },
          finding: { category, severity, summary:issue },
        }
        const sourceRefs = {
          origin: 'money_flow_reconciliation',
          issue_text: issue,
          source_table: sourceTable,
          source_id: sourceId,
          source_reference: sourceRecord?.trans_no || sourceRecord?.id || sourceLedgerGroup || null,
          ledger_entry_group_id: sourceLedgerGroup,
        }
        // Snapshot content participates in identity: unchanged findings replay safely;
        // changed source evidence creates a new immutable case rather than overwriting history.
        const identity = JSON.stringify({ issue:issue.trim().toLowerCase(), sourceRefs, beforeSnapshot, afterSnapshot })
        const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(identity))
        const issueHash = Array.from(new Uint8Array(digest)).map(x => x.toString(16).padStart(2, '0')).join('')
        if (requestId !== loadSequence.current || await getCompanyId() !== companyId) return
        const { error: createError } = await supabase.rpc('rpc_create_discrepancy_case', {
          p_issue_key: 'money-flow:' + issueHash,
          p_category: category,
          p_severity: severity,
          p_summary: issue.slice(0, 1000),
          p_source_refs: sourceRefs,
          p_before_snapshot: beforeSnapshot,
          p_after_snapshot: afterSnapshot,
        })
        if (requestId !== loadSequence.current) return
        if (createError) throw createError
      }
      if (requestId !== loadSequence.current || await getCompanyId() !== companyId) return
      const { data: cases, error: casesError } = await supabase
        .from('discrepancy_cases')
        .select('id,issue_key,category,severity,status,summary,source_refs,before_snapshot,after_snapshot,root_cause,created_by,created_at,updated_at,assigned_to,investigation_submitted_by,resolved_by,verified_by,closed_by')
        .eq('company_id', companyId)
        .order('updated_at', { ascending: false })
        .limit(100)
      if (requestId !== loadSequence.current) return
      if (casesError) throw casesError
      setDiscrepancyCases(cases || [])
    } catch (caseLoadError: any) {
      if (requestId !== loadSequence.current) return
      setDiscrepancyCases([])
      setSelectedCaseId(null)
      setCaseEvents([])
      setCaseError('Discrepancy Case များကို သိမ်းဆည်း/ဖတ်ရှု၍မရပါ။ Permission နှင့် DB migration ကို စစ်ဆေးပါ။ ' + (caseLoadError?.message || ''))
    } else {
      setDiscrepancyCases([])
      setCaseEvents([])
      setCaseError('အချက်အလက်ရင်းမြစ်အားလုံးအတွက် Permission မပြည့်စုံသေးပါ။ Full reconciliation နှင့် အလိုအလျောက် Discrepancy Case သိမ်းဆည်းမှုကို ပိတ်ထားသည်။')
    }
    setEntries(rows)
    setLastRefreshed(new Date().toLocaleString())
    setLoading(false)
  }

  useEffect(() => {
    if (pageAccess.ready && pageAccess.allowed) void load()
    else {
      loadSequence.current += 1
      caseTimelineSequence.current += 1
      caseActionSequence.current += 1
      setEntries([])
      setOpeningBalances({})
      setAuditIssues([])
      setIntegritySummary(null)
      setLastRefreshed(null)
      setDiscrepancyCases([])
      setSelectedCaseId(null)
      setCaseEvents([])
      setCaseError(null)
      setLedgerDetails([])
      setDetailGroup(null)
      setBankReconciliation([])
      setCaseLoading(false)
      setCaseEvidenceUploading(false)
    }
    return () => {
      loadSequence.current += 1
      caseTimelineSequence.current += 1
      caseActionSequence.current += 1
    }
  }, [from, to, pageAccess.ready, pageAccess.allowed])

  const restrictedSources = [
    ['purchases', 'Purchases'], ['ar', 'AR Payments'], ['ap', 'AP Payments'], ['expenses', 'Expenses'],
    ['sales_return', 'Sales Returns'], ['bank_accounts', 'Bank Reconciliation'],
  ].filter(([permission]) => !pageAccess.permissions.includes(permission) && !pageAccess.permissions.includes('all'))
    .map(([, label]) => label)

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

  const loadCaseTimeline = async (caseId: string) => {
    const requestId = ++caseTimelineSequence.current
    caseActionSequence.current += 1
    setSelectedCaseId(caseId)
    setCaseEvents([])
    setCaseLoading(true)
    setCaseError(null)
    try {
      const companyId = await getCompanyId()
      if (!companyId || requestId !== caseTimelineSequence.current) return
      const [{ data: events, error: eventsError }, { data: evidence, error: evidenceError }] = await Promise.all([
        supabase.from('discrepancy_case_events').select('id,event_type,actor_id,from_status,to_status,reason,payload,created_at').eq('company_id', companyId).eq('case_id', caseId).order('created_at'),
        supabase.from('discrepancy_evidence').select('id,evidence_type,storage_uri,content_sha256,caption,added_by,created_at,file_name,mime_type,file_size_bytes').eq('company_id', companyId).eq('case_id', caseId).order('created_at'),
      ])
      if (requestId !== caseTimelineSequence.current || await getCompanyId() !== companyId) return
      if (eventsError || evidenceError) {
        setCaseError('Case Timeline / Evidence ကို ဖတ်မရပါ။')
        setCaseEvents([])
      } else {
        setCaseEvents([...(events || []).filter((x:any) => x.event_type !== 'evidence_added').map((x:any) => ({...x, rowType:'event'})), ...(evidence || []).map((x:any) => ({...x, rowType:'evidence', event_type:'Evidence added', actor_id:x.added_by, reason:x.caption}))].sort((a:any,b:any)=>new Date(a.created_at).getTime()-new Date(b.created_at).getTime()))
      }
    } catch {
      if (requestId === caseTimelineSequence.current) {
        setCaseEvents([])
        setCaseError('Company context မရရှိသဖြင့် Case Timeline ကို ဖတ်မရပါ။')
      }
    } finally {
      if (requestId === caseTimelineSequence.current) setCaseLoading(false)
    }
  }

  const createManualCase = async () => {
    const category = window.prompt('Category: ledger / stock / cash_bank / ar / ap / source_mapping / evidence / other', 'other')
    if (!category || !['ledger','stock','cash_bank','ar','ap','source_mapping','evidence','other'].includes(category.trim())) return
    const severity = window.prompt('Severity: critical / high / warning / info', 'warning')
    if (!severity || !['critical','high','warning','info'].includes(severity.trim())) return
    const summary = window.prompt('ကွာဟချက် / ပြဿနာအကျဉ်းချုပ် (အများဆုံး 1000 characters)')
    if (!summary?.trim()) return
    const sourceReference = window.prompt('Source reference (မသိပါက ဗလာထားနိုင်သည်)') || ''
    const canonical = [category.trim(), severity.trim(), summary.trim(), sourceReference.trim()].join('|').toLowerCase()
    const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(canonical))
    const hash = Array.from(new Uint8Array(digest)).map(x => x.toString(16).padStart(2, '0')).join('')
    const { error } = await supabase.rpc('rpc_create_discrepancy_case', {
      p_issue_key: 'manual:' + hash,
      p_category: category.trim(),
      p_severity: severity.trim(),
      p_summary: summary.trim().slice(0, 1000),
      p_source_refs: { origin: 'manual_money_flow_case', source_reference: sourceReference.trim() || null },
      p_before_snapshot: {},
      p_after_snapshot: {},
    })
    if (error) {
      setCaseError('Manual Case ဖန်တီး၍မရပါ။ ' + error.message)
      return
    }
    const companyId = await getCompanyId()
    if (!companyId) return
    const { data, error: listError } = await supabase.from('discrepancy_cases').select('id,issue_key,category,severity,status,summary,source_refs,before_snapshot,after_snapshot,root_cause,created_by,created_at,updated_at,assigned_to,investigation_submitted_by,resolved_by,verified_by,closed_by').eq('company_id', companyId).order('updated_at', {ascending:false}).limit(100)
    if (listError) setCaseError('Case ဖန်တီးပြီးသော်လည်း စာရင်းပြန်ဖတ်မရပါ။ ' + listError.message)
    else setDiscrepancyCases(data || [])
  }

  const addCaseNote = async () => {
    const caseId = selectedCaseId
    if (!caseId) return
    const contextId = ++caseActionSequence.current
    const timelineId = caseTimelineSequence.current
    const companyId = await getCompanyId()
    if (!companyId || contextId !== caseActionSequence.current || timelineId !== caseTimelineSequence.current || selectedCaseId !== caseId || await getCompanyId() !== companyId) return
    const note = window.prompt('Case အတွက် စစ်ဆေးတွေ့ရှိချက် / Evidence note ရေးပါ')
    if (!note?.trim() || contextId !== caseActionSequence.current || timelineId !== caseTimelineSequence.current) return
    const normalizedNote = note.trim().slice(0, 1000)
    const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(normalizedNote))
    const hash = Array.from(new Uint8Array(digest)).map(x => x.toString(16).padStart(2, '0')).join('')
    if (contextId !== caseActionSequence.current || timelineId !== caseTimelineSequence.current || selectedCaseId !== caseId || await getCompanyId() !== companyId) return
    const { error } = await supabase.rpc('rpc_add_discrepancy_evidence', {
      p_case_id: caseId,
      p_evidence_type: 'note',
      p_storage_uri: null,
      p_content_sha256: hash,
      p_caption: normalizedNote,
    })
    if (contextId !== caseActionSequence.current || timelineId !== caseTimelineSequence.current || selectedCaseId !== caseId || await getCompanyId() !== companyId) return
    if (error) {
      setCaseError('Evidence note မသိမ်းနိုင်ပါ။ ' + error.message)
      return
    }
    await loadCaseTimeline(caseId)
  }


  const uploadCaseFile = async (file: File) => {
    const caseId = selectedCaseId
    if (!caseId || caseEvidenceUploading) return
    const allowed: Record<string,string> = { 'application/pdf':'pdf', 'image/jpeg':'jpg', 'image/png':'png' }
    const extension = file.name.split('.').pop()?.toLowerCase() || ''
    if (file.size < 1 || file.size > 10 * 1024 * 1024 || !allowed[file.type]
      || !(file.type === 'image/jpeg' ? ['jpg','jpeg'].includes(extension) : extension === allowed[file.type])) {
      setCaseError('PDF, JPG သို့ PNG ဖိုင်သာ ခွင့်ပြုသည်။ အများဆုံး 10 MB ဖြစ်ရမည်။')
      return
    }
    const caption = window.prompt('Evidence အတွက် ရှင်းလင်းချက် ရေးပါ', file.name)
    if (!caption?.trim() || caption.trim().length > 1000) return
    const actionId = ++caseActionSequence.current
    const timelineId = caseTimelineSequence.current
    let companyId: string | null = null
    try {
      companyId = await getCompanyId()
    } catch {
      setCaseError('Company context မရနိုင်ပါ။ Evidence Upload ကို မလုပ်ဆောင်နိုင်ပါ။')
      return
    }
    if (!companyId || selectedCaseId !== caseId || actionId !== caseActionSequence.current || timelineId !== caseTimelineSequence.current) return
    const objectPath = companyId + '/' + caseId + '/' + crypto.randomUUID() + '.' + extension
    let objectUploaded = false
    setCaseEvidenceUploading(true)
    setCaseError(null)
    try {
      const { error: uploadError } = await supabase.storage.from('discrepancy-evidence').upload(objectPath, file, {
        contentType: file.type, upsert: false, cacheControl: '0',
      })
      if (uploadError) {
        setCaseError('Evidence ဖိုင် Upload မအောင်မြင်ပါ။ ' + uploadError.message)
        return
      }
      objectUploaded = true
      const stillCurrent = actionId === caseActionSequence.current && timelineId === caseTimelineSequence.current
        && selectedCaseId === caseId && await getCompanyId() === companyId
      if (!stillCurrent) {
        await supabase.storage.from('discrepancy-evidence').remove([objectPath])
        return
      }
      const { error: finalizeError } = await supabase.functions.invoke('discrepancy-evidence-finalize', {
        body: { caseId, objectPath, caption: caption.trim(), fileName: file.name },
      })
      if (finalizeError) {
        await supabase.storage.from('discrepancy-evidence').remove([objectPath])
        setCaseError('Evidence hash စစ်ဆေး/သိမ်းဆည်းမှု မအောင်မြင်ပါ။ ' + finalizeError.message)
      } else if (actionId === caseActionSequence.current && timelineId === caseTimelineSequence.current
        && selectedCaseId === caseId && await getCompanyId() === companyId) {
        await loadCaseTimeline(caseId)
      }
    } catch (error) {
      if (objectUploaded) {
        await supabase.storage.from('discrepancy-evidence').remove([objectPath]).catch(() => undefined)
      }
      setCaseError('Evidence Upload မအောင်မြင်ပါ။ ' + (error instanceof Error ? error.message : 'Unknown error'))
    } finally {
      setCaseEvidenceUploading(false)
    }
  }

  const downloadCaseEvidence = async (storageUri: string) => {
    const prefix = 'storage://discrepancy-evidence/'
    if (!storageUri.startsWith(prefix)) return
    const path = storageUri.slice(prefix.length)
    const { data, error } = await supabase.storage.from('discrepancy-evidence').createSignedUrl(path, 60, { download: true })
    if (error || !data?.signedUrl) {
      setCaseError('Private Evidence ဖိုင်ကို ဖွင့်ခွင့်မရပါ။')
      return
    }
    window.location.assign(data.signedUrl)
  }

  const transitionCase = async (nextStatus: string) => {
    const caseId = selectedCaseId
    if (!caseId) return
    const contextId = ++caseActionSequence.current
    const timelineId = caseTimelineSequence.current
    const companyId = await getCompanyId()
    if (!companyId || contextId !== caseActionSequence.current || timelineId !== caseTimelineSequence.current || selectedCaseId !== caseId || await getCompanyId() !== companyId) return
    const reason = window.prompt('ဤအခြေအနေပြောင်းလဲမှုအတွက် အကြောင်းပြချက်ရေးပါ')
    if (!reason?.trim() || contextId !== caseActionSequence.current || timelineId !== caseTimelineSequence.current || selectedCaseId !== caseId || await getCompanyId() !== companyId) return
    const selected = discrepancyCases.find(x => x.id === caseId)
    const { error } = await supabase.rpc('rpc_transition_discrepancy_case', {
      p_case_id: caseId,
      p_to_status: nextStatus,
      p_reason: reason.trim(),
      p_root_cause: nextStatus === 'resolved' ? (selected?.root_cause || 'Unknown / Under Investigation') : null,
    })
    if (contextId !== caseActionSequence.current || timelineId !== caseTimelineSequence.current || selectedCaseId !== caseId || await getCompanyId() !== companyId) return
    if (error) {
      setCaseError('Status ပြောင်းလဲမှု မအောင်မြင်ပါ။ ' + error.message)
      return
    }
    const { data, error: listError } = await supabase.from('discrepancy_cases').select('*').eq('company_id', companyId).order('updated_at', {ascending:false}).limit(100)
    if (contextId !== caseActionSequence.current || timelineId !== caseTimelineSequence.current || selectedCaseId !== caseId || await getCompanyId() !== companyId) return
    if (listError) {
      setCaseError('Status ပြောင်းပြီးသော်လည်း Case စာရင်းပြန်ဖတ်မရပါ။ ' + listError.message)
      return
    }
    setDiscrepancyCases(data || [])
    await loadCaseTimeline(caseId)
  }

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


  if (!pageAccess.ready) return <AppLayout><div role="status" className="p-6 text-sm text-ink-muted">လုပ်ပိုင်ခွင့် စစ်ဆေးနေပါသည်…</div></AppLayout>
  if (!pageAccess.allowed) return <AppLayout><div role="alert" className="p-6 text-sm text-danger">ဤစာမျက်နှာကို ကြည့်ရှုရန် သက်ဆိုင်ရာ Permission မရှိပါ။</div></AppLayout>

  return (
    <AppLayout>
      <div className="p-4 md:p-6 max-w-6xl mx-auto">
        <div className="flex flex-col md:flex-row md:items-end md:justify-between gap-4 mb-6">
          <div>
            <p className="text-xs font-semibold uppercase tracking-widest text-info">Finance • Audit</p>
            <h1 className="text-2xl md:text-3xl font-bold text-[var(--color-text)]">ငွေစီးဆင်းမှု</h1>
            <p className="text-sm mt-1 text-[var(--color-text-secondary)]">ငွေဝင် / ငွေထွက်ကို source တစ်ခုတည်းကနေ audit လုပ်ရန်</p>
          </div>
          <Button variant="primary" size="sm" onClick={load}><RefreshCw className="inline w-3.5 h-3.5 mr-1" />Refresh</Button>
        </div>

        {restrictedSources.length > 0 && (
          <div role="status" className="rounded-xl border border-warning-border bg-warning-bg px-3 py-2 mb-4 text-xs text-warning">
            Partial view: {restrictedSources.join(', ')} data is excluded because the corresponding module permissions are not assigned.
          </div>
        )}

        <div className="grid grid-cols-1 md:grid-cols-2 gap-3 mb-4">
          <div className="rounded-2xl p-4 bg-surface-1 border border-line">
            <label className="text-xs font-semibold text-[var(--color-text-secondary)]">From</label>
            <ERPDatePicker value={from} onChange={e=>setFrom(e.target.value)} className="w-full mt-2 p-2.5 rounded-xl bg-canvas border border-line text-ink"/>
          </div>
          <div className="rounded-2xl p-4 bg-surface-1 border border-line">
            <label className="text-xs font-semibold text-[var(--color-text-secondary)]">To</label>
            <ERPDatePicker value={to} onChange={e=>setTo(e.target.value)} className="w-full mt-2 p-2.5 rounded-xl bg-canvas border border-line text-ink"/>
          </div>
        </div>

        {integritySummary && (
          <div className="rounded-2xl p-4 mb-4 bg-surface-1 border border-line">
            <div className="flex items-center justify-between mb-3">
              <div><div className="font-bold text-[var(--color-text)]"><Receipt className="inline w-4 h-4 mr-1.5 align-[-2px]" />Legacy Accounting Status</div><div className="text-xs mt-1 text-[var(--color-text-secondary)]">Historical records are classified from source/ledger evidence; nothing is silently reconstructed.</div></div>
            </div>
            <div className="erp-stagger grid grid-cols-2 lg:grid-cols-4 gap-2">
              <div className="rounded-xl p-3 bg-canvas"><div className="text-xs text-[var(--color-text-secondary)]">Sales · manual</div><div className="text-lg font-bold">{integritySummary.posted_sales_without_ledger ?? 0}</div></div>
              <div className="rounded-xl p-3 bg-canvas"><div className="text-xs text-[var(--color-text-secondary)]">Sales · repair candidate</div><div className="text-lg font-bold">{integritySummary.transactions_ledger_link_missing_but_source_ledger_exists ?? 0}</div></div>
              <div className="rounded-xl p-3 bg-canvas"><div className="text-xs text-[var(--color-text-secondary)]">Purchases · manual</div><div className="text-lg font-bold">{integritySummary.purchases_received_without_ledger ?? 0}</div></div>
              <div className="rounded-xl p-3 bg-canvas"><div className="text-xs text-[var(--color-text-secondary)]">Bank · mismatch</div><div className="text-lg font-bold">{integritySummary.bank_balance_mismatch ?? 0}</div></div>
            </div>
          </div>
        )}

        <div className="rounded-2xl p-4 mb-4 bg-surface-1 border border-line">
          <div className="flex items-center justify-between gap-3">
            <div>
              <div className="font-bold text-[var(--color-text)]"><TriangleAlert className="inline w-4 h-4 mr-1.5 align-[-2px] text-warning" />Audit Issues</div>
              <div className="text-xs mt-1 text-[var(--color-text-secondary)]">Data mapping / loading anomalies that need review — not a claim of accounting error.</div>
            </div>
            <button onClick={()=>setIssueFilter(v=>!v)} className={`px-2.5 py-1 min-h-11 rounded-full text-xs font-bold ${auditIssues.length ? 'bg-warning-bg text-warning' : 'bg-success-bg text-success'}`}>{auditIssues.length ? auditIssues.length + ' review' : '✓ Clear'}</button>
          </div>
          {auditIssues.length > 0 && <div className="mt-3 space-y-1.5">
            {auditIssues.slice(0,6).map((issue,i)=>{
              const meta = issueMeta(issue)
              return <div key={issue} className="rounded-lg px-3 py-2 bg-warning-bg text-warning">
                <div className="flex items-start gap-2">
                  <span className="shrink-0 px-1.5 py-0.5 rounded text-xs font-bold bg-surface-1">{meta.severity}</span>
                  <span className="shrink-0 px-1.5 py-0.5 rounded text-xs font-bold bg-surface-1">{meta.type}</span>
                  <span className="text-xs flex-1">{issue}</span>
                </div>
                <div className="mt-2 flex items-center gap-2">
                  {meta.href && <button onClick={()=>{ if(meta.href) window.location.href=meta.href }} className="min-h-11 px-2 inline-flex items-center text-xs font-semibold underline">Review {meta.source}</button>}
                  {issue.startsWith('Ledger group ') && <button onClick={()=>openLedgerGroup(issue.match(/Ledger group ([0-9a-f-]{36})/)?.[1] || '')} className="min-h-11 px-2 inline-flex items-center text-xs font-semibold underline">View ledger rows</button>}
                </div>
              </div>
            })}
            {issueFilter && auditIssues.length > 0 && <div className="mt-2 text-xs font-semibold text-info">Filtered to records associated with review issues</div>}
            {auditIssues.length > 6 && <div className="text-xs text-[var(--color-text-secondary)]">+{auditIssues.length-6} more issues</div>}
          </div>}
          {lastRefreshed && <div className="mt-2 text-xs text-[var(--color-text-secondary)]">Last refreshed: {lastRefreshed}</div>}
          {detailGroup && (
            <div className="mt-3 rounded-xl p-3 bg-canvas border border-line">
              <div className="flex items-center justify-between mb-2"><div className="text-xs font-bold">Ledger group detail</div><button onClick={()=>setDetailGroup(null)} className="min-h-11 px-2 inline-flex items-center text-xs underline">Close</button></div>
              <div className="text-xs mb-2 font-mono break-all">{detailGroup}</div>
              <div className="space-y-1">{ledgerDetails.map((l:any)=><div key={l.id} className="grid grid-cols-[1fr_auto_auto] gap-2 text-xs">
                <span>{l.account_code} · {l.description}</span><span>Dr {money(l.debit)}</span><span>Cr {money(l.credit)}</span>
              </div>)}</div>
            </div>
          )}
        </div>

        <section className="rounded-2xl p-4 mb-4 bg-surface-1 border border-line">
          <div className="flex items-center justify-between gap-3 mb-3">
            <div><h2 className="font-bold text-[var(--color-text)]">Persistent Discrepancy Cases</h2><p className="text-xs text-[var(--color-text-secondary)]">Reconciliation issue များကို DB တွင်သိမ်းဆည်းပြီး စစ်ဆေးမှုမှတ်တမ်းနှင့် ချိတ်ဆက်ထားသည်။</p></div>
            <div className="flex items-center gap-2"><span className="text-xs font-semibold">{discrepancyCases.length} cases</span><button onClick={()=>void createManualCase()} className="min-h-11 px-3 rounded-lg border border-line text-xs font-semibold">New Case</button></div>
          </div>
          {caseError && <p role="alert" className="text-xs text-danger mb-2">{caseError}</p>}
          <div className="grid grid-cols-2 gap-2 mb-3">
            <label className="text-xs">Status
              <select value={caseStatusFilter} onChange={e=>setCaseStatusFilter(e.target.value)} className="mt-1 w-full min-h-11 rounded-lg border border-line bg-canvas px-2 text-xs">
                <option value="all">All statuses</option>{['open','investigating','awaiting_approval','resolved','verified','closed'].map(x=><option key={x} value={x}>{x.replaceAll('_',' ')}</option>)}
              </select>
            </label>
            <label className="text-xs">Severity
              <select value={caseSeverityFilter} onChange={e=>setCaseSeverityFilter(e.target.value)} className="mt-1 w-full min-h-11 rounded-lg border border-line bg-canvas px-2 text-xs">
                <option value="all">All severities</option>{['critical','high','warning','info'].map(x=><option key={x} value={x}>{x}</option>)}
              </select>
            </label>
          </div>
          <div className="space-y-2">
            {discrepancyCases.filter((c:any)=>(caseStatusFilter==='all'||c.status===caseStatusFilter)&&(caseSeverityFilter==='all'||c.severity===caseSeverityFilter)).map((c:any) => <button key={c.id} onClick={()=>void loadCaseTimeline(c.id)} className={`w-full text-left rounded-xl p-3 border ${selectedCaseId===c.id?'border-[var(--color-primary)] bg-canvas':'border-line bg-canvas'}`}>
              <div className="flex flex-wrap items-center gap-2"><b className="text-xs">{c.severity.toUpperCase()}</b><span className="text-xs">{c.category}</span><span className="ml-auto text-xs font-semibold">{c.status.replaceAll('_',' ').toUpperCase()}</span></div>
              <p className="text-sm mt-1">{c.summary}</p><p className="text-[10px] mt-1 text-[var(--color-text-secondary)]">Case {c.id} · Source {c.source_refs?.source_table ? c.source_refs.source_table + ' · ' : ''}{c.source_refs?.source_reference || c.source_refs?.source_id || 'reference not identified'} · Updated {new Date(c.updated_at).toLocaleString()}</p>
            </button>)}
            {!discrepancyCases.filter((c:any)=>(caseStatusFilter==='all'||c.status===caseStatusFilter)&&(caseSeverityFilter==='all'||c.severity===caseSeverityFilter)).length && !caseError && <p className="text-xs text-[var(--color-text-secondary)]">ရွေးထားသော Filter နှင့် ကိုက်ညီသည့် Case မရှိပါ။</p>}
          </div>
          {selectedCaseId && <div className="mt-3 rounded-xl border border-line p-3">
            <div className="flex flex-wrap items-center justify-between gap-2"><b className="text-sm">Case Investigation Timeline</b><div className="flex flex-wrap items-center gap-1"><button className="text-xs underline min-h-11 px-2" onClick={()=>void addCaseNote()}>Add evidence note</button><label className={"text-xs underline min-h-11 px-2 flex items-center cursor-pointer "+(caseEvidenceUploading?"opacity-50 pointer-events-none":"")}><input type="file" className="hidden" accept=".pdf,.jpg,.jpeg,.png,application/pdf,image/jpeg,image/png" disabled={caseEvidenceUploading} onChange={e=>{const f=e.target.files?.[0];if(f)void uploadCaseFile(f);e.target.value="";}}/>Upload evidence file</label><button className="text-xs underline min-h-11 px-2" onClick={()=>{caseTimelineSequence.current+=1;caseActionSequence.current+=1;setSelectedCaseId(null);setCaseEvents([]);setCaseLoading(false);setCaseError(null)}}>Close</button></div></div>{caseEvidenceUploading && <p className="text-xs text-[var(--color-text-secondary)]">Uploading and verifying evidence…</p>}
            {caseLoading ? <p className="text-xs py-3">Loading timeline…</p> : <div className="mt-2 space-y-2">{caseEvents.map((e:any)=><div key={e.rowType+'-'+e.id} className="border-l-2 border-line pl-3 py-1">
              <p className="text-xs font-semibold">{e.event_type?.replaceAll('_',' ')} · {new Date(e.created_at).toLocaleString()}</p><p className="text-xs text-[var(--color-text-secondary)]">Actor: {e.actor_id}</p>{e.reason && <p className="text-xs">{e.reason}</p>}
              {e.payload?.root_cause && <p className="text-xs">Root cause: {e.payload.root_cause}</p>}
              {e.rowType==='evidence' && <><p className="text-xs break-all">{e.file_name || e.evidence_type} · {e.mime_type || 'Note'} · {e.file_size_bytes ? (e.file_size_bytes/1024/1024).toFixed(2)+' MB' : '—'}</p><p className="text-xs break-all">SHA-256: {e.content_sha256 || 'Not supplied'}</p>{e.storage_uri?.startsWith('storage://discrepancy-evidence/') && <button className="text-xs underline min-h-9" onClick={()=>void downloadCaseEvidence(e.storage_uri)}>Download private evidence</button>}</>}
            </div>)}</div>}
            {(() => { const c=discrepancyCases.find((x:any)=>x.id===selectedCaseId); if(!c) return null; const next:Record<string,string>={open:'investigating',investigating:'awaiting_approval',awaiting_approval:'resolved',resolved:'verified',verified:'closed'}; const n=next[c.status]; return n ? <button onClick={()=>void transitionCase(n)} className="mt-3 min-h-11 px-3 rounded-lg bg-[var(--color-primary)] text-white text-xs font-semibold">Move to {n.replaceAll('_',' ')}</button> : <p className="mt-3 text-xs">Case closed.</p> })()}
          </div>}
        </section>

        {bankReconciliation.some((b:any) => b.status === 'legacy') && (
          <div className="rounded-2xl p-4 mb-4 bg-surface-1 border border-amber-500">
            <div className="flex items-start justify-between gap-3">
              <div>
                <div className="font-bold text-[var(--color-text)]"><Landmark className="inline w-4 h-4 mr-1.5 align-[-2px]" />Bank Reconciliation Status</div>
                <div className="text-xs mt-1 text-[var(--color-text-secondary)]">Historical balance differences are shown for review only. ERP2 will not silently overwrite or reset bank balances.</div>
              </div>
              <span className="px-2 py-1 rounded-full text-xs font-bold bg-warning-bg text-warning">LEGACY REVIEW</span>
            </div>
            <div className="mt-3 space-y-2">
              {bankReconciliation.filter((b:any)=>b.status==='legacy').map((b:any)=><div key={b.id} className="rounded-xl p-3 bg-canvas">
                <div className="flex items-center justify-between gap-3"><span className="text-sm font-semibold">{b.name}</span><span className="text-xs font-bold text-warning">Difference {money(b.difference)}</span></div>
                <div className="grid grid-cols-2 lg:grid-cols-4 gap-2 mt-2 text-xs text-[var(--color-text-secondary)]">
                  <span>Opening {money(b.opening)}</span><span>Ledger net {money(b.ledgerNet)}</span><span>Expected {money(b.expected)}</span><span>Recorded {money(b.current)}</span>
                </div>
              </div>)}
            </div>
          </div>
        )}

        <div className="grid grid-cols-2 gap-3 mb-4">
          <button onClick={()=>setFilter(filter==='in'?'all':'in')} aria-pressed={filter==='in'} className={`rounded-2xl p-4 text-left border transition-all duration-micro ease-erp ${filter==='in' ? 'ring-2 ring-[var(--color-success)]' : ''} bg-[image:var(--tint-success-gradient)] border-success-border`}>
            <div className="text-xs font-semibold text-[var(--color-success)]">Money In</div><div className="text-xl md:text-2xl font-bold text-[var(--color-success)]">{money(totalIn)}</div>
          </button>
          <button onClick={()=>setFilter(filter==='out'?'all':'out')} aria-pressed={filter==='out'} className={`rounded-2xl p-4 text-left border transition-all duration-micro ease-erp ${filter==='out' ? 'ring-2 ring-[var(--color-warning)]' : ''} bg-[image:var(--tint-warning-gradient)] border-warning-border`}>
            <div className="text-xs font-semibold text-[var(--color-warning)]">Money Out</div><div className="text-xl md:text-2xl font-bold text-[var(--color-warning)]">{money(totalOut)}</div>
          </button>
        </div>

        <div className="flex gap-2 overflow-x-auto pb-2 mb-4">
          <button onClick={()=>setSource('all')} aria-pressed={source==='all'} className={`px-3 py-2 rounded-full text-xs font-semibold whitespace-nowrap min-h-11 ${source==='all'?'bg-[var(--color-primary)] text-white':'bg-[var(--surface-2)] text-[var(--color-text-secondary)]'}`}>All Sources</button>
          {sources.map(s=><button key={s} onClick={()=>setSource(s)} aria-pressed={source===s} className={`px-3 py-2 rounded-full text-xs font-semibold whitespace-nowrap min-h-11 ${source===s?'bg-[var(--color-primary)] text-white':'bg-[var(--surface-2)] text-[var(--color-text-secondary)]'}`}>{s}</button>)}
        </div>

        <div className="rounded-2xl p-4 mb-4 bg-surface-1 border border-line">
          <div className="flex items-center justify-between mb-3">
            <div><div className="font-bold text-[var(--color-text)]"><Landmark className="inline w-4 h-4 mr-1.5 align-[-2px]" />Account Reconciliation</div><div className="text-xs text-[var(--color-text-secondary)]">ရွေးထားသောကာလအတွင်း account တစ်ခုချင်းစီ၏ recorded flow ကို စစ်ရန်</div></div>
          </div>
          <div className="space-y-2">
            {accountReconciliation.map(a => <div key={a.account} className="rounded-xl px-3 py-2 bg-canvas">
              <div className="flex items-center justify-between gap-3"><span className="text-sm font-semibold truncate">{a.account}</span><span className="text-xs whitespace-nowrap"><span className="text-success">+{money(a.in)}</span> · <span className="text-warning">-{money(a.out)}</span> · <b>Net {money(a.net)}</b></span></div>
              {a.current !== null && <div className="mt-1 text-xs flex justify-between text-[var(--color-text-secondary)]"><span>Current recorded: {money(a.current)}</span><span>Derived before period: {money(a.expected!)}</span></div>}
            </div>)}
          </div>
        </div>

        <div className="rounded-2xl overflow-hidden bg-surface-1 border border-line">
          {loading ? <div className="p-12 text-center text-[var(--color-text-secondary)]">Loading ledger…</div> : filtered.length===0 ? <div className="p-12 text-center text-[var(--color-text-secondary)]"><Inbox className="w-8 h-8 mx-auto mb-2 text-ink-muted" />ဒီကာလအတွင်း Money Flow record မရှိပါ</div> : (
            <div className="overflow-x-auto">
              <table className="w-full text-sm min-w-[600px]">
                <thead className="bg-canvas"><tr>
                  {['Date','Source','Flow','Amount','Account','Reference'].map(h=><th key={h} className="p-3 text-left text-xs font-semibold text-[var(--color-text-secondary)]">{h}</th>)}
                </tr></thead>
                <tbody>{filtered.map(x=><tr key={x.id} className="border-t border-line hover:bg-surface-2">
                  <td className="p-3 whitespace-nowrap">{new Date(x.date).toLocaleString()}</td>
                  <td className="p-3 font-semibold whitespace-nowrap">{x.source}<div className="text-xs font-normal text-[var(--color-text-secondary)]">{x.note}</div></td>
                  <td className={`p-3 font-bold ${x.direction==='in'?'text-success':'text-warning'}`}>{x.direction==='in'?'IN':'OUT'}</td>
                  <td className="p-3 text-right font-bold whitespace-nowrap">{money(x.amount)}</td>
                  <td className="p-3 whitespace-nowrap">{x.account}</td>
                  <td className="p-3 font-mono text-xs"><button onClick={()=>openEntry(x)} className="min-h-11 px-1 inline-flex items-center underline underline-offset-2 hover:opacity-70">{x.reference}</button></td>
                </tr>)}</tbody>
              </table>
            </div>
          )}
        </div>
      </div>
    </AppLayout>
  )
}
