'use client'
import ERPModal from '@/components/ui/ERPModal'
import ERPDatePicker from '@/components/ui/ERPDatePicker'
import ERPSelect from '@/components/ui/ERPSelect'
import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase'
import { getCompanyId } from '@/lib/getCompanyId'
import { getDb } from '@/lib/db'
import AppLayout from '@/components/layout/AppLayout'
import { useI18n } from '@/lib/i18n'
import { Send, Banknote, Landmark } from 'lucide-react'
import { clearPendingRequest, discardUnsubmittedRequest, getPendingRequestKey, markPendingRequestAttempted } from '@/lib/idempotency'
import { toEnglishNumber } from '@/lib/utils'
import { MoneyFlowMethodPicker, MoneyFlowImpact } from '@/components/finance/MoneyFlowUX'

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

  const fetchAll = async () => {
    setLoading(true)
    setLoadError('')
    let requestedCompanyId: string | null = null
    try {
      const cid = await getCompanyId()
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
      setLoading(false)
    }
  }

  useEffect(() => { fetchAll() }, [])

  // Group by supplier
  const supplierMap = new Map<string, { name: string; purchases: CreditPurchase[]; totalDebt: number; supplierBalance: number }>()
  creditPurchases.forEach(p => {
    const supId = p.supplier_id || 'unknown'
    const supName = (p.supplier as any)?.contact_name || 'Unknown'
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
      setMsg('ပေးချေမည့်ငွေသည် ကျန်ရှိသော အကြွေးပမာဏထက် မပိုရပါ')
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
      setMsg('ငွေပေးချေမှု အတည်မပြုနိုင်ပါ။ ထပ်မံမလုပ်ဆောင်မီ မှတ်တမ်းကို ပြန်စစ်ပါ။')
    } finally {
      setSaving(false)
    }
  }

  return (
    <AppLayout>
      <div className="px-3 py-4 md:p-6 max-w-5xl mx-auto">
        <div className="flex items-center justify-between gap-3 mb-4">
          <h1 className="text-xl md:text-2xl font-bold text-ink">{t.ap}</h1>
          {filterSupplier && (
            <button onClick={() => {setFilterSupplier('');setPurchasePage(1);setPaymentPage(1)}} className="text-sm text-info hover:underline px-3 py-1 bg-info-bg rounded-full border border-info-border min-h-11">
              ← {t.ap_show_all}
            </button>
          )}
        </div>

        {loadError && <div role="alert" className="mb-4 rounded-xl border border-danger-border bg-danger-bg px-4 py-3 text-sm text-danger">{loadError}</div>}

        {/* Total AP */}
        <div className="rounded-xl p-4 mb-4">
          <div className="text-sm text-danger mb-1"><Send className="inline w-4 h-4 mr-1" />{t.ap_total} · Ledger အတည်ပြုပြီး</div>
          <div className="text-3xl font-bold text-danger">K {totalAP.toLocaleString()}</div>
          <div className="text-xs text-danger mt-1">{supplierList.length} Supplier</div>
        </div>

        {unresolvedPurchases.length > 0 && (
          <section className="rounded-xl border border-warning-border bg-warning-bg p-4 mb-4" aria-label="Unresolved legacy purchase balances">
            <h2 className="font-bold text-ink mb-2">စစ်ဆေးရန်လိုသေးသော Legacy Purchase များ</h2>
            <p className="text-xs text-ink-muted mb-3">Ledger / GRN အထောက်အထားမပြည့်စုံသေးသဖြင့် အောက်ပါပမာဏများကို အတည်ပြုအကြွေးအဖြစ် မတွက်ထားပါ။ Payment ပြုလုပ်၍မရပါ။</p>
            {unresolvedPurchases.map(p => (
              <div key={p.id} className="flex justify-between gap-3 border-t border-warning-border py-2 text-sm">
                <span>{p.po_no || p.id.slice(0,8)} · {(p.supplier as any)?.contact_name || '-'}</span>
                <strong>{p.source_status === 'payment_integrity_review'
                  ? 'စစ်ဆေးရန် · ' + (p.review_reason === 'grn_without_ledger' ? 'GRN Ledger မရှိ' : p.review_reason === 'linked_payment_ledger_mismatch' ? 'ချိတ်ဆက်ထားသော Payment Ledger မကိုက်ညီ' : 'Supplier Payment ခွဲဝေမှုမရှိ') + ' · Source AP K ' + Number(p.source_ap).toLocaleString() + ' / Linked Payment K ' + Number(p.payment_total).toLocaleString() + ' / Unlinked Payment K ' + Number(p.unlinked_supplier_payment_total).toLocaleString()
                  : 'အကြွေးဖြစ်နိုင်ခြေ (အတည်မပြုရသေး) K ' + Number(p.unresolved_candidate_balance).toLocaleString()}</strong>
              </div>
            ))}
          </section>
        )}

        {openCommitments.length > 0 && (
          <section className="rounded-xl border border-line bg-surface-2 p-4 mb-4" aria-label="Open purchase commitments">
            <h2 className="font-bold text-ink mb-2">လက်ခံရန်ကျန်သော ကုန်ပစ္စည်း Commitment</h2>
            <p className="text-xs text-ink-muted mb-3">GRN ဖြင့် လက်ခံပြီးသော ပမာဏကိုသာ AP တွင်တွက်ပြီး၊ ကျန်ရှိသော ကုန်ပစ္စည်းတန်ဖိုးနှင့် မခွဲဝေရသေးသော ကြိုတင်ငွေကို သီးခြားဖော်ပြထားသည်။ သယ်ယူခကို ဤ Goods Commitment တွင် မပေါင်းထားပါ။</p>
            {openCommitments.map(p => (
              <div key={p.id} className="flex justify-between gap-3 border-t border-line py-2 text-sm">
                <span>{p.po_no || p.id.slice(0,8)} · {(p.supplier as any)?.contact_name || '-'}<br/><small className="text-ink-muted">{p.grn_count > 0 ? 'Partial GRN' : 'မရောက်ရှိသေး'}</small></span>
                <span className="text-right">ကျန် Goods Commitment K {Number(p.open_commitment_balance).toLocaleString()}<br/><small className="text-ink-muted">မခွဲဝေရသေးသော Advance K {Number(p.advance_amount).toLocaleString()}</small></span>
              </div>
            ))}
          </section>
        )}

        {!filterSupplier ? (
          /* Supplier List View */
          <div className="rounded-xl overflow-hidden mb-6">
            <div className="p-4 border-b bg-surface-2">
              <h2 className="font-bold text-ink-secondary">{t.ap_supplier_list}</h2>
            </div>
            {/* Mobile */}
            <div className="md:hidden divide-y">
              {loading ? <p className="text-center p-8 text-ink-muted">{t.loading}</p>
              : supplierList.length===0 ? <p className="text-center p-8 text-ink-muted">{t.ap_no_debt}</p>
              : supplierList.map(s => (
                <div key={s.id} data-pressable className="p-4 flex items-center justify-between cursor-pointer hover:bg-surface-2" onClick={()=>{setFilterSupplier(s.id);setPurchasePage(1);setPaymentPage(1)}}>
                  <div>
                    <p className="font-bold text-info">{s.name}</p>
                    <p className="text-xs text-ink-muted">{s.purchases.length} {t.ap_col_times}</p>
                    <p className="text-xs text-ink-muted">ပေးသွင်းသူလက်ကျန် K {s.supplierBalance.toLocaleString()}</p>
                  </div>
                  <div className="text-right">
                    <p className="font-bold text-danger">K {s.totalDebt.toLocaleString()}</p>
                    <p className="text-xs text-blue-500">{t.ap_view_btn}</p>
                  </div>
                </div>
              ))}
            </div>
            {/* Desktop */}
            <table className="hidden md:table w-full text-sm">
              <thead className="bg-surface-2 border-b">
                <tr>
                  <th className="text-left p-3 font-semibold text-ink-muted">{t.col_name}</th>
                  <th className="text-center p-3 font-semibold text-ink-muted">{t.ap_col_times}</th>
                  <th className="text-right p-3 font-semibold text-ink-muted">{t.ap_col_debt}</th>
                  <th className="text-center p-3 font-semibold text-ink-muted">{t.col_action}</th>
                </tr>
              </thead>
              <tbody>
                {loading ? (
                  <tr><td colSpan={4} className="text-center p-8 text-ink-muted">{t.loading}</td></tr>
                ) : supplierList.length === 0 ? (
                  <tr><td colSpan={4} className="text-center p-8 text-ink-muted">{t.ap_no_debt}</td></tr>
                ) : supplierList.map(s => (
                  <tr key={s.id} data-pressable className="border-b hover:bg-surface-2 cursor-pointer" onClick={() => {setFilterSupplier(s.id);setPurchasePage(1);setPaymentPage(1)}}>
                    <td className="p-3 font-medium text-info hover:underline">{s.name}<div className="text-xs font-normal text-ink-muted">Supplier Balance: K {s.supplierBalance.toLocaleString()}</div></td>
                    <td className="p-3 text-center text-ink-muted">{s.purchases.length} {t.ap_col_times}</td>
                    <td className="p-3 text-right font-bold text-danger">K {s.totalDebt.toLocaleString()}</td>
                    <td className="p-3 text-center">
                      <span className="px-3 py-1 bg-info-bg text-info rounded text-xs">{t.ap_view_btn}</span>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        ) : (
          /* Selected Supplier Detail View */
          <div>
            <div className="rounded-xl overflow-hidden mb-6">
              <div className="p-4 border-b bg-danger-bg flex justify-between items-center">
                <div>
                  <h2 className="font-bold text-lg text-ink">{selectedSupplierData?.name}</h2>
                  <p className="text-sm text-danger">{t.ap_debt_label}: <span className="font-bold">K {selectedSupplierData?.totalDebt.toLocaleString()}</span></p>
                </div>
              </div>
              <div className="overflow-x-auto"><table className="w-full text-sm min-w-[600px]">
                <thead className="bg-surface-2 border-b">
                  <tr>
                    <th className="text-left p-3 font-semibold text-ink-muted">{t.col_date}</th>
                    <th className="text-left p-3 font-semibold text-ink-muted">{t.ap_items}</th>
                    <th className="text-right p-3 font-semibold text-ink-muted">{t.col_total}</th>
                    <th className="text-right p-3 font-semibold text-ink-muted">{t.ap_paid}</th>
                    <th className="text-right p-3 font-semibold text-ink-muted">{t.ap_col_debt}</th>
                    <th className="text-center p-3 font-semibold text-ink-muted">{t.col_action}</th>
                  </tr>
                </thead>
                <tbody>
                  {selectedSupplierData?.purchases.slice((purchasePage - 1) * 50, purchasePage * 50).map(p => {
                    const debt = Number(p.payable_amount)
                    return (
                      <tr key={p.id} className="border-b hover:bg-surface-2">
                        <td className="p-3 text-xs text-ink-muted">
                          {new Date(p.created_at).toLocaleDateString()}<br/>
                          <span className="text-ink-muted">{new Date(p.created_at).toLocaleTimeString('en-US',{hour:'2-digit',minute:'2-digit'})}</span>
                        </td>
                        <td className="p-3">
                          <div className="space-y-1">
                            {(p.items || []).map((item, i) => (
                              <div key={i} className="flex items-center gap-1 text-xs">
                                <span className="font-medium text-ink">{(item.product as any)?.name || '-'}</span>
                                <span className="text-ink-muted">×</span>
                                <span className="text-info font-bold">{item.qty} {(item.product as any)?.unit || 'ခု'}</span>
                                <span className="text-ink-muted">@ K {Number(item.unit_price).toLocaleString()}</span>
                              </div>
                            ))}
                          </div>
                        </td>
                        <td className="p-3 text-right font-bold">K {Number(p.grand_total).toLocaleString()}</td>
                        <td className="p-3 text-right text-success">K {Number(p.amount_paid).toLocaleString()}</td>
                        <td className="p-3 text-right font-bold text-danger">K {debt.toLocaleString()}</td>
                        <td className="p-3 text-center">
                          {p.payment_enabled && debt > 0 && (
                            <button onClick={() => openPay(p)}
                              className="px-3 py-1 bg-orange-500 text-white rounded text-xs hover:bg-orange-600 min-h-11 transition-all active:scale-95">
                              {t.ap_pay_btn}
                            </button>
                          )}
                        </td>
                      </tr>
                    )
                  })}
                </tbody>
              </table>
              </div>
              <div className="flex items-center justify-between p-3 text-xs text-ink-muted">
                <span>ဝယ်ယူမှု {Math.min((purchasePage - 1) * 50 + 1, selectedSupplierData?.purchases.length || 0)}–{Math.min(purchasePage * 50, selectedSupplierData?.purchases.length || 0)} / {selectedSupplierData?.purchases.length || 0}</span>
                <div className="flex gap-2">
                  <button onClick={() => setPurchasePage(p => Math.max(1,p-1))} disabled={purchasePage===1} className="px-3 py-2 border border-line rounded disabled:opacity-40" >ယခင်</button>
                  <button onClick={() => setPurchasePage(p => Math.min(Math.ceil((selectedSupplierData?.purchases.length || 0)/50),p+1))} disabled={purchasePage>=Math.ceil((selectedSupplierData?.purchases.length || 0)/50)} className="px-3 py-2 border border-line rounded disabled:opacity-40" >နောက်</button>
                </div>
              </div>
            </div>

            {/* Payment History */}
            <div className="rounded-xl overflow-hidden">
              <div className="p-4 border-b bg-surface-2">
                <h2 className="font-bold text-ink-secondary">{t.ap_history}</h2>
              </div>
              <div className="overflow-x-auto"><table className="w-full text-sm min-w-[600px]">
                <thead className="bg-surface-2 border-b">
                  <tr>
                    <th className="text-left p-3 font-semibold text-ink-muted">{t.col_date}</th>
                    <th className="text-left p-3 font-semibold text-ink-muted">{t.ap_col_payment}</th>
                    <th className="text-left p-3 font-semibold text-ink-muted">{t.ap_notes}</th>
                    <th className="text-right p-3 font-semibold text-ink-muted">{t.col_amount}</th>
                  </tr>
                </thead>
                <tbody>
                  {filteredPayments.length === 0 ? (
                    <tr><td colSpan={4} className="text-center p-8 text-ink-muted">{t.no_data}</td></tr>
                  ) : filteredPayments.slice((paymentPage - 1) * 50, paymentPage * 50).map(p => (
                    <tr key={p.id} className="border-b hover:bg-surface-2">
                      <td className="p-3 text-xs text-ink-muted">{p.payment_date}</td>
                      <td className="p-3 text-xs">
                        {p.payment_method === 'cash' ? t.ap_cash : (p.bank_account as any)?.account_name || p.payment_method}
                      </td>
                      <td className="p-3 text-xs text-ink-muted">{p.notes || '-'}</td>
                      <td className="p-3 text-right font-bold text-danger">K {Number(p.amount).toLocaleString()}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
              </div>
              <div className="flex items-center justify-between p-3 text-xs text-ink-muted">
                <span>ပေးချေမှု {Math.min((paymentPage - 1) * 50 + 1, filteredPayments.length)}–{Math.min(paymentPage * 50, filteredPayments.length)} / {filteredPayments.length}</span>
                <div className="flex gap-2">
                  <button onClick={() => setPaymentPage(p => Math.max(1,p-1))} disabled={paymentPage===1} className="px-3 py-2 border border-line rounded disabled:opacity-40">ယခင်</button>
                  <button onClick={() => setPaymentPage(p => Math.min(Math.ceil(filteredPayments.length/50),p+1))} disabled={paymentPage>=Math.ceil(filteredPayments.length/50)} className="px-3 py-2 border border-line rounded disabled:opacity-40">နောက်</button>
                </div>
              </div>
            </div>
          </div>
        )}
      </div>

      {/* Pay Modal */}
      <ERPModal open={!!modal.open && !!modal.purchase}>{modal.open && modal.purchase && (
        <div className="fixed inset-0 bg-black bg-opacity-50 flex items-end md:items-center justify-center z-50 p-0 md:p-4">
          <div className="payment-task erp-mobile-form-sheet rounded-t-2xl md:rounded-xl p-4 md:p-6 w-full md:max-w-md shadow-xl max-h-[90vh] overflow-y-auto">
            <h2 className="text-lg font-bold mb-2">{t.ap_modal_title}</h2>
            <div className="bg-danger-bg rounded-lg p-3 mb-4 text-sm">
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
              <button onClick={() => { discardUnsubmittedRequest('erp2:ap:pending:' + (modal.purchase?.id || ''), requestKey); setModal({open:false,purchase:null}); setRequestKey(null); setMsg('') }} disabled={saving} className="flex-1 py-2 border border-line rounded-lg text-sm min-h-11 disabled:opacity-50">{t.btn_cancel}</button>
              <button onClick={handleSave} disabled={saving} className="flex-1 py-2 bg-orange-600 text-white rounded-lg text-sm disabled:opacity-50 min-h-11">
                {saving ? t.loading : t.ap_confirm_btn}
              </button>
            </div>
          </div>
        </div>
      )}</ERPModal>
    </AppLayout>
  )
}
