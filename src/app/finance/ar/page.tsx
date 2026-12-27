'use client'
import { usePagePermission, usePageRequestGuard } from '@/lib/use-page-permission'
import ERPModal from '@/components/ui/ERPModal'
import ERPDatePicker from '@/components/ui/ERPDatePicker'
import ERPSelect from '@/components/ui/ERPSelect'
import Link from 'next/link'
import { useSearchParams } from 'next/navigation'
import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase'
import { getCompanyId } from '@/lib/getCompanyId'
import { getDb } from '@/lib/db'
import AppLayout from '@/components/layout/AppLayout'
import { useI18n } from '@/lib/i18n'
import { Inbox, User, Banknote, Landmark, Wallet, ArrowLeft, ChevronRight, CircleCheck, History, Plus, ReceiptText, ShieldCheck, TriangleAlert, Users, WalletCards, X } from 'lucide-react'
import { toEnglishNumber } from '@/lib/utils'
import { clearPendingRequest, discardUnsubmittedRequest, getPendingRequestKey, markPendingRequestAttempted } from '@/lib/idempotency'
import { MoneyFlowMethodPicker, MoneyFlowImpact } from '@/components/finance/MoneyFlowUX'

const getLocalDateInput = () => {
  const now = new Date()
  return new Date(now.getTime() - now.getTimezoneOffset() * 60000).toISOString().slice(0, 10)
}

interface CreditSale {
  id: string
  total_amount: number
  amount_received: number
  created_at: string
  customer_id: string | null
  customer?: { contact_name: string }
  items?: { quantity: number; unit_price: number; product?: { name: string; unit: string } }[]
  outstanding_balance: number
  payment_max: number
  payment_enabled: boolean
  customer_balance: number
}
interface ARReconciliationRow {
  transaction_id: string
  trans_no: string
  created_at: string
  customer_id: string | null
  customer_name: string | null
  total_amount: number
  amount_received: number
  outstanding_balance: number
  review_balance: number
  source_ledger_balance: number
  expected_source_balance: number
  credit_return_total: number
  unallocated_payment_total: number
  status: string
  payment_enabled: boolean
  payment_max: number
  customer_balance: number
}
interface ARReconciliationSummary {
  verified_receivable: number
  review_receivable: number
  customer_balance_total: number
  customer_balance_variance_total: number
  unallocated_customer_payments: number
}
interface ARCustomerReconciliation {
  customer_id: string
  customer_name: string
  current_balance: number
  verified_invoice_balance: number
  review_invoice_balance: number
  unallocated_payment_total: number
  balance_variance: number
}
interface BankAccount { id: string; account_name: string; account_type?: { icon: string } }
interface ARPayment {
  id: string; contact_id: string; transaction_id?: string; amount: number
  payment_date: string; payment_method: string; notes: string
  contact?: { contact_name: string }
  bank_account?: { account_name: string }
}

// Manual AR entry (not from POS)
interface ManualAR {
  customerId: string
  amount: string
  description: string
  date: string
}

const getARReviewLabel = (status: string, t: any) => ({
  unassigned_customer: t.ar_review_unassigned,
  missing_customer: t.ar_review_missing_customer,
  deleted_customer: t.ar_review_deleted_customer,
  invalid_customer_type: t.ar_review_invalid_customer,
  missing_source_ledger: t.ar_review_missing_ledger,
  source_ledger_mismatch: t.ar_review_source_mismatch,
  payment_ledger_mismatch: t.ar_review_payment_mismatch,
  return_ledger_mismatch: t.ar_review_return_mismatch,
  negative_receivable_review: t.ar_review_negative,
  unallocated_customer_payment: t.ar_review_unallocated,
}[status] || status.replace(/_/g, ' '))

export default function ARPage() {
  const pageAccess = usePagePermission('ar')
  const requestGuard = usePageRequestGuard()
  const { t } = useI18n()
  const supabase = createClient() // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS
  const [creditSales, setCreditSales] = useState<CreditSale[]>([])
  const [reviewRows, setReviewRows] = useState<ARReconciliationRow[]>([])
  const [customerReconciliation, setCustomerReconciliation] = useState<ARCustomerReconciliation[]>([])
  const [reconciliationSummary, setReconciliationSummary] = useState<ARReconciliationSummary>({
    verified_receivable: 0, review_receivable: 0, customer_balance_total: 0, customer_balance_variance_total: 0, unallocated_customer_payments: 0,
  })
  const [hasMoreRows, setHasMoreRows] = useState(false)
  const [loadedRows, setLoadedRows] = useState(0)
  const [loadingMore, setLoadingMore] = useState(false)
  const [bankAccounts, setBankAccounts] = useState<BankAccount[]>([])
  const [payments, setPayments] = useState<ARPayment[]>([])
  const [allCustomers, setAllCustomers] = useState<{id:string;contact_name:string}[]>([])
  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState('')
  const [loadedCompanyId, setLoadedCompanyId] = useState<string | null>(null)

  // Receive payment modal
  const [receiveModal, setReceiveModal] = useState<{ open: boolean; txn: CreditSale | null }>({ open: false, txn: null })
  // Add manual AR modal
  const [addModal, setAddModal] = useState(false)
  const [manualAR, setManualAR] = useState<ManualAR>({ customerId: '', amount: '', description: '', date: getLocalDateInput() })

  const [saving, setSaving] = useState(false)
  const [requestKey, setRequestKey] = useState<string | null>(null)
  const [manualARRequestKey, setManualARRequestKey] = useState<string | null>(null)
  const [msg, setMsg] = useState('')
  const [amount, setAmount] = useState('')
  // Batch payment state
  const [selectedSales, setSelectedSales] = useState<string[]>([])
  const [showBatchModal, setShowBatchModal] = useState(false)
  const [batchPayMethod, setBatchPayMethod] = useState<'cash'|'bank'|'split'>('cash')
  const [batchCash, setBatchCash] = useState('')
  const [batchBankId, setBatchBankId] = useState('')
  const [batchSaving, setBatchSaving] = useState(false)
  const [batchPlan, setBatchPlan] = useState<any | null>(null)

  const toggleSale = (id: string) => setSelectedSales(prev =>
    prev.includes(id) ? prev.filter(x => x !== id) : [...prev, id]
  )
  // The customer balance is shared by all invoices, so batch totals must be capped once per customer.
  const getSelectedTotal = (data: typeof selectedCustomerData) => {
    const selected = (data?.sales || []).filter(s => selectedSales.includes(s.id))
    const selectedOutstanding = selected.reduce((sum, sale) => sum + Number(sale.outstanding_balance || 0), 0)
    return Math.min(selectedOutstanding, Math.max(0, Number(selected[0]?.customer_balance || 0)))
  }

  const handleBatchPay = async () => {
    setMsg('')
    setBatchSaving(true)

    type BatchPayment = {
      saleId: string
      customerId: string
      amount: number
      method: 'cash' | 'bank'
      bankAccountId: string | null
      idempotencyKey: string
    }
    type StoredBatch = {
      version: 1
      key: string
      date: string
      selectedSales: string[]
      method: 'cash' | 'bank' | 'split'
      cash: string
      bankAccountId: string
      payments: BatchPayment[]
    }

    let pending: StoredBatch | null = batchPlan as StoredBatch | null
    if (!pending) {
      try {
        const raw = sessionStorage.getItem('erp2:ar:batch-pending')
        if (raw) {
          const parsed = JSON.parse(raw)
          if (parsed?.version === 1 && parsed?.key && Array.isArray(parsed.payments)) {
            pending = parsed as StoredBatch
            setBatchPlan(pending)
          }
        }
      } catch {}
    }

    if (!pending) {
      if (!selectedSales.length) { setBatchSaving(false); return }
      const selected = (selectedCustomerData?.sales || []).filter(s => selectedSales.includes(s.id))
      if (selected.length !== selectedSales.length || selected.some(s => !s.customer_id || !s.payment_enabled)) {
        setMsg('ရွေးချယ်ထားသော အကြွေးစာရင်းကို ပြန်စစ်ပါ')
        setBatchSaving(false); return
      }

      const selectedOutstanding = selected.reduce((sum, sale) => sum + Number(sale.outstanding_balance || 0), 0)
      const customerBalance = Math.max(0, Number(selected[0]?.customer_balance || 0))
      const totalSelected = Math.min(selectedOutstanding, customerBalance)
      const requestedCash = batchPayMethod === 'cash' ? totalSelected
        : batchPayMethod === 'bank' ? 0
        : Number.parseFloat(toEnglishNumber(batchCash)) || 0
      if (!Number.isFinite(requestedCash) || requestedCash < 0 || requestedCash > totalSelected) {
        setMsg('Cash ပမာဏကို မှန်ကန်စွာ ဖြည့်ပါ')
        setBatchSaving(false); return
      }
      const bankRemainingStart = totalSelected - requestedCash
      if (bankRemainingStart > 0 && !batchBankId) {
        setMsg('Bank account ရွေးပါ')
        setBatchSaving(false); return
      }

      let cashRemaining = requestedCash
      let bankRemaining = bankRemainingStart
      const allocations: Omit<BatchPayment, 'idempotencyKey'>[] = []
      for (const sale of selected) {
        let remaining = Math.max(0, Number(sale.outstanding_balance || 0))
        if (remaining <= 0) continue
        const cashPay = Math.min(cashRemaining, remaining)
        if (cashPay > 0) {
          allocations.push({ saleId: sale.id, customerId: sale.customer_id!, amount: cashPay, method: 'cash', bankAccountId: null })
          remaining -= cashPay
          cashRemaining -= cashPay
        }
        const bankPay = Math.min(bankRemaining, remaining)
        if (bankPay > 0) {
          allocations.push({ saleId: sale.id, customerId: sale.customer_id!, amount: bankPay, method: 'bank', bankAccountId: batchBankId })
          remaining -= bankPay
          bankRemaining -= bankPay
        }
      }

      if (cashRemaining > 0.01 || bankRemaining > 0.01) {
        setMsg('ရွေးချယ်ထားသော အကြွေးစာရင်းများသို့ ငွေပမာဏအပြည့် ခွဲဝေမရပါ။ စာရင်းကို ပြန်စစ်ပါ')
        setBatchSaving(false); return
      }

      const date = getLocalDateInput()
      const requestFingerprintPayload = {
        date,
        method: batchPayMethod,
        cashAmount: requestedCash,
        bankAmount: bankRemainingStart,
        bankAccountId: batchBankId || null,
        payments: allocations,
      }
      let batchKey: string
      try {
        batchKey = await getPendingRequestKey('erp2:ar:batch-idempotency', requestFingerprintPayload)
      } catch (error) {
        setMsg(error instanceof Error ? error.message : 'Secure request key unavailable')
        setBatchSaving(false); return
      }
      const payments: BatchPayment[] = allocations.map(payment => ({
        ...payment,
        idempotencyKey: `${batchKey}:${payment.saleId}:${payment.method}`,
      }))
      pending = {
        version: 1,
        key: batchKey,
        date,
        selectedSales: selected.map(sale => sale.id),
        method: batchPayMethod,
        cash: String(requestedCash),
        bankAccountId: batchBankId,
        payments,
      }
      setBatchPlan(pending)
      setSelectedSales(pending.selectedSales)
      try { sessionStorage.setItem('erp2:ar:batch-pending', JSON.stringify(pending)) } catch {}
    }

    // Freeze the exact payment allocation before the first RPC. If a request
    // times out or the page reloads, every retry replays this same plan and keys.
    markPendingRequestAttempted('erp2:ar:batch-idempotency', pending.key)
    for (const payment of pending.payments) {
      const { error } = await supabase.rpc('rpc_record_ar_payment_v2', {
        p_idempotency_key: payment.idempotencyKey,
        p_contact_id: payment.customerId,
        p_amount: payment.amount,
        p_payment_method: payment.method,
        p_transaction_id: payment.saleId,
        p_bank_account_id: payment.bankAccountId,
        p_payment_date: pending.date,
        p_notes: 'Batch payment',
      })
      if (error) {
        setMsg('Error: ' + error.message + ' — မူလ Batch Plan ကို မပြောင်းဘဲ Retry လုပ်ပါ')
        setBatchSaving(false)
        return
      }
    }

    clearPendingRequest('erp2:ar:batch-idempotency', pending.key)
    try { sessionStorage.removeItem('erp2:ar:batch-pending') } catch {}
    setSelectedSales([])
    setShowBatchModal(false)
    setBatchCash('')
    setBatchSaving(false)
    setBatchPlan(null)
    await fetchAll()
  }

  const [payMethod, setPayMethod] = useState('cash')
  const [bankAccountId, setBankAccountId] = useState('')
  const [notes, setNotes] = useState('')
  const [payDate, setPayDate] = useState(getLocalDateInput())
  const searchParams = useSearchParams()
  const [filterCustomer, setFilterCustomer] = useState(searchParams.get('customer') || '')
  // Main list is primary; review / variance live in their own views,
  // reached from noti buttons that only appear when there is something to see.
  const [view, setView] = useState<'main' | 'review' | 'variance'>('main')

  const fetchTransactionDetails = async (companyId: string, transactionIds: string[]) => {
    const results: any[] = []
    const chunkSize = 100
    for (let offset = 0; offset < transactionIds.length; offset += chunkSize) {
      const ids = transactionIds.slice(offset, offset + chunkSize)
      const { data, error } = await supabase.from('transactions')
        .select('id,total_amount,amount_received,created_at,customer_id,customer:customer_id(contact_name),items:transaction_items(quantity,unit_price,product:product_id(name,unit))')
        .eq('company_id', companyId).in('id', ids)
      if (error) throw error
      results.push(...((data as any[]) || []))
    }
    return results
  }

  const fetchAll = async () => {
    if (!pageAccess.ready || !pageAccess.allowed) { setLoading(false); return }
    const requestId = requestGuard.begin()
    setLoadingMore(false)
    setLoading(true)
    setLoadError('')
    let requestedCompanyId: string | null = null
    try {
      const cid = await getCompanyId()
      if (!requestGuard.isCurrent(requestId) || !pageAccess.ready || !pageAccess.allowed) return
      requestedCompanyId = cid || null
      if (!cid) {
        setCreditSales([])
        setReviewRows([])
        setCustomerReconciliation([])
        setReconciliationSummary({ verified_receivable: 0, review_receivable: 0, customer_balance_total: 0, customer_balance_variance_total: 0, unallocated_customer_payments: 0 })
        setHasMoreRows(false)
        setLoadedRows(0)
        setBankAccounts([])
        setPayments([])
        setAllCustomers([])
        setLoadedCompanyId(null)
        setLoadError('Company အချက်အလက် မရရှိပါ။ ပြန်လည် Login ဝင်ပြီး စစ်ဆေးပါ။')
        return
      }
      const [{ data: reconciliation, error: reconciliationError }, { data: banks, error: bankError }, { data: pays, error: paymentError }, { data: custs, error: customerError }] = await Promise.all([
        supabase.rpc('rpc_ar_reconciliation_v1', { p_limit: 1000, p_offset: 0 }),
        supabase.from('bank_accounts').select('id,account_name,account_type:account_type_id(icon)')
          .eq('company_id', cid).eq('is_active', true).eq('is_deleted', false),
        supabase.from('ar_payments').select('*,contact:contact_id(contact_name),bank_account:bank_account_id(account_name)')
          .eq('company_id', cid).order('created_at', { ascending: false }).limit(100),
        supabase.from('contacts').select('id,contact_name').in('contact_type',['Customer','Both']).eq('company_id',cid).eq('is_deleted',false).order('contact_name'),
      ])
      if (reconciliationError) throw reconciliationError
      if (bankError) throw bankError
      if (paymentError) throw paymentError
      if (customerError) throw customerError

      const rows = ((reconciliation as any)?.rows || []) as ARReconciliationRow[]
      const verifiedRows = rows.filter(row => row.status === 'verified' && Number(row.outstanding_balance) > 0.01)
      const transactionIds = verifiedRows.map(row => row.transaction_id)
      const txns = await fetchTransactionDetails(cid, transactionIds)
      const rowById = new Map(verifiedRows.map(row => [row.transaction_id, row]))
      const credits = txns.map(txn => {
        const row = rowById.get(txn.id)
        return row ? {
          ...txn,
          outstanding_balance: Number(row.outstanding_balance),
          payment_max: Number(row.payment_max),
          payment_enabled: Boolean(row.payment_enabled),
          customer_balance: Number(row.customer_balance),
        } : null
      }).filter(Boolean) as CreditSale[]

      const initialCompanyId = cid
      requestedCompanyId = null
      const confirmedCompanyId = await getCompanyId()
      if (!requestGuard.isCurrent(requestId) || !pageAccess.ready || !pageAccess.allowed) return
      if (confirmedCompanyId !== initialCompanyId) throw new Error('Active company changed during AR refresh')
      requestedCompanyId = initialCompanyId
      setCreditSales(credits)
      setReviewRows(rows.filter(row => row.status !== 'verified'))
      setCustomerReconciliation(((reconciliation as any)?.customer_reconciliation || []) as ARCustomerReconciliation[])
      setReconciliationSummary((reconciliation as any)?.summary || {
        verified_receivable: 0, review_receivable: 0, customer_balance_total: 0, customer_balance_variance_total: 0, unallocated_customer_payments: 0,
      })
      setHasMoreRows(Boolean((reconciliation as any)?.has_more))
      setLoadedRows(rows.length)
      setBankAccounts((banks as any)||[])
      setPayments((pays as any)||[])
      setAllCustomers((custs as any)||[])
      setLoadedCompanyId(cid)
    } catch (error) {
      if (!requestGuard.isCurrent(requestId)) return
      const diagnostic = error as { code?: unknown; message?: unknown; details?: unknown; hint?: unknown }
      const errorCode = typeof diagnostic?.code === 'string' && diagnostic.code.trim() ? diagnostic.code : 'UNKNOWN'
      console.error('[AR] load failed:', {
        code: errorCode,
        message: diagnostic?.message,
        details: diagnostic?.details,
        hint: diagnostic?.hint,
      })
      // Preserve the last successful snapshot only for the same verified tenant.
      // A tenant change or unknown identity must clear prior-company data.
      if (!requestedCompanyId || requestedCompanyId !== loadedCompanyId) {
        setCreditSales([])
        setReviewRows([])
        setCustomerReconciliation([])
        setReconciliationSummary({ verified_receivable: 0, review_receivable: 0, customer_balance_total: 0, customer_balance_variance_total: 0, unallocated_customer_payments: 0 })
        setHasMoreRows(false)
        setLoadedRows(0)
        setBankAccounts([])
        setPayments([])
        setAllCustomers([])
        setLoadedCompanyId(null)
      }
      setLoadError(`ရရန်ရှိငွေစာရင်း ရယူ၍မရပါ။ ခဏအကြာ ပြန်ကြိုးစားပါ။ (Error Code: ${errorCode})`)
    } finally {
      if (requestGuard.isCurrent(requestId)) setLoading(false)
    }
  }

  const loadMoreRows = async () => {
    if (!pageAccess.ready || !pageAccess.allowed || !hasMoreRows || loadingMore) return
    const requestId = requestGuard.begin()
    setLoadingMore(true)
    try {
      const cid = await getCompanyId()
      if (!requestGuard.isCurrent(requestId) || !pageAccess.ready || !pageAccess.allowed) return
      if (!cid) {
        // Reuse the full refresh's no-company path to clear any prior tenant snapshot.
        setLoadingMore(false)
        await fetchAll()
        return
      }
      if (cid !== loadedCompanyId) {
        setLoadingMore(false)
        await fetchAll()
        return
      }
      const { data: reconciliation, error: reconciliationError } = await supabase.rpc('rpc_ar_reconciliation_v1', {
        p_limit: 1000,
        p_offset: loadedRows,
      })
      if (reconciliationError) throw reconciliationError
      if (!requestGuard.isCurrent(requestId) || !pageAccess.ready || !pageAccess.allowed) return
      const rows = ((reconciliation as any)?.rows || []) as ARReconciliationRow[]
      const verifiedRows = rows.filter(row => row.status === 'verified' && Number(row.outstanding_balance) > 0.01)
      const transactionIds = verifiedRows.map(row => row.transaction_id)
      const txns = await fetchTransactionDetails(cid, transactionIds)
      const rowById = new Map(verifiedRows.map(row => [row.transaction_id, row]))
      const credits = txns.map(txn => {
        const row = rowById.get(txn.id)
        return row ? {
          ...txn,
          outstanding_balance: Number(row.outstanding_balance),
          payment_max: Number(row.payment_max),
          payment_enabled: Boolean(row.payment_enabled),
          customer_balance: Number(row.customer_balance),
        } : null
      }).filter(Boolean) as CreditSale[]
      const confirmedCompanyId = await getCompanyId()
      if (!requestGuard.isCurrent(requestId) || !pageAccess.ready || !pageAccess.allowed) return
      if (confirmedCompanyId !== cid || confirmedCompanyId !== loadedCompanyId) {
        await fetchAll()
        return
      }
      setCreditSales(previous => [...previous, ...credits])
      setReviewRows(previous => [...previous, ...rows.filter(row => row.status !== 'verified')])
      setCustomerReconciliation(((reconciliation as any)?.customer_reconciliation || []) as ARCustomerReconciliation[])
      setReconciliationSummary((reconciliation as any)?.summary || reconciliationSummary)
      setLoadedRows(previous => previous + rows.length)
      setHasMoreRows(Boolean((reconciliation as any)?.has_more))
    } catch (error) {
      if (!requestGuard.isCurrent(requestId)) return
      console.error('[AR] load more failed:', error)
      setLoadError('နောက်ထပ် AR စာရင်းများ ရယူ၍မရပါ။ ပြန်ကြိုးစားပါ။')
    } finally {
      if (requestGuard.isCurrent(requestId)) setLoadingMore(false)
    }
  }

  useEffect(() => {
    if (!pageAccess.ready || !pageAccess.allowed) {
      requestGuard.invalidate()
      setLoadingMore(false)
      setCreditSales([]); setReviewRows([]); setCustomerReconciliation([]); setBankAccounts([]); setPayments([]); setAllCustomers([]); setLoadedCompanyId(null); setLoading(false)
      return
    }
    void fetchAll()
    try {
      const raw = sessionStorage.getItem('erp2:ar:batch-pending')
      if (raw) {
        const pending = JSON.parse(raw)
        if (pending?.version === 1 && pending?.key && Array.isArray(pending.payments)) {
          setBatchPlan(pending)
          setSelectedSales(Array.isArray(pending.selectedSales) ? pending.selectedSales : [])
          setBatchPayMethod(pending.method || 'cash')
          setBatchCash(pending.cash || '')
          setBatchBankId(pending.bankAccountId || '')
          setShowBatchModal(true)
          setMsg('ယခင် Batch Payment မပြီးဆုံးသေးပါ။ မူလ Plan အတိုင်း Retry လုပ်ပါ')
        }
      }
    } catch {}
  }, [pageAccess.ready, pageAccess.allowed])

  // Group credit sales by customer
  const customerMap = new Map<string, { name: string; sales: CreditSale[]; totalDebt: number }>()
  creditSales.forEach(s => {
    const custId = s.customer_id || 'unknown'
    const custName = (s.customer as any)?.contact_name || 'Unknown'
    const debt = Number(s.outstanding_balance || 0)
    if (!customerMap.has(custId)) customerMap.set(custId, { name: custName, sales: [], totalDebt: 0 })
    const entry = customerMap.get(custId)!
    entry.sales.push(s)
    entry.totalDebt += debt
  })
  const customerList = Array.from(customerMap.entries()).map(([id, v]) => ({ id, ...v }))
  const totalAR = Number(reconciliationSummary.verified_receivable || 0)

  const selectedCustomerData = filterCustomer ? customerMap.get(filterCustomer) : null
  const filteredPayments = filterCustomer
    ? payments.filter(p => p.contact_id === filterCustomer)
    : payments
  const visibleReviewRows = reviewRows.filter(row => !filterCustomer || row.customer_id === filterCustomer)
  const visibleCustomerReconciliation = customerReconciliation.filter(row => !filterCustomer || row.customer_id === filterCustomer)

  // Open receive payment modal
  const openReceive = (txn: CreditSale) => {
    const maxAmt = Number(txn.payment_max || 0)
    setAmount(String(maxAmt))
    setReceiveModal({ open: true, txn })
    setRequestKey(null)
    setMsg('')
  }

  // Handle receive payment
  const handleReceive = async () => {
    if (!receiveModal.txn) return
    if (!amount || !Number.isFinite(Number(amount)) || Number(amount) <= 0) { setMsg(t.ar_err_amount); return }
    const payAmt = Number(amount)
    const maxAmt = Number(receiveModal.txn.payment_max || 0)
    if (!Number.isFinite(maxAmt) || maxAmt <= 0 || payAmt > maxAmt) {
      setMsg(t.ar_error_payment_limit)
      return
    }
    const actualAmt = payAmt
    setSaving(true); setMsg('')

    const storageKey = 'erp2:ar:pending:' + receiveModal.txn.id
    const requestPayload = {
      p_contact_id: receiveModal.txn.customer_id,
      p_amount: actualAmt,
      p_payment_method: payMethod,
      p_transaction_id: receiveModal.txn.id,
      p_bank_account_id: payMethod === 'bank' ? (bankAccountId || null) : null,
      p_payment_date: payDate,
      p_notes: notes || null,
    }
    let idempotencyKey: string
    try {
      idempotencyKey = await getPendingRequestKey(storageKey, requestPayload)
    } catch (error) {
      setMsg(error instanceof Error ? error.message : 'Secure request key unavailable')
      setSaving(false); return
    }
    setRequestKey(idempotencyKey)
    markPendingRequestAttempted(storageKey, idempotencyKey)
    try {
      const { error } = await supabase.rpc('rpc_record_ar_payment_v2', {
        p_idempotency_key: idempotencyKey,
        ...requestPayload,
      })
      if (error) throw error
      setMsg('✓')
      clearPendingRequest(storageKey, idempotencyKey)
      await fetchAll()
      setReceiveModal({ open: false, txn: null })
      setAmount('')
      setNotes('')
      setBankAccountId('')
      setRequestKey(null)
    } catch (error) {
      console.error('[AR] payment receive failed:', error)
      setMsg('ငွေလက်ခံမှု အတည်မပြုနိုင်ပါ။ ထပ်မံမလုပ်ဆောင်မီ မှတ်တမ်းကို ပြန်စစ်ပါ။')
    } finally {
      setSaving(false)
    }
  }

  // Handle manual AR add (ကြွေးထည့်)
  const handleAddManualAR = async () => {
    if (!manualAR.customerId) { setMsg('Customer ရွေးပါ'); return }
    if (!manualAR.amount || !Number.isFinite(Number(manualAR.amount)) || Number(manualAR.amount) <= 0) { setMsg(t.ar_err_amount); return }
    setSaving(true); setMsg('')
    const amt = Number(manualAR.amount)

    const storageKey = 'erp2:ar:manual:pending'
    const requestPayload = {
      p_customer_id: manualAR.customerId,
      p_amount: amt,
      p_transaction_date: manualAR.date,
      p_notes: manualAR.description || null,
    }
    let idempotencyKey: string
    try {
      idempotencyKey = await getPendingRequestKey(storageKey, requestPayload)
    } catch (error) {
      setMsg(error instanceof Error ? error.message : 'Secure request key unavailable')
      setSaving(false); return
    }
    setManualARRequestKey(idempotencyKey)
    markPendingRequestAttempted(storageKey, idempotencyKey)
    try {
      const { error } = await supabase.rpc('rpc_create_manual_ar', {
        p_idempotency_key: idempotencyKey,
        ...requestPayload,
      })
      if (error) throw error
      setMsg('✓')
      await fetchAll()
      setAddModal(false)
      clearPendingRequest(storageKey, idempotencyKey)
      setManualARRequestKey(null)
      setManualAR({ customerId: '', amount: '', description: '', date: getLocalDateInput() })
    } catch (error) {
      console.error('[AR] manual receivable create failed:', error)
      setMsg('ရရန်ရှိငွေ အသစ်ထည့်သွင်းမှု အတည်မပြုနိုင်ပါ။ ထပ်မံမလုပ်ဆောင်မီ စာရင်းကို ပြန်စစ်ပါ။')
    } finally {
      setSaving(false)
    }
  }


  if (!pageAccess.ready) return <AppLayout><div role="status" className="p-6 text-sm text-ink-muted">လုပ်ပိုင်ခွင့် စစ်ဆေးနေပါသည်…</div></AppLayout>
  if (!pageAccess.allowed) return <AppLayout><div role="alert" className="p-6 text-sm text-danger">ဤစာမျက်နှာကို ကြည့်ရှုရန် သက်ဆိုင်ရာ Permission မရှိပါ။</div></AppLayout>

  return (
    <AppLayout>
      <div className={`erp-record-page erp-record-page--warning px-3 py-4 md:p-6 max-w-6xl mx-auto ${selectedSales.length > 0 ? 'pb-32 md:pb-28' : ''}`}>
        <div className="erp-record-header">
          <div className="erp-record-heading">
            <span className="erp-record-heading-icon" aria-hidden="true"><Inbox className="w-5 h-5" /></span>
            <div className="min-w-0">
              <h1 className="text-xl md:text-2xl font-bold text-ink">{t.ar}</h1>
              <p className="erp-record-subtitle">{t.ar_verified_invoice_balance}</p>
            </div>
          </div>
          <div className="erp-record-header-actions">
            {(filterCustomer || view !== 'main') && (
              <button type="button" onClick={() => { setFilterCustomer(''); setView('main') }} className="erp-record-action">
                <ArrowLeft className="w-4 h-4" aria-hidden="true" />{t.ar_show_all}
              </button>
            )}
            <button type="button" onClick={() => {
              setManualARRequestKey(null)
              setAddModal(true); setMsg('')
            }} className="erp-record-action erp-record-action--primary">
              <Plus className="w-4 h-4" aria-hidden="true" />{t.ar_add_debt_btn}
            </button>
          </div>
        </div>

        {loadError && <div role="alert" className="erp-record-alert">{loadError}</div>}

        {!filterCustomer && view === 'main' && (<>
        <section className="erp-record-hero" aria-label={t.ar_total}>
          <div className="min-w-0">
            <p className="erp-record-hero-label"><Inbox className="w-4 h-4" aria-hidden="true" />{t.ar_total}</p>
            <p className="erp-record-hero-value">K {totalAR.toLocaleString()}</p>
            <div className="erp-record-hero-meta">
              <span className="erp-record-pill erp-record-pill--tone"><Users className="w-3.5 h-3.5" aria-hidden="true" />{customerList.length} {t.ar_customer_list}</span>
              <span className="erp-record-pill"><ShieldCheck className="w-3.5 h-3.5" aria-hidden="true" />{t.ar_verified_invoice_balance}</span>
            </div>
          </div>
          <span className="erp-record-hero-icon" aria-hidden="true"><WalletCards className="w-7 h-7" /></span>
        </section>

        <div className="erp-record-summary-grid erp-record-summary-grid--5">
          <div className="erp-record-summary-card">
            <p className="erp-record-summary-label">{t.ar_verified_invoice_balance}</p>
            <p className="erp-record-summary-value text-warning">K {Number(reconciliationSummary.verified_receivable || 0).toLocaleString()}</p>
          </div>
          <div className="erp-record-summary-card">
            <p className="erp-record-summary-label">{t.ar_review_balance}</p>
            <p className="erp-record-summary-value text-danger">K {Number(reconciliationSummary.review_receivable || 0).toLocaleString()}</p>
          </div>
          <div className="erp-record-summary-card">
            <p className="erp-record-summary-label">{t.ar_customer_balance_control}</p>
            <p className="erp-record-summary-value">K {Number(reconciliationSummary.customer_balance_total || 0).toLocaleString()}</p>
          </div>
          <div className="erp-record-summary-card">
            <p className="erp-record-summary-label">{t.ar_unallocated_payment}</p>
            <p className="erp-record-summary-value">K {Number(reconciliationSummary.unallocated_customer_payments || 0).toLocaleString()}</p>
          </div>
          <div className="erp-record-summary-card col-span-2 md:col-span-1">
            <p className="erp-record-summary-label">{t.ar_balance_variance}</p>
            <p className="erp-record-summary-value text-danger">K {Number(reconciliationSummary.customer_balance_variance_total || 0).toLocaleString()}</p>
          </div>
        </div>
        </>)}

        {!filterCustomer && view === 'main' && (reviewRows.length > 0 || customerReconciliation.length > 0) && (
          <div className="erp-record-attention">
            {reviewRows.length > 0 && (
              <button type="button" className="erp-record-attention-btn erp-record-attention-btn--danger" onClick={() => setView('review')}>
                <span className="erp-record-attention-icon" aria-hidden="true"><TriangleAlert className="w-5 h-5" /></span>
                <span className="erp-record-attention-text">{t.ar_review_list_title}</span>
                <span className="erp-record-attention-badge">{reviewRows.length}</span>
                <ChevronRight className="erp-record-attention-chevron w-5 h-5" aria-hidden="true" />
              </button>
            )}
            {customerReconciliation.length > 0 && (
              <button type="button" className="erp-record-attention-btn erp-record-attention-btn--warning" onClick={() => setView('variance')}>
                <span className="erp-record-attention-icon" aria-hidden="true"><ShieldCheck className="w-5 h-5" /></span>
                <span className="erp-record-attention-text">{t.ar_balance_mismatch_title}</span>
                <span className="erp-record-attention-badge">{customerReconciliation.length}</span>
                <ChevronRight className="erp-record-attention-chevron w-5 h-5" aria-hidden="true" />
              </button>
            )}
          </div>
        )}

        {!filterCustomer && view !== 'main' && (
          <div className="erp-record-subview-bar">
            <button type="button" onClick={() => setView('main')} className="erp-record-action">
              <ArrowLeft className="w-4 h-4" aria-hidden="true" />{t.ar_customer_list}
            </button>
          </div>
        )}

        {((!filterCustomer && view === 'variance' && customerReconciliation.length > 0) || (filterCustomer && visibleCustomerReconciliation.length > 0)) && (
          <section className="erp-record-section erp-record-section--warning" aria-label={t.ar_balance_mismatch_title}>
            <div className="erp-record-section-header erp-record-section-header--warning">
              <div className="min-w-0">
                <h2 className="erp-record-section-title">{t.ar_balance_mismatch_title}</h2>
                {!filterCustomer && <p className="erp-record-section-desc">{t.ar_balance_mismatch_desc}</p>}
              </div>
              <span className="erp-record-count">{visibleCustomerReconciliation.length}</span>
            </div>
            <div className="erp-record-cards">
              {visibleCustomerReconciliation.map(row => (
                <article key={row.customer_id} className="erp-record-card">
                  <div className="erp-record-card-head">
                    <div className="flex items-center gap-3 min-w-0">
                      <span className="erp-record-avatar" aria-hidden="true">{row.customer_name.charAt(0)}</span>
                      <div className="min-w-0">
                        <p className="erp-record-name">{row.customer_name}</p>
                        <p className="erp-record-meta">{Number(row.balance_variance) > 0 ? t.ar_balance_customer_higher : t.ar_balance_ledger_higher}</p>
                      </div>
                    </div>
                    <div className="erp-record-amount">
                      <p className="erp-record-amount-value !text-[var(--color-danger)]">K {Number(row.balance_variance).toLocaleString()}</p>
                      <p className="erp-record-amount-label">{t.ar_variance}</p>
                    </div>
                  </div>
                  <div className="erp-record-metrics erp-record-metrics--4">
                    <div className="erp-record-metric"><p className="erp-record-metric-label">{t.ar_customer_balance}</p><p className="erp-record-metric-value">K {Number(row.current_balance).toLocaleString()}</p></div>
                    <div className="erp-record-metric"><p className="erp-record-metric-label">{t.ar_verified_ar}</p><p className="erp-record-metric-value erp-record-metric-value--warning">K {Number(row.verified_invoice_balance).toLocaleString()}</p></div>
                    <div className="erp-record-metric"><p className="erp-record-metric-label">{t.ar_review_ar}</p><p className="erp-record-metric-value erp-record-metric-value--danger">K {Number(row.review_invoice_balance).toLocaleString()}</p></div>
                    <div className="erp-record-metric"><p className="erp-record-metric-label">{t.ar_unallocated_payment}</p><p className="erp-record-metric-value">K {Number(row.unallocated_payment_total).toLocaleString()}</p></div>
                  </div>
                </article>
              ))}
            </div>
          </section>
        )}

        {((!filterCustomer && view === 'review' && reviewRows.length > 0) || (filterCustomer && visibleReviewRows.length > 0)) && (
          <section className="erp-record-section erp-record-section--danger" aria-label={t.ar_review_list_title}>
            <div className="erp-record-section-header erp-record-section-header--danger">
              <div className="min-w-0">
                <h2 className="erp-record-section-title">{t.ar_review_list_title}</h2>
                {!filterCustomer && <p className="erp-record-section-desc">{t.ar_review_list_desc}</p>}
              </div>
              <span className="erp-record-count">{visibleReviewRows.length}</span>
            </div>
            <div className="erp-record-cards">
              {visibleReviewRows.map(row => (
                <article key={row.transaction_id} className="erp-record-card">
                  <div className="erp-record-card-head">
                    <div className="min-w-0">
                      <p className="erp-record-name">{row.customer_name || t.ar_unknown_customer}</p>
                      <p className="erp-record-meta">{row.trans_no}</p>
                      <span className="erp-record-pill erp-record-pill--danger mt-2"><TriangleAlert className="w-3.5 h-3.5" aria-hidden="true" />{getARReviewLabel(row.status, t)}</span>
                      <Link href={`/finance/ar/${row.transaction_id}`} className="erp-record-action erp-record-action--tone mt-2 inline-flex">{t.ar_source_detail.source_detail} <ChevronRight className="w-4 h-4" aria-hidden="true" /></Link>
                    </div>
                    <div className="erp-record-amount">
                      <p className="erp-record-amount-value !text-[var(--color-danger)]">K {Number(row.review_balance || 0).toLocaleString()}</p>
                      <p className="erp-record-amount-label">{t.ar_review_balance}</p>
                    </div>
                  </div>
                  <div className="erp-record-metrics erp-record-metrics--4">
                    <div className="erp-record-metric"><p className="erp-record-metric-label">{t.ar_expected_source}</p><p className="erp-record-metric-value">K {Number(row.expected_source_balance || 0).toLocaleString()}</p></div>
                    <div className="erp-record-metric"><p className="erp-record-metric-label">{t.ar_ledger_source}</p><p className="erp-record-metric-value">K {Number(row.source_ledger_balance || 0).toLocaleString()}</p></div>
                    {Number(row.unallocated_payment_total || 0) > 0 && (
                      <div className="erp-record-metric"><p className="erp-record-metric-label">{t.ar_unallocated_payment}</p><p className="erp-record-metric-value erp-record-metric-value--warning">K {Number(row.unallocated_payment_total).toLocaleString()}</p></div>
                    )}
                    {Number(row.credit_return_total || 0) > 0 && (
                      <div className="erp-record-metric"><p className="erp-record-metric-label">{t.ar_credit_returns}</p><p className="erp-record-metric-value">K {Number(row.credit_return_total).toLocaleString()}</p></div>
                    )}
                  </div>
                </article>
              ))}
            </div>
          </section>
        )}

        {!filterCustomer ? (
          view === 'main' && (
          <section className="erp-record-section" aria-label={t.ar_customer_list}>
            <div className="erp-record-section-header">
              <div className="min-w-0">
                <h2 className="erp-record-section-title">{t.ar_customer_list}</h2>
                <p className="erp-record-section-desc">{t.ar_col_times} · {t.ar_col_debt}</p>
              </div>
              <span className="erp-record-count">{customerList.length}</span>
            </div>
            <div className="erp-record-list md:hidden">
              {loading ? (
                <div className="erp-record-empty" aria-busy="true"><span className="erp-record-empty-icon"><ReceiptText className="w-5 h-5" /></span>{t.loading}</div>
              ) : customerList.length === 0 ? (
                <div className="erp-record-empty"><span className="erp-record-empty-icon"><CircleCheck className="w-5 h-5" /></span>{t.ar_no_debt}</div>
              ) : customerList.map(c => (
                <button key={c.id} type="button" data-pressable className="erp-record-row" onClick={() => setFilterCustomer(c.id)}>
                  <span className="erp-record-avatar" aria-hidden="true">{c.name.charAt(0)}</span>
                  <span className="erp-record-main">
                    <span className="erp-record-name block">{c.name}</span>
                    <span className="erp-record-meta block">{c.sales.length} {t.ar_times}</span>
                  </span>
                  <span className="erp-record-amount">
                    <span className="erp-record-amount-value block">K {c.totalDebt.toLocaleString()}</span>
                    <span className="erp-record-amount-label block">{t.ar_col_debt}</span>
                  </span>
                  <ChevronRight className="erp-record-chevron w-5 h-5" aria-hidden="true" />
                </button>
              ))}
            </div>
            <div className="erp-record-table-wrap hidden md:block">
              <table className="erp-record-table">
                <thead>
                  <tr>
                    <th>{t.col_name}</th>
                    <th className="is-center">{t.ar_col_times}</th>
                    <th className="is-numeric">{t.ar_col_debt}</th>
                    <th className="is-center">{t.col_action}</th>
                  </tr>
                </thead>
                <tbody>
                  {loading ? (
                    <tr><td colSpan={4}><div className="erp-record-empty" aria-busy="true">{t.loading}</div></td></tr>
                  ) : customerList.length === 0 ? (
                    <tr><td colSpan={4}><div className="erp-record-empty"><span className="erp-record-empty-icon"><CircleCheck className="w-5 h-5" /></span>{t.ar_no_debt}</div></td></tr>
                  ) : customerList.map(c => (
                    <tr key={c.id} data-pressable className="cursor-pointer" onClick={() => setFilterCustomer(c.id)}>
                      <td>
                        <div className="flex items-center gap-3 min-w-0">
                          <span className="erp-record-avatar" aria-hidden="true">{c.name.charAt(0)}</span>
                          <span className="erp-record-name">{c.name}</span>
                        </div>
                      </td>
                      <td className="is-center text-ink-muted">{c.sales.length} {t.ar_times}</td>
                      <td className="is-numeric font-bold text-warning">K {c.totalDebt.toLocaleString()}</td>
                      <td className="is-center">
                        <button type="button" className="erp-record-action erp-record-action--tone" onClick={(e) => {e.stopPropagation();setFilterCustomer(c.id)}}>
                          {t.ar_view_btn.replace(' →','')}<ChevronRight className="w-4 h-4" aria-hidden="true" />
                        </button>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </section>
          )
        ) : (
          <div>
            <section className="erp-record-section" aria-label={selectedCustomerData?.name || t.ar_unknown_customer}>
              <div className="erp-record-section-header erp-record-section-header--warning">
                <div className="flex items-center gap-3 min-w-0">
                  <span className="erp-record-avatar" aria-hidden="true">{(selectedCustomerData?.name || t.ar_unknown_customer).charAt(0)}</span>
                  <div className="min-w-0">
                    <h2 className="erp-record-section-title">{selectedCustomerData?.name || t.ar_unknown_customer}</h2>
                    <p className="erp-record-section-desc">{selectedCustomerData?.sales.length || 0} {t.ar_times}</p>
                  </div>
                </div>
                <div className="erp-record-amount">
                  <p className="erp-record-amount-value">K {selectedCustomerData?.totalDebt.toLocaleString()}</p>
                  <p className="erp-record-amount-label">{t.ar_col_debt}</p>
                </div>
              </div>

              <div className="erp-record-cards md:hidden">
                {selectedCustomerData?.sales.map(s => {
                  const debt = Number(s.outstanding_balance || 0)
                  const selected = selectedSales.includes(s.id)
                  return (
                    <article key={s.id} data-pressable
                      className={`erp-record-card ${selected ? 'is-selected' : ''}`}
                      onClick={() => debt > 0 && s.payment_enabled && !batchPlan && toggleSale(s.id)}>
                      <div className="erp-record-card-head">
                        <div className="flex items-start gap-3 min-w-0">
                          {debt > 0 && s.payment_enabled && (
                            <span className="flex min-h-11 min-w-11 items-center justify-center -ml-2 -mt-2" onClick={e => e.stopPropagation()}>
                              <input type="checkbox" className="erp-record-checkbox" checked={selected} onChange={() => toggleSale(s.id)} disabled={!!batchPlan} aria-label={t.ar_selected} />
                            </span>
                          )}
                          <div>
                            <p className="erp-record-name">{new Date(s.created_at).toLocaleDateString()}</p>
                            <p className="erp-record-date">{new Date(s.created_at).toLocaleTimeString('en-US',{hour:'2-digit',minute:'2-digit'})}</p>
                          </div>
                        </div>
                        <div className="erp-record-amount">
                          <p className="erp-record-amount-value">K {debt.toLocaleString()}</p>
                          <p className="erp-record-amount-label">{t.ar_col_debt}</p>
                        </div>
                      </div>
                      {(s.items || []).length > 0 && (
                        <div className="erp-record-items">
                          {(s.items || []).map((item,i) => (
                            <div key={i} className="erp-record-item">
                              <span className="erp-record-item-name">{(item.product as any)?.name || '-'}</span>
                              <span className="erp-record-item-meta">{item.quantity} {(item.product as any)?.unit || 'ခု'} @ K {Number(item.unit_price).toLocaleString()}</span>
                            </div>
                          ))}
                        </div>
                      )}
                      <div className="erp-record-metrics">
                        <div className="erp-record-metric"><p className="erp-record-metric-label">{t.col_total}</p><p className="erp-record-metric-value">K {Number(s.total_amount).toLocaleString()}</p></div>
                        <div className="erp-record-metric"><p className="erp-record-metric-label">{t.ar_paid}</p><p className="erp-record-metric-value erp-record-metric-value--success">K {Number(s.amount_received).toLocaleString()}</p></div>
                        <div className="erp-record-metric"><p className="erp-record-metric-label">{t.ar_col_debt}</p><p className="erp-record-metric-value erp-record-metric-value--warning">K {debt.toLocaleString()}</p></div>
                      </div>
                      {debt > 0 && (
                        <div className="erp-record-card-actions">
                          <Link href={`/finance/ar/${s.id}`} onClick={e => e.stopPropagation()} className="erp-record-action erp-record-action--tone">{t.ar_source_detail.source_detail} <ChevronRight className="w-4 h-4" aria-hidden="true" /></Link>
                          {s.payment_enabled && (
                            <button type="button" onClick={(e) => { e.stopPropagation(); openReceive(s); }} className="erp-record-action erp-record-action--success">
                              <Banknote className="w-4 h-4" aria-hidden="true" />{t.ar_receive_btn}
                            </button>
                          )}
                        </div>
                      )}
                    </article>
                  )
                })}
              </div>

              <div className="erp-record-table-wrap hidden md:block">
                <table className="erp-record-table min-w-[820px]">
                  <thead>
                    <tr>
                      <th className="is-center w-12">
                        <input type="checkbox" className="erp-record-checkbox"
                          checked={selectedSales.length === (selectedCustomerData?.sales.filter(s=>s.payment_enabled).length||0) && selectedSales.length > 0}
                          onChange={e => {
                            if (e.target.checked) setSelectedSales(selectedCustomerData?.sales.filter(s=>s.payment_enabled).map(s=>s.id)||[])
                            else setSelectedSales([])
                          }} aria-label={t.ar_selected} />
                      </th>
                      <th>{t.col_date}</th>
                      <th>{t.ar_items}</th>
                      <th className="is-numeric">{t.col_total}</th>
                      <th className="is-numeric">{t.ar_paid}</th>
                      <th className="is-numeric">{t.ar_col_debt}</th>
                      <th className="is-center">{t.col_action}</th>
                    </tr>
                  </thead>
                  <tbody>
                    {selectedCustomerData?.sales.map(s => {
                      const debt = Number(s.outstanding_balance || 0)
                      return (
                        <tr key={s.id} data-pressable
                          className={`cursor-pointer ${selectedSales.includes(s.id) ? 'is-selected' : ''}`}
                          onClick={() => debt > 0 && s.payment_enabled && !batchPlan && toggleSale(s.id)}>
                          <td className="is-center" onClick={e => e.stopPropagation()}>
                            {debt > 0 && s.payment_enabled && <input type="checkbox" className="erp-record-checkbox" checked={selectedSales.includes(s.id)} onChange={() => toggleSale(s.id)} disabled={!!batchPlan} aria-label={t.ar_selected} />}
                          </td>
                          <td className="whitespace-nowrap">
                            <span className="font-semibold text-ink">{new Date(s.created_at).toLocaleDateString()}</span>
                            <span className="block text-xs text-ink-muted">{new Date(s.created_at).toLocaleTimeString('en-US',{hour:'2-digit',minute:'2-digit'})}</span>
                          </td>
                          <td>
                            <div className="erp-record-items !mt-0 min-w-[240px]">
                              {(s.items||[]).map((item,i) => (
                                <div key={i} className="erp-record-item">
                                  <span className="erp-record-item-name">{(item.product as any)?.name||'-'}</span>
                                  <span className="erp-record-item-meta">{item.quantity} {(item.product as any)?.unit||'ခု'} @ K {Number(item.unit_price).toLocaleString()}</span>
                                </div>
                              ))}
                            </div>
                          </td>
                          <td className="is-numeric font-bold">K {Number(s.total_amount).toLocaleString()}</td>
                          <td className="is-numeric text-success">K {Number(s.amount_received).toLocaleString()}</td>
                          <td className="is-numeric font-bold text-warning">K {debt.toLocaleString()}</td>
                          <td className="is-center">
                            <Link href={`/finance/ar/${s.id}`} onClick={e => e.stopPropagation()} className="erp-record-action erp-record-action--tone mb-1">{t.ar_source_detail.source_detail}</Link>
                            {debt > 0 && s.payment_enabled && (
                              <button type="button" onClick={(e) => { e.stopPropagation(); openReceive(s); }} className="erp-record-action erp-record-action--success">
                                <Banknote className="w-4 h-4" aria-hidden="true" />{t.ar_receive_btn}
                              </button>
                            )}
                          </td>
                        </tr>
                      )
                    })}
                  </tbody>
                </table>
              </div>
            </section>

            <section className="erp-record-section" aria-label={t.ar_history}>
              <div className="erp-record-section-header">
                <div className="min-w-0">
                  <h2 className="erp-record-section-title">{t.ar_history}</h2>
                  <p className="erp-record-section-desc">{t.ar_col_payment} · {t.col_amount}</p>
                </div>
                <span className="erp-record-count">{filteredPayments.length}</span>
              </div>
              <div className="erp-record-list md:hidden">
                {filteredPayments.length === 0 ? (
                  <div className="erp-record-empty"><span className="erp-record-empty-icon"><History className="w-5 h-5" /></span>{t.no_data}</div>
                ) : filteredPayments.map(p => (
                  <article key={p.id} className="erp-record-row">
                    <span className="erp-record-avatar" aria-hidden="true">{p.payment_method==='cash' ? <Banknote className="w-5 h-5" /> : <Landmark className="w-5 h-5" />}</span>
                    <span className="erp-record-main">
                      <span className="erp-record-name block">{p.payment_method==='cash' ? t.ar_cash : (p.bank_account as any)?.account_name || p.payment_method}</span>
                      <span className="erp-record-meta block">{p.payment_date}{p.notes ? ` · ${p.notes}` : ''}</span>
                    </span>
                    <span className="erp-record-amount"><span className="erp-record-amount-value block !text-[var(--color-success)]">K {Number(p.amount).toLocaleString()}</span></span>
                    {p.transaction_id && <Link href={`/finance/ar/${p.transaction_id}`} className="erp-record-action erp-record-action--tone">{t.ar_source_detail.source_detail}</Link>}
                  </article>
                ))}
              </div>
              <div className="erp-record-table-wrap hidden md:block">
                <table className="erp-record-table min-w-[680px]">
                  <thead>
                    <tr>
                      <th>{t.col_date}</th>
                      <th>{t.ar_col_payment}</th>
                      <th>{t.ar_notes}</th>
                      <th className="is-numeric">{t.col_amount}</th>
                      <th className="is-center">{t.ar_source_detail.source_detail}</th>
                    </tr>
                  </thead>
                  <tbody>
                    {filteredPayments.length === 0 ? (
                      <tr><td colSpan={5}><div className="erp-record-empty"><span className="erp-record-empty-icon"><History className="w-5 h-5" /></span>{t.no_data}</div></td></tr>
                    ) : filteredPayments.map(p => (
                      <tr key={p.id}>
                        <td className="whitespace-nowrap text-ink-muted">{p.payment_date}</td>
                        <td>
                          <span className="erp-record-pill">
                            {p.payment_method==='cash' ? <Banknote className="w-3.5 h-3.5" aria-hidden="true" /> : <Landmark className="w-3.5 h-3.5" aria-hidden="true" />}
                            {p.payment_method==='cash' ? t.ar_cash : (p.bank_account as any)?.account_name || p.payment_method}
                          </span>
                        </td>
                        <td className="text-ink-muted">{p.notes||'-'}</td>
                        <td className="is-numeric font-bold text-success">K {Number(p.amount).toLocaleString()}</td>
                        <td className="is-center">{p.transaction_id ? <Link href={`/finance/ar/${p.transaction_id}`} className="erp-record-action erp-record-action--tone">{t.ar_source_detail.source_detail}</Link> : '-'}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </section>
          </div>
        )}
        {hasMoreRows && (
          <div className="flex justify-center my-5">
            <button type="button" onClick={loadMoreRows} disabled={loadingMore} className="erp-record-action">
              {loadingMore ? t.loading : t.ar_load_more}
            </button>
          </div>
        )}
      </div>

      {/* Receive Payment Modal */}
      <ERPModal open={!!receiveModal.open && !!receiveModal.txn}>{receiveModal.open && receiveModal.txn && (
        <div className="fixed inset-0 bg-black/50 flex items-end md:items-center justify-center z-50 p-0 md:p-4">
          <div className="payment-task erp-mobile-form-sheet erp-record-page erp-record-page--warning rounded-t-2xl md:rounded-2xl p-4 md:p-6 w-full md:max-w-md shadow-xl max-h-[90vh] overflow-y-auto border border-line">
            <h2 className="text-lg font-bold mb-2">{t.ar_modal_title}</h2>
            <div className="erp-record-modal-summary text-sm">
              <p className="font-medium text-ink"><User className="inline w-4 h-4 mr-1" />{(receiveModal.txn.customer as any)?.contact_name}</p>
              <p className="text-warning">{t.ar_col_debt}: <span className="font-bold">K {Number(receiveModal.txn.outstanding_balance || 0).toLocaleString()}</span></p>
              <div className="mt-2 space-y-0.5">
                {(receiveModal.txn.items||[]).map((item,i) => (
                  <div key={i} className="text-xs text-ink-muted flex gap-1">
                    <span>{(item.product as any)?.name}</span>
                    <span className="text-ink-muted">× {item.quantity}</span>
                    <span>@ K {Number(item.unit_price).toLocaleString()}</span>
                  </div>
                ))}
              </div>
            </div>
            <div className="space-y-3">
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">{t.col_date}</label>
                <ERPDatePicker value={payDate} onChange={e => setPayDate(e.target.value)} className="pos-search min-h-[48px] w-full p-2 rounded-xl text-sm" />
              </div>
              <MoneyFlowMethodPicker
                value={payMethod}
                onChange={setPayMethod}
                title={t.ar_payment_method}
                options={[
                  { value:'cash', icon:<Banknote className="w-4 h-4" />, label:t.ar_cash },
                  { value:'bank', icon:<Landmark className="w-4 h-4" />, label:t.ar_bank },
                ]}
              />
              <MoneyFlowImpact
                direction="in"
                amount={Number(amount || 0)}
                routeLabel={payMethod === 'cash' ? t.ar_cash : t.ar_bank}
                accountLabel={payMethod === 'bank'
                  ? (bankAccounts.find(b => b.id === bankAccountId)?.account_name || t.ar_bank_account)
                  : undefined}
                helper={payMethod === 'bank'
                  ? t.money_bank_in_helper
                  : t.money_cash_in_helper}
              />
              {payMethod==='bank' && (
                <div>
                  <label className="block text-xs font-medium text-ink-secondary mb-1">{t.ar_bank_account}</label>
                  <ERPSelect value={bankAccountId} onChange={e => setBankAccountId(e.target.value)} className="pos-search min-h-[48px] w-full p-2 rounded-xl text-sm">
                    <option value="">{t.ar_select}</option>
                    {bankAccounts.map(b => <option key={b.id} value={b.id}>{(b.account_type as any)?.icon} {b.account_name}</option>)}
                  </ERPSelect>
                </div>
              )}
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">{t.ar_amount}</label>
                <input type="text" inputMode="numeric" value={amount}
                  onChange={e => { const v=toEnglishNumber(e.target.value); if(/^[0-9.]*$/.test(v)) setAmount(v) }}
                  className="pos-search min-h-[48px] w-full p-2 rounded-xl text-sm" placeholder="0" />
              </div>
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">{t.ar_notes}</label>
                <input type="text" value={notes} onChange={e => setNotes(e.target.value)} className="pos-search min-h-[48px] w-full p-2 rounded-xl text-sm" />
              </div>
            </div>
            {msg && <p className={'text-sm mt-3 '+(msg.includes('✓')?'text-success':'text-danger')}>{msg}</p>}
            <div className="flex gap-2 mt-4">
              <button onClick={() => { discardUnsubmittedRequest('erp2:ar:pending:' + (receiveModal.txn?.id || ''), requestKey); setReceiveModal({open:false,txn:null}); setRequestKey(null); setMsg('') }} disabled={saving} className="erp-record-action flex-1">{t.btn_cancel}</button>
              <button onClick={handleReceive} disabled={saving} className="erp-record-action erp-record-action--primary flex-1">
                {saving ? t.loading : t.ar_confirm_btn}
              </button>
            </div>
          </div>
        </div>
      )}</ERPModal>

      {/* Add Manual AR Modal */}
      <ERPModal open={!!addModal}>{addModal && (
        <div className="fixed inset-0 bg-black/50 flex items-end md:items-center justify-center z-50 p-0 md:p-4">
          <div className="payment-task erp-mobile-form-sheet erp-record-page erp-record-page--warning rounded-t-2xl md:rounded-2xl p-4 md:p-6 w-full md:max-w-md shadow-xl max-h-[90vh] overflow-y-auto border border-line">
            <h2 className="text-lg font-bold mb-4">{t.ar_add_debt_title}</h2>
            <div className="space-y-3">
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">{t.ar_customer_label}</label>
                <ERPSelect value={manualAR.customerId} onChange={e => setManualAR(m => ({...m, customerId: e.target.value}))}
                  className="pos-search min-h-[48px] w-full p-2 rounded-xl text-sm">
                  <option value="">{t.ar_select}</option>
                  {allCustomers.map(c => <option key={c.id} value={c.id}>{c.contact_name}</option>)}
                </ERPSelect>
              </div>
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">{t.col_date}</label>
                <ERPDatePicker value={manualAR.date} onChange={e => setManualAR(m => ({...m, date: e.target.value}))}
                  className="pos-search min-h-[48px] w-full p-2 rounded-xl text-sm" />
              </div>
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">{t.ar_description}</label>
                <input type="text" value={manualAR.description} onChange={e => setManualAR(m => ({...m, description: e.target.value}))}
                  className="pos-search min-h-[48px] w-full p-2 rounded-xl text-sm" placeholder={t.ar_description_ph} />
              </div>
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">{t.ar_amount}</label>
                <input type="text" inputMode="numeric" value={manualAR.amount}
                  onChange={e => { const v=toEnglishNumber(e.target.value); if(/^[0-9.]*$/.test(v)) setManualAR(m => ({...m, amount: v})) }}
                  className="pos-search min-h-[48px] w-full p-2 rounded-xl text-sm" placeholder="0" />
              </div>
            </div>
            {msg && <p className={'text-sm mt-3 '+(msg.includes('✓')?'text-success':'text-danger')}>{msg}</p>}
            <div className="flex gap-2 mt-4">
              <button onClick={() => { discardUnsubmittedRequest('erp2:ar:manual:pending', manualARRequestKey); setAddModal(false); setManualARRequestKey(null); setMsg('') }} disabled={saving} className="erp-record-action flex-1">{t.btn_cancel}</button>
              <button onClick={handleAddManualAR} disabled={saving} className="erp-record-action erp-record-action--primary flex-1">
                {saving ? t.loading : t.ar_add_debt_confirm}
              </button>
            </div>
          </div>
        </div>
      )}</ERPModal>

      {/* Batch Payment Floating Bar */}
      {selectedSales.length > 0 && (
        <div className="erp-record-page erp-record-page--warning erp-record-floating-bar" role="region" aria-label={t.ar_batch_payment}>
          <span className="erp-record-avatar" aria-hidden="true">{selectedSales.length}</span>
          <div className="min-w-0 flex-1">
            <p className="text-xs font-medium text-ink-muted leading-tight">{t.ar_selected}</p>
            <p className="text-base font-bold text-warning leading-tight tabular-nums">K {getSelectedTotal(selectedCustomerData).toLocaleString()}</p>
          </div>
          <button type="button" disabled={!!batchPlan} onClick={() => setSelectedSales([])}
            className="erp-record-icon-button" aria-label={t.common_cancel}>
            <X className="w-4 h-4" aria-hidden="true" />
          </button>
          <button type="button" onClick={() => setShowBatchModal(true)}
            className="erp-record-action erp-record-action--success">
            <Wallet className="w-4 h-4" aria-hidden="true" />
            <span>{t.ar_pay}</span>
          </button>
        </div>
      )}

      {/* Batch Payment Modal */}
      <ERPModal open={showBatchModal}>{showBatchModal && (
        <div className="fixed inset-0 bg-black/50 flex items-end sm:items-center justify-center z-50 sm:p-4">
          <div className="erp-mobile-form-sheet erp-record-page erp-record-page--warning bg-surface-1 rounded-t-2xl sm:rounded-2xl p-5 sm:p-6 w-full sm:max-w-sm shadow-2xl max-h-[90vh] overflow-y-auto border border-line">
            <h3 className="font-bold text-lg mb-4 text-ink">{t.ar_batch_payment}</h3>
            <div className="erp-record-modal-summary">
              <p className="text-sm text-ink-muted">{selectedSales.length} ခု • စုစုပေါင်း</p>
              <p className="text-2xl font-bold text-warning tabular-nums">K {getSelectedTotal(selectedCustomerData).toLocaleString()}</p>
            </div>
            <div className="grid grid-cols-3 gap-2 mb-4">
              {([['cash','Cash'],['bank','Bank'],['split','Split']] as [string,string][]).map(([val,label]) => (
                <button type="button" key={val} onClick={() => setBatchPayMethod(val as any)} disabled={!!batchPlan} aria-pressed={batchPayMethod===val}
                  className={`erp-record-action ${batchPayMethod===val ? 'erp-record-action--tone' : ''}`}>
                  {label}
                </button>
              ))}
            </div>
            {(batchPayMethod === 'bank' || batchPayMethod === 'split') && (
              <div className="mb-3">
                <label className="block text-xs font-medium mb-1 text-ink-muted">{t.ar_bank_account}</label>
                <ERPSelect value={batchBankId} onChange={e => setBatchBankId(e.target.value)} disabled={!!batchPlan}
                  className="pos-search min-h-[48px] w-full p-2 rounded-xl text-sm">
                  <option value="">{t.common_select}</option>
                  {bankAccounts.map(b => <option key={b.id} value={b.id}>{b.account_name}</option>)}
                </ERPSelect>
              </div>
            )}
            {batchPayMethod === 'split' && (
              <div className="mb-3">
                <label className="block text-xs font-medium mb-1 text-ink-muted">{t.ar_cash_amount}</label>
                <input type="number" value={batchCash} onChange={e => setBatchCash(e.target.value)} disabled={!!batchPlan}
                  className="pos-search min-h-[48px] w-full p-2 rounded-xl text-sm" placeholder="0" />
                {batchCash && <p className="text-xs text-ink-muted mt-1">Bank: K {Math.max(0, getSelectedTotal(selectedCustomerData) - (parseFloat(batchCash)||0)).toLocaleString()}</p>}
              </div>
            )}
            <div className="flex gap-2 mt-4">
              <button type="button" onClick={() => setShowBatchModal(false)} disabled={batchSaving}
                className="erp-record-action flex-1">{t.common_cancel}</button>
              <button type="button" onClick={handleBatchPay} disabled={batchSaving}
                className="erp-record-action erp-record-action--primary flex-1">
                {batchSaving ? 'ချေနေသည်...' : '✓ ချေမည်'}
              </button>
            </div>
          </div>
        </div>
      )}</ERPModal>
    </AppLayout>
  )
}
