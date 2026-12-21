'use client'

import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { AlertTriangle, CheckCircle2, ChevronDown, RefreshCw, Settings2 } from 'lucide-react'
import { createClient } from '@/lib/supabase'
import { getCompanyId } from '@/lib/getCompanyId'
import { clearPendingRequest, getPendingRequestKey, markPendingRequestAttempted } from '@/lib/idempotency'

type QueueItem = {
  cost_line_id: string
  legacy_shipment_id: string
  cost_code: string
  description: string
  amount: number | string
  currency_code: string
  incurred_at: string
  transaction_date: string
  capitalization_class: string
  approval_status: string
  posting_status: string
  payee_contact_id: string | null
  payee_name: string | null
  functional_amount: number | string | null
  functional_currency_code: string | null
  fx_rate: number | string | null
  fx_rate_id: string | null
  fx_conversion_snapshot_id: string | null
  submitted_at: string | null
  reviewed_at: string | null
  rejection_reason: string | null
  shipment_ref_type: string | null
  purchase_id: string | null
  shipment_status: string
  shipment_total_charge: number | string
  shipment_currency_code: string
  last_event_type: string | null
  integrity_status: string
}

type QueueCursor = { incurred_at: string; cost_line_id: string }
type SupplierCursor = { name: string; id: string }
type FxCursor = { effective_date: string; id: string }
type Supplier = { id: string; name: string }
type FxRate = {
  id: string
  source_currency_code: string
  functional_currency_code: string
  effective_date: string
  rate: number | string
  rate_source: string
}

const formatMoney = (value: number | string, currency: string) =>
  `${Number(value || 0).toLocaleString(undefined, { maximumFractionDigits: 6 })} ${currency}`

const localDate = (value: string) => {
  const date = new Date(value)
  return Number.isNaN(date.getTime()) ? '' : new Intl.DateTimeFormat('en-CA').format(date)
}

export default function LegacyShipmentFinanceQueue() {
  const supabase = useMemo(() => createClient(), [])
  const loadedCompanyId = useRef<string | null>(null)
  const [items, setItems] = useState<QueueItem[]>([])
  const [suppliers, setSuppliers] = useState<Supplier[]>([])
  const [supplierSearch, setSupplierSearch] = useState('')
  const [supplierCursor, setSupplierCursor] = useState<SupplierCursor | null>(null)
  const [supplierHasMore, setSupplierHasMore] = useState(false)
  const [loadingSuppliers, setLoadingSuppliers] = useState(false)
  const supplierRequestSeq = useRef(0)
  const [rates, setRates] = useState<FxRate[]>([])
  const [fxCursor, setFxCursor] = useState<FxCursor | null>(null)
  const [fxHasMore, setFxHasMore] = useState(false)
  const [loadingRates, setLoadingRates] = useState(false)
  const fxRequestSeq = useRef(0)
  const [functionalCurrency, setFunctionalCurrency] = useState('')
  const [selectedId, setSelectedId] = useState('')
  const [payeeId, setPayeeId] = useState('')
  const [classification, setClassification] = useState<'operating_expense' | 'capitalizable'>('operating_expense')
  const [rateId, setRateId] = useState('')
  const [loading, setLoading] = useState(true)
  const [loadingMore, setLoadingMore] = useState(false)
  const [hasMore, setHasMore] = useState(false)
  const [nextCursor, setNextCursor] = useState<QueueCursor | null>(null)
  const [saving, setSaving] = useState(false)
  const [error, setError] = useState('')
  const [notice, setNotice] = useState('')

  const load = useCallback(async () => {
    supplierRequestSeq.current += 1
    fxRequestSeq.current += 1
    setLoadingSuppliers(false)
    setLoadingRates(false)
    setLoading(true)
    setError('')
    try {
      const companyBefore = await getCompanyId()
      if (!companyBefore) {
        loadedCompanyId.current = null
        setItems([])
        setSuppliers([])
        setRates([])
        setFunctionalCurrency('')
        setHasMore(false)
        setNextCursor(null)
        setSelectedId('')
        return
      }
      const { data, error: rpcError } = await supabase.rpc('rpc_legacy_shipment_finance_queue_v1', {
        p_limit: 250,
        p_after_incurred_at: null,
        p_after_cost_line_id: null,
      })
      if (rpcError) throw rpcError
      const companyAfter = await getCompanyId()
      if (companyAfter !== companyBefore) throw new Error('Active company changed during Finance Queue refresh')
      const firstPage = ((data as any)?.items || []) as QueueItem[]
      loadedCompanyId.current = companyBefore
      setSelectedId('')
      setItems(firstPage)
      setNextCursor(((data as any)?.next_cursor || null) as QueueCursor | null)
      setHasMore(Boolean((data as any)?.has_more))
      setSuppliers([])
      setRates([])
      setSupplierCursor(null)
      setSupplierHasMore(false)
      setFxCursor(null)
      setFxHasMore(false)
      setFunctionalCurrency(String((data as any)?.functional_currency_code || ''))
    } catch (cause) {
      loadedCompanyId.current = null
      const code = typeof (cause as any)?.code === 'string' ? (cause as any).code : 'UNKNOWN'
      setItems([])
      setSuppliers([])
      setRates([])
      setSupplierCursor(null)
      setSupplierHasMore(false)
      setFxCursor(null)
      setFxHasMore(false)
      setFunctionalCurrency('')
      setHasMore(false)
      setNextCursor(null)
      setSelectedId('')
      setError(`Legacy Shipment Finance Queue ကို ရယူ၍မရပါ။ (Error Code: ${code})`)
    } finally {
      setLoading(false)
    }
  }, [supabase])

  useEffect(() => { void load() }, [load])

  const loadMore = async () => {
    if (loadingMore || loading || !hasMore) return
    setLoadingMore(true)
    setError('')
    try {
      const companyBefore = await getCompanyId()
      if (!companyBefore) throw new Error('No active company')
      if (loadedCompanyId.current !== companyBefore) {
        setItems([])
        setSuppliers([])
        setRates([])
        setFunctionalCurrency('')
        setSelectedId('')
        setNextCursor(null)
        setHasMore(false)
        await load()
        return
      }
      if (!nextCursor) throw new Error('Finance Queue pagination cursor is missing')
      const { data, error: rpcError } = await supabase.rpc('rpc_legacy_shipment_finance_queue_v1', {
        p_limit: 250,
        p_after_incurred_at: nextCursor?.incurred_at || null,
        p_after_cost_line_id: nextCursor?.cost_line_id || null,
      })
      if (rpcError) throw rpcError
      const companyAfter = await getCompanyId()
      if (companyAfter !== companyBefore) {
        loadedCompanyId.current = null
        setItems([])
        setSuppliers([])
        setRates([])
        setFunctionalCurrency('')
        setSelectedId('')
        setNextCursor(null)
        setHasMore(false)
        throw new Error('Active company changed during Finance Queue pagination')
      }
      const batch = ((data as any)?.items || []) as QueueItem[]
      setItems(batch)
      setSelectedId('')
      setNextCursor(((data as any)?.next_cursor || null) as QueueCursor | null)
      setHasMore(Boolean((data as any)?.has_more) && batch.length > 0)
    } catch (cause) {
      const code = typeof (cause as any)?.code === 'string' ? (cause as any).code : 'UNKNOWN'
      setError(`Finance Queue အချက်အလက်ထပ်မံရယူ၍မရပါ။ (Error Code: ${code})`)
    } finally {
      setLoadingMore(false)
    }
  }

  const selectedItem = items.find(item => item.cost_line_id === selectedId) || null

  const loadSuppliers = useCallback(async (search: string, cursor: SupplierCursor | null = null, append = false) => {
    const requestSeq = ++supplierRequestSeq.current
    setLoadingSuppliers(true)
    try {
      const companyBefore = await getCompanyId()
      if (!companyBefore || loadedCompanyId.current !== companyBefore) throw new Error('Active company changed')
      const { data, error: rpcError } = await supabase.rpc('rpc_legacy_shipment_finance_suppliers_v1', {
        p_search: search.trim() || null,
        p_limit: 50,
        p_after_name: cursor?.name || null,
        p_after_id: cursor?.id || null,
      })
      if (rpcError) throw rpcError
      const companyAfter = await getCompanyId()
      if (requestSeq !== supplierRequestSeq.current) return
      if (companyAfter !== companyBefore) throw new Error('Active company changed')
      const page = ((data as any)?.items || []) as Supplier[]
      setSuppliers(current => append ? [...current, ...page] : page)
      setSupplierCursor(((data as any)?.next_cursor || null) as SupplierCursor | null)
      setSupplierHasMore(Boolean((data as any)?.has_more))
    } catch {
      if (requestSeq === supplierRequestSeq.current) {
        setSuppliers([])
        setSupplierCursor(null)
        setSupplierHasMore(false)
        setError('Supplier စာရင်းကို လုံခြုံစွာရယူ၍မရပါ။ ပြန်လည်ရှာဖွေပါ။')
      }
    } finally {
      if (requestSeq === supplierRequestSeq.current) setLoadingSuppliers(false)
    }
  }, [supabase])

  useEffect(() => {
    if (!selectedId) return
    const handle = setTimeout(() => { void loadSuppliers(supplierSearch) }, 250)
    return () => clearTimeout(handle)
  }, [selectedId, supplierSearch, loadSuppliers])

  const loadFxRates = useCallback(async (item: QueueItem, cursor: FxCursor | null = null, append = false) => {
    const requestSeq = ++fxRequestSeq.current
    setLoadingRates(true)
    try {
      const companyBefore = await getCompanyId()
      if (!companyBefore || loadedCompanyId.current !== companyBefore) throw new Error('Active company changed')
      const { data, error: rpcError } = await supabase.rpc('rpc_legacy_shipment_finance_fx_rates_v1', {
        p_source_currency_code: item.currency_code,
        p_transaction_date: item.transaction_date || localDate(item.incurred_at),
        p_limit: 50,
        p_after_effective_date: cursor?.effective_date || null,
        p_after_id: cursor?.id || null,
      })
      if (rpcError) throw rpcError
      const companyAfter = await getCompanyId()
      if (requestSeq !== fxRequestSeq.current) return
      if (companyAfter !== companyBefore) throw new Error('Active company changed')
      const page = ((data as any)?.items || []) as FxRate[]
      setRates(current => append ? [...current, ...page] : page)
      setFxCursor(((data as any)?.next_cursor || null) as FxCursor | null)
      setFxHasMore(Boolean((data as any)?.has_more))
    } catch {
      if (requestSeq === fxRequestSeq.current) {
        setRates([])
        setFxCursor(null)
        setFxHasMore(false)
        setError('Transaction Date နှင့်ကိုက်ညီသော Approved FX Rate ကို ရယူ၍မရပါ။')
      }
    } finally {
      if (requestSeq === fxRequestSeq.current) setLoadingRates(false)
    }
  }, [supabase])

  const openConfigure = (item: QueueItem) => {
    supplierRequestSeq.current += 1
    fxRequestSeq.current += 1
    setSelectedId(item.cost_line_id)
    setPayeeId('')
    setSupplierSearch('')
    setSuppliers([])
    setSupplierCursor(null)
    setSupplierHasMore(false)
    setRates([])
    setFxCursor(null)
    setFxHasMore(false)
    setClassification(item.purchase_id ? 'capitalizable' : 'operating_expense')
    setRateId('')
    setNotice('')
    setError('')
    if (item.currency_code !== functionalCurrency) void loadFxRates(item)
  }

  const closeConfigure = () => {
    if (saving) return
    supplierRequestSeq.current += 1
    fxRequestSeq.current += 1
    setLoadingSuppliers(false)
    setLoadingRates(false)
    setSelectedId('')
    setPayeeId('')
    setRateId('')
    setSupplierSearch('')
    setSuppliers([])
    setRates([])
  }

  const configure = async () => {
    if (!selectedItem || saving) return
    if (!payeeId) {
      setError('Supplier ကို အတိအကျရွေးချယ်ပါ။')
      return
    }
    if (classification === 'capitalizable' && !selectedItem.purchase_id) {
      setError('Purchase နှင့်ချိတ်ဆက်ထားသော Shipment မဟုတ်သဖြင့် Capitalizable မရွေးနိုင်ပါ။')
      return
    }
    const sameCurrency = selectedItem.currency_code === functionalCurrency
    if (!functionalCurrency) {
      setError('Company Functional Currency မသတ်မှတ်ရသေးပါ။')
      return
    }
    if (!sameCurrency && !rateId) {
      setError('Transaction Date နှင့်ကိုက်ညီသော Approved FX Rate ကို ရွေးချယ်ပါ။')
      return
    }
    const payload = {
      p_cost_line_id: selectedItem.cost_line_id,
      p_capitalization_class: classification,
      p_payee_contact_id: payeeId,
      p_fx_rate_id: sameCurrency ? null : rateId,
    }
    const storageKey = `erp2:legacy-shipment-finance-config:${selectedItem.cost_line_id}`
    setSaving(true)
    setError('')
    setNotice('')
    try {
      const idempotencyKey = await getPendingRequestKey(storageKey, payload, undefined, { blockDifferentAttempted: true })
      markPendingRequestAttempted(storageKey, idempotencyKey)
      const { data, error: rpcError } = await supabase.rpc('rpc_configure_legacy_shipment_cost_v1', {
        ...payload,
        p_idempotency_key: idempotencyKey,
      })
      if (rpcError) {
        // A PostgREST/database error with a SQLSTATE is definitive; a transport error is ambiguous.
        if (typeof (rpcError as any)?.code === 'string') clearPendingRequest(storageKey, idempotencyKey)
        throw rpcError
      }
      clearPendingRequest(storageKey, idempotencyKey)
      setNotice((data as any)?.idempotent_replay
        ? 'ယခင်အောင်မြင်ပြီးသော Finance Configuration ကို ပြန်လည်အတည်ပြုပြီးပါပြီ။'
        : 'Finance Classification နှင့် FX Snapshot ကို သိမ်းဆည်းပြီးပါပြီ။ AP/GL Posting မလုပ်ရသေးပါ။')
      setSelectedId('')
      await load()
    } catch (cause) {
      const code = typeof (cause as any)?.code === 'string' ? (cause as any).code : 'UNKNOWN'
      setError(`Finance Configuration မအောင်မြင်ပါ။ (Error Code: ${code})`)
    } finally {
      setSaving(false)
    }
  }

  return (
    <section className="erp-record-section" aria-label="Legacy Shipment Finance Queue">
      <div className="erp-record-section-header">
        <div className="min-w-0">
          <h2 className="erp-record-section-title">Legacy Shipment Finance Queue</h2>
          <p className="erp-record-section-desc">Delivered Shipment ကုန်ကျစရိတ်များကို Finance က စစ်ဆေးသတ်မှတ်ရန်</p>
        </div>
        <div className="flex items-center gap-2">
          <span className="erp-record-count">{items.length}</span>
          <button type="button" onClick={() => void load()} disabled={loading || loadingMore || saving} className="erp-record-action" aria-label="Refresh Finance Queue">
            <RefreshCw className={`w-4 h-4 ${loading ? 'animate-spin' : ''}`} />
          </button>
        </div>
      </div>

      <div className="px-4 py-3 text-sm border-b border-line bg-surface-muted">
        <p className="font-medium text-ink">သတိပြုရန်</p>
        <p className="text-ink-secondary mt-1">ဤအဆင့်သည် Supplier၊ Expense/Capitalizable Classification နှင့် FX Evidence ကိုသာ သတ်မှတ်သည်။ AP Recognition၊ GL Posting၊ Cash/Bank Settlement နှင့် GRN Allocation ကို မလုပ်ဆောင်ပါ။</p>
      </div>

      {error && <div role="alert" className="mx-4 my-3 rounded-xl border border-danger/30 bg-danger/5 p-3 text-sm text-danger flex gap-2"><AlertTriangle className="w-4 h-4 shrink-0 mt-0.5" />{error}</div>}
      {notice && <div role="status" className="mx-4 my-3 rounded-xl border border-success/30 bg-success/5 p-3 text-sm text-success flex gap-2"><CheckCircle2 className="w-4 h-4 shrink-0 mt-0.5" />{notice}</div>}

      {loading ? (
        <div className="erp-record-empty" aria-busy="true">Finance Queue ကို စစ်ဆေးနေသည်…</div>
      ) : items.length === 0 ? (
        <div className="erp-record-empty"><CheckCircle2 className="w-5 h-5" /> Pending Legacy Shipment Finance Cost မရှိပါ။</div>
      ) : (
        <div className="divide-y divide-line">
          {items.map(item => {
            const canConfigure = item.integrity_status === 'pending_configuration'
            const statusLabel = item.integrity_status === 'pending_configuration'
              ? 'သတ်မှတ်ရန်လို'
              : item.integrity_status === 'configured' ? 'သတ်မှတ်ပြီး'
              : 'စစ်ဆေးရန်လို'
            return (
              <article key={item.cost_line_id} className="p-4 space-y-3">
                <div className="flex flex-wrap items-start justify-between gap-3">
                  <div className="min-w-0">
                    <p className="font-semibold text-ink">{item.description || item.cost_code}</p>
                    <p className="text-xs text-ink-muted mt-1">{item.transaction_date || item.incurred_at?.slice(0,10)} · {item.legacy_shipment_id}</p>
                    <p className="text-xs text-ink-secondary mt-1">{item.shipment_ref_type === 'purchase' ? `Purchase: ${item.purchase_id}` : 'Standalone Shipment'}</p>
                  </div>
                  <span className={`erp-record-pill ${canConfigure ? 'text-warning' : item.integrity_status === 'configured' ? 'text-success' : 'text-danger'}`}>{statusLabel}</span>
                </div>
                <div className="grid grid-cols-2 md:grid-cols-4 gap-3 text-sm">
                  <div><p className="text-xs text-ink-muted">Shipment Cost</p><p className="font-semibold">{formatMoney(item.amount,item.currency_code)}</p></div>
                  <div><p className="text-xs text-ink-muted">Classification</p><p>{item.capitalization_class}</p></div>
                  <div><p className="text-xs text-ink-muted">Approval</p><p>{item.approval_status}</p></div>
                  <div><p className="text-xs text-ink-muted">Payee</p><p>{item.payee_name || 'မသတ်မှတ်ရသေး'}</p></div>
                </div>
                {item.integrity_status !== 'pending_configuration' && item.integrity_status !== 'configured' && (
                  <p className="text-xs text-danger">Source / Supplier / FX Evidence ကို ပြန်လည်စစ်ဆေးရန်လိုသည်။ ဤ Queue မှ အလိုအလျောက်ပြင်ဆင်မည်မဟုတ်ပါ။</p>
                )}
                {item.integrity_status === 'configured' && (
                  <p className="text-xs text-success">Functional Amount: {formatMoney(item.functional_amount || 0,item.functional_currency_code || '')} · FX Snapshot အတည်ပြုပြီး</p>
                )}
                {canConfigure && (
                  <div className="flex flex-wrap gap-2">
                    <button type="button" onClick={() => selectedId === item.cost_line_id ? closeConfigure() : openConfigure(item)} className="erp-record-action erp-record-action--tone">
                      <Settings2 className="w-4 h-4" /> Finance သတ်မှတ်ရန် <ChevronDown className="w-4 h-4" />
                    </button>
                  </div>
                )}
                {selectedId === item.cost_line_id && (
                  <div className="rounded-xl border border-line p-3 space-y-3">
                    <div>
                      <label className="block text-xs font-medium text-ink-secondary mb-1">Supplier</label>
                      <input value={supplierSearch} onChange={e => { supplierRequestSeq.current += 1; setPayeeId(''); setSupplierSearch(e.target.value) }} placeholder="Supplier အမည်ဖြင့် ရှာရန်" className="pos-search min-h-[44px] w-full p-2 rounded-xl text-sm mb-2" />
                      <select value={payeeId} onChange={e => setPayeeId(e.target.value)} className="pos-search min-h-[44px] w-full p-2 rounded-xl text-sm">
                        <option value="">Supplier ရွေးချယ်ပါ</option>
                        {suppliers.map(supplier => <option key={supplier.id} value={supplier.id}>{supplier.name}</option>)}
                      </select>
                      {loadingSuppliers && <p className="text-xs text-ink-muted mt-1">Supplier ရှာဖွေနေသည်…</p>}
                      {!loadingSuppliers && suppliers.length === 0 && <p className="text-xs text-ink-muted mt-1">ကိုက်ညီသော Active Supplier မတွေ့ပါ။</p>}
                      {supplierHasMore && <button type="button" onClick={() => supplierCursor && void loadSuppliers(supplierSearch,supplierCursor,true)} disabled={loadingSuppliers} className="erp-record-action mt-2">နောက်ထပ် Supplier များ</button>}
                    </div>
                    <div>
                      <label className="block text-xs font-medium text-ink-secondary mb-1">Cost Classification</label>
                      <select value={classification} onChange={e => setClassification(e.target.value as 'operating_expense' | 'capitalizable')} className="pos-search min-h-[44px] w-full p-2 rounded-xl text-sm">
                        <option value="operating_expense">Operating Expense</option>
                        {item.purchase_id && <option value="capitalizable">Purchase Landed Cost (Capitalizable)</option>}
                      </select>
                    </div>
                    {item.currency_code !== functionalCurrency && (
                      <div>
                        <label className="block text-xs font-medium text-ink-secondary mb-1">Approved FX Rate · {item.currency_code} → {functionalCurrency || 'Functional Currency'}</label>
                        <select value={rateId} onChange={e => setRateId(e.target.value)} className="pos-search min-h-[44px] w-full p-2 rounded-xl text-sm">
                          <option value="">Transaction Date နှင့်ကိုက်ညီသော FX Rate ရွေးပါ</option>
                          {rates.map(rate => <option key={rate.id} value={rate.id}>{rate.effective_date} · {Number(rate.rate).toLocaleString()} · {rate.rate_source}</option>)}
                        </select>
                        {loadingRates && <p className="text-xs text-ink-muted mt-1">Approved FX Rate များရယူနေသည်…</p>}
                        {!loadingRates && rates.length === 0 && <p className="text-xs text-danger mt-1">Transaction Date မတိုင်မီ Effective Date ရှိသော Approved FX Rate မတွေ့ပါ။</p>}
                        {fxHasMore && <button type="button" onClick={() => fxCursor && void loadFxRates(item,fxCursor,true)} disabled={loadingRates} className="erp-record-action mt-2">နောက်ထပ် FX Rate များ</button>}
                      </div>
                    )}
                    <div className="flex flex-wrap gap-2 justify-end">
                      <button type="button" onClick={closeConfigure} disabled={saving} className="erp-record-action">မလုပ်တော့ပါ</button>
                      <button type="button" onClick={() => void configure()} disabled={saving || loadingSuppliers || loadingRates || !payeeId || (item.currency_code !== functionalCurrency && !rateId)} className="erp-record-action erp-record-action--primary">
                        {saving ? 'သိမ်းဆည်းနေသည်…' : 'Finance Configuration သိမ်းမည်'}
                      </button>
                    </div>
                  </div>
                )}
              </article>
            )
          })}
        </div>
      )}
      {!loading && hasMore && (
        <div className="p-4 flex justify-center border-t border-line">
          <button type="button" onClick={() => void loadMore()} disabled={loadingMore || saving} className="erp-record-action">
            {loadingMore ? 'ထပ်မံရယူနေသည်…' : 'နောက်ထပ် 250 ခု ကြည့်ရန်'}
          </button>
        </div>
      )}
      {!loading && items.length > 0 && (
        <p className="px-4 pb-3 text-xs text-ink-muted text-center">
          {items.length} ခု ပြသထားသည်{hasMore ? ' · နောက်ထပ်အချက်အလက်များ ရှိသေးသည်' : ' · အားလုံးပြသပြီး'}
        </p>
      )}
    </section>
  )
}
