'use client'
import ERPModal from '@/components/ui/ERPModal'
import ERPDatePicker from '@/components/ui/ERPDatePicker'
import ERPSelect from '@/components/ui/ERPSelect'
import { useSearchParams } from 'next/navigation'
import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase'
import { getCompanyId } from '@/lib/getCompanyId'
import { getDb } from '@/lib/db'
import AppLayout from '@/components/layout/AppLayout'
import { useI18n } from '@/lib/i18n'
import { Inbox, User, Banknote, Landmark, Wallet } from 'lucide-react'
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

const getARReviewLabel = (status: string) => ({
  unassigned_customer: 'Customer မသတ်မှတ်ထားပါ',
  missing_customer: 'Customer မှတ်တမ်းမရှိပါ',
  deleted_customer: 'ဖျက်ထားသော Customer ဖြစ်နေပါသည်',
  invalid_customer_type: 'Customer အမျိုးအစား မကိုက်ညီပါ',
  missing_source_ledger: 'မူရင်း AR Ledger မရှိပါ',
  source_ledger_mismatch: 'Sale နှင့် Ledger လက်ကျန် မကိုက်ညီပါ',
  payment_ledger_mismatch: 'AR Payment နှင့် Ledger မကိုက်ညီပါ',
  return_ledger_mismatch: 'Sales Return နှင့် Ledger မကိုက်ညီပါ',
  negative_receivable_review: 'AR လက်ကျန် အနုတ်ဖြစ်နေပါသည်',
  unallocated_customer_payment: 'Customer Payment ကို Invoice များသို့ မခွဲဝေရသေးပါ',
}[status] || status.replace(/_/g, ' '))

export default function ARPage() {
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
    setLoading(true)
    setLoadError('')
    let requestedCompanyId: string | null = null
    try {
      const cid = await getCompanyId()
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
      setLoading(false)
    }
  }

  const loadMoreRows = async () => {
    if (!hasMoreRows || loadingMore) return
    setLoadingMore(true)
    try {
      const cid = await getCompanyId()
      if (!cid) {
        // Reuse the full refresh's no-company path to clear any prior tenant snapshot.
        await fetchAll()
        return
      }
      if (cid !== loadedCompanyId) {
        await fetchAll()
        return
      }
      const { data: reconciliation, error: reconciliationError } = await supabase.rpc('rpc_ar_reconciliation_v1', {
        p_limit: 1000,
        p_offset: loadedRows,
      })
      if (reconciliationError) throw reconciliationError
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
      console.error('[AR] load more failed:', error)
      setLoadError('နောက်ထပ် AR စာရင်းများ ရယူ၍မရပါ။ ပြန်ကြိုးစားပါ။')
    } finally {
      setLoadingMore(false)
    }
  }

  useEffect(() => {
    fetchAll()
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
  }, [])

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
      setMsg('လက်ခံမည့်ငွေသည် ကျန်ရှိသော ရရန်ရှိငွေထက် မပိုရပါ')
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

  return (
    <AppLayout>
      <div className="px-3 py-4 md:p-6 max-w-5xl mx-auto">
        <div className="flex items-center justify-between gap-3 mb-4">
          <h1 className="text-xl md:text-2xl font-bold text-[var(--color-text)]">{t.ar}</h1>
          <div className="flex gap-2">
            {filterCustomer && (
              <button onClick={() => setFilterCustomer('')}
                className="text-sm text-info hover:underline px-3 py-1 bg-info-bg rounded-full border border-info-border min-h-11">
                ← {t.ar_show_all}
              </button>
            )}
            <button onClick={() => {
              setManualARRequestKey(null)
              setAddModal(true); setMsg('')
            }}
              className="px-4 py-2 bg-orange-500 text-white rounded-lg text-sm font-medium hover:bg-orange-600">
              {t.ar_add_debt_btn}
            </button>
          </div>
        </div>

        {loadError && <div role="alert" className="mb-4 rounded-xl border border-danger-border bg-danger-bg px-4 py-3 text-sm text-danger">{loadError}</div>}

        {/* Total AR */}
        <div className="rounded-xl p-4 mb-4 bg-[var(--tint-warning-gradient)] border border-warning-border shadow-[0_4px_20px_rgba(249,115,22,0.1),0_1px_4px_rgba(0,0,0,0.05)]">
          <div className="flex items-center justify-between">
            <div>
              <div className="text-sm font-medium mb-1 text-[var(--color-warning)]"><Inbox className="inline w-4 h-4 mr-1" />{t.ar_total}</div>
              <div className="text-3xl font-bold text-[var(--color-warning)]">K {totalAR.toLocaleString()}</div>
              <div className="text-xs mt-1 text-[var(--color-warning)]">{customerList.length} customers · ကြွေးကျန်</div>
            </div>
            <div className="w-14 h-14 rounded-2xl flex items-center justify-center bg-[rgba(249,115,22,0.15)]"
             >
              <Inbox className="w-7 h-7 text-warning" />
            </div>
          </div>
        </div>

        <div className="grid grid-cols-2 md:grid-cols-5 gap-3 mb-4">
          <div className="rounded-xl border border-line bg-surface-1 p-3">
            <p className="text-xs text-ink-muted">Verified Invoice AR</p>
            <p className="mt-1 font-bold text-warning">K {Number(reconciliationSummary.verified_receivable || 0).toLocaleString()}</p>
          </div>
          <div className="rounded-xl border border-line bg-surface-1 p-3">
            <p className="text-xs text-ink-muted">စိစစ်ရန် AR</p>
            <p className="mt-1 font-bold text-danger">K {Number(reconciliationSummary.review_receivable || 0).toLocaleString()}</p>
          </div>
          <div className="rounded-xl border border-line bg-surface-1 p-3">
            <p className="text-xs text-ink-muted">Customer Balance Control</p>
            <p className="mt-1 font-bold">K {Number(reconciliationSummary.customer_balance_total || 0).toLocaleString()}</p>
          </div>
          <div className="rounded-xl border border-line bg-surface-1 p-3">
            <p className="text-xs text-ink-muted">ခွဲဝေမထားသော Payment</p>
            <p className="mt-1 font-bold">K {Number(reconciliationSummary.unallocated_customer_payments || 0).toLocaleString()}</p>
          </div>
          <div className="rounded-xl border border-line bg-surface-1 p-3">
            <p className="text-xs text-ink-muted">Customer / Invoice Variance (Absolute)</p>
            <p className="mt-1 font-bold text-danger">K {Number(reconciliationSummary.customer_balance_variance_total || 0).toLocaleString()}</p>
          </div>
        </div>

        {visibleCustomerReconciliation.length > 0 && (
          <div className="rounded-xl overflow-hidden mb-6 border border-warning-border bg-surface-1">
            <div className="p-4 border-b border-warning-border bg-warning-bg">
              <h2 className="font-bold text-warning">Customer Balance နှင့် Invoice Ledger ကွာဟချက်</h2>
              <p className="mt-1 text-xs text-warning">ဤကွာဟချက်များသည် Opening Balance၊ မခွဲဝေရသေးသော Payment သို့မဟုတ် Legacy Ledger မှားယွင်းမှု ဖြစ်နိုင်သည်။ အထောက်အထားမရှိဘဲ ပြင်ဆင်စာရင်းမသွင်းပါနှင့်။</p>
            </div>
            <div className="divide-y divide-line">
              {visibleCustomerReconciliation.map(row => (
                <div key={row.customer_id} className="p-3 grid grid-cols-2 md:grid-cols-6 gap-2 text-xs">
                  <div className="col-span-2 md:col-span-1 min-w-0">
                    <p className="font-semibold text-sm">{row.customer_name}</p>
                    <p className={Number(row.balance_variance) > 0 ? 'text-warning' : 'text-danger'}>
                      {Number(row.balance_variance) > 0 ? 'Customer Balance ပိုနေ' : 'Invoice Ledger ပိုနေ'}
                    </p>
                  </div>
                  <div><p className="text-ink-muted">Customer Balance</p><p className="font-semibold">K {Number(row.current_balance).toLocaleString()}</p></div>
                  <div><p className="text-ink-muted">Verified AR</p><p className="font-semibold">K {Number(row.verified_invoice_balance).toLocaleString()}</p></div>
                  <div><p className="text-ink-muted">Review AR</p><p className="font-semibold">K {Number(row.review_invoice_balance).toLocaleString()}</p></div>
                  <div><p className="text-ink-muted">Unallocated Payment</p><p className="font-semibold">K {Number(row.unallocated_payment_total).toLocaleString()}</p></div>
                  <div><p className="text-ink-muted">Variance</p><p className="font-bold text-danger">K {Number(row.balance_variance).toLocaleString()}</p></div>
                </div>
              ))}
            </div>
          </div>
        )}

        {visibleReviewRows.length > 0 && (
          <div className="rounded-xl overflow-hidden mb-6 border border-danger-border bg-surface-1">
            <div className="p-4 border-b border-danger-border bg-danger-bg">
              <h2 className="font-bold text-danger">စိစစ်ရန်လိုအပ်သော AR စာရင်း ({visibleReviewRows.length})</h2>
              <p className="mt-1 text-xs text-danger">အောက်ပါ Invoice များကို Ledger နှင့် Customer မှတ်တမ်း မကိုက်ညီသေးသဖြင့် ငွေလက်ခံမှု ပိတ်ထားသည်။</p>
            </div>
            <div className="divide-y divide-line">
              {visibleReviewRows.map(row => (
                <div key={row.transaction_id} className="p-3 flex flex-col sm:flex-row sm:items-center sm:justify-between gap-1">
                  <div className="min-w-0">
                    <p className="font-semibold text-sm">{row.customer_name || 'Unknown Customer'} · {row.trans_no}</p>
                    <p className="text-xs text-danger">{getARReviewLabel(row.status)}</p>
                    <p className="text-xs text-ink-muted">Expected Source: K {Number(row.expected_source_balance || 0).toLocaleString()} · Ledger Source: K {Number(row.source_ledger_balance || 0).toLocaleString()}</p>
                    {Number(row.unallocated_payment_total || 0) > 0 && <p className="text-xs text-ink-muted">Unallocated Payment: K {Number(row.unallocated_payment_total).toLocaleString()}</p>}
                    {Number(row.credit_return_total || 0) > 0 && <p className="text-xs text-ink-muted">Credit Returns: K {Number(row.credit_return_total).toLocaleString()}</p>}
                  </div>
                  <p className="text-sm font-bold text-danger">K {Number(row.review_balance || 0).toLocaleString()}</p>
                </div>
              ))}
            </div>
          </div>
        )}

        {!filterCustomer ? (
          /* Customer List */
          <div className="rounded-xl overflow-hidden mb-6 bg-surface-1 border border-line shadow-md">
            <div className="p-4 border-b bg-canvas border-line">
              <h2 className="font-bold text-[var(--color-text)]">{t.ar_customer_list}</h2>
            </div>
            {/* Mobile */}
            <div className="md:hidden divide-y">
              {loading ? <p className="text-center p-8 text-ink-muted">{t.loading}</p>
              : customerList.length===0 ? <p className="text-center p-8 text-ink-muted">{t.ar_no_debt}</p>
              : customerList.map(c => (
                <div key={c.id} data-pressable className="p-4 flex items-center justify-between cursor-pointer transition-colors hover:bg-surface-2 border-b-[0.5px] border-line"

                  onClick={()=>setFilterCustomer(c.id)}>
                  <div className="flex items-center gap-3">
                    <div className="w-9 h-9 rounded-full flex items-center justify-center text-sm font-bold bg-[rgba(249,115,22,0.12)] text-warning"
                     >
                      {c.name.charAt(0)}
                    </div>
                    <div>
                      <p className="font-bold text-sm text-[var(--color-text)]">{c.name}</p>
                      <p className="text-xs text-ink-muted">{c.sales.length} {t.ar_times}</p>
                    </div>
                  </div>
                  <div className="text-right">
                    <p className="font-bold text-warning">K {c.totalDebt.toLocaleString()}</p>
                    <p className="text-xs text-info mt-0.5">{t.ar_view_btn} →</p>
                  </div>
                </div>
              ))}
            </div>
            {/* Desktop */}
            <table className="hidden md:table w-full text-sm">
              <thead className="bg-canvas border-b border-line">
                <tr>
                  <th className="text-left p-3 font-semibold text-ink-muted uppercase tracking-wide text-xs">{t.col_name}</th>
                  <th className="text-center p-3 font-semibold text-ink-muted uppercase tracking-wide text-xs">{t.ar_col_times}</th>
                  <th className="text-right p-3 font-semibold text-ink-muted uppercase tracking-wide text-xs">{t.ar_col_debt}</th>
                  <th className="text-center p-3 font-semibold text-ink-muted uppercase tracking-wide text-xs">{t.col_action}</th>
                </tr>
              </thead>
              <tbody>
                {loading ? (
                  <tr><td colSpan={4} className="text-center p-8 text-ink-muted">{t.loading}</td></tr>
                ) : customerList.length === 0 ? (
                  <tr><td colSpan={4} className="text-center p-8 text-ink-muted">{t.ar_no_debt}</td></tr>
                ) : customerList.map(c => (
                  <tr key={c.id} data-pressable className="border-b hover:bg-surface-2 cursor-pointer" onClick={() => setFilterCustomer(c.id)}>
                    <td className="p-3 font-medium text-info">{c.name}</td>
                    <td className="p-3 text-center text-ink-muted">{c.sales.length} {t.ar_times}</td>
                    <td className="p-3 text-right font-bold text-warning">K {c.totalDebt.toLocaleString()}</td>
                    <td className="p-3 text-center">
                      <span className="px-3 py-1 bg-info-bg text-info rounded text-xs">{t.ar_view_btn}</span>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        ) : (
          /* Customer Detail */
          <div>
            <div className="rounded-xl overflow-hidden mb-6 bg-surface-1 border border-line shadow-md">
              <div className="p-4 border-b bg-[image:var(--tint-warning-gradient)] border-warning-border">
                <h2 className="font-bold text-lg text-[var(--color-text)]">{selectedCustomerData?.name || 'Unknown Customer'}</h2>
                <p className="text-sm text-[var(--color-warning)]">{t.ar_col_debt}: <span className="font-bold">K {selectedCustomerData?.totalDebt.toLocaleString()}</span></p>
              </div>
              <div className="overflow-x-auto"><table className="w-full text-sm min-w-[600px]">
                <thead className="bg-surface-2 border-b">
                  <tr>
                    <th className="p-3 w-8">
                      <input type="checkbox" className="w-4 h-4"
                        checked={selectedSales.length === (selectedCustomerData?.sales.filter(s=>s.payment_enabled).length||0) && selectedSales.length > 0}
                        onChange={e => {
                          if (e.target.checked) setSelectedSales(selectedCustomerData?.sales.filter(s=>s.payment_enabled).map(s=>s.id)||[])
                          else setSelectedSales([])
                        }}/>
                    </th>
                    <th className="text-left p-3 font-semibold text-ink-muted">{t.col_date}</th>
                    <th className="text-left p-3 font-semibold text-ink-muted">{t.ar_items}</th>
                    <th className="text-right p-3 font-semibold text-ink-muted">{t.col_total}</th>
                    <th className="text-right p-3 font-semibold text-ink-muted">{t.ar_paid}</th>
                    <th className="text-right p-3 font-semibold text-ink-muted">{t.ar_col_debt}</th>
                    <th className="text-center p-3 font-semibold text-ink-muted">{t.col_action}</th>
                  </tr>
                </thead>
                <tbody>
                  {selectedCustomerData?.sales.map(s => {
                    const debt = Number(s.outstanding_balance || 0)
                    return (
                      <tr key={s.id} data-pressable
                        className={"border-b cursor-pointer transition-colors " + (selectedSales.includes(s.id) ? "bg-warning-bg" : "hover:bg-surface-2")}
                        onClick={() => debt > 0 && s.payment_enabled && !batchPlan && toggleSale(s.id)}>
                        <td className="p-3" onClick={e => e.stopPropagation()}>
                          {debt > 0 && s.payment_enabled && <input type="checkbox" className="w-4 h-4" checked={selectedSales.includes(s.id)} onChange={() => toggleSale(s.id)} disabled={!!batchPlan}/>}
                        </td>
                        <td className="p-3 text-xs text-ink-muted">
                          {new Date(s.created_at).toLocaleDateString()}<br/>
                          <span className="text-ink-muted">{new Date(s.created_at).toLocaleTimeString('en-US',{hour:'2-digit',minute:'2-digit'})}</span>
                        </td>
                        <td className="p-3">
                          <div className="space-y-1">
                            {(s.items||[]).map((item,i) => (
                              <div key={i} className="flex items-center gap-1 text-xs min-w-0">
                                <span className="font-medium text-ink truncate">{(item.product as any)?.name||'-'}</span>
                                <span className="text-ink-muted">×</span>
                                <span className="text-info font-bold">{item.quantity} {(item.product as any)?.unit||'ခု'}</span>
                                <span className="text-ink-muted">@ K {Number(item.unit_price).toLocaleString()}</span>
                              </div>
                            ))}
                          </div>
                        </td>
                        <td className="p-3 text-right font-bold">K {Number(s.total_amount).toLocaleString()}</td>
                        <td className="p-3 text-right text-success">K {Number(s.amount_received).toLocaleString()}</td>
                        <td className="p-3 text-right font-bold text-warning">K {debt.toLocaleString()}</td>
                        <td className="p-3 text-center">
                          {debt > 0 && s.payment_enabled && (
                            <button onClick={(e) => { e.stopPropagation(); openReceive(s); }}
                              className="px-3 py-1 bg-green-500 text-white rounded text-xs hover:bg-green-600 min-h-11 transition-all active:scale-95">
                              {t.ar_receive_btn}
                            </button>
                          )}
                        </td>
                      </tr>
                    )
                  })}
                </tbody>
              </table>
              </div>
            </div>

            {/* Payment History */}
            <div className="rounded-xl overflow-hidden bg-surface-1 border border-line shadow-md">
              <div className="p-4 border-b bg-canvas border-line">
                <h2 className="font-bold text-ink-secondary">{t.ar_history}</h2>
              </div>
              <div className="overflow-x-auto"><table className="w-full text-sm min-w-[600px]">
                <thead className="bg-surface-2 border-b">
                  <tr>
                    <th className="text-left p-3 font-semibold text-ink-muted">{t.col_date}</th>
                    <th className="text-left p-3 font-semibold text-ink-muted">{t.ar_col_payment}</th>
                    <th className="text-left p-3 font-semibold text-ink-muted">{t.ar_notes}</th>
                    <th className="text-right p-3 font-semibold text-ink-muted">{t.col_amount}</th>
                  </tr>
                </thead>
                <tbody>
                  {filteredPayments.length === 0 ? (
                    <tr><td colSpan={4} className="text-center p-8 text-ink-muted">{t.no_data}</td></tr>
                  ) : filteredPayments.map(p => (
                    <tr key={p.id} className="border-b hover:bg-surface-2">
                      <td className="p-3 text-xs text-ink-muted">{p.payment_date}</td>
                      <td className="p-3 text-xs">{p.payment_method==='cash' ? t.ar_cash : <><Landmark className="inline w-3.5 h-3.5 mr-1" />{(p.bank_account as any)?.account_name||p.payment_method}</>}</td>
                      <td className="p-3 text-xs text-ink-muted">{p.notes||'-'}</td>
                      <td className="p-3 text-right font-bold text-success">K {Number(p.amount).toLocaleString()}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
              </div>
            </div>
          </div>
        )}
        {hasMoreRows && (
          <div className="flex justify-center my-5">
            <button onClick={loadMoreRows} disabled={loadingMore} className="px-4 py-2 rounded-lg border border-line bg-surface-1 text-sm font-medium disabled:opacity-50">
              {loadingMore ? 'Loading…' : 'နောက်ထပ် AR စာရင်းများ ဖော်ပြရန်'}
            </button>
          </div>
        )}
      </div>

      {/* Receive Payment Modal */}
      <ERPModal open={!!receiveModal.open && !!receiveModal.txn}>{receiveModal.open && receiveModal.txn && (
        <div className="fixed inset-0 bg-black bg-opacity-50 flex items-end md:items-center justify-center z-50 p-0 md:p-4">
          <div className="payment-task erp-mobile-form-sheet rounded-t-2xl md:rounded-xl p-4 md:p-6 w-full md:max-w-md shadow-xl max-h-[90vh] overflow-y-auto">
            <h2 className="text-lg font-bold mb-2">{t.ar_modal_title}</h2>
            <div className="bg-warning-bg rounded-lg p-3 mb-4 text-sm">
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
              <button onClick={() => { discardUnsubmittedRequest('erp2:ar:pending:' + (receiveModal.txn?.id || ''), requestKey); setReceiveModal({open:false,txn:null}); setRequestKey(null); setMsg('') }} disabled={saving} className="flex-1 py-2 border border-line rounded-lg text-sm min-h-11 disabled:opacity-50">{t.btn_cancel}</button>
              <button onClick={handleReceive} disabled={saving} className="flex-1 py-2 bg-green-600 text-white rounded-lg text-sm disabled:opacity-50 min-h-11">
                {saving ? t.loading : t.ar_confirm_btn}
              </button>
            </div>
          </div>
        </div>
      )}</ERPModal>

      {/* Add Manual AR Modal */}
      <ERPModal open={!!addModal}>{addModal && (
        <div className="fixed inset-0 bg-black bg-opacity-50 flex items-end md:items-center justify-center z-50 p-0 md:p-4">
          <div className="payment-task erp-mobile-form-sheet rounded-t-2xl md:rounded-xl p-4 md:p-6 w-full md:max-w-md shadow-xl max-h-[90vh] overflow-y-auto">
            <h2 className="text-lg font-bold mb-4">{t.ar_add_debt_title}</h2>
            <div className="space-y-3">
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">Customer</label>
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
              <button onClick={() => { discardUnsubmittedRequest('erp2:ar:manual:pending', manualARRequestKey); setAddModal(false); setManualARRequestKey(null); setMsg('') }} disabled={saving} className="flex-1 py-2 border border-line rounded-lg text-sm min-h-11 disabled:opacity-50">{t.btn_cancel}</button>
              <button onClick={handleAddManualAR} disabled={saving} className="flex-1 py-2 bg-orange-500 text-white rounded-lg text-sm disabled:opacity-50 min-h-11">
                {saving ? t.loading : t.ar_add_debt_confirm}
              </button>
            </div>
          </div>
        </div>
      )}</ERPModal>

      {/* Batch Payment Floating Bar */}
      {selectedSales.length > 0 && (
        <div className="fixed bottom-6 left-1/2 md:left-[calc(50%+112px)] z-40 flex items-center gap-3 px-5 py-3 rounded-2xl"
          style={{
            transform: 'translateX(-50%)',
            backgroundColor: '#1e293b',
            boxShadow: '0 8px 32px rgba(0,0,0,0.35), 0 2px 8px rgba(0,0,0,0.2)',
            border: '1px solid rgba(255,255,255,0.1)',
            backdropFilter: 'blur(12px)',
            minWidth: '320px',
            maxWidth: '90vw',
          }}>
          {/* Left - selection info */}
          <div className="flex items-center gap-2 flex-1">
            <div className="w-8 h-8 bg-orange-500/20 rounded-full flex items-center justify-center flex-shrink-0">
              <span className="text-orange-400 font-bold text-xs">{selectedSales.length}</span>
            </div>
            <div>
              <p className="text-white text-xs font-medium leading-none mb-0.5">ရွေးထားသည်</p>
              <p className="text-orange-400 font-bold text-sm leading-none">K {getSelectedTotal(selectedCustomerData).toLocaleString()}</p>
            </div>
          </div>

          {/* Divider */}
          <div className="w-px h-8 bg-white/10"/>

          {/* Clear button */}
          <button disabled={!!batchPlan} onClick={() => setSelectedSales([])}
            className="p-2 rounded-xl text-white/50 hover:text-white hover:bg-white/10 transition-all text-xs min-h-11 min-w-11 disabled:opacity-50">
            ✕
          </button>

          {/* Pay button */}
          <button onClick={() => setShowBatchModal(true)}
            className="flex items-center gap-2 px-4 py-2 rounded-xl text-white text-sm font-semibold transition-all active:scale-95"
            style={{
              background: 'linear-gradient(135deg, #10b981, #059669)',
              boxShadow: '0 2px 12px rgba(16,185,129,0.4)',
            }}>
            <Wallet className="w-4 h-4" />
            <span>ငွေချေမည်</span>
          </button>
        </div>
      )}

      {/* Batch Payment Modal */}
      <ERPModal open={showBatchModal}>{showBatchModal && (
        <div className="fixed inset-0 bg-black/50 flex items-center justify-center z-50 p-4">
          <div className="bg-surface-1 rounded-2xl p-6 w-full max-w-sm shadow-2xl">
            <h3 className="font-bold text-lg mb-4">Batch payment</h3>
            <div className="mb-4 p-3 bg-warning-bg rounded-xl">
              <p className="text-sm text-ink-muted">{selectedSales.length} ခု • စုစုပေါင်း</p>
              <p className="text-2xl font-bold text-warning">K {getSelectedTotal(selectedCustomerData).toLocaleString()}</p>
            </div>
            <div className="grid grid-cols-3 gap-2 mb-4">
              {([['cash','Cash'],['bank','Bank'],['split','Split']] as [string,string][]).map(([val,label]) => (
                <button key={val} onClick={() => setBatchPayMethod(val as any)} disabled={!!batchPlan}
                  className={"p-2 min-h-11 rounded-xl border-2 text-center text-xs font-medium transition-all disabled:opacity-50 " + (batchPayMethod===val ? "border-info bg-info-bg text-info" : "border-line")}>
                  {label}
                </button>
              ))}
            </div>
            {(batchPayMethod === 'bank' || batchPayMethod === 'split') && (
              <div className="mb-3">
                <label className="block text-xs font-medium mb-1 text-ink-muted">Bank account</label>
                <ERPSelect value={batchBankId} onChange={e => setBatchBankId(e.target.value)} disabled={!!batchPlan}
                  className="w-full p-2 border rounded-xl text-sm">
                  <option value="">ရွေးပါ</option>
                  {bankAccounts.map(b => <option key={b.id} value={b.id}>{b.account_name}</option>)}
                </ERPSelect>
              </div>
            )}
            {batchPayMethod === 'split' && (
              <div className="mb-3">
                <label className="block text-xs font-medium mb-1 text-ink-muted">Cash amount</label>
                <input type="number" value={batchCash} onChange={e => setBatchCash(e.target.value)} disabled={!!batchPlan}
                  className="w-full p-2 border rounded-xl text-sm" placeholder="0" />
                {batchCash && <p className="text-xs text-ink-muted mt-1">Bank: K {Math.max(0, getSelectedTotal(selectedCustomerData) - (parseFloat(batchCash)||0)).toLocaleString()}</p>}
              </div>
            )}
            <div className="flex gap-2 mt-4">
              <button onClick={() => setShowBatchModal(false)} disabled={batchSaving}
                className="material-control flex-1 min-h-[52px] rounded-xl text-sm disabled:opacity-50">ပယ်ဖျက်</button>
              <button onClick={handleBatchPay} disabled={batchSaving}
                className="flex-1 py-2 bg-green-500 text-white rounded-xl text-sm font-medium disabled:opacity-50">
                {batchSaving ? 'ချေနေသည်...' : '✓ ချေမည်'}
              </button>
            </div>
          </div>
        </div>
      )}</ERPModal>
    </AppLayout>
  )
}
