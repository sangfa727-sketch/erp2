'use client'
import { getCompanyId } from '@/lib/getCompanyId'
import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase'
import { getDb } from '@/lib/db'
import { toEnglishNumber } from '@/lib/utils'
import AppLayout from '@/components/layout/AppLayout'
import { useI18n } from '@/lib/i18n'
import ConfirmModal from '@/components/ui/ConfirmModal'
import { clearPendingRequest, discardUnsubmittedRequest, getPendingRequestKey, markPendingRequestAttempted } from '@/lib/idempotency'

interface GRN {
  id: string; grn_no: string; received_date: string; received_by: string
  supplier_id: string | null; vehicle_no: string | null; carrier_name: string | null
  notes: string | null; purchase_id?: string | null; supplier?: { contact_name: string }; purchase?: { po_no: string; is_received: boolean }; items?: any[]
}
interface Product { id: string; name: string; unit: string; base_cost: number; stock_qty: number }
interface Supplier { id: string; contact_name: string }
interface Purchase { id: string; po_no: string; supplier_id: string | null; is_received: boolean; supplier?: { contact_name: string }; items: any[] }
interface LineItem {
  product_id: string; product_name: string; qty_received: any; unit_cost: any
  batch_no: string; unit: string; isNew?: boolean; newName?: string
  purchase_item_id?: string; remaining_qty?: number
}

export default function GRNPage() {
  const { t } = useI18n()
  const [grns, setGrns] = useState<GRN[]>([])
  const [products, setProducts] = useState<Product[]>([])
  const [suppliers, setSuppliers] = useState<Supplier[]>([])
  const [purchases, setPurchases] = useState<Purchase[]>([])
  const [purchaseId, setPurchaseId] = useState('')
  const [uoms, setUoms] = useState<string[]>(['ခု'])
  const [loading, setLoading] = useState(true)
  const [modal, setModal] = useState(false)
  const [saving, setSaving] = useState(false)
  const [pendingGrnNo, setPendingGrnNo] = useState<string | null>(null)
  const [msg, setMsg] = useState('')
  const [confirmState, setConfirmState] = useState<{open:boolean;msg:string;cb:()=>void}>({open:false,msg:'',cb:()=>{}})
  const showConfirm = (msg: string, cb: ()=>void) => setConfirmState({open:true,msg,cb})
  const hideConfirm = () => setConfirmState(s=>({...s,open:false}))
  const supabase = createClient() // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS

  const [supplierId, setSupplierId] = useState('')
  const [receivedDate, setReceivedDate] = useState(new Date().toISOString().split('T')[0])
  const [vehicleNo, setVehicleNo] = useState('')
  const [carrierName, setCarrierName] = useState('')
  const [notes, setNotes] = useState('')
  const [lines, setLines] = useState<LineItem[]>([{ product_id:'', product_name:'', qty_received:'', unit_cost:'', batch_no:'', unit:'ခု' }])

  const fetchAll = async () => {
    const cid = await getCompanyId()
    setLoading(true)
    const [{ data: grnData }, { data: prods }, { data: sups }, { data: uomData }, { data: purchaseData }] = await Promise.all([
      supabase.from('grn').select('*, supplier:supplier_id(contact_name), purchase:purchase_id(po_no,is_received), items:grn_items(id,qty_received,unit_cost,batch_no,product:product_id(name,unit))').eq('company_id', cid).order('received_date', { ascending: false }),
      supabase.from('products').select('id,name,unit,base_cost,stock_qty').eq('is_deleted', false).eq('company_id', cid).order('name'),
      supabase.from('contacts').select('id,contact_name').in('contact_type', ['Supplier','Both']).eq('company_id', cid).order('contact_name'),
      supabase.from('uom').select('name').order('name'),
      supabase.from('purchases').select('id,po_no,supplier_id,is_received,supplier:supplier_id(contact_name),items:purchase_items(id,product_id,qty,unit_price,received_qty,product:product_id(name,unit))').eq('company_id', cid).eq('is_received', false).order('created_at', { ascending: false }),
    ])
    setGrns((grnData as any) || [])
    setProducts(prods || [])
    setSuppliers(sups || [])
    setUoms(uomData ? uomData.map((u:any) => u.name) : ['ခု'])
    setPurchases(((purchaseData as any[]) || []).filter(p => !p.is_received && (p.items || []).some((item:any) => Number(item.received_qty || 0) < Number(item.qty))))
    setLoading(false)
  }

  useEffect(() => { fetchAll() }, [])

  const addLine = () => setLines([...lines, { product_id:'', product_name:'', qty_received:'', unit_cost:'', batch_no:'', unit:'ခု' }])
  const removeLine = (i: number) => setLines(lines.filter((_, idx) => idx !== i))
  const updateLine = (i: number, field: string, value: any) => {
    setLines(prev => prev.map((item, idx) => {
      if (idx !== i) return item
      if (field === 'product_id') {
        if (value === '__new__') return { ...item, isNew: true, product_id: '', product_name: '', unit_cost: '', unit: 'ခု' }
        const prod = products.find(p => p.id === value)
        return { ...item, isNew: false, product_id: value, product_name: prod?.name || '', unit_cost: prod?.base_cost?.toString() || '', unit: prod?.unit || 'ခု' }
      }
      return { ...item, [field]: value }
    }))
  }

  const totalQty = lines.reduce((s, l) => s + Number(l.qty_received || 0), 0)
  const totalCost = lines.reduce((s, l) => s + (Number(l.qty_received || 0) * Number(l.unit_cost || 0)), 0)

  const openModal = () => {
    setPurchaseId(''); setSupplierId(''); setReceivedDate(new Date().toISOString().split('T')[0])
    setVehicleNo(''); setCarrierName(''); setNotes('')
    setLines([{ product_id:'', product_name:'', qty_received:'', unit_cost:'', batch_no:'', unit:'ခု' }])
    setPendingGrnNo(null)
    setMsg(''); setModal(true)
  }

  const selectPurchase = (id: string) => {
    setPurchaseId(id)
    const purchase = purchases.find(p => p.id === id)
    if (!purchase) {
      setSupplierId('')
      setLines([{ product_id:'', product_name:'', qty_received:'', unit_cost:'', batch_no:'', unit:'ခု' }])
      return
    }
    setSupplierId(purchase.supplier_id || '')
    const pending = (purchase.items || []).filter((item:any) => Number(item.qty) > Number(item.received_qty || 0))
    setLines(pending.map((item:any) => ({
      product_id: item.product_id, product_name: item.product?.name || '',
      purchase_item_id: item.id, remaining_qty: Number(item.qty) - Number(item.received_qty || 0),
      qty_received: '', unit_cost: String(item.unit_price), batch_no: '', unit: item.product?.unit || 'ခု',
    })))
  }

  const handleSave = async () => {
    if (!purchaseId) { setMsg('GRN လက်ခံရန် Purchase Order ကို မဖြစ်မနေ ရွေးချယ်ပါ'); return }
    const receiptLines = lines.filter(l => String(l.qty_received).trim() !== '' && Number(l.qty_received) > 0)
    if (receiptLines.length === 0) { setMsg(t.grn_err_qty); return }
    if (receiptLines.some(l => !l.product_id && !l.isNew)) { setMsg(t.grn_err_select_product); return }
    if (receiptLines.some(l => l.isNew && !l.newName?.trim())) { setMsg(t.grn_err_new_name); return }
    if (receiptLines.some(l => !Number.isFinite(Number(l.qty_received)) || Number(l.qty_received) <= 0)) { setMsg(t.grn_err_qty); return }
    if (receiptLines.some(l => l.remaining_qty !== undefined && Number(l.qty_received) > l.remaining_qty)) { setMsg('ကျန်ရှိသော PO အရေအတွက်ထက် ပိုလက်ခံ၍မရပါ'); return }
    if (receiptLines.some(l => !Number.isFinite(Number(l.unit_cost || 0)) || Number(l.unit_cost || 0) < 0)) { setMsg('Unit cost မှားနေပါသည်'); return }

    setSaving(true); setMsg('')
    const items = receiptLines.map(l => ({
      purchase_item_id: l.purchase_item_id || null,
      product_id: l.isNew ? null : l.product_id,
      new_name: l.isNew ? l.newName : null,
      unit: l.unit || 'ခု',
      qty_received: Number(l.qty_received),
      unit_cost: Number(l.unit_cost || 0),
      batch_no: l.batch_no || '',
    }))
    const requestPayload = {
      p_purchase_id: purchaseId || null,
      p_supplier_id: supplierId || null,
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
        setMsg('GRN သိမ်းမရပါ: ' + error.message)
        setSaving(false)
        return
      }
    } catch (error) {
      setMsg('GRN သိမ်းဆည်းမှု အတည်မပြုနိုင်ပါ: ' + (error instanceof Error ? error.message : 'Network error'))
      setSaving(false)
      return
    }

    setMsg('✅')
    clearPendingRequest('erp2:grn:pending', grnNo)
    setPendingGrnNo(null)
    await fetchAll()
    setTimeout(() => setModal(false), 1000)
    setSaving(false)
  }

  const handleDelete = (id: string) => {
    showConfirm(t.grn_delete_confirm, async () => {
      const { error } = await supabase.rpc('rpc_delete_grn_v2', { p_grn_id: id })
      if (error) {
        setMsg('GRN ကို ဖျက်မရပါ: ' + error.message)
        return
      }
      await fetchAll()
    })
  }

  return (
    <AppLayout>
      <div className="px-3 py-4 md:p-6 max-w-5xl mx-auto">
        <div className="flex items-center justify-between gap-3 mb-4">
          <h1 className="text-xl font-bold" style={{color:'var(--color-text)'}}>📦 {t.page_grn}</h1>
          <button onClick={openModal} className="text-sm px-4 py-2 rounded-lg font-medium text-white" style={{backgroundColor:'var(--color-primary)'}}>{t.grn_add_btn}</button>
        </div>

        <div className="space-y-3">
          {loading ? (
            <div className="text-center p-8" style={{color:'var(--color-text-sub)'}}>{t.loading}</div>
          ) : grns.length === 0 ? (
            <div className="text-center p-8" style={{color:'var(--color-text-sub)'}}>{t.grn_no_data}</div>
          ) : grns.map(g => (
            <div key={g.id} className="material-control rounded-xl p-4"
              style={{backgroundColor:'var(--color-card)', border:'1px solid var(--color-border)', boxShadow:'0 1px 3px rgba(0,0,0,0.05)'}}>
              <div className="flex items-start justify-between">
                <div className="flex-1">
                  <div className="flex flex-wrap items-center gap-2 mb-2">
                    <span className="font-mono text-sm px-2 py-0.5 rounded font-bold" style={{backgroundColor:'#eff6ff', color:'#1d4ed8'}}>{g.grn_no}</span>
                    <span className="text-sm" style={{color:'var(--color-text-sub)'}}>📅 {g.received_date}</span>
                    {g.supplier?.contact_name && <span className="text-sm" style={{color:'var(--color-text)'}}>🏪 {g.supplier.contact_name}</span>}
                    {g.purchase?.po_no && <span className="text-xs px-2 py-0.5 rounded bg-indigo-50 text-indigo-700">PO {g.purchase.po_no}</span>}
                    {g.purchase?.po_no && <span className="text-xs px-2 py-0.5 rounded bg-indigo-50 text-indigo-700">PO {g.purchase.po_no}</span>}
                    {g.carrier_name && <span className="text-xs text-gray-500">🚚 {g.carrier_name}</span>}
                    {g.vehicle_no && <span className="text-xs bg-gray-100 px-2 py-0.5 rounded">🚗 {g.vehicle_no}</span>}
                    <span className="text-xs text-gray-400">{t.grn_received_by}: {g.received_by}</span>
                  </div>
                  <div className="space-y-1 ml-2">
                    {(g.items || []).map((item: any, i: number) => (
                      <div key={i} className="flex items-center gap-2 text-sm">
                        <span className="w-1.5 h-1.5 rounded-full bg-green-400 inline-block"></span>
                        <span className="font-medium text-gray-800">{item.product?.name}</span>
                        <span className="text-blue-700 font-bold">× {item.qty_received} {item.product?.unit}</span>
                        <span className="text-xs bg-gray-100 px-1.5 py-0.5 rounded text-gray-500">#{item.batch_no}</span>
                        <span className="text-gray-400 text-xs">K {Number(item.unit_cost).toLocaleString()}{t.grn_per_unit}</span>
                      </div>
                    ))}
                  </div>
                  {g.notes && <p className="text-xs text-gray-400 mt-2 ml-2">📝 {g.notes}</p>}
                </div>
                {!g.purchase?.is_received && <button onClick={() => handleDelete(g.id)} className="ml-4 px-3 py-1 rounded text-xs text-white" style={{backgroundColor:'#ef4444'}}>{t.btn_delete}</button>}
              </div>
            </div>
          ))}
        </div>
      </div>

      {modal && (
        <div className="fixed inset-0 bg-black bg-opacity-50 flex items-center justify-center z-50 p-4">
          <div className="payment-task rounded-t-2xl md:rounded-xl p-5 w-full max-w-2xl shadow-xl max-h-[92vh] overflow-y-auto" style={{backgroundColor:'var(--color-card)', color:'var(--color-text)'}}>
            <h2 className="text-lg font-bold mb-4">{t.grn_modal_title}</h2>

            <div className="grid grid-cols-1 sm:grid-cols-2 gap-3 mb-3">
              <div className="sm:col-span-2">
                <label className="block text-xs font-medium text-gray-700 mb-1">Purchase Order (PO) — မဖြစ်မနေ ရွေးချယ်ရန်</label>
                <select value={purchaseId} onChange={e => selectPurchase(e.target.value)} className="pos-search w-full min-h-[48px] p-3 rounded-xl text-sm" style={{backgroundColor:'var(--color-bg)', border:'1px solid var(--color-border)', color:'var(--color-text)'}}>
                  <option value="">Purchase Order ရွေးချယ်ပါ</option>
                  {purchases.map(p => <option key={p.id} value={p.id}>{p.po_no} — {p.supplier?.contact_name || 'Supplier မရှိ'}</option>)}
                </select>
              </div>
              <div>
                <label className="block text-xs font-medium text-gray-700 mb-1">{t.grn_supplier}</label>
                {purchaseId ? (
                  <div className="min-h-[48px] p-3 rounded-xl text-sm border" style={{backgroundColor:'var(--color-bg)', borderColor:'var(--color-border)'}}>{purchases.find(p => p.id === purchaseId)?.supplier?.contact_name || 'PO Supplier'}</div>
                ) : (
                  <select value={supplierId} onChange={e => setSupplierId(e.target.value)} className="pos-search w-full min-h-[48px] p-3 rounded-xl text-sm" style={{backgroundColor:'var(--color-bg)', border:'1px solid var(--color-border)', color:'var(--color-text)'}}>
                    <option value="">{t.grn_no_supplier}</option>
                    {suppliers.map(s => <option key={s.id} value={s.id}>{s.contact_name}</option>)}
                  </select>
                )}
              </div>
              <div>
                <label className="block text-xs font-medium text-gray-700 mb-1">{t.grn_received_date}</label>
                <input type="date" value={receivedDate} onChange={e => setReceivedDate(e.target.value)} className="pos-search w-full min-h-[48px] p-3 rounded-xl text-sm" style={{backgroundColor:'var(--color-bg)', border:'1px solid var(--color-border)', color:'var(--color-text)'}} />
              </div>
              <div>
                <label className="block text-xs font-medium text-gray-700 mb-1">{t.grn_carrier}</label>
                <input type="text" value={carrierName} onChange={e => setCarrierName(e.target.value)}
                  className="pos-search w-full min-h-[48px] p-3 rounded-xl text-sm" style={{backgroundColor:'var(--color-bg)', border:'1px solid var(--color-border)', color:'var(--color-text)'}} placeholder={t.grn_carrier_placeholder} />
              </div>
              <div>
                <label className="block text-xs font-medium text-gray-700 mb-1">{t.grn_vehicle}</label>
                <input type="text" value={vehicleNo} onChange={e => setVehicleNo(e.target.value)}
                  className="pos-search w-full min-h-[48px] p-3 rounded-xl text-sm" style={{backgroundColor:'var(--color-bg)', border:'1px solid var(--color-border)', color:'var(--color-text)'}} placeholder={t.grn_vehicle_placeholder} />
              </div>
            </div>

            <div className="mb-3">
              <div className="flex justify-between mb-2">
                <label className="text-xs font-medium text-gray-700">{t.grn_items_label}</label>
                {!purchaseId && <span className="text-xs text-gray-400">PO ရွေးပြီးမှ လက်ခံနိုင်ပါသည်</span>}
              </div>
              <div className="space-y-2">
                {lines.map((l, i) => (
                  <div key={i} className="border rounded-lg p-2 bg-gray-50">
                    <div className="flex gap-2 mb-1">
                      <div className="flex-1">
                        {purchaseId ? (
                          <div className="w-full p-2 border rounded text-sm bg-white">{l.product_name} — ကျန် Qty {l.remaining_qty} {l.unit}</div>
                        ) : (
                          <select value={l.isNew ? '__new__' : l.product_id}
                            onChange={e => updateLine(i, 'product_id', e.target.value)}
                            className="w-full p-2 border rounded text-sm bg-white">
                            <option value="">{t.grn_product_select}</option>
                            <option value="__new__">{t.grn_new_product}</option>
                            {products.map(p => <option key={p.id} value={p.id}>{p.name} ({p.unit})</option>)}
                          </select>
                        )}
                        {l.isNew && (
                          <div className="flex gap-1 mt-1">
                            <input type="text" value={l.newName || ''} onChange={e => updateLine(i, 'newName', e.target.value)}
                              placeholder={t.grn_new_name_placeholder} className="flex-1 p-2 border rounded text-sm border-blue-400" />
                            <select value={l.unit} onChange={e => updateLine(i, 'unit', e.target.value)}
                              className="w-20 p-2 border rounded text-sm border-blue-400">
                              {uoms.map(u => <option key={u} value={u}>{u}</option>)}
                            </select>
                          </div>
                        )}
                      </div>
                      {lines.length > 1 && (
                        <button onClick={() => removeLine(i)} className="text-red-500 text-lg px-1">×</button>
                      )}
                    </div>
                    <div className="grid grid-cols-3 gap-2">
                      <div>
                        <label className="text-xs text-gray-500">{t.grn_qty_label} ({l.unit || 'ခု'})</label>
                        <input type="text" inputMode="numeric" value={l.qty_received} max={l.remaining_qty}
                          onChange={e => { const v = toEnglishNumber(e.target.value); if(/^[0-9.]*$/.test(v)) updateLine(i, 'qty_received', v) }}
                          className="w-full p-2 border rounded text-sm mt-0.5" />
                      </div>
                      <div>
                        <label className="text-xs text-gray-500">{t.grn_cost_label}</label>
                        <input type="text" inputMode="numeric" value={l.unit_cost} readOnly={!!purchaseId}
                          onChange={e => { const v = toEnglishNumber(e.target.value); if(/^[0-9.]*$/.test(v)) updateLine(i, 'unit_cost', v) }}
                          className="w-full p-2 border rounded text-sm mt-0.5" />
                      </div>
                      <div>
                        <label className="text-xs text-gray-500">{t.grn_batch_label}</label>
                        <input type="text" value={l.batch_no}
                          onChange={e => updateLine(i, 'batch_no', e.target.value)}
                          className="w-full p-2 border rounded text-sm mt-0.5" placeholder={t.grn_batch_placeholder} />
                      </div>
                    </div>
                  </div>
                ))}
              </div>
            </div>

            <div className="mb-3 rounded-lg border border-blue-200 bg-blue-50 p-3 text-xs text-blue-800">
              GRN လက်ခံချိန်တွင် လက်ခံရရှိသည့် Qty အပြည့်ကိုသာ မှတ်တမ်းတင်ပါ။ ပျက်စီးမှုစစ်ဆေးခြင်းကို GRN မှ သီးခြား Inspection workflow ဖြင့် နောက်အဆင့်တွင် ဆောင်ရွက်မည်ဖြစ်ပြီး လက်ရှိ GRN သိမ်းဆည်းမှုတွင် Damaged Qty ကို မဖြတ်တောက်ပါ။
            </div>
            <div className="bg-blue-50 rounded-lg p-3 mb-3 text-sm flex justify-between">
              <span>{t.grn_summary_types}: <strong>{lines.length}</strong></span>
              <span>{t.grn_summary_qty}: <strong>{totalQty}</strong></span>
              <span>{t.grn_summary_cost}: <strong className="text-blue-700">K {totalCost.toLocaleString()}</strong></span>
            </div>

            <div>
              <label className="block text-xs font-medium text-gray-700 mb-1">{t.grn_notes}</label>
              <input type="text" value={notes} onChange={e => setNotes(e.target.value)}
                className="pos-search w-full min-h-[48px] p-3 rounded-xl text-sm" style={{backgroundColor:'var(--color-bg)', border:'1px solid var(--color-border)', color:'var(--color-text)'}} placeholder={t.grn_notes_placeholder} />
            </div>

            {msg && <p className={'text-sm mt-3 ' + (msg.includes('✅') ? 'text-green-600' : 'text-red-500')}>{msg}</p>}
            <div className="flex gap-2 mt-4">
              <button onClick={() => { discardUnsubmittedRequest('erp2:grn:pending', pendingGrnNo); setModal(false); setPendingGrnNo(null) }} disabled={saving} className="material-control flex-1 min-h-[52px] py-2 border rounded-xl text-sm">{t.btn_cancel}</button>
              <button onClick={handleSave} disabled={saving || !purchaseId} className="material-control flex-1 min-h-[52px] py-2 bg-blue-600 text-white rounded-xl text-sm disabled:opacity-50">
                {saving ? t.loading : t.grn_save_btn}
              </button>
            </div>
          </div>
        </div>
      )}

      <ConfirmModal open={confirmState.open} message={confirmState.msg}
        onConfirm={()=>{hideConfirm();confirmState.cb()}} onCancel={hideConfirm} />
    </AppLayout>
  )
}
