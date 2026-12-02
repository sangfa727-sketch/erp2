'use client'
import { useEffect, useState } from 'react'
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

  const fetchAll = async () => {
    const cid = await getCompanyId()
    setLoading(true); setLoadError('')
    if (!cid) { setItems([]); setLoading(false); setLoadError('Company context မရရှိပါ'); return }
    const { data, error } = await supabase.from('damaged_stock')
      .select('*,product:product_id(name,unit),supplier:supplier_id(contact_name)')
      .eq('company_id', cid).order('created_at',{ascending:false})
    if (error) {
      setItems([]); setLoadError(error.message)
    } else {
      setItems(data || [])
    }
    setLoading(false)
  }
  useEffect(()=>{fetchAll()},[])

  const totalLoss = items.reduce((s,i)=>s+Number(i.total_cost||0),0)

  return (
    <AppLayout>
      <div className="px-3 py-4 md:p-6 max-w-6xl mx-auto">
        <div className="flex items-center justify-between gap-3 mb-4">
          <div>
            <h1 className="text-xl md:text-2xl font-bold text-gray-800">{tAny.dmg_title}</h1>
            <p className="text-xs text-gray-500 mt-1">{tAny.dmg_subtitle}</p>
          </div>
          <span className="text-xs px-3 py-2 rounded-lg bg-amber-50 text-amber-800 border border-amber-200">GRN မှ အလိုအလျောက်မှတ်တမ်းတင်သည်</span>
        </div>

        {loadError && <p className="mb-4 text-sm text-red-600">Quarantine စာရင်းဖတ်မရပါ: {loadError}</p>}

        <div className="mb-4 rounded-xl border border-blue-200 bg-blue-50 p-3 text-sm text-blue-800">
          ပျက်စီးပစ္စည်းများကို GRN လက်ခံစဉ် Quarantine အဖြစ် အလိုအလျောက်သိမ်းဆည်းထားသည်။ ဤတန်ဖိုးသည် ဆုံးရှုံးမှုမဟုတ်သေးဘဲ သီးခြားထိန်းသိမ်းထားသော Inventory Asset ဖြစ်သည်။ Supplier AP ထပ်မတိုးစေရန် ဤစာမျက်နှာတွင် တိုက်ရိုက်ထည့်/ပြင်ခြင်းကို ပိတ်ထားသည်။ Supplier Return နှင့် Discounted Resale ကို သီးခြား Atomic Workflow ဖြင့် ဆက်လက်တည်ဆောက်နေသည်။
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
                <span className="text-gray-600">{tAny.dmg_qty}: {item.qty} × K {Number(item.unit_cost).toLocaleString()}</span>
                <span className="font-bold text-red-600">K {Number(item.total_cost||0).toLocaleString()}</span>
              </div>
              {item.note&&<p className="text-xs text-gray-500 mb-2">📝 {item.note}</p>}
              <div className="flex justify-between items-center">
                <span className="text-xs text-gray-400">{new Date(item.created_at).toLocaleDateString()}</span>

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
              </tr>
            </thead>
            <tbody>
              {loading?(<tr><td colSpan={7} className="text-center p-8 text-gray-400">{t.loading}</td></tr>)
              :items.length===0?(<tr><td colSpan={7} className="text-center p-8 text-gray-400">{tAny.dmg_no_records}</td></tr>)
              :items.map(item=>(
                <tr key={item.id} className="border-b hover:bg-gray-50">
                  <td className="p-3 font-medium">{item.product?.name} <span className="text-xs text-gray-400">{item.product?.unit}</span></td>
                  <td className="p-3 text-gray-600">{item.supplier?.contact_name||'-'}</td>
                  <td className="p-3 text-right">{item.qty}</td>
                  <td className="p-3 text-right">K {Number(item.unit_cost).toLocaleString()}</td>
                  <td className="p-3 text-right font-bold text-red-600">K {Number(item.total_cost||0).toLocaleString()}</td>
                  <td className="p-3">
                    <span className={`text-xs px-2 py-1 rounded-full ${STATUS_COLORS[item.status]||''}`}>{tAny['dmg_status_'+item.status]||item.status}</span>
                  </td>
                  <td className="p-3 text-xs text-gray-500">{new Date(item.created_at).toLocaleDateString()}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </div>

    </AppLayout>
  )
}
