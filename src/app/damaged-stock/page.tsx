'use client'
import { useEffect, useState, type FormEvent } from 'react'
import { createClient } from '@/lib/supabase'
import { getCompanyId } from '@/lib/getCompanyId'
import AppLayout from '@/components/layout/AppLayout'
import { useI18n } from '@/lib/i18n'

const STATUS_COLORS: Record<string,string> = {
  pending: 'bg-yellow-100 text-yellow-700',
  posted: 'bg-green-100 text-green-700',
  void: 'bg-red-100 text-red-600',
}

export default function DamagedStockPage() {
  const supabase = createClient() // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS
  const { t } = useI18n()
  const tAny = t as any
  const [items, setItems] = useState<any[]>([])
  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState('')
  const [returningItem, setReturningItem] = useState<any | null>(null)
  const [returnQuantity, setReturnQuantity] = useState('')
  const [returnNote, setReturnNote] = useState('')
  const [returnRequestKey, setReturnRequestKey] = useState('')
  const [returnAttempted, setReturnAttempted] = useState(false)
  const [returning, setReturning] = useState(false)
  const [returnError, setReturnError] = useState('')
  const [resellingItem, setResellingItem] = useState<any | null>(null)
  const [resaleQuantity, setResaleQuantity] = useState('')
  const [resalePrice, setResalePrice] = useState('')
  const [resaleNote, setResaleNote] = useState('')
  const [resaleRequestKey, setResaleRequestKey] = useState('')
  const [resaleAttempted, setResaleAttempted] = useState(false)
  const [reselling, setReselling] = useState(false)
  const [resaleError, setResaleError] = useState('')

  const fetchAll = async () => {
    setLoading(true)
    setLoadError('')
    try {
      const cid = await getCompanyId()
      if (!cid) {
        setItems([])
        setLoadError('Company အချက်အလက် မရရှိပါ။ ပြန်လည် Login ဝင်ပြီး စစ်ဆေးပါ။')
        return
      }
      const { data, error } = await supabase.from('damaged_stock')
        .select('*,product:product_id(name,unit,selling_price),supplier:supplier_id(contact_name)')
        .eq('company_id', cid).order('created_at',{ascending:false})
      if (error) throw error
      setItems(data || [])
    } catch (error) {
      console.error('[Damaged Stock] load failed:', error)
      setItems([])
      setLoadError('ပျက်စီးကုန်ပစ္စည်းအချက်အလက် ရယူ၍မရပါ။ ခဏအကြာ ပြန်ကြိုးစားပါ။')
    } finally {
      setLoading(false)
    }
  }
  useEffect(()=>{fetchAll()},[])

  const totalLoss = items.reduce((s,i)=>s + Number(i.qty_remaining ?? i.qty ?? 0) * Number(i.landed_unit_cost ?? i.unit_cost ?? 0),0)

  const openSupplierReturn = (item: any) => {
    setReturningItem(item)
    setReturnQuantity(String(item.qty_remaining ?? item.qty ?? 0))
    setReturnNote('')
    setReturnRequestKey(crypto.randomUUID ? crypto.randomUUID() : `dmg-return-${Date.now()}-${Math.random().toString(36).slice(2)}`)
    setReturnAttempted(false)
    setReturnError('')
  }

  const openDiscountedResale = (item: any) => {
    setResellingItem(item)
    setResaleQuantity(String(item.qty_remaining ?? item.qty ?? 0))
    setResalePrice('')
    setResaleNote('')
    setResaleRequestKey(crypto.randomUUID ? crypto.randomUUID() : `dmg-resale-${Date.now()}-${Math.random().toString(36).slice(2)}`)
    setResaleAttempted(false)
    setResaleError('')
  }

  const submitDiscountedResale = async (event: FormEvent) => {
    event.preventDefault()
    if (!resellingItem || reselling) return
    const quantity = Number(resaleQuantity)
    const unitPrice = Number(resalePrice)
    const remaining = Number(resellingItem.qty_remaining ?? resellingItem.qty ?? 0)
    const standardPrice = Number(resellingItem.product?.selling_price ?? 0)
    if (!Number.isFinite(quantity) || quantity <= 0 || quantity > remaining || Math.round(quantity * 100) !== quantity * 100) {
      setResaleError('ရောင်းချမည့် အရေအတွက်သည် လက်ကျန် Quarantine အရေအတွက်ထက် မကျော်ရပါ (ဒဿမ ၂ နေရာအထိ)')
      return
    }
    if (!Number.isFinite(unitPrice) || unitPrice <= 0 || unitPrice >= standardPrice || Math.round(unitPrice * 100) !== unitPrice * 100) {
      setResaleError('ရောင်းဈေးသည် ပုံမှန်ရောင်းဈေးထက် နိမ့်ပြီး ဒဿမ ၂ နေရာအထိ ဖြစ်ရပါမည်')
      return
    }
    setReselling(true)
    setResaleAttempted(true)
    setResaleError('')
    const idempotencyKey = resaleRequestKey || (crypto.randomUUID
      ? crypto.randomUUID()
      : `dmg-resale-${Date.now()}-${Math.random().toString(36).slice(2)}`)
    setResaleRequestKey(idempotencyKey)
    try {
      const { data, error } = await supabase.rpc('rpc_resell_damaged_stock_v2', {
        p_idempotency_key: idempotencyKey,
        p_damaged_stock_id: resellingItem.id,
        p_quantity: quantity,
        p_unit_price: unitPrice,
        p_customer_id: null,
        p_note: resaleNote.trim() || null,
      })
      if (error) throw error
      if (!data?.success) {
        setResaleError('Discounted Resale မအောင်မြင်ပါ။ ပြန်လည်စစ်ဆေးပါ။')
        return
      }
      setResellingItem(null)
      setResaleRequestKey('')
      setResaleAttempted(false)
      await fetchAll()
    } catch (error) {
      console.error('[Damaged Stock] discounted resale failed:', error)
      setResaleError('ပျက်စီးကုန်ပစ္စည်း ပြန်လည်ရောင်းချမှု မအောင်မြင်ပါ။ အခြေအနေကို ပြန်စစ်ပြီးမှ ထပ်ကြိုးစားပါ။')
    } finally {
      setReselling(false)
    }
    return
    if (error) {
      setResaleError(error.message)
      return
    }
    if (!data?.success) {
      setResaleError('Discounted Resale မအောင်မြင်ပါ။ ပြန်လည်စစ်ဆေးပါ။')
      return
    }
    setResellingItem(null)
    setResaleRequestKey('')
    setResaleAttempted(false)
    await fetchAll()
  }

  const submitSupplierReturn = async (event: FormEvent) => {
    event.preventDefault()
    if (!returningItem || returning) return
    const quantity = Number(returnQuantity)
    const remaining = Number(returningItem.qty_remaining ?? returningItem.qty ?? 0)
    if (!Number.isFinite(quantity) || quantity <= 0 || quantity > remaining || Math.round(quantity * 100) !== quantity * 100) {
      setReturnError('ပြန်ပို့မည့် အရေအတွက်သည် လက်ကျန် Quarantine အရေအတွက်ထက် မကျော်ရပါ (ဒဿမ ၂ နေရာအထိ)')
      return
    }
    setReturning(true)
    setReturnAttempted(true)
    setReturnError('')
    const idempotencyKey = returnRequestKey || (crypto.randomUUID
      ? crypto.randomUUID()
      : `dmg-return-${Date.now()}-${Math.random().toString(36).slice(2)}`)
    setReturnRequestKey(idempotencyKey)
    try {
      const { data, error } = await supabase.rpc('rpc_return_damaged_stock_to_supplier', {
        p_idempotency_key: idempotencyKey,
        p_damaged_stock_id: returningItem.id,
        p_quantity: quantity,
        p_note: returnNote.trim() || null,
      })
      if (error) throw error
      if (!data?.success) {
        setReturnError('Supplier Return မအောင်မြင်ပါ။ ပြန်လည်စစ်ဆေးပါ။')
        return
      }
      setReturningItem(null)
      setReturnRequestKey('')
      setReturnAttempted(false)
      await fetchAll()
    } catch (error) {
      console.error('[Damaged Stock] supplier return failed:', error)
      setReturnError('Supplier ထံ ပြန်ပို့ခြင်း မအောင်မြင်ပါ။ အခြေအနေကို ပြန်စစ်ပြီးမှ ထပ်ကြိုးစားပါ။')
    } finally {
      setReturning(false)
    }
    return
    if (error) {
      setReturnError(error.message)
      return
    }
    if (!data?.success) {
      setReturnError('Supplier Return မအောင်မြင်ပါ။ ပြန်လည်စစ်ဆေးပါ။')
      return
    }
    setReturningItem(null)
    setReturnRequestKey('')
    setReturnAttempted(false)
    await fetchAll()
  }

  return (
    <AppLayout>
      <div className="px-3 py-4 md:p-6 max-w-6xl mx-auto">
        <div className="flex items-center justify-between gap-3 mb-4">
          <div>
            <h1 className="text-xl md:text-2xl font-bold text-gray-800">{tAny.dmg_title}</h1>
          </div>
          <span className="text-xs px-3 py-2 rounded-lg bg-amber-50 text-amber-800 border border-amber-200">GRN မှ အလိုအလျောက်မှတ်တမ်းတင်သည်</span>
        </div>

        {loadError && <p className="mb-4 text-sm text-red-600">Quarantine စာရင်းဖတ်မရပါ: {loadError}</p>}

        <div className="mb-4 rounded-xl border border-blue-200 bg-blue-50 p-3 text-sm text-blue-800">
          ပျက်စီးပစ္စည်းများကို GRN လက်ခံစဉ် Quarantine အဖြစ် အလိုအလျောက်သိမ်းဆည်းထားသည်။ ဤတန်ဖိုးသည် ဆုံးရှုံးမှုမဟုတ်သေးဘဲ သီးခြားထိန်းသိမ်းထားသော Inventory Asset ဖြစ်သည်။ Supplier AP ထပ်မတိုးစေရန် ဤစာမျက်နှာတွင် တိုက်ရိုက်ထည့်/ပြင်ခြင်းကို ပိတ်ထားသည်။ Supplier Return ကို အရေအတွက်တစ်စိတ်တစ်ပိုင်းစီ ပြန်ပို့နိုင်ပြီး Supplier AP နှင့် မပြန်ရနိုင်သော သယ်ယူစရိတ်ကို သီးခြားစာရင်းသွင်းသည်။
        </div>

        {/* Summary */}
        <div className="bg-red-50 border border-red-200 rounded-xl p-4 mb-4">
          <p className="text-sm text-red-700">Quarantine Inventory Value — <span className="font-bold text-lg">K {totalLoss.toLocaleString()}</span></p>
        </div>

        {/* Mobile Card View */}
        <div className="md:hidden space-y-3">
          {loading?<p className="text-center text-gray-400 py-8">{t.loading}</p>
          :items.length===0?<p className="text-center text-gray-400 py-8">{tAny.dmg_no_records}</p>
          :items.map(item=>(
            <div key={item.id} className="bg-white rounded-xl shadow-sm p-4 border-l-4 border-red-400">
              <div className="flex justify-between items-start mb-2">
                <div>
                  <p className="font-bold text-gray-800">{item.product?.name} <span className="text-xs text-gray-400">{item.product?.unit}</span></p>
                  <p className="text-xs text-gray-500">{item.supplier?.contact_name||'-'} {item.source_grn_id ? '· GRN '+String(item.source_grn_id).slice(0,8) : ''}</p>
                </div>
                <span className={`text-xs px-2 py-1 rounded-full ${STATUS_COLORS[item.status]||''}`}>{tAny['dmg_status_'+item.status]||item.status}</span>
              </div>
              <div className="flex justify-between text-sm mb-2">
                <span className="text-gray-600">လက်ကျန်: {Number(item.qty_remaining ?? item.qty ?? 0).toLocaleString()} / {Number(item.qty).toLocaleString()} × K {Number(item.landed_unit_cost ?? item.unit_cost).toLocaleString()}</span>
                <span className="font-bold text-red-600">K {(Number(item.qty_remaining ?? item.qty ?? 0) * Number(item.landed_unit_cost ?? item.unit_cost ?? 0)).toLocaleString()}</span>
              </div>
              {item.note&&<p className="text-xs text-gray-500 mb-2">📝 {item.note}</p>}
              <div className="flex justify-between items-center gap-2">
                <span className="text-xs text-gray-400">{new Date(item.created_at).toLocaleDateString()}</span>
                {item.status === 'pending' && Number(item.qty_remaining ?? item.qty ?? 0) > 0 && ['quarantine','partially_disposed'].includes(item.disposition) && (
                  <div className="flex flex-wrap gap-2">
                    {item.supplier_id && <button onClick={() => openSupplierReturn(item)} className="px-3 py-2 rounded-lg bg-amber-600 text-white text-xs font-semibold">Supplier Return</button>}
                    <button onClick={() => openDiscountedResale(item)} className="px-3 py-2 rounded-lg bg-blue-600 text-white text-xs font-semibold">Discounted Resale</button>
                  </div>
                )}
              </div>
            </div>
          ))}
        </div>

        {/* Desktop Table */}
        <div className="hidden md:block bg-white rounded-xl shadow-sm overflow-hidden">
          <table className="w-full text-sm">
            <thead className="bg-gray-50 border-b">
              <tr>
                <th className="text-left p-3 font-semibold text-gray-600">{tAny.dmg_product}</th>
                <th className="text-left p-3 font-semibold text-gray-600">{tAny.dmg_supplier}</th>
                <th className="text-right p-3 font-semibold text-gray-600">{tAny.dmg_qty}</th>
                <th className="text-right p-3 font-semibold text-gray-600">{tAny.dmg_unit_cost}</th>
                <th className="text-right p-3 font-semibold text-gray-600">{tAny.dmg_total_cost}</th>
                <th className="text-left p-3 font-semibold text-gray-600">{tAny.dmg_status}</th>
                <th className="text-left p-3 font-semibold text-gray-600">{tAny.dmg_date}</th>
                <th className="text-right p-3 font-semibold text-gray-600">Action</th>
              </tr>
            </thead>
            <tbody>
              {loading?(<tr><td colSpan={8} className="text-center p-8 text-gray-400">{t.loading}</td></tr>)
              :items.length===0?(<tr><td colSpan={8} className="text-center p-8 text-gray-400">{tAny.dmg_no_records}</td></tr>)
              :items.map(item=>(
                <tr key={item.id} className="border-b hover:bg-gray-50">
                  <td className="p-3 font-medium">{item.product?.name} <span className="text-xs text-gray-400">{item.product?.unit}</span></td>
                  <td className="p-3 text-gray-600">{item.supplier?.contact_name||'-'}</td>
                  <td className="p-3 text-right">{Number(item.qty_remaining ?? item.qty ?? 0).toLocaleString()} / {Number(item.qty).toLocaleString()}</td>
                  <td className="p-3 text-right">K {Number(item.unit_cost).toLocaleString()}</td>
                  <td className="p-3 text-right font-bold text-red-600">K {(Number(item.qty_remaining ?? item.qty ?? 0) * Number(item.landed_unit_cost ?? item.unit_cost ?? 0)).toLocaleString()}</td>
                  <td className="p-3">
                    <span className={`text-xs px-2 py-1 rounded-full ${STATUS_COLORS[item.status]||''}`}>{tAny['dmg_status_'+item.status]||item.status}</span>
                  </td>
                  <td className="p-3 text-xs text-gray-500">{new Date(item.created_at).toLocaleDateString()}</td>
                  <td className="p-3 text-right">
                    {item.status === 'pending' && Number(item.qty_remaining ?? item.qty ?? 0) > 0 && ['quarantine','partially_disposed'].includes(item.disposition) ? (
                      <div className="flex flex-wrap justify-end gap-2">
                        {item.supplier_id && <button onClick={() => openSupplierReturn(item)} className="px-3 py-2 rounded-lg bg-amber-600 text-white text-xs font-semibold">Supplier Return</button>}
                        <button onClick={() => openDiscountedResale(item)} className="px-3 py-2 rounded-lg bg-blue-600 text-white text-xs font-semibold">Discounted Resale</button>
                      </div>
                    ) : <span className="text-xs text-gray-400">—</span>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </div>

      {resellingItem && (
        <div className="fixed inset-0 z-[100] bg-black/50 flex items-center justify-center p-4">
          <form onSubmit={submitDiscountedResale} className="w-full max-w-md rounded-2xl bg-white shadow-xl p-5 space-y-4">
            <div>
              <h2 className="text-lg font-bold text-gray-900">Discounted Resale</h2>
              <p className="text-sm text-gray-500 mt-1">{resellingItem.product?.name}</p>
              <p className="text-xs text-gray-500 mt-1">လက်ကျန် Quarantine: {Number(resellingItem.qty_remaining ?? resellingItem.qty ?? 0).toLocaleString()} · ပုံမှန်ရောင်းဈေး: K {Number(resellingItem.product?.selling_price||0).toLocaleString()}</p>
            </div>
            <label className="block text-sm font-medium text-gray-700">
              ရောင်းချမည့် အရေအတွက်
              <input type="number" min="0.01" step="0.01" max={Number(resellingItem.qty_remaining ?? resellingItem.qty ?? 0)}
                value={resaleQuantity} disabled={resaleAttempted || reselling}
                onChange={e=>setResaleQuantity(e.target.value)}
                required className="mt-1 w-full rounded-lg border border-gray-300 px-3 py-2" />
            </label>
            <label className="block text-sm font-medium text-gray-700">
              Discounted unit price (Company price override ဖွင့်ထားရန်လိုသည်)
              <input type="number" min="0.01" step="0.01" max={Number(resellingItem.product?.selling_price||0)}
                value={resalePrice} disabled={resaleAttempted || reselling}
                onChange={e=>setResalePrice(e.target.value)}
                required className="mt-1 w-full rounded-lg border border-gray-300 px-3 py-2" />
            </label>
            <div className="rounded-lg bg-blue-50 border border-blue-200 p-3 text-sm text-blue-900">
              ရောင်းရငွေ: K {(Math.round(Number(resaleQuantity||0)*Number(resalePrice||0)*100)/100).toLocaleString()}<br/>
              Landed cost: K {(Math.round(Number(resaleQuantity||0)*Number(resellingItem.landed_unit_cost||0)*100)/100).toLocaleString()}<br/>
              ခန့်မှန်းအမြတ်/အရှုံး: K {((Math.round(Number(resaleQuantity||0)*Number(resalePrice||0)*100)/100)-(Math.round(Number(resaleQuantity||0)*Number(resellingItem.landed_unit_cost||0)*100)/100)).toLocaleString()}
            </div>
            <label className="block text-sm font-medium text-gray-700">
              မှတ်ချက် (မဖြစ်မနေမဟုတ်)
              <textarea value={resaleNote} disabled={resaleAttempted || reselling}
                onChange={e=>setResaleNote(e.target.value)} rows={2}
                className="mt-1 w-full rounded-lg border border-gray-300 px-3 py-2" />
            </label>
            {resaleError && <p className="text-sm text-red-600">{resaleError}</p>}
            <div className="flex justify-end gap-2">
              <button type="button" disabled={reselling}
                onClick={()=>{setResellingItem(null);setResaleRequestKey('');setResaleAttempted(false);void fetchAll()}}
                className="px-4 py-2 rounded-lg border border-gray-300 text-gray-700">ပယ်ဖျက်</button>
              <button type="submit" disabled={reselling}
                className="px-4 py-2 rounded-lg bg-blue-600 text-white font-semibold disabled:opacity-50">
                {reselling ? 'လုပ်ဆောင်နေသည်…' : 'Discounted Resale အတည်ပြုမည်'}
              </button>
            </div>
          </form>
        </div>
      )}

      {returningItem && (
        <div className="fixed inset-0 z-[100] bg-black/50 flex items-center justify-center p-4">
          <form onSubmit={submitSupplierReturn} className="w-full max-w-md rounded-2xl bg-white shadow-xl p-5 space-y-4">
            <div>
              <h2 className="text-lg font-bold text-gray-900">Supplier Return</h2>
              <p className="text-sm text-gray-500 mt-1">{returningItem.product?.name} · {returningItem.supplier?.contact_name}</p>
              <p className="text-xs text-gray-500 mt-1">လက်ကျန် Quarantine: {Number(returningItem.qty_remaining ?? returningItem.qty ?? 0).toLocaleString()}</p>
            </div>
            <label className="block text-sm font-medium text-gray-700">
              ပြန်ပို့မည့် အရေအတွက်
              <input
                type="number" min="0.01" step="0.01" max={Number(returningItem.qty_remaining ?? returningItem.qty ?? 0)}
                value={returnQuantity} disabled={returnAttempted || returning} onChange={e=>setReturnQuantity(e.target.value)}
                required className="mt-1 w-full rounded-lg border border-gray-300 px-3 py-2"
              />
            </label>
            <div className="rounded-lg bg-amber-50 border border-amber-200 p-3 text-sm text-amber-900">
              Supplier AP လျှော့မည့်တန်ဖိုး: K {(Math.round(Number(returnQuantity||0) * Number(returningItem.unit_cost||0) * 100) / 100).toLocaleString()}<br/>
              ပြန်မရနိုင်သော သယ်ယူစရိတ်: K {((Math.round(Number(returnQuantity||0) * Number(returningItem.landed_unit_cost||0) * 100) / 100) - (Math.round(Number(returnQuantity||0) * Number(returningItem.unit_cost||0) * 100) / 100)).toLocaleString()}
            </div>
            <label className="block text-sm font-medium text-gray-700">
              မှတ်ချက် (မဖြစ်မနေမဟုတ်)
              <textarea value={returnNote} disabled={returnAttempted || returning} onChange={e=>setReturnNote(e.target.value)} rows={2}
                className="mt-1 w-full rounded-lg border border-gray-300 px-3 py-2" />
            </label>
            {returnError && <p className="text-sm text-red-600">{returnError}</p>}
            <div className="flex justify-end gap-2">
              <button type="button" disabled={returning} onClick={()=>{setReturningItem(null);setReturnRequestKey('');setReturnAttempted(false);void fetchAll()}}
                className="px-4 py-2 rounded-lg border border-gray-300 text-gray-700">ပယ်ဖျက်</button>
              <button type="submit" disabled={returning}
                className="px-4 py-2 rounded-lg bg-amber-600 text-white font-semibold disabled:opacity-50">
                {returning ? 'လုပ်ဆောင်နေသည်…' : 'Supplier Return အတည်ပြုမည်'}
              </button>
            </div>
          </form>
        </div>
      )}

    </AppLayout>
  )
}
