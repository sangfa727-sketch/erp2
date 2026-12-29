'use client'
import ERPModal from '@/components/ui/ERPModal'
import ERPDatePicker from '@/components/ui/ERPDatePicker'
import ERPSelect from '@/components/ui/ERPSelect'
import { getCompanyId } from '@/lib/getCompanyId'
import { getAuthProfileContext } from '@/lib/auth-profile-context'
import { useEffect, useRef, useState } from 'react'
import { createClient } from '@/lib/supabase'
import { getDb } from '@/lib/db'
import { toEnglishNumber } from '@/lib/utils'
import AppLayout from '@/components/layout/AppLayout'
import { useI18n } from '@/lib/i18n'
import { Package, Calendar, Store, Truck, Car, StickyNote } from 'lucide-react'
import Button from '@/components/ui/Button'
import ConfirmModal from '@/components/ui/ConfirmModal'
import { clearPendingRequest, discardUnsubmittedRequest, getPendingRequestKey, markPendingRequestAttempted } from '@/lib/idempotency'

const getLocalDateInput = () => {
  const now = new Date()
  return new Date(now.getTime() - now.getTimezoneOffset() * 60000).toISOString().slice(0, 10)
}

interface GRN {
  id: string; grn_no: string; received_date: string; received_by: string
  supplier_id: string | null; vehicle_no: string | null; carrier_name: string | null
  notes: string | null; purchase_id?: string | null; supplier?: { contact_name: string }; purchase?: { po_no: string; is_received: boolean }; items?: any[]
}
interface Purchase { id: string; po_no: string; supplier_id: string | null; purchase_currency_code?: string | null; is_received: boolean; supplier?: { contact_name: string }; items: any[] }
interface LineItem {
  product_id: string; product_name: string; qty_received: any; qty_good: any; qty_damaged: any; unit_cost: any
  batch_no: string; unit: string
  purchase_item_id?: string; remaining_qty?: number
}

export default function GRNPage() {
  const { t } = useI18n()
  const [grns, setGrns] = useState<GRN[]>([])
  const [purchases, setPurchases] = useState<Purchase[]>([])
  const [purchaseId, setPurchaseId] = useState('')
  const [grnSearch, setGrnSearch] = useState('')
  const [grnPage, setGrnPage] = useState(1)
  const [grnTotal, setGrnTotal] = useState(0)
  const [purchaseSearch, setPurchaseSearch] = useState('')
  const [purchasePage, setPurchasePage] = useState(1)
  const [purchaseTotal, setPurchaseTotal] = useState(0)
  const fetchRequestRef = useRef(0)
  const selectedPurchaseRequestRef = useRef(0)
  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState('')
  const [loadedCompanyId, setLoadedCompanyId] = useState<string | null>(null)
  const [permissions, setPermissions] = useState<string[]>([])
  const [isOwner, setIsOwner] = useState(false)
  const [permissionsReady, setPermissionsReady] = useState(false)
  const [modal, setModal] = useState(false)
  const [saving, setSaving] = useState(false)
  const [purchaseDetailLoading, setPurchaseDetailLoading] = useState(false)
  const [pendingGrnNo, setPendingGrnNo] = useState<string | null>(null)
  const [msg, setMsg] = useState('')
  const [confirmState, setConfirmState] = useState<{open:boolean;msg:string;cb:()=>void}>({open:false,msg:'',cb:()=>{}})
  const showConfirm = (msg: string, cb: ()=>void) => setConfirmState({open:true,msg,cb})
  const hideConfirm = () => setConfirmState(s=>({...s,open:false}))
  const supabase = createClient() // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS
  const hasPermission = (key: string) => isOwner || permissions.includes('all') || permissions.includes(key)
  const canViewGrn = hasPermission('grn')
  const canLoadPurchases = canViewGrn && hasPermission('purchases')
  const canCreateGrn = canLoadPurchases && hasPermission('products')
  const canDeleteGrn = canLoadPurchases

  useEffect(() => {
    let cancelled = false
    let permissionRequest = 0
    const loadPermissions = async () => {
      const requestId = ++permissionRequest
      setPermissionsReady(false)
      setPermissions([])
      setIsOwner(false)
      const context = await getAuthProfileContext(true)
      if (cancelled || requestId !== permissionRequest) return
      setPermissions(context?.permissions || [])
      setIsOwner(context?.isOwner === true)
      setPermissionsReady(true)
    }
    const refreshPermissions = () => { void loadPermissions() }
    void loadPermissions()
    window.addEventListener('permissions-updated', refreshPermissions)
    const { data: { subscription } } = supabase.auth.onAuthStateChange((event) => {
      if (event === 'SIGNED_IN' || event === 'SIGNED_OUT' || event === 'USER_UPDATED') {
        window.setTimeout(refreshPermissions, 0)
      }
    })
    return () => {
      cancelled = true
      permissionRequest += 1
      window.removeEventListener('permissions-updated', refreshPermissions)
      subscription.unsubscribe()
    }
  }, [])

  const [receivedDate, setReceivedDate] = useState(getLocalDateInput())
  const [vehicleNo, setVehicleNo] = useState('')
  const [carrierName, setCarrierName] = useState('')
  const [notes, setNotes] = useState('')
  const [lines, setLines] = useState<LineItem[]>([{ product_id:'', product_name:'', qty_received:'', qty_good:'', qty_damaged:'0', unit_cost:'', batch_no:'', unit:'ခု' }])

  const fetchAll = async () => {
    const requestId = ++fetchRequestRef.current
    setLoading(true)
    setLoadError('')
    let requestedCompanyId: string | null = null
    try {
      const cid = await getCompanyId()
      requestedCompanyId = cid || null
      if (!cid) {
        if (requestId !== fetchRequestRef.current) return
        setGrns([])
        setPurchases([])
        setGrnTotal(0)
        setPurchaseTotal(0)
        selectedPurchaseRequestRef.current += 1
        setPurchaseId('')
        setLines([])
        setPurchaseDetailLoading(false)
        setLoadedCompanyId(null)
        setLoadError('Company အချက်အလက် မရရှိပါ။ ပြန်လည် Login ဝင်ပြီး စစ်ဆေးပါ။')
        return
      }
      const [grnResponse, purchaseResponse] = await Promise.all([
        supabase.rpc('rpc_grn_page_v1', {
          p_company_id: cid, p_search: grnSearch, p_page: grnPage, p_page_size: 50,
        }),
        canLoadPurchases
          ? supabase.rpc('rpc_grn_pending_purchases_v1', {
              p_company_id: cid, p_search: purchaseSearch, p_page: purchasePage, p_page_size: 50,
            })
          : Promise.resolve({ data: { purchases: [], total_count: 0 }, error: null }),
      ])
      if (grnResponse.error) throw grnResponse.error
      if (purchaseResponse.error) throw purchaseResponse.error
      const initialCompanyId = cid
      // Clear the requested tenant marker before revalidation so a tenant switch
      // cannot preserve the previous tenant's successful snapshot on this failure path.
      requestedCompanyId = null
      const confirmedCompanyId = await getCompanyId()
      if (confirmedCompanyId !== initialCompanyId) throw new Error('Active company changed during GRN refresh')
      requestedCompanyId = initialCompanyId
      if (requestId !== fetchRequestRef.current) return
      const grnPayload = grnResponse.data as { grns?: GRN[]; total_count?: number } | null
      const purchasePayload = purchaseResponse.data as { purchases?: Purchase[]; total_count?: number } | null
      setGrns(grnPayload?.grns || [])
      setGrnTotal(Number(grnPayload?.total_count || 0))
      const selectedPurchase = purchases.find(item => item.id === purchaseId && item.purchase_currency_code === 'MMK')
      // Keep the UI boundary explicit as well as the database filter: unclassified
      // legacy and foreign-currency Purchase Orders must never enter GRN selection.
      const nextPurchases = (purchasePayload?.purchases || []).filter(p => p.purchase_currency_code === 'MMK')
      setPurchases(selectedPurchase && !nextPurchases.some(item => item.id === selectedPurchase.id)
        ? [selectedPurchase, ...nextPurchases]
        : nextPurchases)
      setPurchaseTotal(Number(purchasePayload?.total_count || 0))
      setLoadedCompanyId(cid)
    } catch (error) {
      console.error('[GRN] load failed:', error)
      if (requestId !== fetchRequestRef.current) return
      // If tenant identity is unavailable or changed, clear stale rows to avoid cross-tenant display.
      if (!requestedCompanyId || requestedCompanyId !== loadedCompanyId) {
        setGrns([])
        setPurchases([])
        setGrnTotal(0)
        setPurchaseTotal(0)
        selectedPurchaseRequestRef.current += 1
        setPurchaseId('')
        setLines([])
        setPurchaseDetailLoading(false)
        setLoadedCompanyId(null)
      }
      setLoadError('ကုန်ပစ္စည်းလက်ခံမှတ်တမ်း ရယူ၍မရပါ။ ခဏအကြာ ပြန်ကြိုးစားပါ။')
    } finally {
      if (requestId === fetchRequestRef.current) setLoading(false)
    }
  }

  useEffect(() => {
    if (!permissionsReady) return
    if (!canViewGrn) {
      fetchRequestRef.current += 1
      selectedPurchaseRequestRef.current += 1
      setGrns([])
      setPurchases([])
      setGrnTotal(0)
      setPurchaseTotal(0)
      setPurchaseId('')
      setLines([])
      setPurchaseDetailLoading(false)
      setLoadedCompanyId(null)
      setLoadError('')
      setLoading(false)
      return
    }
    void fetchAll()
  }, [grnSearch, grnPage, purchaseSearch, purchasePage, permissionsReady, canViewGrn, canLoadPurchases])

  const removeLine = (i: number) => setLines(lines.filter((_, idx) => idx !== i))
  const updateLine = (i: number, field: string, value: any) => {
    setLines(prev => prev.map((item, idx) => {
      if (idx !== i) return item
      if (field === 'qty_received') {
        const damaged = Number(item.qty_damaged || 0)
        return { ...item, qty_received: value, qty_good: String(Math.max(0, Number(value || 0) - damaged)) }
      }
      if (field === 'qty_damaged') {
        return { ...item, qty_damaged: value, qty_good: String(Math.max(0, Number(item.qty_received || 0) - Number(value || 0))) }
      }
      if (field === 'qty_good') return { ...item, qty_good: value }
      return { ...item, [field]: value }
    }))
  }

  const totalQty = lines.reduce((s, l) => s + Number(l.qty_received || 0), 0)
  const totalCost = lines.reduce((s, l) => s + (Number(l.qty_received || 0) * Number(l.unit_cost || 0)), 0)

  const openModal = () => {
    if (!canCreateGrn) return
    selectedPurchaseRequestRef.current += 1
    setPurchaseDetailLoading(false)
    setPurchaseId(''); setReceivedDate(getLocalDateInput())
    setVehicleNo(''); setCarrierName(''); setNotes('')
    setLines([{ product_id:'', product_name:'', qty_received:'', qty_good:'', qty_damaged:'0', unit_cost:'', batch_no:'', unit:'ခု' }])
    setPendingGrnNo(null)
    setMsg(''); setModal(true)
  }

  const selectPurchase = async (id: string) => {
    const requestId = ++selectedPurchaseRequestRef.current
    setPurchaseId(id)
    if (!id) {
      setPurchaseDetailLoading(false)
      setLines([{ product_id:'', product_name:'', qty_received:'', qty_good:'', qty_damaged:'0', unit_cost:'', batch_no:'', unit:'ခု' }])
      return
    }
    setPurchaseDetailLoading(true)
    setLines([])
    try {
      const cid = await getCompanyId()
      if (!cid) throw new Error('Company အချက်အလက် မရရှိပါ။')
      const { data, error } = await supabase.rpc('rpc_grn_purchase_detail_v1', {
        p_company_id: cid, p_purchase_id: id,
      })
      if (requestId !== selectedPurchaseRequestRef.current) return
      if (error) throw error
      const confirmedCompanyId = await getCompanyId()
      if (requestId !== selectedPurchaseRequestRef.current) return
      if (confirmedCompanyId !== cid) throw new Error('Active company ပြောင်းလဲသွားပါသည်။ ပြန်လည်ရွေးချယ်ပါ။')
      const purchase = data as Purchase
      if (purchase.purchase_currency_code !== 'MMK') throw new Error('GRN လက်ခံရန် MMK ဖြင့် မှတ်ပုံတင်ထားသော Purchase Order ကိုသာ ရွေးချယ်နိုင်ပါသည်။')
      setPurchases(prev => [purchase, ...prev.filter(item => item.id !== purchase.id && item.purchase_currency_code === 'MMK')])
      const pending = (purchase.items || []).filter((item:any) => Number(item.qty) > Number(item.received_qty || 0))
      setLines(pending.map((item:any) => ({
        product_id: item.product_id, product_name: item.product?.name || '',
        purchase_item_id: item.id, remaining_qty: Number(item.qty) - Number(item.received_qty || 0),
        qty_received: '', qty_good: '', qty_damaged: '0', unit_cost: String(item.unit_price),
        batch_no: '', unit: item.product?.unit || 'ခု',
      })))
    } catch (error) {
      if (requestId !== selectedPurchaseRequestRef.current) return
      console.error('[GRN] selected PO detail failed:', error)
      setMsg(error instanceof Error ? error.message : 'Purchase Order အသေးစိတ် ရယူ၍မရပါ။ ပြန်ရွေးချယ်ပါ။')
      setPurchaseId('')
      setLines([])
    } finally {
      if (requestId === selectedPurchaseRequestRef.current) setPurchaseDetailLoading(false)
    }
  }

  const handleSave = async () => {
    if (!canCreateGrn) { setMsg('GRN လက်ခံရန် grn, purchases နှင့် products Permission လိုအပ်ပါသည်။'); return }
    if (!purchaseId) { setMsg('GRN လက်ခံရန် Purchase Order ကို မဖြစ်မနေ ရွေးချယ်ပါ'); return }
    const receiptLines = lines.filter(l => String(l.qty_received).trim() !== '' && Number(l.qty_received) > 0)
    if (receiptLines.length === 0) { setMsg(t.grn_err_qty); return }
    if (receiptLines.some(l => !l.product_id)) { setMsg(t.grn_err_select_product); return }
    if (receiptLines.some(l => !Number.isFinite(Number(l.qty_received)) || Number(l.qty_received) <= 0)) { setMsg(t.grn_err_qty); return }
    if (receiptLines.some(l => !Number.isFinite(Number(l.qty_good || 0)) || !Number.isFinite(Number(l.qty_damaged || 0))
      || Number(l.qty_good || 0) < 0 || Number(l.qty_damaged || 0) < 0
      || Math.abs(Number(l.qty_good || 0) + Number(l.qty_damaged || 0) - Number(l.qty_received)) > 0.0001)) {
      setMsg('ရောင်းချနိုင် Qty + ပျက်စီး Qty = လက်ခံရရှိ Qty ဖြစ်ရပါမည်'); return
    }
    if (receiptLines.some(l => l.remaining_qty !== undefined && Number(l.qty_received) > l.remaining_qty)) { setMsg('ကျန်ရှိသော PO အရေအတွက်ထက် ပိုလက်ခံ၍မရပါ'); return }
    if (receiptLines.some(l => !Number.isFinite(Number(l.unit_cost || 0)) || Number(l.unit_cost || 0) < 0)) { setMsg('Unit cost မှားနေပါသည်'); return }

    setSaving(true); setMsg('')
    const items = receiptLines.map(l => ({
      purchase_item_id: l.purchase_item_id || null,
      product_id: l.product_id,
      unit: l.unit || 'ခု',
      qty_received: Number(l.qty_received),
      qty_good: Number(l.qty_good || 0),
      qty_damaged: Number(l.qty_damaged || 0),
      unit_cost: Number(l.unit_cost || 0),
      batch_no: l.batch_no || '',
    }))
    const requestPayload = {
      p_purchase_id: purchaseId || null,
      p_supplier_id: purchases.find(p => p.id === purchaseId)?.supplier_id || null,
      p_received_date: receivedDate,
      p_vehicle_no: vehicleNo || null,
      p_carrier_name: carrierName || null,
      p_notes: notes || null,
      p_items: items,
    }
    let grnNo: string
    try {
      grnNo = await getPendingRequestKey(
        'erp2:grn:pending',
        requestPayload,
        () => 'GRN-' + crypto.randomUUID().slice(0, 8).toUpperCase(),
      )
    } catch (error) {
      setMsg(error instanceof Error ? error.message : 'Secure request key unavailable')
      setSaving(false); return
    }
    setPendingGrnNo(grnNo)
    markPendingRequestAttempted('erp2:grn:pending', grnNo)
    try {
      const { error } = await supabase.rpc('rpc_create_grn_v2', {
        p_grn_no: grnNo,
        ...requestPayload,
        p_items: items.map(item => ({ ...item, batch_no: item.batch_no || grnNo })),
      })
      if (error) {
        const errorCode = typeof error.code === 'string' && error.code.trim() ? error.code : 'UNKNOWN'
        console.error('[GRN] save RPC rejected:', {
          code: errorCode,
          message: error.message,
          details: error.details,
          hint: error.hint,
        })
        const reason = errorCode === '42501'
          ? 'လုပ်ပိုင်ခွင့် သို့မဟုတ် Company Access ကို စစ်ဆေးပါ။'
          : errorCode === 'PGRST202'
            ? 'Backend RPC Version မကိုက်ညီပါ။'
            : errorCode === '22023'
              ? 'PO, Shipment, Qty သို့မဟုတ် Cost စည်းမျဉ်းတစ်ခု မကိုက်ညီပါ။'
              : errorCode === '23505'
                ? 'ထပ်နေသော GRN မှတ်တမ်း ဖြစ်နိုင်ပါသည်။'
                : 'အချက်အလက်များနှင့် Backend ချိတ်ဆက်မှုကို စစ်ဆေးပါ။'
        setMsg(`GRN သိမ်းဆည်း၍မရပါ။ ${reason} (Error Code: ${errorCode})`)
        setSaving(false)
        return
      }
    } catch (error) {
      const caught = error as { code?: unknown; message?: unknown }
      const errorCode = typeof caught?.code === 'string' && caught.code.trim() ? caught.code : 'UNKNOWN'
      console.error('[GRN] save request failed:', { code: errorCode, message: caught?.message })
      setMsg(`GRN သိမ်းဆည်းမှု အတည်မပြုနိုင်ပါ။ မှတ်တမ်းကို ပြန်စစ်ပါ။ (Error Code: ${errorCode})`)
      setSaving(false)
      return
    }

    clearPendingRequest('erp2:grn:pending', grnNo)
    setPendingGrnNo(null)
    setModal(false)
    setSaving(false)
    void fetchAll()
  }

  const handleDelete = (id: string) => {
    if (!canDeleteGrn) return
    showConfirm(t.grn_delete_confirm, async () => {
      try {
        const { error } = await supabase.rpc('rpc_delete_grn_v2', { p_grn_id: id })
        if (error) throw error
        await fetchAll()
      } catch (error) {
        console.error('[GRN] delete failed:', error)
        setLoadError('GRN မှတ်တမ်းကို ဖျက်၍မရပါ။ အခြေအနေကို စစ်ဆေးပြီး ပြန်ကြိုးစားပါ။')
      }
    })
  }

  if (!permissionsReady) {
    return <AppLayout><div role="status" className="p-6 text-sm text-ink-secondary">Permission စစ်ဆေးနေသည်...</div></AppLayout>
  }
  if (!canViewGrn) {
    return <AppLayout><div role="alert" className="p-6 text-sm text-danger">လုပ်ပိုင်ခွင့် မရှိပါ။ GRN Permission လိုအပ်ပါသည်။</div></AppLayout>
  }

  return (
    <AppLayout>
      <div className="px-3 py-4 md:p-6 max-w-5xl mx-auto">
        <div className="flex items-center justify-between gap-3 mb-4">
          <h1 className="text-xl font-bold text-ink"><Package className="inline w-6 h-6 mr-1.5 align-[-3px]" />{t.page_grn}</h1>
          {canCreateGrn && <button onClick={openModal} className="text-sm px-4 py-2 rounded-lg font-medium text-white bg-[var(--color-primary)] min-h-11">{t.grn_add_btn}</button>}
        </div>

        {loadError && <div role="alert" className="mb-4 rounded-xl border border-danger-border bg-danger-bg px-4 py-3 text-sm text-danger">{loadError}</div>}
        {permissionsReady && canViewGrn && !canLoadPurchases && (
          <div role="status" className="mb-4 rounded-xl border border-info-border bg-info-bg px-4 py-3 text-sm text-info">
            GRN မှတ်တမ်းကို ကြည့်ရှုနိုင်ပါသည်။ PO ရွေးချယ်ပြီး လက်ခံခြင်းနှင့် GRN ပြန်လည်ဖျက်သိမ်းခြင်းအတွက် Purchases Permission လိုအပ်ပါသည်။ GRN အသစ်လက်ခံရန် Products Permission လည်း လိုအပ်ပါသည်။
          </div>
        )}

        <div className="mb-3">
          <label className="block text-xs font-medium text-ink-secondary mb-1">GRN Search</label>
          <input value={grnSearch} onChange={e => { setGrnSearch(e.target.value); setGrnPage(1) }}
            placeholder="GRN No / Supplier / PO" maxLength={100} className="w-full min-h-11 rounded-lg border border-line bg-canvas px-3 text-sm" />
          <p className="mt-1 text-xs text-ink-muted">စုစုပေါင်း {grnTotal} မှတ်တမ်း</p>
        </div>
        <div className="space-y-3">
          {loading ? (
            <div className="text-center p-8 text-ink-secondary">{t.loading}</div>
          ) : grns.length === 0 ? (
            <div className="text-center p-8 text-ink-secondary">{t.grn_no_data}</div>
          ) : grns.map(g => (
            <div key={g.id} className="rounded-xl p-4 bg-surface-1 border border-line shadow-sm">
              <div className="flex items-start justify-between">
                <div className="flex-1">
                  <div className="flex flex-wrap items-center gap-2 mb-2">
                    <span className="font-mono text-sm px-2 py-0.5 rounded font-bold bg-info-bg text-info">{g.grn_no}</span>
                    <span className="text-sm text-ink-secondary"><Calendar className="inline w-3.5 h-3.5 mr-1" />{g.received_date}</span>
                    {g.supplier?.contact_name && <span className="text-sm text-ink"><Store className="inline w-3.5 h-3.5 mr-1" />{g.supplier.contact_name}</span>}
                    {g.purchase?.po_no && <span className="text-xs px-2 py-0.5 rounded bg-info-bg text-info">PO {g.purchase.po_no}</span>}
                    {g.carrier_name && <span className="text-xs text-ink-muted"><Truck className="inline w-3.5 h-3.5 mr-1" />{g.carrier_name}</span>}
                    {g.vehicle_no && <span className="text-xs bg-surface-3 px-2 py-0.5 rounded"><Car className="inline w-3.5 h-3.5 mr-1" />{g.vehicle_no}</span>}
                    <span className="text-xs text-ink-muted">{t.grn_received_by}: {g.received_by}</span>
                  </div>
                  <div className="space-y-1 ml-2">
                    {(g.items || []).map((item: any, i: number) => (
                      <div key={i} className="flex items-center gap-2 text-sm">
                        <span className="w-1.5 h-1.5 rounded-full bg-green-400 inline-block"></span>
                        <span className="font-medium text-ink">{item.product?.name}</span>
                        <span className="text-info font-bold">လက်ခံ {item.qty_received} {item.product?.unit}</span>
                        <span className="text-success text-xs">ရောင်းချ {item.qty_good ?? item.qty_received}</span>
                        {Number(item.qty_damaged || 0) > 0 && <span className="text-danger text-xs">ပျက်စီး {item.qty_damaged}</span>}
                        <span className="text-xs bg-surface-3 px-1.5 py-0.5 rounded text-ink-muted">#{item.batch_no}</span>
                        <span className="text-ink-muted text-xs">K {Number(item.unit_cost).toLocaleString()}{t.grn_per_unit}</span>
                      </div>
                    ))}
                  </div>
                  {g.notes && <p className="text-xs text-ink-muted mt-2 ml-2"><StickyNote className="inline w-3.5 h-3.5 mr-1" />{g.notes}</p>}
                </div>
                {canDeleteGrn && !g.purchase?.is_received && <button onClick={() => handleDelete(g.id)} className="ml-4 px-3 py-1 rounded text-xs text-white bg-red-500 min-h-11 active:scale-95 hover:brightness-110">{t.btn_delete}</button>}
              </div>
            </div>
          ))}
        </div>
        <div className="mt-4 flex items-center justify-between gap-3">
          <button onClick={() => setGrnPage(page => Math.max(1, page - 1))} disabled={grnPage <= 1 || loading}
            className="min-h-10 rounded-lg border border-line px-3 text-sm disabled:opacity-40">Previous page</button>
          <span className="text-xs text-ink-muted">Page {grnPage} / {Math.max(1, Math.ceil(grnTotal / 50))}</span>
          <button onClick={() => setGrnPage(page => page + 1)} disabled={loading || grnPage >= Math.ceil(grnTotal / 50)}
            className="min-h-10 rounded-lg border border-line px-3 text-sm disabled:opacity-40">Next page</button>
        </div>
      </div>

      <ERPModal open={!!modal}>{modal && (
        <div className="fixed inset-0 bg-black bg-opacity-50 flex items-center justify-center z-50 p-4">
          <div className="payment-task erp-mobile-form-sheet rounded-t-2xl md:rounded-xl p-5 w-full max-w-2xl shadow-xl max-h-[92vh] overflow-y-auto bg-surface-1 text-ink">
            <h2 className="text-lg font-bold mb-4">{t.grn_modal_title}</h2>

            <div className="grid grid-cols-1 sm:grid-cols-2 gap-3 mb-3">
              <div className="sm:col-span-2">
                <label className="block text-xs font-medium text-ink-secondary mb-1">Purchase Order (PO) — မဖြစ်မနေ ရွေးချယ်ရန်</label>
                <input value={purchaseSearch} onChange={e => { setPurchaseSearch(e.target.value); setPurchasePage(1) }}
                  placeholder="Pending PO No / Supplier Search" maxLength={100} className="mb-2 w-full min-h-11 rounded-lg border border-line bg-canvas px-3 text-sm" />
                <div className="mb-2 flex items-center justify-between gap-2 text-xs text-ink-muted">
                  <button type="button" onClick={() => setPurchasePage(page => Math.max(1, page - 1))}
                    disabled={purchasePage <= 1 || loading} className="rounded border border-line px-2 py-1 disabled:opacity-40">Previous page</button>
                  <span>Pending PO {purchaseTotal} · Page {purchasePage}/{Math.max(1, Math.ceil(purchaseTotal / 50))}</span>
                  <button type="button" onClick={() => setPurchasePage(page => page + 1)}
                    disabled={loading || purchasePage >= Math.ceil(purchaseTotal / 50)}
                    className="rounded border border-line px-2 py-1 disabled:opacity-40">Next page</button>
                </div>
                <ERPSelect value={purchaseId} onChange={e => selectPurchase(e.target.value)} className="pos-search w-full min-h-[48px] p-3 rounded-xl text-sm bg-canvas border border-line text-ink">
                  <option value="">Purchase Order ရွေးချယ်ပါ</option>
                   {purchases.filter(p => p.id === purchaseId).map(p => <option key={p.id} value={p.id}>{p.po_no} — {p.supplier?.contact_name || 'Supplier မရှိ'}</option>)}
                  {purchases.filter(p => p.id !== purchaseId).map(p => <option key={p.id} value={p.id}>{p.po_no} — {p.supplier?.contact_name || 'Supplier မရှိ'}</option>)}
                </ERPSelect>
              </div>
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">{t.grn_supplier}</label>
                <div className="min-h-[48px] p-3 rounded-xl text-sm border bg-canvas border-line">
                  {purchases.find(p => p.id === purchaseId)?.supplier?.contact_name || 'Purchase Order ရွေးချယ်ပါ'}
                </div>
              </div>
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">{t.grn_received_date}</label>
                <ERPDatePicker value={receivedDate} onChange={e => setReceivedDate(e.target.value)} className="pos-search w-full min-h-[48px] p-3 rounded-xl text-sm bg-canvas border border-line text-ink" />
              </div>
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">{t.grn_carrier}</label>
                <input type="text" value={carrierName} onChange={e => setCarrierName(e.target.value)}
                  className="pos-search w-full min-h-[48px] p-3 rounded-xl text-sm bg-canvas border border-line text-ink" placeholder={t.grn_carrier_placeholder} />
              </div>
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">{t.grn_vehicle}</label>
                <input type="text" value={vehicleNo} onChange={e => setVehicleNo(e.target.value)}
                  className="pos-search w-full min-h-[48px] p-3 rounded-xl text-sm bg-canvas border border-line text-ink" placeholder={t.grn_vehicle_placeholder} />
              </div>
            </div>

            {purchaseId ? (
            <div className="space-y-3">
            <div className="mb-3">
              <div className="flex justify-between mb-2">
                <label className="text-xs font-medium text-ink-secondary">{t.grn_items_label}</label>
                {!purchaseId && <span className="text-xs text-ink-muted">PO ရွေးပြီးမှ လက်ခံနိုင်ပါသည်</span>}
              </div>
              <div className="space-y-2">
                {lines.map((l, i) => (
                  <div key={i} className="border rounded-lg p-2 bg-surface-2">
                    <div className="flex gap-2 mb-1">
                      <div className="flex-1">
                        <div className="w-full p-2 border rounded text-sm bg-surface-1">
                          {l.product_name} — ကျန် Qty {l.remaining_qty} {l.unit}
                        </div>
                      </div>
                      {lines.length > 1 && (
                        <button onClick={() => removeLine(i)} className="text-danger text-lg px-1 min-h-11 min-w-11 rounded-lg hover:bg-danger-bg active:scale-95">×</button>
                      )}
                    </div>
                    <div className="grid grid-cols-2 md:grid-cols-5 gap-2">
                      <div>
                        <label className="text-xs text-ink-muted">လက်ခံ Qty ({l.unit || 'ခု'})</label>
                        <input type="text" inputMode="numeric" value={l.qty_received} max={l.remaining_qty}
                          onChange={e => { const v = toEnglishNumber(e.target.value); if(/^[0-9.]*$/.test(v)) updateLine(i, 'qty_received', v) }}
                          className="w-full p-2 border rounded text-sm mt-0.5" />
                      </div>
                      <div>
                        <label className="text-xs text-success">ရောင်းချနိုင် Qty</label>
                        <input type="text" inputMode="numeric" value={l.qty_good}
                          onChange={e => { const v = toEnglishNumber(e.target.value); if(/^[0-9.]*$/.test(v)) updateLine(i, 'qty_good', v) }}
                          className="w-full p-2 border border-success-border rounded text-sm mt-0.5" />
                      </div>
                      <div>
                        <label className="text-xs text-danger">ပျက်စီး Qty</label>
                        <input type="text" inputMode="numeric" value={l.qty_damaged}
                          onChange={e => { const v = toEnglishNumber(e.target.value); if(/^[0-9.]*$/.test(v)) updateLine(i, 'qty_damaged', v) }}
                          className="w-full p-2 border border-danger-border rounded text-sm mt-0.5" />
                      </div>
                      <div>
                        <label className="text-xs text-ink-muted">{t.grn_cost_label}</label>
                        <input type="text" inputMode="numeric" value={l.unit_cost} readOnly={!!purchaseId}
                          onChange={e => { const v = toEnglishNumber(e.target.value); if(/^[0-9.]*$/.test(v)) updateLine(i, 'unit_cost', v) }}
                          className="w-full p-2 border rounded text-sm mt-0.5" />
                      </div>
                      <div>
                        <label className="text-xs text-ink-muted">{t.grn_batch_label}</label>
                        <input type="text" value={l.batch_no}
                          onChange={e => updateLine(i, 'batch_no', e.target.value)}
                          className="w-full p-2 border rounded text-sm mt-0.5" placeholder={t.grn_batch_placeholder} />
                      </div>
                    </div>
                  </div>
                ))}
              </div>
            </div>

            <div className="mb-3 rounded-lg border border-info-border bg-info-bg p-3 text-xs text-info">
              လက်ခံ Qty ကို ရောင်းချနိုင် Qty နှင့် ပျက်စီး Qty ခွဲထည့်ပါ။ ရောင်းချနိုင်သောပမာဏသာ Sellable Stock ထဲဝင်မည်။ ပျက်စီးပစ္စည်းသည် Quarantine ထဲသီးခြားဝင်မည်ဖြစ်ပြီး Supplier AP ကို ထပ်မံမတိုးပါ။
            </div>
            <div className="bg-info-bg rounded-lg p-3 mb-3 text-sm flex justify-between">
              <span>{t.grn_summary_types}: <strong>{lines.length}</strong></span>
              <span>{t.grn_summary_qty}: <strong>{totalQty}</strong></span>
              <span>{t.grn_summary_cost}: <strong className="text-info">K {totalCost.toLocaleString()}</strong></span>
            </div>
            </div>
            ) : (
              <div className="mb-3 rounded-lg border border-dashed p-4 text-sm text-ink-muted">
                Purchase Order ကို အရင်ရွေးချယ်ပါ။ လက်ကျန်ပစ္စည်းလိုင်းများကို PO မှ အလိုအလျောက် ဖြည့်ပေးပါမည်။
              </div>
            )}

            <div>
              <label className="block text-xs font-medium text-ink-secondary mb-1">{t.grn_notes}</label>
              <input type="text" value={notes} onChange={e => setNotes(e.target.value)}
                className="pos-search w-full min-h-[48px] p-3 rounded-xl text-sm bg-canvas border border-line text-ink" placeholder={t.grn_notes_placeholder} />
            </div>

            {msg && <p className={'text-sm mt-3 ' + (msg.includes('✓') ? 'text-success' : 'text-danger')}>{msg}</p>}
            <div className="flex gap-2 mt-4">
              <button onClick={() => { discardUnsubmittedRequest('erp2:grn:pending', pendingGrnNo); setModal(false); setPendingGrnNo(null) }} disabled={saving} className="material-control flex-1 min-h-[52px] py-2 border rounded-xl text-sm disabled:opacity-50">{t.btn_cancel}</button>
              <Button variant="primary" size="lg" onClick={handleSave} disabled={saving || !purchaseId || purchaseDetailLoading} className="flex-1">
                {saving ? t.loading : t.grn_save_btn}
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
