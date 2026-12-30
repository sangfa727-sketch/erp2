'use client'
import ERPModal from '@/components/ui/ERPModal'
import ERPSelect from '@/components/ui/ERPSelect'
import { useEffect, useRef, useState } from 'react'
import { usePagePermission } from '@/lib/use-page-permission'
import { createClient } from '@/lib/supabase'
import { getCompanyId } from '@/lib/getCompanyId'
import { getDb } from '@/lib/db'
import AppLayout from '@/components/layout/AppLayout'
import { useI18n } from '@/lib/i18n'
import { Undo2, CreditCard, Banknote, TriangleAlert } from 'lucide-react'
import Button from '@/components/ui/Button'
import { clearPendingRequest, discardUnsubmittedRequest, getPendingRequestKey, markPendingRequestAttempted } from '@/lib/idempotency'
import { MoneyFlowMethodPicker, MoneyFlowImpact } from '@/components/finance/MoneyFlowUX'

export default function SalesReturnPage() {
  const pageAccess = usePagePermission('sales_return')
  const supabase = createClient() // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS
  const { t } = useI18n()
  const tAny = t as any
  const [returns, setReturns] = useState<any[]>([])
  const [page, setPage] = useState(1)
  const [totalCount, setTotalCount] = useState(0)
  const [searchInput, setSearchInput] = useState('')
  const [appliedSearch, setAppliedSearch] = useState('')
  const fetchRequestRef = useRef(0)
  const [customers, setCustomers] = useState<any[]>([])
  const [banks, setBanks] = useState<any[]>([])
  const [customerLookupSearch, setCustomerLookupSearch] = useState('')
  const [customerLookupPage, setCustomerLookupPage] = useState(1)
  const [customerLookupTotal, setCustomerLookupTotal] = useState(0)
  const [customerLookupLoading, setCustomerLookupLoading] = useState(false)
  const [bankLookupSearch, setBankLookupSearch] = useState('')
  const [bankLookupPage, setBankLookupPage] = useState(1)
  const [bankLookupTotal, setBankLookupTotal] = useState(0)
  const [bankLookupLoading, setBankLookupLoading] = useState(false)
  const customerLookupRequestRef = useRef(0)
  const bankLookupRequestRef = useRef(0)
  const txnRequestRef = useRef(0)
  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState('')
  const [modal, setModal] = useState<any>(null)
  const [saving, setSaving] = useState(false)
  const [requestKey, setRequestKey] = useState<string | null>(null)
  const [msg, setMsg] = useState('')
  const [txnSearch, setTxnSearch] = useState('')
  const [txnResult, setTxnResult] = useState<any>(null)
  const [txnLoading, setTxnLoading] = useState(false)
  const modalOpen = Boolean(modal)
  const selectedCustomerId = modal?.customer_id || ''
  const selectedBankAccountId = modal?.bank_account_id || ''
  const refundMethod = modal?.refund_method || ''

  const fetchAll = async (showLoading = true, requestedPage = page, requestedSearch = appliedSearch) => {
    if (!pageAccess.ready || !pageAccess.allowed) { setLoading(false); return }
    const requestId = ++fetchRequestRef.current
    if (showLoading) setLoading(true)
    setLoadError('')
    try {
      const cid = await getCompanyId()
      if (!cid) {
        if (requestId !== fetchRequestRef.current) return
        setReturns([]); setTotalCount(0)
        setLoadError('Company အချက်အလက် မရရှိပါ။ ပြန်လည် Login ဝင်ပြီး စစ်ဆေးပါ။')
        return
      }
      const { data: returnPage, error: returnError } = await supabase.rpc('rpc_sales_returns_page_v1', {
        p_company_id: cid, p_search: requestedSearch, p_page: requestedPage, p_page_size: 50,
      })
      if (returnError) throw returnError
      if (await getCompanyId() !== cid) throw new Error('Active company changed during Sales Return refresh')
      if (requestId !== fetchRequestRef.current) return
      const rows = Array.isArray(returnPage?.returns) ? returnPage.returns : []
      setReturns(rows); setTotalCount(Number(returnPage?.total_count || 0))
      if (rows.length === 0 && requestedPage > 1) setPage(requestedPage - 1)
    } catch (error) {
      console.error('[Sales Return] load failed:', error)
      if (requestId !== fetchRequestRef.current) return
      setReturns([]); setTotalCount(0)
      setLoadError('Sales Return အချက်အလက် ရယူ၍မရပါ။ ခဏအကြာ ပြန်ကြိုးစားပါ။')
    } finally {
      if (requestId === fetchRequestRef.current && showLoading) setLoading(false)
    }
  }

  useEffect(() => {
    const timer = window.setTimeout(() => { setPage(1); setAppliedSearch(searchInput.trim()) }, 250)
    return () => window.clearTimeout(timer)
  }, [searchInput])

  useEffect(() => {
    if (!pageAccess.ready || !pageAccess.allowed) {
      fetchRequestRef.current += 1
      customerLookupRequestRef.current += 1
      bankLookupRequestRef.current += 1
      txnRequestRef.current += 1
      setReturns([]); setTotalCount(0); setCustomers([]); setBanks([])
      setModal(null); setTxnResult(null); setRequestKey(null)
      setLoading(false); setCustomerLookupLoading(false); setBankLookupLoading(false); setTxnLoading(false)
      setLoadError(''); setMsg('')
      return
    }
    void fetchAll(true, page, appliedSearch)
  }, [page, appliedSearch, pageAccess.ready, pageAccess.allowed])

  useEffect(() => {
    if (!pageAccess.ready || !pageAccess.allowed || !modalOpen) return
    const timer = window.setTimeout(async () => {
      const requestId = ++customerLookupRequestRef.current
      setCustomerLookupLoading(true)
      try {
        const cid = await getCompanyId()
        if (!cid) throw new Error('Missing company context')
        const { data, error } = await supabase.rpc('rpc_sales_return_lookup_v1', {
          p_company_id: cid, p_lookup_kind: 'customers', p_search: customerLookupSearch.trim(),
          p_page: customerLookupPage, p_page_size: 50, p_selected_id: selectedCustomerId || null,
        })
        if (error) throw error
        if (await getCompanyId() !== cid) throw new Error('Active company changed during customer lookup')
        if (requestId !== customerLookupRequestRef.current) return
        const items = Array.isArray(data?.items) ? data.items : []
        const selected = data?.selected_item ? [data.selected_item] : []
        setCustomers(previous => {
          const base = customerLookupPage === 1 ? [] : previous
          return Array.from(new Map([...base, ...selected, ...items].map(item => [item.id, item])).values())
        })
        setCustomerLookupTotal(Number(data?.total_count || 0))
      } catch (error) {
        if (requestId === customerLookupRequestRef.current) {
          console.error('[Sales Return] customer lookup failed:', error)
          setCustomers([]); setCustomerLookupTotal(0)
        }
      } finally {
        if (requestId === customerLookupRequestRef.current) setCustomerLookupLoading(false)
      }
    }, 250)
    return () => { window.clearTimeout(timer); customerLookupRequestRef.current += 1 }
  }, [pageAccess.ready, pageAccess.allowed, modalOpen, customerLookupSearch, customerLookupPage, selectedCustomerId])

  useEffect(() => {
    if (!pageAccess.ready || !pageAccess.allowed || !modalOpen || refundMethod !== 'cash') return
    const timer = window.setTimeout(async () => {
      const requestId = ++bankLookupRequestRef.current
      setBankLookupLoading(true)
      try {
        const cid = await getCompanyId()
        if (!cid) throw new Error('Missing company context')
        const { data, error } = await supabase.rpc('rpc_sales_return_lookup_v1', {
          p_company_id: cid, p_lookup_kind: 'banks', p_search: bankLookupSearch.trim(),
          p_page: bankLookupPage, p_page_size: 50, p_selected_id: selectedBankAccountId || null,
        })
        if (error) throw error
        if (await getCompanyId() !== cid) throw new Error('Active company changed during bank lookup')
        if (requestId !== bankLookupRequestRef.current) return
        const items = Array.isArray(data?.items) ? data.items : []
        const selected = data?.selected_item ? [data.selected_item] : []
        setBanks(previous => {
          const base = bankLookupPage === 1 ? [] : previous
          return Array.from(new Map([...base, ...selected, ...items].map(item => [item.id, item])).values())
        })
        setBankLookupTotal(Number(data?.total_count || 0))
      } catch (error) {
        if (requestId === bankLookupRequestRef.current) {
          console.error('[Sales Return] bank lookup failed:', error)
          setBanks([]); setBankLookupTotal(0)
        }
      } finally {
        if (requestId === bankLookupRequestRef.current) setBankLookupLoading(false)
      }
    }, 250)
    return () => { window.clearTimeout(timer); bankLookupRequestRef.current += 1 }
  }, [pageAccess.ready, pageAccess.allowed, modalOpen, refundMethod, selectedBankAccountId, bankLookupSearch, bankLookupPage])

  const searchTxn = async () => {
    if (!pageAccess.ready || !pageAccess.allowed || !txnSearch.trim() || txnLoading) return
    const requestId = ++txnRequestRef.current
    setTxnLoading(true)
    setTxnResult(null)
    setMsg('')
    try {
      const cid = await getCompanyId()
      if (!cid) throw new Error('Missing company context')
      const { data, error } = await supabase
        .from('transactions')
        .select('id,total_amount,amount_received,created_at,customer_id,customer:customer_id(contact_name),items:transaction_items(product_id,quantity,unit_price,product:product_id(name,unit))')
        .eq('company_id', cid)
        .ilike('id', txnSearch.trim()+'%')
        .maybeSingle()
      if (error) throw error
      if (requestId !== txnRequestRef.current || !pageAccess.ready || !pageAccess.allowed) return
      setTxnResult(data)
      if (data) {
        setModal((prev: any) => ({
          ...prev,
          original_transaction_id: data.id,
          customer_id: data.customer_id||'',
          items: (data.items||[]).map((i:any) => ({
            product_id: i.product_id,
            product_name: i.product?.name,
            unit: i.product?.unit,
            original_qty: i.quantity,
            return_qty: i.quantity,
            unit_price: i.unit_price,
          })),
          total_amount: data.total_amount,
        }))
      } else {
        setMsg('သက်ဆိုင်ရာ Sale မှတ်တမ်း မတွေ့ပါ')
      }
    } catch (error) {
      console.error('[Sales Return] transaction lookup failed:', error)
      if (requestId === txnRequestRef.current && pageAccess.ready && pageAccess.allowed) {
        setMsg('Sale မှတ်တမ်း ရှာမတွေ့ပါ။ နံပါတ်ကို စစ်ဆေးပြီး ပြန်ကြိုးစားပါ။')
      }
    } finally {
      if (requestId === txnRequestRef.current && pageAccess.ready && pageAccess.allowed) {
        setTxnLoading(false)
      }
    }
  }

  const openNew = () => {
    if (!pageAccess.ready || !pageAccess.allowed) return
    setTxnSearch(''); setTxnResult(null)
    setCustomers([]); setBanks([])
    setCustomerLookupSearch(''); setCustomerLookupPage(1)
    setBankLookupSearch(''); setBankLookupPage(1)
    setRequestKey(null)
    setModal({ original_transaction_id:'', customer_id:'', items:[], total_amount:0, refund_method:'credit', bank_account_id:'', note:'' })
  }

  const calcTotal = (items: any[]) =>
    items.reduce((s:number,i:any) => s+(Number(i.return_qty)*Number(i.unit_price)),0)

  const save = async () => {
    if (!pageAccess.ready || !pageAccess.allowed || !modal || saving) return
    if (!pageAccess.canActNow()) return
    if (modal.refund_method === 'credit' && !modal.customer_id) {
      setMsg('✗ ' + tAny.sr_customer_required); return
    }
    if (modal.items.length === 0) {
      setMsg('✗ Return items are required'); return
    }
    setSaving(true); setMsg('')
    const total = calcTotal(modal.items)
    const storageKey = 'erp2:sales-return:pending'
    const requestPayload = {
      p_original_transaction_id: modal.original_transaction_id || null,
      p_customer_id: modal.customer_id || null,
      p_items: modal.items,
      p_total_amount: total,
      p_refund_method: modal.refund_method,
      p_bank_account_id: modal.refund_method === 'cash' ? (modal.bank_account_id || null) : null,
      p_note: modal.note || null,
    }
    let idempotencyKey: string
    try {
      idempotencyKey = await getPendingRequestKey(storageKey, requestPayload)
      if (!pageAccess.canActNow()) {
        discardUnsubmittedRequest(storageKey, idempotencyKey)
        throw new Error('Sales Return permission changed before posting')
      }
    } catch (error) {
      setMsg('✗ ' + (error instanceof Error ? error.message : 'Secure request key unavailable'))
      setSaving(false); return
    }
    if (!pageAccess.canActNow()) {
      discardUnsubmittedRequest(storageKey, idempotencyKey)
      setSaving(false)
      return
    }
    setRequestKey(idempotencyKey)
    markPendingRequestAttempted(storageKey, idempotencyKey)
    try {
      const { error } = await supabase.rpc('rpc_record_sales_return_v2', {
        p_idempotency_key: idempotencyKey,
        ...requestPayload,
      })
      if (error) throw error
      setModal(null)
      setRequestKey(null)
      clearPendingRequest(storageKey, idempotencyKey)
      if (pageAccess.canActNow()) {
        await fetchAll()
        setMsg('✓ ' + tAny.sr_saved)
        window.setTimeout(() => setMsg(''), 3000)
      }
    } catch (error) {
      console.error('[Sales Return] save failed:', error)
      setMsg('✗ Sales Return သိမ်းဆည်းမှု အတည်မပြုနိုင်ပါ။ ထပ်မံမလုပ်ဆောင်မီ မှတ်တမ်းကို ပြန်စစ်ပါ။')
    } finally {
      setSaving(false)
    }
  }

  if (!pageAccess.ready) return <AppLayout><div role="status" className="p-6 text-sm text-ink-muted">လုပ်ပိုင်ခွင့် စစ်ဆေးနေပါသည်…</div></AppLayout>
  if (!pageAccess.allowed) return <AppLayout><div role="alert" className="p-6 text-sm text-danger">ဤစာမျက်နှာကို ကြည့်ရှုရန် သက်ဆိုင်ရာ Permission မရှိပါ။</div></AppLayout>

  return (
    <AppLayout>
      <div className="p-4 md:p-6 max-w-6xl mx-auto">
        <div className="flex items-center justify-between mb-6">
          <div>
            <h1 className="text-xl md:text-2xl font-bold text-ink"><Undo2 className="inline w-6 h-6 mr-1.5 align-[-3px]" />{tAny.page_sales_return}</h1>
          </div>
          <Button variant="primary" size="md" onClick={openNew}>
            {tAny.sr_return}
          </Button>
        </div>

        {loadError && <div role="alert" className="mb-4 rounded-xl border border-danger-border bg-danger-bg px-4 py-3 text-sm text-danger">{loadError}</div>}
        {msg && <p className={'mb-4 text-sm '+(msg.includes('✓')?'text-success':'text-danger')}>{msg}</p>}
        <div className="mb-4 flex flex-col sm:flex-row gap-3 sm:items-center sm:justify-between">
          <input value={searchInput} onChange={e => setSearchInput(e.target.value)} maxLength={100}
            placeholder="Return ID, original voucher, customer name ဖြင့်ရှာရန်"
            className="w-full sm:max-w-md p-2.5 border rounded-xl text-sm bg-surface-1" aria-label="Search Sales Returns" />
          <p className="text-xs text-ink-muted">စုစုပေါင်း {totalCount.toLocaleString()} ခု</p>
        </div>

        {loading ? (
          <div className="text-center py-20 text-ink-muted">Loading...</div>
        ) : (
          <>
            {/* Mobile Card View */}
            <div className="md:hidden space-y-3">
              {returns.length===0 ? (
                <p className="text-center py-12 text-ink-muted">{tAny.sr_no_records}</p>
              ) : returns.map(r => (
                <div key={r.id} className="bg-surface-1 rounded-xl shadow-sm p-4 border-l-4 border-blue-400">
                  <div className="flex justify-between items-start mb-2">
                    <div>
                      <p className="font-bold text-ink">{r.customer_name}</p>
                      <p className="text-xs text-ink-muted">{new Date(r.created_at).toLocaleDateString()}</p>
                    </div>
                    <p className="font-bold text-info">{Number(r.total_amount).toLocaleString()} Ks</p>
                  </div>
                  <div className="flex justify-between items-center">
                    <span className="font-mono text-xs text-ink-muted">#{r.id.slice(0,8).toUpperCase()}</span>
                    <span className={`px-2 py-1 rounded-full text-xs font-medium ${r.refund_method==='credit'?'bg-info-bg text-info':'bg-success-bg text-success'}`}>
                      {r.refund_method==='credit' ? <><CreditCard className="inline w-3.5 h-3.5 mr-1" />{tAny.sr_credit}</> : <><Banknote className="inline w-3.5 h-3.5 mr-1" />{tAny.sr_cash}</>}
                    </span>
                  </div>
                  {r.original_transaction_id && (
                    <p className="text-xs text-blue-500 mt-1">{tAny.sr_original_voucher}: #{r.original_transaction_id.slice(0,8).toUpperCase()}</p>
                  )}
                </div>
              ))}
            </div>
            {/* Desktop Table */}
            <div className="hidden md:block bg-surface-1 rounded-2xl shadow-sm overflow-x-auto">
              <table className="w-full text-sm min-w-[600px]">
                <thead className="bg-surface-2 border-b">
                  <tr>
                    <th className="text-left p-4 font-semibold text-ink-muted">{tAny.sr_return_hash}</th>
                    <th className="text-left p-4 font-semibold text-ink-muted">{tAny.sr_original_voucher}</th>
                    <th className="text-left p-4 font-semibold text-ink-muted">{tAny.sr_customer}</th>
                    <th className="text-right p-4 font-semibold text-ink-muted">{tAny.sr_total}</th>
                    <th className="text-left p-4 font-semibold text-ink-muted">{tAny.sr_refund_method}</th>
                    <th className="text-left p-4 font-semibold text-ink-muted">{tAny.dmg_date}</th>
                  </tr>
                </thead>
                <tbody>
                  {returns.length===0 && (
                    <tr><td colSpan={6} className="text-center py-12 text-ink-muted">{tAny.sr_no_records}</td></tr>
                  )}
                  {returns.map(r => (
                    <tr key={r.id} className="border-b hover:bg-surface-2">
                      <td className="p-4 font-mono text-xs text-ink-muted">{r.id.slice(0,8).toUpperCase()}</td>
                      <td className="p-4 font-mono text-xs text-info">{r.original_transaction_id?r.original_transaction_id.slice(0,8).toUpperCase():'-'}</td>
                      <td className="p-4 font-medium">{r.customer_name}</td>
                      <td className="p-4 text-right font-medium">{Number(r.total_amount).toLocaleString()} Ks</td>
                      <td className="p-4">
                        <span className={`px-2 py-1 rounded-full text-xs font-medium ${r.refund_method==='credit'?'bg-info-bg text-info':'bg-success-bg text-success'}`}>
                          {r.refund_method==='credit' ? <><CreditCard className="inline w-3.5 h-3.5 mr-1" />{tAny.sr_credit}</> : <><Banknote className="inline w-3.5 h-3.5 mr-1" />{tAny.sr_cash}</>}
                        </span>
                      </td>
                      <td className="p-4 text-ink-muted text-xs">{new Date(r.created_at).toLocaleDateString()}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            <div className="mt-4 flex items-center justify-between gap-3">
              <p className="text-xs text-ink-muted">စာမျက်နှာ {page} / {Math.max(1, Math.ceil(totalCount / 50))}</p>
              <div className="flex gap-2">
                <Button variant="secondary" size="md" onClick={() => setPage(current => Math.max(1, current - 1))} disabled={page <= 1 || loading}>ရှေ့စာမျက်နှာ</Button>
                <Button variant="secondary" size="md" onClick={() => setPage(current => current + 1)} disabled={loading || page >= Math.max(1, Math.ceil(totalCount / 50))}>နောက်စာမျက်နှာ</Button>
              </div>
            </div>
          </>
        )}
      </div>

      <ERPModal open={!!modal}>{modal && (
        <div className="fixed inset-0 bg-black/50 flex items-end md:items-center justify-center z-50 p-0 md:p-4">
          <div className="erp-mobile-form-sheet bg-surface-1 rounded-t-2xl md:rounded-2xl p-5 md:p-6 w-full md:max-w-2xl shadow-2xl max-h-[90vh] overflow-y-auto">
            <div className="flex items-center justify-between mb-5">
              <h2 className="font-bold text-lg"><Undo2 className="inline w-5 h-5 mr-1.5 align-[-2px]" />{tAny.sr_modal_title}</h2>
              <button onClick={() => !saving && setModal(null)} disabled={saving} className="min-h-11 min-w-11 rounded-xl flex items-center justify-center text-ink-muted disabled:opacity-50 hover:bg-surface-2 hover:text-ink text-xl" aria-label="Close">✕</button>
            </div>

            <div className="mb-4 p-4 bg-info-bg rounded-xl">
              <label className="text-xs font-medium text-ink-muted mb-2 block">{tAny.sr_search_voucher}</label>
              <div className="flex gap-2">
                <input value={txnSearch} onChange={e=>setTxnSearch(e.target.value)}
                  onKeyDown={e=>e.key==='Enter'&&searchTxn()}
                  className="flex-1 p-2 border rounded-xl text-sm" placeholder={tAny.sr_search_placeholder}/>
                <Button variant="primary" size="md" onClick={searchTxn} disabled={txnLoading}>
                  {txnLoading?'...':tAny.sr_search_btn}
                </Button>
              </div>
              {txnResult && (
                <div className="mt-2 p-2 bg-surface-1 rounded-lg border border-info-border text-xs">
                  ✓ {tAny.sr_voucher_found_msg}: {txnResult.customer?.contact_name} | Total: {Number(txnResult.total_amount).toLocaleString()} Ks
                </div>
              )}
              {txnSearch && !txnResult && !txnLoading && (
                <p className="mt-2 text-xs text-danger">{tAny.sr_voucher_not_found}</p>
              )}
            </div>

            <div className="space-y-4">
              <div>
                <label className="text-xs font-medium text-ink-muted mb-1 block">{tAny.sr_customer}{modal.refund_method === 'credit' ? ' *' : ' (Cash refund တွင် မလိုအပ်ပါ)'}</label>
                <input value={customerLookupSearch} onChange={e=>{setCustomerLookupSearch(e.target.value);setCustomerLookupPage(1)}}
                  maxLength={100} placeholder="Customer အမည်ဖြင့်ရှာရန်"
                  className="w-full mb-2 p-2 border rounded-xl text-sm bg-surface-1" aria-label="Search customers" />
                <ERPSelect value={modal.customer_id} onChange={e=>setModal({...modal,customer_id:e.target.value})}
                  className="w-full p-2 border rounded-xl text-sm">
                  <option value="">{tAny.sr_select}</option>
                  {customers.map(c=><option key={c.id} value={c.id}>{c.contact_name}</option>)}
                </ERPSelect>
                <div className="mt-2 flex items-center justify-between text-xs text-ink-muted">
                  <span>{customerLookupTotal.toLocaleString()} Customers {customerLookupLoading ? '· Loading...' : ''}</span>
                  {customerLookupPage < Math.max(1, Math.ceil(customerLookupTotal / 50)) && (
                    <Button variant="secondary" size="sm" onClick={()=>setCustomerLookupPage(current=>current+1)} disabled={customerLookupLoading}>နောက်ထပ် ၅၀ ခု</Button>
                  )}
                </div>
              </div>

              {modal.items.length>0 && (
                <div>
                  <label className="text-xs font-medium text-ink-muted mb-2 block">{tAny.sr_return}</label>
                  <div className="space-y-2">
                    {modal.items.map((item:any,idx:number) => (
                      <div key={idx} className="flex items-center gap-3 p-3 bg-surface-2 rounded-xl">
                        <div className="flex-1">
                          <p className="text-sm font-medium">{item.product_name} <span className="text-xs text-ink-muted">({item.unit})</span></p>
                          <p className="text-xs text-ink-muted">{tAny.sr_unit_price}: {Number(item.unit_price).toLocaleString()} Ks</p>
                        </div>
                        <div className="w-24">
                          <label className="text-xs text-ink-muted block mb-1">{tAny.sr_return_qty}</label>
                          <input type="number" value={item.return_qty}
                            min={0} max={item.original_qty}
                            onChange={e=>{
                              const ni=[...modal.items]
                              ni[idx]={...item,return_qty:e.target.value}
                              setModal({...modal,items:ni,total_amount:calcTotal(ni)})
                            }}
                            className="w-full p-1.5 border rounded-lg text-sm text-center"/>
                        </div>
                        <div className="text-right w-24">
                          <p className="text-xs text-ink-muted">{tAny.sr_subtotal}</p>
                          <p className="text-sm font-medium">{(Number(item.return_qty)*Number(item.unit_price)).toLocaleString()}</p>
                        </div>
                      </div>
                    ))}
                  </div>
                  <div className="mt-3 p-3 bg-info-bg rounded-xl flex justify-between items-center">
                    <span className="text-sm font-medium text-ink-secondary">{tAny.sr_return_total}</span>
                    <span className="text-lg font-bold text-info">{calcTotal(modal.items).toLocaleString()} Ks</span>
                  </div>
                </div>
              )}

              <MoneyFlowMethodPicker
                value={modal.refund_method}
                onChange={(value) => setModal({...modal, refund_method: value})}
                title={tAny.sr_refund_label}
                options={[
                  { value:'credit', icon:<CreditCard className="w-4 h-4" />, label:tAny.sr_credit, description:tAny.sr_credit_desc },
                  { value:'cash', icon:<Banknote className="w-4 h-4" />, label:tAny.sr_cash, description:tAny.sr_cash_desc },
                ]}
              />

              {modal.refund_method==='cash' && (
                <div className="space-y-2">
                  <label className="text-xs font-medium text-ink-muted block">Cash/Bank Account *</label>
                  <input value={bankLookupSearch} onChange={e=>{setBankLookupSearch(e.target.value);setBankLookupPage(1)}}
                    maxLength={100} placeholder="Bank Account အမည်ဖြင့်ရှာရန်"
                    className="w-full mb-2 p-2 border rounded-xl text-sm bg-surface-1" aria-label="Search bank accounts" />
                  <ERPSelect value={modal.bank_account_id} onChange={e=>setModal({...modal,bank_account_id:e.target.value})}
                    className="w-full min-h-11 p-2.5 border rounded-xl text-sm bg-surface-1">
                    <option value="">{tAny.sr_select}</option>
                    {banks.map(b=><option key={b.id} value={b.id}>{b.account_name}</option>)}
                  </ERPSelect>
                  <div className="mt-2 flex items-center justify-between text-xs text-ink-muted">
                    <span>{bankLookupTotal.toLocaleString()} Accounts {bankLookupLoading ? '· Loading...' : ''}</span>
                    {bankLookupPage < Math.max(1, Math.ceil(bankLookupTotal / 50)) && (
                      <Button variant="secondary" size="sm" onClick={()=>setBankLookupPage(current=>current+1)} disabled={bankLookupLoading}>နောက်ထပ် ၅၀ ခု</Button>
                    )}
                  </div>
                  <p className="text-xs text-orange-500"><TriangleAlert className="inline w-3.5 h-3.5 mr-1" />{tAny.sr_cash_warning}: {calcTotal(modal.items).toLocaleString()} Ks</p>
                </div>
              )}

              {modal.refund_method==='credit' && modal.customer_id && (
                <div className="p-3 bg-info-bg rounded-xl text-xs text-info">
                  <CreditCard className="inline w-3.5 h-3.5 mr-1" />{tAny.sr_credit_note}: {calcTotal(modal.items).toLocaleString()} Ks
                </div>
              )}

              <MoneyFlowImpact
                direction="out"
                amount={calcTotal(modal.items)}
                routeLabel={modal.refund_method==='credit' ? tAny.sr_credit : tAny.sr_cash}
                accountLabel={modal.refund_method==='cash'
                  ? (banks.find((b:any) => b.id === modal.bank_account_id)?.account_name || tAny.sr_select)
                  : (modal.customer_id ? (customers.find((c:any) => c.id === modal.customer_id)?.contact_name || tAny.customers) : undefined)}
                helper={modal.refund_method==='cash'
                  ? tAny.money_refund_cash_helper
                  : tAny.money_refund_credit_helper}
              />

              <div>
                <label className="text-xs font-medium text-ink-muted mb-1 block">{tAny.sr_note}</label>
                <textarea value={modal.note} onChange={e=>setModal({...modal,note:e.target.value})}
                  className="w-full p-2 border rounded-xl text-sm" rows={2}/>
              </div>
            </div>

            <div className="flex gap-2 mt-5">
              <button onClick={()=>{ discardUnsubmittedRequest('erp2:sales-return:pending', requestKey); setModal(null); setRequestKey(null) }} disabled={saving} className="flex-1 py-2 border border-line rounded-xl text-sm min-h-11 disabled:opacity-50">{tAny.sr_cancel}</button>
              <Button variant="primary" size="md" onClick={save} disabled={saving} className="flex-1">
                {saving?tAny.sr_saving:tAny.sr_save}
              </Button>
            </div>
          </div>
        </div>
      )}</ERPModal>
    </AppLayout>
  )
}
