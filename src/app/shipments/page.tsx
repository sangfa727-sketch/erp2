'use client'
import { usePagePermission } from '@/lib/use-page-permission'
import ERPModal from '@/components/ui/ERPModal'
import ERPDatePicker from '@/components/ui/ERPDatePicker'
import ERPSelect from '@/components/ui/ERPSelect'
import { getCompanyId } from '@/lib/getCompanyId'
import { useEffect, useRef, useState } from 'react'
import { createClient } from '@/lib/supabase'
import { getDb } from '@/lib/db'
import AppLayout from '@/components/layout/AppLayout'
import { useI18n } from '@/lib/i18n'
import { Truck, Car, Package, StickyNote } from 'lucide-react'
import Button from '@/components/ui/Button'
import ConfirmModal from '@/components/ui/ConfirmModal'
import { toEnglishNumber } from '@/lib/utils'
import { getPendingRequestKey, markPendingRequestAttempted, clearPendingRequest } from '@/lib/idempotency'

const getLocalDateInput = () => {
  const now = new Date()
  return new Date(now.getTime() - now.getTimezoneOffset() * 60000).toISOString().slice(0, 10)
}

const EMPTY = {
  id: '', ref_type: 'standalone', carrier_type: 'road',
  carrier_name: '', vehicle_number: '', tracking_number: '',
  origin: '', destination: '', charge_type: 'fixed',
  charge_rate: 0, quantity: 0, weight_kg: 0,
  total_charge: 0, currency_code: '', notes: '', status: 'pending',
  shipment_date: getLocalDateInput()
}
const STATUS_COLORS: Record<string,string> = {
  pending: 'bg-warning-bg text-warning',
  in_transit: 'bg-info-bg text-info',
  delivered: 'bg-success-bg text-success',
  cancelled: 'bg-danger-bg text-danger'
}
const getStatusLabels = (t: any) => ({
  pending: t.ship_status_pending,
  in_transit: t.ship_status_in_transit,
  delivered: t.ship_status_delivered,
  cancelled: t.ship_status_cancelled,
})
const getCarrierLabels = (t: any) => ({
  road: t.ship_carrier_road,
  sea: t.ship_carrier_sea,
  air: t.ship_carrier_air,
  express: t.ship_carrier_express,
})

export default function ShipmentsPage() {
  const pageAccess = usePagePermission('shipments')
  const pageAccessRef = useRef(pageAccess)
  pageAccessRef.current = pageAccess
  const supabase = createClient() // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS
  const { t } = useI18n()
  const CARRIER_LABELS = getCarrierLabels(t)
  const STATUS_LABELS = getStatusLabels(t)
  const [shipments, setShipments] = useState<any[]>([])
  const [purchaseOrders, setPurchaseOrders] = useState<any[]>([])
  const [purchaseLookupUnavailable, setPurchaseLookupUnavailable] = useState(false)
  const [currencies, setCurrencies] = useState<any[]>([])
  const [sales, setSales] = useState<any[]>([])
  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState('')
  const [search, setSearch] = useState('')
  const [debouncedSearch, setDebouncedSearch] = useState('')
  const [filterStatus, setFilterStatus] = useState('')
  const [totalCount, setTotalCount] = useState(0)
  const [statusCounts, setStatusCounts] = useState<Record<string,number>>({pending:0,in_transit:0,delivered:0,cancelled:0})
  const [currencyTotals, setCurrencyTotals] = useState<Record<string,number>>({})
  const [hasMore, setHasMore] = useState(false)
  const [loadingMore, setLoadingMore] = useState(false)
  const [page, setPage] = useState(1)
  const fetchRequestRef = useRef(0)
  const [modal, setModal] = useState<any>(null)
  const [saving, setSaving] = useState(false)
  const [msg, setMsg] = useState('')
  const [expandedId, setExpandedId] = useState<string|null>(null)
  const [confirmState, setConfirmState] = useState<{open:boolean;msg:string;cb:()=>void}>({open:false,msg:'',cb:()=>{}})
  const showConfirm = (msg:string,cb:()=>void) => setConfirmState({open:true,msg,cb})
  const hideConfirm = () => setConfirmState(s=>({...s,open:false}))

  const fetchAll = async (options:{append?:boolean;nextPage?:number;searchValue?:string}={}) => {
    if (!pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
    const append = Boolean(options.append)
    const requestedPage = options.nextPage || 1
    const searchValue = options.searchValue ?? debouncedSearch
    const requestId = ++fetchRequestRef.current
    if (append) setLoadingMore(true)
    else setLoading(true)
    setLoadError('')
    try {
      const cid = await getCompanyId()
      if (!cid) {
        if (requestId !== fetchRequestRef.current) return
        setShipments([])
        setPurchaseOrders([])
        setPurchaseLookupUnavailable(false)
        setCurrencies([])
        setSales([])
        setTotalCount(0)
        setStatusCounts({pending:0,in_transit:0,delivered:0,cancelled:0})
        setCurrencyTotals({})
        setHasMore(false)
        setLoadError('Company အချက်အလက် မရရှိပါ။ ပြန်လည် Login ဝင်ပြီး စစ်ဆေးပါ။')
        return
      }
      const [{ data, error }, { data: poData, error: poError }, { data: salesData, error: salesError }, { data: currencyData, error: currencyError }] = await Promise.all([
        supabase.rpc('rpc_shipments_page_v1', {
          p_company_id: cid,
          p_search: searchValue,
          p_status: filterStatus || null,
          p_page: requestedPage,
          p_page_size: 50,
        }),
        supabase.rpc('rpc_shipment_purchase_lookup_v1', { p_company_id: cid, p_page_size: 200 }),
        supabase.rpc('rpc_shipment_transaction_lookup_v1', { p_company_id: cid, p_page_size: 200 }),
        supabase.from('currency_master').select('currency_code,currency_name,minor_unit').eq('is_active',true).order('currency_code'),
      ])
      if (error) throw error
      if (salesError) throw salesError
      if (currencyError) throw currencyError
      const activeCompanyId = await getCompanyId()
      if (requestId !== fetchRequestRef.current || activeCompanyId !== cid || !pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
      const rows = Array.isArray(data?.shipments) ? data.shipments : []
      setShipments(current => {
        if (!append) return rows
        const merged = new Map(current.map(row=>[row.id,row]))
        rows.forEach((row:any)=>merged.set(row.id,row))
        return Array.from(merged.values())
      })
      setTotalCount(Number(data?.total_count || 0))
      setStatusCounts(data?.status_counts || {pending:0,in_transit:0,delivered:0,cancelled:0})
      setCurrencyTotals(data?.currency_totals || {})
      setHasMore(requestedPage * 50 < Number(data?.total_count || 0))
      setPage(requestedPage)
      setPurchaseLookupUnavailable(Boolean(poError))
      setPurchaseOrders(poError ? [] : poData || [])
      setCurrencies(currencyData || [])
      setSales(salesData || [])
    } catch (error) {
      console.error('[Shipments] load failed:', error)
      if (requestId === fetchRequestRef.current && pageAccessRef.current.ready && pageAccessRef.current.allowed) {
        if (!append) {
          setShipments([])
          setTotalCount(0)
          setStatusCounts({pending:0,in_transit:0,delivered:0,cancelled:0})
          setCurrencyTotals({})
          setHasMore(false)
        }
        setLoadError('ပို့ဆောင်မှုစာရင်း ရယူ၍မရပါ။ ခဏအကြာ ပြန်ကြိုးစားပါ။')
      }
    } finally {
      if (requestId === fetchRequestRef.current) {
        setLoading(false)
        setLoadingMore(false)
      }
    }
  }
  useEffect(()=>{
    const timer = setTimeout(()=>setDebouncedSearch(search.trim().slice(0,100)),250)
    return ()=>clearTimeout(timer)
  },[search])
  useEffect(()=>{
    if (!pageAccess.ready || !pageAccess.allowed) { fetchRequestRef.current += 1; setShipments([]); setPurchaseOrders([]); setPurchaseLookupUnavailable(false); setCurrencies([]); setSales([]); setTotalCount(0); setStatusCounts({pending:0,in_transit:0,delivered:0,cancelled:0}); setCurrencyTotals({}); setHasMore(false); setModal(EMPTY); setConfirmState(s=>({...s,open:false})); setLoadingMore(false); setLoadError(''); setLoading(false); return }
    void fetchAll({nextPage:1,searchValue:debouncedSearch})
    return () => { fetchRequestRef.current += 1 }
  },[pageAccess.ready,pageAccess.allowed,filterStatus,debouncedSearch])

  const calcTotal = (d:any) => {
    const rate = Number(d.charge_rate||0)
    if (d.charge_type==='fixed') return rate
    if (d.charge_type==='per_unit') return rate * Number(d.quantity||0)
    if (d.charge_type==='per_weight') return rate * Number(d.weight_kg||0)
    return 0
  }

  const handleSave = async () => {
    const d = modal
    if (!d.carrier_name?.trim()) { setMsg(t.ship_err_carrier); return }
    if (!d.destination?.trim()) { setMsg(t.ship_err_destination); return }
    if (d.ref_type !== 'standalone' && !d.ref_id) { setMsg('Reference ကို ရွေးချယ်ပါ'); return }
    if (!d.id && !d.currency_code) { setMsg('သယ်ယူခ၏ Transaction Currency ကို ရွေးချယ်ပါ'); return }
    setSaving(true); setMsg('')

    const payload = {
      id: d.id || null,
      ref_type: d.ref_type || 'standalone',
      ref_id: d.ref_id || null,
      shipment_date: d.shipment_date,
      carrier_type: d.carrier_type,
      carrier_name: d.carrier_name.trim(),
      vehicle_number: d.vehicle_number || null,
      tracking_number: d.tracking_number || null,
      origin: d.origin || null,
      destination: d.destination.trim(),
      charge_type: d.charge_type,
      charge_rate: Number(d.charge_rate || 0),
      currency_code: d.currency_code || null,
      quantity: d.charge_type === 'per_unit' ? Number(d.quantity || 0) : null,
      weight_kg: d.charge_type === 'per_weight' ? Number(d.weight_kg || 0) : null,
      notes: d.notes || null,
      status: d.status,
    }

    try {
      const key = await getPendingRequestKey('erp2:shipment:v2', payload)
      markPendingRequestAttempted('erp2:shipment:v2', key)
      const { data, error } = await supabase.rpc('rpc_save_shipment_v2', {
        p_id: payload.id,
        p_idempotency_key: key,
        p_ref_type: payload.ref_type,
        p_ref_id: payload.ref_id,
        p_shipment_date: payload.shipment_date,
        p_carrier_type: payload.carrier_type,
        p_carrier_name: payload.carrier_name,
        p_vehicle_number: payload.vehicle_number,
        p_tracking_number: payload.tracking_number,
        p_origin: payload.origin,
        p_destination: payload.destination,
        p_charge_type: payload.charge_type,
        p_charge_rate: payload.charge_rate,
        p_quantity: payload.quantity,
        p_weight_kg: payload.weight_kg,
        p_notes: payload.notes,
        p_status: payload.status,
        p_currency_code: payload.currency_code,
      })
      if (error) throw error
      clearPendingRequest('erp2:shipment:v2', key)
      setModal(null)
      setMsg('')
      void fetchAll()
    } catch (error: any) {
      setMsg('✗ ' + (error?.message || 'Shipment သိမ်းဆည်းမှု မအောင်မြင်ပါ'))
    } finally {
      setSaving(false)
    }
  }

  const handleDelete = (id:string) => {
    showConfirm('Shipment ဖျက်မှာ သေချာလား?', async()=>{
      try {
        const { error } = await supabase.rpc('rpc_delete_shipment_v2', { p_id: id })
        if (error) throw error
        await fetchAll()
      } catch (error) {
        console.error('[Shipments] delete failed:', error)
        setLoadError('Shipment မှတ်တမ်းကို ဖျက်၍မရပါ။ ပြန်ကြိုးစားပါ။')
      }
    })
  }

  const filtered = shipments
  const totalsByCurrency = currencyTotals

  if (!pageAccess.ready) return <AppLayout><div role="status" className="p-6 text-sm text-ink-muted">လုပ်ပိုင်ခွင့် စစ်ဆေးနေပါသည်…</div></AppLayout>
  if (!pageAccess.allowed) return <AppLayout><div role="alert" className="p-6 text-sm text-danger">ဤစာမျက်နှာကို ကြည့်ရှုရန် သက်ဆိုင်ရာ Permission မရှိပါ။</div></AppLayout>

  return (
    <AppLayout>
      <div className="px-3 py-4 md:p-6 max-w-6xl mx-auto">
        <div className="flex items-center justify-between gap-3 mb-4">
          <h1 className="text-xl md:text-2xl font-bold text-ink"><Truck className="inline w-6 h-6 mr-1.5 align-[-3px]" />{t.page_shipments}</h1>
          <Button variant="primary" size="md" onClick={()=>setModal({...EMPTY})}>{t.ship_add_btn}</Button>
        </div>

        {/* Status filter */}
        <div className="erp-stagger grid grid-cols-2 lg:grid-cols-4 gap-2 mb-4">
          {Object.entries(STATUS_LABELS).map(([key,label])=>{
            const count = statusCounts[key] || 0
            return (
              <button key={key} onClick={()=>setFilterStatus(filterStatus===key?'':key)}
                className={`p-2.5 rounded-xl border text-left transition-all ${filterStatus===key?'ring-2 ring-blue-500':''} ${STATUS_COLORS[key]}`}>
                <div className="font-bold text-lg">{count}</div>
                <div className="text-xs">{label}</div>
              </button>
            )
          })}
        </div>

        <div className="flex gap-2 mb-4">
          <input type="text" placeholder={t.ship_search} value={search} onChange={e=>setSearch(e.target.value)}
            className="flex-1 p-2 border rounded-lg text-sm" />
          {filterStatus && <button onClick={()=>setFilterStatus('')} className="px-3 py-2 bg-surface-3 rounded-lg text-sm min-h-11">{t.ship_filter_clear}</button>}
        </div>

        {filtered.length>0 && (
          <p className="text-sm text-ink-muted mb-3">
            စုစုပေါင်း {totalCount} ခု — ကုန်ကျ {Object.entries(totalsByCurrency).map(([code,amount])=><span key={code} className="font-bold text-info ml-2">{code} {amount.toLocaleString()}</span>)}
          </p>
        )}

        {loadError && <div role="alert" className="mb-3 rounded-xl border border-danger-border bg-danger-bg px-4 py-3 text-sm text-danger">{loadError}</div>}
        {/* Mobile Card View */}
        <div className="md:hidden space-y-3">
          {loading ? <p className="text-center text-ink-muted py-8">{t.loading}</p>
          : filtered.length===0 ? <p className="text-center text-ink-muted py-8">{t.no_data}</p>
          : filtered.map(s=>{
            const expanded = expandedId===s.id
            return (
              <div key={s.id} className="rounded-xl overflow-hidden bg-surface-1 border border-line shadow-sm">
                <div className="p-4" data-pressable onClick={()=>setExpandedId(expanded?null:s.id)}>
                  <div className="flex justify-between items-start">
                    <div>
                      <p className="font-bold text-ink">{s.carrier_name}</p>
                      <p className="text-xs text-ink-muted">{CARRIER_LABELS[s.carrier_type as keyof typeof CARRIER_LABELS]} · {s.shipment_date}</p>
                    </div>
                    <div className="text-right">
                      <span className={`text-xs px-2 py-1 rounded-full ${STATUS_COLORS[s.status]}`}>{STATUS_LABELS[s.status as keyof typeof STATUS_LABELS]}</span>
                      <p className="font-bold text-info mt-1">{s.currency_code || 'Unclassified'} {Number(s.total_charge).toLocaleString()}</p>
                    </div>
                  </div>
                  <p className="text-xs text-ink-muted mt-1">
                    {s.origin && <span>{s.origin} → </span>}{s.destination}
                  </p>
                  <div className="flex justify-between items-center mt-2">
                    <span className="text-xs text-ink-muted">{expanded?'▲':'▼ အသေးစိတ်'}</span>
                    <div className="flex gap-2">
                      <button onClick={e=>{e.stopPropagation();setModal({...s})}} className="material-control min-h-[44px] px-3 py-1 rounded-xl text-xs text-white bg-yellow-500 hover:bg-yellow-600 active:scale-95">ပြင်</button>
                      <button onClick={e=>{e.stopPropagation();handleDelete(s.id)}} className="material-control min-h-[44px] px-3 py-1 rounded-xl text-xs text-white bg-red-500 hover:bg-red-600 active:scale-95">ဖျက်</button>
                    </div>
                  </div>
                </div>
                {expanded && (
                  <div className="border-t px-4 pb-3 bg-surface-2 text-xs space-y-1">
                    {s.vehicle_number && <p><Car className="inline w-3.5 h-3.5 mr-1" />{s.vehicle_number}</p>}
                    {s.tracking_number && <p><Package className="inline w-3.5 h-3.5 mr-1" />{s.tracking_number}</p>}
                    {s.notes && <p><StickyNote className="inline w-3.5 h-3.5 mr-1" />{s.notes}</p>}
                    <p>ကုန်ကျ: {s.charge_type==='fixed'?'Fixed':s.charge_type==='per_unit'?'Per Unit':'Per Weight'} — {s.currency_code || 'Unclassified'} {Number(s.charge_rate).toLocaleString()}</p>
                  </div>
                )}
              </div>
            )
          })}
        </div>

        {/* Desktop Table */}
        <div className="hidden md:block bg-surface-1 rounded-xl shadow-sm overflow-x-auto">
          <table className="w-full text-sm min-w-[600px]">
            <thead className="bg-surface-2 border-b">
              <tr>
                <th className="text-left p-3 font-semibold text-ink-muted">{t.col_date}</th>
                <th className="text-left p-3 font-semibold text-ink-muted">{t.ship_col_carrier}</th>
                <th className="text-left p-3 font-semibold text-ink-muted">{t.ship_col_location}</th>
                <th className="text-left p-3 font-semibold text-ink-muted">{t.ship_col_vehicle}</th>
                <th className="text-right p-3 font-semibold text-ink-muted">{t.ship_col_charge}</th>
                <th className="text-center p-3 font-semibold text-ink-muted">{t.col_status}</th>
                <th className="text-center p-3 font-semibold text-ink-muted">{t.col_action}</th>
              </tr>
            </thead>
            <tbody>
              {loading?(<tr><td colSpan={7} className="text-center p-8 text-ink-muted">{t.loading}</td></tr>)
              :filtered.length===0?(<tr><td colSpan={7} className="text-center p-8 text-ink-muted">{t.no_data}</td></tr>)
              :filtered.map(s=>(
                <tr key={s.id} className="border-b hover:bg-surface-2">
                  <td className="p-3 text-xs text-ink-muted">{s.shipment_date}</td>
                  <td className="p-3">
                    <p className="font-medium">{s.carrier_name}</p>
                    <p className="text-xs text-ink-muted">{CARRIER_LABELS[s.carrier_type as keyof typeof CARRIER_LABELS]}</p>
                  </td>
                  <td className="p-3 text-xs">{s.origin&&<span className="text-ink-muted">{s.origin} → </span>}{s.destination}</td>
                  <td className="p-3 text-xs text-ink-muted">
                    {s.vehicle_number&&<div><Car className="inline w-3.5 h-3.5 mr-1" />{s.vehicle_number}</div>}
                    {s.tracking_number&&<div><Package className="inline w-3.5 h-3.5 mr-1" />{s.tracking_number}</div>}
                  </td>
                  <td className="p-3 text-right font-bold text-info">{s.currency_code || "Unclassified"} {Number(s.total_charge).toLocaleString()}</td>
                  <td className="p-3 text-center">
                    <span className={`text-xs px-2 py-1 rounded-full ${STATUS_COLORS[s.status]}`}>{STATUS_LABELS[s.status as keyof typeof STATUS_LABELS]}</span>
                  </td>
                  <td className="p-3 text-center">
                    <div className="flex gap-1 justify-center">
                      <button onClick={()=>setModal({...s})} className="px-2 py-1 bg-yellow-500 text-white rounded text-xs min-h-11 active:scale-95 hover:brightness-110">ပြင်</button>
                      <button onClick={()=>handleDelete(s.id)} className="px-2 py-1 bg-red-500 text-white rounded text-xs min-h-11 active:scale-95 hover:brightness-110">ဖျက်</button>
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>

        {hasMore && !loading && (
          <div className="flex justify-center my-4">
            <Button variant="secondary" size="md" disabled={loadingMore} onClick={()=>fetchAll({append:true,nextPage:page+1})}>
              {loadingMore ? t.loading : 'နောက်ထပ် 50 ခု ကြည့်ရန်'}
            </Button>
          </div>
        )}

      </div>

      {/* Modal */}
      <ERPModal open={!!modal}>{modal && (
        <div className="fixed inset-0 bg-black bg-opacity-50 flex items-end md:items-center justify-center z-50">
          <div className="payment-task erp-mobile-form-sheet rounded-t-2xl md:rounded-xl p-5 w-full md:max-w-lg shadow-xl max-h-[92vh] overflow-y-auto">
            <h2 className="text-lg font-bold mb-4">{modal.id ? t.ship_modal_title_edit : t.ship_modal_title_add}</h2>
            {loadError && <div role="alert" className="mb-4 rounded-xl border border-danger-border bg-danger-bg px-4 py-3 text-sm text-danger">{loadError}</div>}

        <div className="space-y-3">
              <div className="grid grid-cols-2 gap-3">
                <div>
                  <label className="block text-xs font-medium text-ink-secondary mb-1">{t.ship_field_type}</label>
                  <ERPSelect value={modal.ref_type} onChange={e=>setModal({...modal,ref_type:e.target.value,ref_id:null})}
                    className="pos-search w-full min-h-[48px] p-3 border rounded-xl text-sm">
                    <option value="standalone">{t.ship_ref_standalone}</option>
                    <option value="purchase">ဝယ်ယူမှု</option>
                    <option value="sale">ရောင်းချမှု</option>
                  </ERPSelect>
                </div>
                <div>
                  <label className="block text-xs font-medium text-ink-secondary mb-1">{t.ship_carrier_label}</label>
                  <ERPSelect value={modal.carrier_type} onChange={e=>setModal({...modal,carrier_type:e.target.value})}
                    className="pos-search w-full min-h-[48px] p-3 border rounded-xl text-sm">
                    <option value="road">{t.ship_carrier_road}</option>
                    <option value="sea">{t.ship_carrier_sea}</option>
                    <option value="air">{t.ship_carrier_air}</option>
                    <option value="express">{t.ship_carrier_express}</option>
                  </ERPSelect>
                </div>
              </div>
              {modal.ref_type !== 'standalone' && (
                <div>
                  <label className="block text-xs font-medium text-ink-secondary mb-1">
                    {modal.ref_type === 'purchase' ? 'Purchase Order' : 'Sales Transaction'} *
                  </label>
                  <ERPSelect value={modal.ref_id || ''} onChange={e=>setModal({...modal,ref_id:e.target.value})}
                    className="pos-search w-full min-h-[48px] p-3 border rounded-xl text-sm">
                    <option value="">Reference ရွေးပါ</option>
                    {(modal.ref_type === 'purchase' ? purchaseOrders : sales).map((item:any)=>(
                      <option key={item.id} value={item.id}>
                        {modal.ref_type === 'purchase' ? item.po_no : item.trans_no}
                      </option>
                    ))}
                  </ERPSelect>
                  {modal.ref_type === 'purchase' && purchaseLookupUnavailable && <p className="text-xs text-danger mt-1">Purchase reference ရယူ၍မရပါ။ Purchase permission ကို စစ်ဆေးပါ။</p>}
                  {modal.ref_type === 'purchase' && !purchaseLookupUnavailable && purchaseOrders.length === 0 && <p className="text-xs text-warning mt-1">Purchase Order မရှိသေးပါ</p>}
                  {modal.ref_type === 'sale' && sales.length === 0 && <p className="text-xs text-warning mt-1">Posted Sale မရှိသေးပါ</p>}
                </div>
              )}
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">သယ်ယူခ Transaction Currency *</label>
                <ERPSelect value={modal.currency_code || ''} disabled={Boolean(modal.id)} onChange={e=>setModal({...modal,currency_code:e.target.value})}
                  className="pos-search w-full min-h-[48px] p-3 border rounded-xl text-sm">
                  <option value="">{modal.id ? 'Historical — Unclassified' : 'Currency ရွေးချယ်ပါ'}</option>
                  {currencies.map((currency:any)=><option key={currency.currency_code} value={currency.currency_code}>{currency.currency_code} — {currency.currency_name}</option>)}
                </ERPSelect>
                {modal.id && !modal.currency_code && <p className="text-xs text-warning mt-1">Historical Currency မသိရှိပါ။ အလိုအလျောက် မသတ်မှတ်ပါ။ Finance-controlled correction မရှိမချင်း Unclassified အဖြစ်ထားမည်။</p>}
              </div>
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">{t.ship_carrier_name} *</label>
                <input type="text" value={modal.carrier_name||''} onChange={e=>setModal({...modal,carrier_name:e.target.value})}
                  className="pos-search w-full min-h-[48px] p-3 border rounded-xl text-sm" />
              </div>
              <div className="grid grid-cols-2 gap-3">
                <div>
                  <label className="block text-xs font-medium text-ink-secondary mb-1">{(t as any).ship_origin || 'ထွက်ရာ'}</label>
                  <input type="text" value={modal.origin||''} onChange={e=>setModal({...modal,origin:e.target.value})}
                    className="pos-search w-full min-h-[48px] p-3 border rounded-xl text-sm" />
                </div>
                <div>
                  <label className="block text-xs font-medium text-ink-secondary mb-1">{t.ship_destination} *</label>
                  <input type="text" value={modal.destination||''} onChange={e=>setModal({...modal,destination:e.target.value})}
                    className="pos-search w-full min-h-[48px] p-3 border rounded-xl text-sm" />
                </div>
              </div>
              <div className="grid grid-cols-2 gap-3">
                <div>
                  <label className="block text-xs font-medium text-ink-secondary mb-1">{t.ship_vehicle}</label>
                  <input type="text" value={modal.vehicle_number||''} onChange={e=>setModal({...modal,vehicle_number:e.target.value})}
                    className="pos-search w-full min-h-[48px] p-3 border rounded-xl text-sm" />
                </div>
                <div>
                  <label className="block text-xs font-medium text-ink-secondary mb-1">{t.ship_tracking_label}</label>
                  <input type="text" value={modal.tracking_number||''} onChange={e=>setModal({...modal,tracking_number:e.target.value})}
                    className="pos-search w-full min-h-[48px] p-3 border rounded-xl text-sm" />
                </div>
              </div>
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">{t.ship_charge_type}</label>
                <div className="flex gap-2">
                  {[['fixed','Fixed'],['per_unit','Per Unit'],['per_weight','Per KG']].map(([v,l])=>(
                    <button key={v} onClick={()=>setModal({...modal,charge_type:v})}
                      className={`flex-1 py-2 rounded-lg text-xs font-medium border ${modal.charge_type===v?'bg-[var(--color-primary)] text-white border-[var(--color-primary)]':'bg-surface-1'}`}>
                      {l}
                    </button>
                  ))}
                </div>
              </div>
              <div className="grid grid-cols-2 gap-3">
                <div>
                  <label className="block text-xs font-medium text-ink-secondary mb-1">
                    {modal.charge_type==='fixed'?t.ship_charge_fixed:modal.charge_type==='per_unit'?t.ship_charge_per_unit:t.ship_charge_per_kg}
                  </label>
                  <input type="text" value={modal.charge_rate||''} onChange={e=>{const v=toEnglishNumber(e.target.value);if(/^\d*$/.test(v))setModal({...modal,charge_rate:Number(v)})}}
                    className="pos-search w-full min-h-[48px] p-3 border rounded-xl text-sm" />
                </div>
                {modal.charge_type==='per_unit' && (
                  <div>
                    <label className="block text-xs font-medium text-ink-secondary mb-1">အရေအတွက်</label>
                    <input type="text" value={modal.quantity||''} onChange={e=>{const v=toEnglishNumber(e.target.value);if(/^\d*$/.test(v))setModal({...modal,quantity:Number(v)})}}
                      className="pos-search w-full min-h-[48px] p-3 border rounded-xl text-sm" />
                  </div>
                )}
                {modal.charge_type==='per_weight' && (
                  <div>
                    <label className="block text-xs font-medium text-ink-secondary mb-1">အလေးချိန် (KG)</label>
                    <input type="text" value={modal.weight_kg||''} onChange={e=>{const v=toEnglishNumber(e.target.value);if(/^\d*\.?\d*$/.test(v))setModal({...modal,weight_kg:Number(v)})}}
                      className="pos-search w-full min-h-[48px] p-3 border rounded-xl text-sm" />
                  </div>
                )}
              </div>
              <div className="p-3 bg-info-bg rounded-lg text-sm font-bold text-info">
                {t.ship_charge_total}: {modal.currency_code || '—'} {calcTotal(modal).toLocaleString()}
              </div>
              <div className="grid grid-cols-2 gap-3">
                <div>
                  <label className="block text-xs font-medium text-ink-secondary mb-1">{t.col_date}</label>
                  <ERPDatePicker value={modal.shipment_date||''} onChange={e=>setModal({...modal,shipment_date:e.target.value})}
                    className="pos-search w-full min-h-[48px] p-3 border rounded-xl text-sm" />
                </div>
                <div>
                  <label className="block text-xs font-medium text-ink-secondary mb-1">{t.col_status}</label>
                  <ERPSelect value={modal.status} onChange={e=>setModal({...modal,status:e.target.value})}
                    className="pos-search w-full min-h-[48px] p-3 border rounded-xl text-sm">
                    <option value="pending">Pending</option>
                    <option value="in_transit">In Transit</option>
                    <option value="delivered">Delivered</option>
                    <option value="cancelled">Cancelled</option>
                  </ERPSelect>
                </div>
              </div>
              {modal.ref_type === 'purchase' && (
                <div className="rounded-lg border border-info-border bg-info-bg p-3 text-xs text-info">
                  Delivered ဖြစ်သောအခါ ကုန်ကျစရိတ်ကို Pending Policy အဖြစ်သာ ဖမ်းယူမည်။ Cash Expense သို့မဟုတ် Journal အလိုအလျောက် မဖန်တီးပါ။ Purchase GRN ကို Freight အမျိုးအစားသတ်မှတ်ခြင်းနှင့် သက်ဆိုင်ရာ landed-cost စာရင်းချိတ်ဆက်မှု မပြီးမချင်း ပိတ်ထားမည်။
                </div>
              )}
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">{(t as any).col_remarks || 'မှတ်ချက်'}</label>
                <textarea value={modal.notes||''} onChange={e=>setModal({...modal,notes:e.target.value})}
                  className="pos-search w-full min-h-[48px] p-3 border rounded-xl text-sm" rows={2} />
              </div>
            </div>
            {msg&&<p className={'text-sm mt-3 '+(msg.includes('✓')?'text-success':'text-danger')}>{msg}</p>}
            <div className="flex gap-2 mt-4">
              <button onClick={()=>!saving && setModal(null)} disabled={saving} className="material-control flex-1 min-h-[52px] py-2.5 border rounded-xl text-sm disabled:opacity-50">{t.btn_cancel}</button>
              <Button variant="primary" size="lg" onClick={handleSave} disabled={saving} className="flex-1">
                {saving ? t.settings_saving : '✓ ' + t.btn_save}
              </Button>
            </div>
          </div>
        </div>
      )}</ERPModal>
      <ConfirmModal open={confirmState.open} message={confirmState.msg}
        onConfirm={()=>{hideConfirm();confirmState.cb()}} onCancel={hideConfirm} />
    </AppLayout>
  )
}
