'use client'
import { usePagePermission, usePageRequestGuard } from '@/lib/use-page-permission'
import ERPModal from '@/components/ui/ERPModal'
import ERPDatePicker from '@/components/ui/ERPDatePicker'
import ERPSelect from '@/components/ui/ERPSelect'
import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase'
import { getCompanyId } from '@/lib/getCompanyId'
import { getDb } from '@/lib/db'
import AppLayout from '@/components/layout/AppLayout'
import { useI18n } from '@/lib/i18n'
import { Send, Banknote, Landmark, ArrowLeft, Building2, ChevronRight, CircleCheck, History, PackageCheck, ReceiptText, ShieldCheck, TriangleAlert, WalletCards } from 'lucide-react'
import { clearPendingRequest, discardUnsubmittedRequest, getPendingRequestKey, markPendingRequestAttempted } from '@/lib/idempotency'
import { toEnglishNumber } from '@/lib/utils'
import { MoneyFlowMethodPicker, MoneyFlowImpact } from '@/components/finance/MoneyFlowUX'
import ShipmentCostAPSection from '@/components/finance/ShipmentCostAPSection'
import LegacyShipmentFinanceQueue from '@/components/finance/LegacyShipmentFinanceQueue'

const getLocalDateInput = () => {
  const now = new Date()
  return new Date(now.getTime() - now.getTimezoneOffset() * 60000).toISOString().slice(0, 10)
}

interface CreditPurchase {
  id: string
  po_no?: string
  grand_total: number
  items_total: number
  amount_paid: number
  created_at: string
  supplier_id: string | null
  supplier?: { contact_name: string }
  items?: { qty: number; unit_price: number; product?: { name: string; unit: string } }[]
  review_reason?: 'grn_without_ledger' | 'linked_payment_ledger_mismatch' | 'unallocated_supplier_payment' | null
  source_status: 'verified_grn' | 'verified_legacy' | 'unresolved_legacy' | 'open_commitment' | 'payment_integrity_review'
  source_ap: number
  payment_total: number
  unlinked_supplier_payment_total: number
  payable_amount: number
  unresolved_candidate_balance: number
  open_commitment_balance: number
  advance_amount: number
  supplier_current_balance: number
  grn_count: number
  payment_enabled: boolean
}
interface BankAccount { id: string; account_name: string; account_type?: { icon: string } }
interface APPayment {
  id: string; contact_id: string; purchase_id: string; amount: number
  payment_date: string; payment_method: string; notes: string
  contact?: { contact_name: string }
  bank_account?: { account_name: string }
}

export default function APPage() {
  const pageAccess = usePagePermission('ap')
  const requestGuard = usePageRequestGuard()
  const { t } = useI18n()
  const supabase = createClient() // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS
  const [creditPurchases, setCreditPurchases] = useState<CreditPurchase[]>([])
  const [unresolvedPurchases, setUnresolvedPurchases] = useState<CreditPurchase[]>([])
  const [openCommitments, setOpenCommitments] = useState<CreditPurchase[]>([])
  const [purchasePage, setPurchasePage] = useState(1)
  const [paymentPage, setPaymentPage] = useState(1)
  const [bankAccounts, setBankAccounts] = useState<BankAccount[]>([])
  const [payments, setPayments] = useState<APPayment[]>([])
  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState('')
  const [loadedCompanyId, setLoadedCompanyId] = useState<string | null>(null)
  const [modal, setModal] = useState<{ open: boolean; purchase: CreditPurchase | null }>({ open: false, purchase: null })
  const [saving, setSaving] = useState(false)
  const [requestKey, setRequestKey] = useState<string | null>(null)
  const [msg, setMsg] = useState('')
  const [amount, setAmount] = useState('')
  const [payMethod, setPayMethod] = useState('cash')
  const [bankAccountId, setBankAccountId] = useState('')
  const [notes, setNotes] = useState('')
  const [payDate, setPayDate] = useState(getLocalDateInput())
  const [filterSupplier, setFilterSupplier] = useState('')
  // Main list is primary; review / commitments live in their own views,
  // reached from noti buttons that only appear when there is something to see.
  const [view, setView] = useState<'main' | 'review' | 'commitment'>('main')

  const fetchAll = async () => {
    if (!pageAccess.ready || !pageAccess.allowed) { setLoading(false); return }
    const requestId = requestGuard.begin()
    setLoading(true)
    setLoadError('')
    let requestedCompanyId: string | null = null
    try {
      const cid = await getCompanyId()
      if (!requestGuard.isCurrent(requestId) || !pageAccess.ready || !pageAccess.allowed) return
      requestedCompanyId = cid || null
      if (!cid) {
        setCreditPurchases([])
        setUnresolvedPurchases([])
        setOpenCommitments([])
        setBankAccounts([])
        setPayments([])
        setLoadedCompanyId(null)
        setLoadError('Company အချက်အလက် မရရှိပါ။ ပြန်လည် Login ဝင်ပြီး စစ်ဆေးပါ။')
        return
      }
      const { data: banks, error: bankError } = await supabase.from('bank_accounts')
        .select('id,account_name,account_type:account_type_id(icon)')
        .eq('company_id', cid).eq('is_active', true).eq('is_deleted', false)
      if (bankError) throw bankError

      const reconciled: CreditPurchase[] = []
      const reconciliationPageSize = 1000
      for (let offset = 0; ; ) {
        const { data: page, error: reconciliationError } = await supabase.rpc('rpc_ap_reconciliation_v1', {
          p_limit: reconciliationPageSize,
          p_offset: offset,
        })
        if (reconciliationError) throw reconciliationError
        const batch = (((page as any)?.purchases || []) as CreditPurchase[])
        reconciled.push(...batch)
        if (!(page as any)?.has_more || batch.length === 0) break
        offset += batch.length
      }
      const verifiedPurchases = reconciled.filter(p => (p.source_status === 'verified_grn' || p.source_status === 'verified_legacy') && Number(p.payable_amount) > 0)
      const unresolved = reconciled.filter(p => p.source_status === 'unresolved_legacy' || p.source_status === 'payment_integrity_review')
      const commitments = reconciled.filter(p => Number(p.open_commitment_balance) > 0 || Number(p.advance_amount) > 0)

      const allPayments: APPayment[] = []
      const paymentPageSize = 1000
      for (let offset = 0; ; offset += paymentPageSize) {
        const { data: batch, error: paymentError } = await supabase.from('ap_payments')
          .select('*,contact:contact_id(contact_name),bank_account:bank_account_id(account_name)')
          .eq('company_id', cid).order('created_at', { ascending: false })
          .order('id', { ascending: false }).range(offset, offset + paymentPageSize - 1)
        if (paymentError) throw paymentError
        allPayments.push(...((batch as any) || []))
        if (!batch || batch.length < paymentPageSize) break
      }
      // Re-verify tenant identity immediately before committing this async snapshot.
      const initialCompanyId = cid
      requestedCompanyId = null
      const confirmedCompanyId = await getCompanyId()
      if (!requestGuard.isCurrent(requestId) || !pageAccess.ready || !pageAccess.allowed) return
      if (confirmedCompanyId !== initialCompanyId) throw new Error('Active company changed during AP refresh')
      requestedCompanyId = initialCompanyId
      // Commit the refreshed snapshot only after every required source has loaded.
      setCreditPurchases(verifiedPurchases)
      setUnresolvedPurchases(unresolved)
      setOpenCommitments(commitments)
      setBankAccounts((banks as any) || [])
      setPayments(allPayments)
      setLoadedCompanyId(cid)
      setPurchasePage(1)
      setPaymentPage(1)
    } catch (error) {
      if (!requestGuard.isCurrent(requestId)) return
      const diagnostic = error as { code?: unknown; message?: unknown; details?: unknown; hint?: unknown }
      const errorCode = typeof diagnostic?.code === 'string' && diagnostic.code.trim() ? diagnostic.code : 'UNKNOWN'
      console.error('[AP] load failed:', {
        code: errorCode,
        message: diagnostic?.message,
        details: diagnostic?.details,
        hint: diagnostic?.hint,
      })
      // Preserve the last complete snapshot only for the same verified tenant.
      // A tenant change or unknown identity must clear prior-company data.
      if (!requestedCompanyId || requestedCompanyId !== loadedCompanyId) {
        setCreditPurchases([])
        setUnresolvedPurchases([])
        setOpenCommitments([])
        setBankAccounts([])
        setPayments([])
        setLoadedCompanyId(null)
      }
      setLoadError(`ပေးရန်ရှိငွေစာရင်း ရယူ၍မရပါ။ ခဏအကြာ ပြန်ကြိုးစားပါ။ (Error Code: ${errorCode})`)
    } finally {
      if (requestGuard.isCurrent(requestId)) setLoading(false)
    }
  }

  useEffect(() => {
    if (!pageAccess.ready || !pageAccess.allowed) {
      requestGuard.invalidate(); setCreditPurchases([]); setUnresolvedPurchases([]); setOpenCommitments([]); setBankAccounts([]); setPayments([]); setLoadedCompanyId(null); setLoading(false)
      return
    }
    void fetchAll()
    return () => requestGuard.invalidate()
  }, [pageAccess.ready, pageAccess.allowed])

  // Group by supplier
  const supplierMap = new Map<string, { name: string; purchases: CreditPurchase[]; totalDebt: number; supplierBalance: number }>()
  creditPurchases.forEach(p => {
    const supId = p.supplier_id || 'unknown'
    const supName = (p.supplier as any)?.contact_name || t.ap_unknown_supplier
    const debt = Number(p.payable_amount)
    if (!supplierMap.has(supId)) supplierMap.set(supId, { name: supName, purchases: [], totalDebt: 0, supplierBalance: Number(p.supplier_current_balance) || 0 })
    const entry = supplierMap.get(supId)!
    entry.purchases.push(p)
    entry.totalDebt += debt
  })
  const supplierList = Array.from(supplierMap.entries()).map(([id, v]) => ({ id, ...v }))
  const totalAP = supplierList.reduce((s, c) => s + c.totalDebt, 0)

  const selectedSupplierData = filterSupplier ? supplierMap.get(filterSupplier) : null
  const filteredPayments = filterSupplier
    ? payments.filter(p => p.contact_id === filterSupplier)
    : payments
  const visibleUnresolved = unresolvedPurchases.filter(p => !filterSupplier || p.supplier_id === filterSupplier)
  const visibleCommitments = openCommitments.filter(p => !filterSupplier || p.supplier_id === filterSupplier)

  const openPay = (purchase: CreditPurchase) => {
    const maxAmt = Math.min(Number(purchase.payable_amount), Number(purchase.supplier_current_balance))
    setAmount(String(maxAmt))
    setModal({ open: true, purchase })
    setRequestKey(null)
    setMsg('')
  }

  const handleSave = async () => {
    if (!modal.purchase) return
    if (!amount || !Number.isFinite(Number(amount)) || Number(amount) <= 0) { setMsg(t.ap_err_amount); return }
    const payAmt = Number(amount)
    const maxAmt = Math.min(Number(modal.purchase.payable_amount), Number(modal.purchase.supplier_current_balance))
    if (!Number.isFinite(maxAmt) || maxAmt <= 0 || payAmt > maxAmt) {
      setMsg(t.ap_error_payment_limit)
      return
    }
    const actualAmt = payAmt
    setSaving(true); setMsg('')

    const storageKey = 'erp2:ap:pending:' + modal.purchase.id
    const requestPayload = {
      p_contact_id: modal.purchase.supplier_id,
      p_amount: actualAmt,
      p_payment_method: payMethod,
      p_purchase_id: modal.purchase.id,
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
      const { error } = await supabase.rpc('rpc_record_ap_payment_v2', {
        p_idempotency_key: idempotencyKey,
        ...requestPayload,
      })
      if (error) throw error
      setMsg('✓')
      clearPendingRequest(storageKey, idempotencyKey)
      await fetchAll()
      setModal({ open: false, purchase: null })
      setAmount('')
      setNotes('')
      setBankAccountId('')
      setRequestKey(null)
    } catch (error) {
      console.error('[AP] payment save failed:', error)
      setMsg(t.ap_error_retry)
    } finally {
      setSaving(false)
    }
  }


  if (!pageAccess.ready) return <AppLayout><div role="status" className="p-6 text-sm text-ink-muted">လုပ်ပိုင်ခွင့် စစ်ဆေးနေပါသည်…</div></AppLayout>
  if (!pageAccess.allowed) return <AppLayout><div role="alert" className="p-6 text-sm text-danger">ဤစာမျက်နှာကို ကြည့်ရှုရန် သက်ဆိုင်ရာ Permission မရှိပါ။</div></AppLayout>

  return (
    <AppLayout>
      <div className="erp-record-page erp-record-page--danger px-3 py-4 md:p-6 max-w-6xl mx-auto">
        <div className="erp-record-header">
          <div className="erp-record-heading">
            <span className="erp-record-heading-icon" aria-hidden="true"><Send className="w-5 h-5" /></span>
            <div className="min-w-0">
              <h1 className="text-xl md:text-2xl font-bold text-ink">{t.ap}</h1>
              <p className="erp-record-subtitle">{t.ap_ledger_verified}</p>
            </div>
          </div>
          {(filterSupplier || view !== 'main') && (
            <div className="erp-record-header-actions">
              <button type="button" onClick={() => {setFilterSupplier('');setView('main');setPurchasePage(1);setPaymentPage(1)}} className="erp-record-action">
                <ArrowLeft className="w-4 h-4" aria-hidden="true" />{t.ap_show_all}
              </button>
            </div>
          )}
        </div>

        {loadError && <div role="alert" className="erp-record-alert">{loadError}</div>}

        {!filterSupplier && view === 'main' && (
        <section className="erp-record-hero" aria-label={t.ap_total}>
          <div className="min-w-0">
            <p className="erp-record-hero-label"><Send className="w-4 h-4" aria-hidden="true" />{t.ap_total}</p>
            <p className="erp-record-hero-value">K {totalAP.toLocaleString()}</p>
            <div className="erp-record-hero-meta">
              <span className="erp-record-pill erp-record-pill--tone"><Building2 className="w-3.5 h-3.5" aria-hidden="true" />{supplierList.length} {t.ap_supplier_count}</span>
              <span className="erp-record-pill"><ShieldCheck className="w-3.5 h-3.5" aria-hidden="true" />{t.ap_ledger_verified}</span>
            </div>
          </div>
          <span className="erp-record-hero-icon" aria-hidden="true"><WalletCards className="w-7 h-7" /></span>
        </section>
        )}

        {!filterSupplier && view === 'main' && (unresolvedPurchases.length > 0 || openCommitments.length > 0) && (
          <div className="erp-record-attention">
            {unresolvedPurchases.length > 0 && (
              <button type="button" className="erp-record-attention-btn erp-record-attention-btn--warning" onClick={() => setView('review')}>
                <span className="erp-record-attention-icon" aria-hidden="true"><TriangleAlert className="w-5 h-5" /></span>
                <span className="erp-record-attention-text">{t.ap_review_title}</span>
                <span className="erp-record-attention-badge">{unresolvedPurchases.length}</span>
                <ChevronRight className="erp-record-attention-chevron w-5 h-5" aria-hidden="true" />
              </button>
            )}
            {openCommitments.length > 0 && (
              <button type="button" className="erp-record-attention-btn erp-record-attention-btn--info" onClick={() => setView('commitment')}>
                <span className="erp-record-attention-icon" aria-hidden="true"><PackageCheck className="w-5 h-5" /></span>
                <span className="erp-record-attention-text">{t.ap_commitment_title}</span>
                <span className="erp-record-attention-badge">{openCommitments.length}</span>
                <ChevronRight className="erp-record-attention-chevron w-5 h-5" aria-hidden="true" />
              </button>
            )}
          </div>
        )}

        {!filterSupplier && view !== 'main' && (
          <div className="erp-record-subview-bar">
            <button type="button" onClick={() => setView('main')} className="erp-record-action">
              <ArrowLeft className="w-4 h-4" aria-hidden="true" />{t.ap_supplier_list}
            </button>
          </div>
        )}

        {((!filterSupplier && view === 'review' && unresolvedPurchases.length > 0) || (filterSupplier && visibleUnresolved.length > 0)) && (
          <section className="erp-record-section erp-record-section--warning" aria-label="Unresolved legacy purchase balances">
            <div className="erp-record-section-header erp-record-section-header--warning">
              <div className="min-w-0">
                <h2 className="erp-record-section-title">{t.ap_review_title}</h2>
                {!filterSupplier && <p className="erp-record-section-desc">{t.ap_review_desc}</p>}
              </div>
              <span className="erp-record-count">{visibleUnresolved.length}</span>
            </div>
            <div className="erp-record-cards">
              {visibleUnresolved.map(p => (
                <article key={p.id} className="erp-record-card">
                  <div className="erp-record-card-head">
                    <div className="min-w-0">
                      <p className="erp-record-name">{(p.supplier as any)?.contact_name || '-'}</p>
                      <p className="erp-record-meta">{p.po_no || p.id.slice(0,8)}</p>
                    </div>
                    <span className="erp-record-pill erp-record-pill--warning">
                      {p.source_status === 'payment_integrity_review'
                        ? t.ap_review_label + ' · ' + (p.review_reason === 'grn_without_ledger' ? t.ap_review_missing_grn_ledger : p.review_reason === 'linked_payment_ledger_mismatch' ? t.ap_review_payment_mismatch : t.ap_review_unallocated_supplier_payment)
                        : t.ap_review_label}
                    </span>
                  </div>
                  {p.source_status === 'payment_integrity_review' ? (
                    <div className="erp-record-metrics">
                      <div className="erp-record-metric"><p className="erp-record-metric-label">{t.ap_source_ap}</p><p className="erp-record-metric-value">K {Number(p.source_ap).toLocaleString()}</p></div>
                      <div className="erp-record-metric"><p className="erp-record-metric-label">{t.ap_linked_payment}</p><p className="erp-record-metric-value erp-record-metric-value--success">K {Number(p.payment_total).toLocaleString()}</p></div>
                      <div className="erp-record-metric"><p className="erp-record-metric-label">{t.ap_unlinked_payment}</p><p className="erp-record-metric-value erp-record-metric-value--warning">K {Number(p.unlinked_supplier_payment_total).toLocaleString()}</p></div>
                    </div>
                  ) : (
                    <div className="erp-record-metrics erp-record-metrics--2">
                      <div className="erp-record-metric"><p className="erp-record-metric-label">{t.ap_unresolved_balance}</p><p className="erp-record-metric-value erp-record-metric-value--warning">K {Number(p.unresolved_candidate_balance).toLocaleString()}</p></div>
                    </div>
                  )}
                </article>
              ))}
            </div>
          </section>
        )}

        {((!filterSupplier && view === 'commitment' && openCommitments.length > 0) || (filterSupplier && visibleCommitments.length > 0)) && (
          <section className="erp-record-section erp-record-section--info" aria-label="Open purchase commitments">
            <div className="erp-record-section-header erp-record-section-header--info">
              <div className="min-w-0">
                <h2 className="erp-record-section-title">{t.ap_commitment_title}</h2>
                {!filterSupplier && <p className="erp-record-section-desc">{t.ap_commitment_desc}</p>}
              </div>
              <span className="erp-record-count">{visibleCommitments.length}</span>
            </div>
            <div className="erp-record-cards">
              {visibleCommitments.map(p => (
                <article key={p.id} className="erp-record-card">
                  <div className="erp-record-card-head">
                    <div className="min-w-0">
                      <p className="erp-record-name">{(p.supplier as any)?.contact_name || '-'}</p>
                      <p className="erp-record-meta">{p.po_no || p.id.slice(0,8)}</p>
                    </div>
                    <span className="erp-record-pill erp-record-pill--info"><PackageCheck className="w-3.5 h-3.5" aria-hidden="true" />{p.grn_count > 0 ? t.ap_partial_grn : t.ap_not_arrived}</span>
                  </div>
                  <div className="erp-record-metrics erp-record-metrics--2">
                    <div className="erp-record-metric"><p className="erp-record-metric-label">{t.ap_goods_commitment}</p><p className="erp-record-metric-value">K {Number(p.open_commitment_balance).toLocaleString()}</p></div>
                    <div className="erp-record-metric"><p className="erp-record-metric-label">{t.ap_unallocated_advance}</p><p className="erp-record-metric-value erp-record-metric-value--warning">K {Number(p.advance_amount).toLocaleString()}</p></div>
                  </div>
                </article>
              ))}
            </div>
          </section>
        )}

        {!filterSupplier && view === 'main' && <>
          <LegacyShipmentFinanceQueue />
          <ShipmentCostAPSection />
        </>}

        {!filterSupplier ? (
          view === 'main' && (
          <section className="erp-record-section" aria-label={t.ap_supplier_list}>
            <div className="erp-record-section-header">
              <div className="min-w-0">
                <h2 className="erp-record-section-title">{t.ap_supplier_list}</h2>
                <p className="erp-record-section-desc">{t.ap_supplier_balance} · {t.ap_col_debt}</p>
              </div>
              <span className="erp-record-count">{supplierList.length}</span>
            </div>
            <div className="erp-record-list md:hidden">
              {loading ? (
                <div className="erp-record-empty" aria-busy="true"><span className="erp-record-empty-icon"><ReceiptText className="w-5 h-5" /></span>{t.loading}</div>
              ) : supplierList.length === 0 ? (
                <div className="erp-record-empty"><span className="erp-record-empty-icon"><CircleCheck className="w-5 h-5" /></span>{t.ap_no_debt}</div>
              ) : supplierList.map(s => (
                <button key={s.id} type="button" data-pressable className="erp-record-row" onClick={() => {setFilterSupplier(s.id);setPurchasePage(1);setPaymentPage(1)}}>
                  <span className="erp-record-avatar" aria-hidden="true">{s.name.charAt(0)}</span>
                  <span className="erp-record-main">
                    <span className="erp-record-name block">{s.name}</span>
                    <span className="erp-record-meta block">{s.purchases.length} {t.ap_col_times} · {t.ap_supplier_balance} K {s.supplierBalance.toLocaleString()}</span>
                  </span>
                  <span className="erp-record-amount">
                    <span className="erp-record-amount-value block">K {s.totalDebt.toLocaleString()}</span>
                    <span className="erp-record-amount-label block">{t.ap_col_debt}</span>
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
                    <th className="is-center">{t.ap_col_times}</th>
                    <th className="is-numeric">{t.ap_supplier_balance}</th>
                    <th className="is-numeric">{t.ap_col_debt}</th>
                    <th className="is-center">{t.col_action}</th>
                  </tr>
                </thead>
                <tbody>
                  {loading ? (
                    <tr><td colSpan={5}><div className="erp-record-empty" aria-busy="true">{t.loading}</div></td></tr>
                  ) : supplierList.length === 0 ? (
                    <tr><td colSpan={5}><div className="erp-record-empty"><span className="erp-record-empty-icon"><CircleCheck className="w-5 h-5" /></span>{t.ap_no_debt}</div></td></tr>
                  ) : supplierList.map(s => (
                    <tr key={s.id} data-pressable className="cursor-pointer" onClick={() => {setFilterSupplier(s.id);setPurchasePage(1);setPaymentPage(1)}}>
                      <td>
                        <div className="flex items-center gap-3 min-w-0">
                          <span className="erp-record-avatar" aria-hidden="true">{s.name.charAt(0)}</span>
                          <span className="erp-record-name">{s.name}</span>
                        </div>
                      </td>
                      <td className="is-center text-ink-muted">{s.purchases.length} {t.ap_col_times}</td>
                      <td className="is-numeric">K {s.supplierBalance.toLocaleString()}</td>
                      <td className="is-numeric font-bold text-danger">K {s.totalDebt.toLocaleString()}</td>
                      <td className="is-center">
                        <button type="button" className="erp-record-action erp-record-action--tone" onClick={(e) => {e.stopPropagation();setFilterSupplier(s.id);setPurchasePage(1);setPaymentPage(1)}}>
                          {t.ap_view_btn.replace(' →','')}<ChevronRight className="w-4 h-4" aria-hidden="true" />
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
            <section className="erp-record-section" aria-label={selectedSupplierData?.name}>
              <div className="erp-record-section-header erp-record-section-header--danger">
                <div className="flex items-center gap-3 min-w-0">
                  <span className="erp-record-avatar" aria-hidden="true">{selectedSupplierData?.name.charAt(0)}</span>
                  <div className="min-w-0">
                    <h2 className="erp-record-section-title">{selectedSupplierData?.name}</h2>
                    <p className="erp-record-section-desc">{selectedSupplierData?.purchases.length} {t.ap_col_times} · {t.ap_supplier_balance} K {selectedSupplierData?.supplierBalance.toLocaleString()}</p>
                  </div>
                </div>
                <div className="erp-record-amount">
                  <p className="erp-record-amount-value">K {selectedSupplierData?.totalDebt.toLocaleString()}</p>
                  <p className="erp-record-amount-label">{t.ap_debt_label}</p>
                </div>
              </div>

              <div className="erp-record-cards md:hidden">
                {selectedSupplierData?.purchases.slice((purchasePage - 1) * 50, purchasePage * 50).map(p => {
                  const debt = Number(p.payable_amount)
                  return (
                    <article key={p.id} className="erp-record-card">
                      <div className="erp-record-card-head">
                        <div>
                          <p className="erp-record-name">{new Date(p.created_at).toLocaleDateString()}</p>
                          <p className="erp-record-date">{new Date(p.created_at).toLocaleTimeString('en-US',{hour:'2-digit',minute:'2-digit'})}{p.po_no ? ` · ${p.po_no}` : ''}</p>
                        </div>
                        <div className="erp-record-amount">
                          <p className="erp-record-amount-value">K {debt.toLocaleString()}</p>
                          <p className="erp-record-amount-label">{t.ap_col_debt}</p>
                        </div>
                      </div>
                      {(p.items || []).length > 0 && (
                        <div className="erp-record-items">
                          {(p.items || []).map((item, i) => (
                            <div key={i} className="erp-record-item">
                              <span className="erp-record-item-name">{(item.product as any)?.name || '-'}</span>
                              <span className="erp-record-item-meta">{item.qty} {(item.product as any)?.unit || 'ခု'} @ K {Number(item.unit_price).toLocaleString()}</span>
                            </div>
                          ))}
                        </div>
                      )}
                      <div className="erp-record-metrics">
                        <div className="erp-record-metric"><p className="erp-record-metric-label">{t.col_total}</p><p className="erp-record-metric-value">K {Number(p.grand_total).toLocaleString()}</p></div>
                        <div className="erp-record-metric"><p className="erp-record-metric-label">{t.ap_paid}</p><p className="erp-record-metric-value erp-record-metric-value--success">K {Number(p.amount_paid).toLocaleString()}</p></div>
                        <div className="erp-record-metric"><p className="erp-record-metric-label">{t.ap_col_debt}</p><p className="erp-record-metric-value erp-record-metric-value--danger">K {debt.toLocaleString()}</p></div>
                      </div>
                      {p.payment_enabled && debt > 0 && (
                        <div className="erp-record-card-actions">
                          <button type="button" onClick={() => openPay(p)} className="erp-record-action erp-record-action--tone">
                            <Banknote className="w-4 h-4" aria-hidden="true" />{t.ap_pay_btn}
                          </button>
                        </div>
                      )}
                    </article>
                  )
                })}
              </div>

              <div className="erp-record-table-wrap hidden md:block">
                <table className="erp-record-table min-w-[760px]">
                  <thead>
                    <tr>
                      <th>{t.col_date}</th>
                      <th>{t.ap_items}</th>
                      <th className="is-numeric">{t.col_total}</th>
                      <th className="is-numeric">{t.ap_paid}</th>
                      <th className="is-numeric">{t.ap_col_debt}</th>
                      <th className="is-center">{t.col_action}</th>
                    </tr>
                  </thead>
                  <tbody>
                    {selectedSupplierData?.purchases.slice((purchasePage - 1) * 50, purchasePage * 50).map(p => {
                      const debt = Number(p.payable_amount)
                      return (
                        <tr key={p.id}>
                          <td className="whitespace-nowrap">
                            <span className="font-semibold text-ink">{new Date(p.created_at).toLocaleDateString()}</span>
                            <span className="block text-xs text-ink-muted">{new Date(p.created_at).toLocaleTimeString('en-US',{hour:'2-digit',minute:'2-digit'})}{p.po_no ? ` · ${p.po_no}` : ''}</span>
                          </td>
                          <td>
                            <div className="erp-record-items !mt-0 min-w-[240px]">
                              {(p.items || []).map((item, i) => (
                                <div key={i} className="erp-record-item">
                                  <span className="erp-record-item-name">{(item.product as any)?.name || '-'}</span>
                                  <span className="erp-record-item-meta">{item.qty} {(item.product as any)?.unit || 'ခု'} @ K {Number(item.unit_price).toLocaleString()}</span>
                                </div>
                              ))}
                            </div>
                          </td>
                          <td className="is-numeric font-bold">K {Number(p.grand_total).toLocaleString()}</td>
                          <td className="is-numeric text-success">K {Number(p.amount_paid).toLocaleString()}</td>
                          <td className="is-numeric font-bold text-danger">K {debt.toLocaleString()}</td>
                          <td className="is-center">
                            {p.payment_enabled && debt > 0 && (
                              <button type="button" onClick={() => openPay(p)} className="erp-record-action erp-record-action--tone">
                                <Banknote className="w-4 h-4" aria-hidden="true" />{t.ap_pay_btn}
                              </button>
                            )}
                          </td>
                        </tr>
                      )
                    })}
                  </tbody>
                </table>
              </div>
              <div className="erp-record-pagination">
                <span>ဝယ်ယူမှု {Math.min((purchasePage - 1) * 50 + 1, selectedSupplierData?.purchases.length || 0)}–{Math.min(purchasePage * 50, selectedSupplierData?.purchases.length || 0)} / {selectedSupplierData?.purchases.length || 0}</span>
                <div className="erp-record-pagination-actions">
                  <button type="button" onClick={() => setPurchasePage(p => Math.max(1,p-1))} disabled={purchasePage===1} className="erp-record-action">{t.common_previous}</button>
                  <button type="button" onClick={() => setPurchasePage(p => Math.min(Math.ceil((selectedSupplierData?.purchases.length || 0)/50),p+1))} disabled={purchasePage>=Math.ceil((selectedSupplierData?.purchases.length || 0)/50)} className="erp-record-action">{t.common_next}</button>
                </div>
              </div>
            </section>

            <section className="erp-record-section" aria-label={t.ap_history}>
              <div className="erp-record-section-header">
                <div className="min-w-0">
                  <h2 className="erp-record-section-title">{t.ap_history}</h2>
                  <p className="erp-record-section-desc">{t.ap_col_payment} · {t.col_amount}</p>
                </div>
                <span className="erp-record-count">{filteredPayments.length}</span>
              </div>
              <div className="erp-record-list md:hidden">
                {filteredPayments.length === 0 ? (
                  <div className="erp-record-empty"><span className="erp-record-empty-icon"><History className="w-5 h-5" /></span>{t.no_data}</div>
                ) : filteredPayments.slice((paymentPage - 1) * 50, paymentPage * 50).map(p => (
                  <article key={p.id} className="erp-record-row">
                    <span className="erp-record-avatar" aria-hidden="true">{p.payment_method === 'cash' ? <Banknote className="w-5 h-5" /> : <Landmark className="w-5 h-5" />}</span>
                    <span className="erp-record-main">
                      <span className="erp-record-name block">{p.payment_method === 'cash' ? t.ap_cash : (p.bank_account as any)?.account_name || p.payment_method}</span>
                      <span className="erp-record-meta block">{p.payment_date}{p.notes ? ` · ${p.notes}` : ''}</span>
                    </span>
                    <span className="erp-record-amount"><span className="erp-record-amount-value block">K {Number(p.amount).toLocaleString()}</span></span>
                  </article>
                ))}
              </div>
              <div className="erp-record-table-wrap hidden md:block">
                <table className="erp-record-table min-w-[680px]">
                  <thead>
                    <tr>
                      <th>{t.col_date}</th>
                      <th>{t.ap_col_payment}</th>
                      <th>{t.ap_notes}</th>
                      <th className="is-numeric">{t.col_amount}</th>
                    </tr>
                  </thead>
                  <tbody>
                    {filteredPayments.length === 0 ? (
                      <tr><td colSpan={4}><div className="erp-record-empty"><span className="erp-record-empty-icon"><History className="w-5 h-5" /></span>{t.no_data}</div></td></tr>
                    ) : filteredPayments.slice((paymentPage - 1) * 50, paymentPage * 50).map(p => (
                      <tr key={p.id}>
                        <td className="whitespace-nowrap text-ink-muted">{p.payment_date}</td>
                        <td>
                          <span className="erp-record-pill">
                            {p.payment_method === 'cash' ? <Banknote className="w-3.5 h-3.5" aria-hidden="true" /> : <Landmark className="w-3.5 h-3.5" aria-hidden="true" />}
                            {p.payment_method === 'cash' ? t.ap_cash : (p.bank_account as any)?.account_name || p.payment_method}
                          </span>
                        </td>
                        <td className="text-ink-muted">{p.notes || '-'}</td>
                        <td className="is-numeric font-bold text-danger">K {Number(p.amount).toLocaleString()}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
              <div className="erp-record-pagination">
                <span>ပေးချေမှု {Math.min((paymentPage - 1) * 50 + 1, filteredPayments.length)}–{Math.min(paymentPage * 50, filteredPayments.length)} / {filteredPayments.length}</span>
                <div className="erp-record-pagination-actions">
                  <button type="button" onClick={() => setPaymentPage(p => Math.max(1,p-1))} disabled={paymentPage===1} className="erp-record-action">{t.common_previous}</button>
                  <button type="button" onClick={() => setPaymentPage(p => Math.min(Math.ceil(filteredPayments.length/50),p+1))} disabled={paymentPage>=Math.ceil(filteredPayments.length/50)} className="erp-record-action">{t.common_next}</button>
                </div>
              </div>
            </section>
          </div>
        )}
      </div>

      {/* Pay Modal */}
      <ERPModal open={!!modal.open && !!modal.purchase}>{modal.open && modal.purchase && (
        <div className="fixed inset-0 bg-black/50 flex items-end md:items-center justify-center z-50 p-0 md:p-4">
          <div className="payment-task erp-mobile-form-sheet erp-record-page erp-record-page--danger rounded-t-2xl md:rounded-2xl p-4 md:p-6 w-full md:max-w-md shadow-xl max-h-[90vh] overflow-y-auto border border-line">
            <h2 className="text-lg font-bold mb-2">{t.ap_modal_title}</h2>
            <div className="erp-record-modal-summary text-sm">
              <p className="font-medium text-ink">{(modal.purchase.supplier as any)?.contact_name}</p>
              <p className="text-danger">{t.ap_debt_label}: <span className="font-bold">K {Number(modal.purchase.payable_amount).toLocaleString()}</span></p>
              <div className="mt-2 space-y-0.5">
                {(modal.purchase.items || []).map((item, i) => (
                  <div key={i} className="text-xs text-ink-muted flex gap-1">
                    <span>{(item.product as any)?.name}</span>
                    <span className="text-ink-muted">×{item.qty}</span>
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
                title={t.ap_payment_method}
                options={[
                  { value:'cash', icon:<Banknote className="w-4 h-4" />, label:t.ap_cash },
                  { value:'bank', icon:<Landmark className="w-4 h-4" />, label:t.ap_bank },
                ]}
              />
              <MoneyFlowImpact
                direction="out"
                amount={Number(amount || 0)}
                routeLabel={payMethod === 'cash' ? t.ap_cash : t.ap_bank}
                accountLabel={payMethod === 'bank'
                  ? (bankAccounts.find(b => b.id === bankAccountId)?.account_name || t.ap_bank_account)
                  : undefined}
                helper={payMethod === 'bank'
                  ? t.money_bank_out_helper
                  : t.money_cash_out_helper}
              />

              {payMethod === 'bank' && (
                <div>
                  <label className="block text-xs font-medium text-ink-secondary mb-1">{t.ap_bank_account}</label>
                  <ERPSelect value={bankAccountId} onChange={e => setBankAccountId(e.target.value)} className="pos-search min-h-[48px] w-full p-2 rounded-xl text-sm">
                    <option value="">{t.ap_select}</option>
                    {bankAccounts.map(b => <option key={b.id} value={b.id}>{(b.account_type as any)?.icon} {b.account_name}</option>)}
                  </ERPSelect>
                </div>
              )}
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">{t.ap_amount}</label>
                <input type="text" inputMode="numeric" value={amount}
                  onChange={e => { const v = toEnglishNumber(e.target.value); if(/^[0-9.]*$/.test(v)) setAmount(v) }}
                  className="pos-search min-h-[48px] w-full p-2 rounded-xl text-sm" placeholder="0" />
              </div>
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">{t.ap_notes}</label>
                <input type="text" value={notes} onChange={e => setNotes(e.target.value)} className="pos-search min-h-[48px] w-full p-2 rounded-xl text-sm" />
              </div>
            </div>
            {msg && <p className={'text-sm mt-3 ' + (msg.includes('✓')?'text-success':'text-danger')}>{msg}</p>}
            <div className="flex gap-2 mt-4">
              <button onClick={() => { discardUnsubmittedRequest('erp2:ap:pending:' + (modal.purchase?.id || ''), requestKey); setModal({open:false,purchase:null}); setRequestKey(null); setMsg('') }} disabled={saving} className="erp-record-action flex-1">{t.btn_cancel}</button>
              <button onClick={handleSave} disabled={saving} className="erp-record-action erp-record-action--primary flex-1">
                {saving ? t.loading : t.ap_confirm_btn}
              </button>
            </div>
          </div>
        </div>
      )}</ERPModal>
    </AppLayout>
  )
}
