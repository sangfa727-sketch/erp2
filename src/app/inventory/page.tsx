'use client'
import ERPModal from '@/components/ui/ERPModal'
import { getCompanyId } from '@/lib/getCompanyId'
import { useEffect, useState } from 'react'
import AppLayout from '@/components/layout/AppLayout'
import { useI18n } from '@/lib/i18n'
import { TriangleAlert } from 'lucide-react'
import { createClient } from '@/lib/supabase'
import { getDb } from '@/lib/db'

interface Product {
  id: string; name: string; sku: string; stock_qty: number
  reorder_level: number; selling_price: number; base_cost: number; landing_cost: number | null
}
interface ModalState { type: 'in' | 'adjust' | null; product: Product | null }

const localDateInput = () => {
  const now = new Date()
  return new Date(now.getTime() - now.getTimezoneOffset() * 60000).toISOString().slice(0, 10)
}

export default function InventoryPage() {
  const { t } = useI18n()
  const [products, setProducts] = useState<Product[]>([])
  const [loading, setLoading] = useState(true)
  const [search, setSearch] = useState('')
  const [modal, setModal] = useState<ModalState>({ type: null, product: null })
  const [qty, setQty] = useState('')
  const [reason, setReason] = useState('')
  const [occurredAt, setOccurredAt] = useState(localDateInput())
  const [requestId, setRequestId] = useState('')
  const [idempotencyKey, setIdempotencyKey] = useState('')
  const [saving, setSaving] = useState(false)
  const [msg, setMsg] = useState('')
  const [loadError, setLoadError] = useState('')
  const supabase = createClient() // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS

  const fetchProducts = async () => {
    setLoading(true)
    setLoadError('')
    try {
      const cid = await getCompanyId()
      if (!cid) {
        setProducts([])
        setLoadError('Company အချက်အလက် မရရှိပါ။ ပြန်လည် Login ဝင်ပြီး စစ်ဆေးပါ။')
        return
      }
      const { data, error } = await supabase.from('products')
        .select('id,name,sku,stock_qty,reorder_level,selling_price,base_cost,landing_cost')
        .eq('is_deleted', false).eq('company_id', cid).order('name')
      if (error) throw error
      setProducts(data || [])
    } catch (error) {
      console.error('[Inventory] load failed:', error)
      setProducts([])
      setLoadError('ကုန်လက်ကျန် အချက်အလက် ရယူ၍မရပါ။ ခဏအကြာ ပြန်ကြိုးစားပါ။')
    } finally {
      setLoading(false)
    }
  }

  useEffect(() => { fetchProducts() }, [])

  const filtered = products.filter(p =>
    p.name.toLowerCase().includes(search.toLowerCase()) ||
    p.sku.toLowerCase().includes(search.toLowerCase())
  )
  const lowStock = products.filter(p => p.stock_qty <= p.reorder_level)

  const openModal = (type: 'in' | 'adjust', product: Product) => {
    setModal({ type, product })
    setQty('')
    setReason('')
    setOccurredAt(localDateInput())
    setRequestId(crypto.randomUUID())
    setIdempotencyKey(crypto.randomUUID())
    setMsg('')
  }
  const closeModal = () => setModal({ type: null, product: null })

  const handleSubmit = async () => {
    if (!modal.product || !qty || saving) return
    const qtyNum = Number(qty)
    if (!Number.isFinite(qtyNum) || qtyNum === 0 || (modal.type === 'in' && qtyNum < 0)) {
      setMsg(modal.type === 'in' ? 'ကုန်ဝင်အရေအတွက်ကို သုညထက်ကြီးသော အပေါင်းကိန်းဖြင့် ထည့်ပါ' : t.inv_err_qty)
      return
    }
    if (!reason.trim() || reason.trim().length > 500) {
      setMsg('ပြင်ဆင်ရသည့် အကြောင်းပြချက်ကို စာလုံး ၅၀၀ အတွင်း ဖြည့်ပါ။')
      return
    }
    if (!occurredAt) {
      setMsg('စာရင်းသွင်းသည့် ရက်စွဲကို ရွေးချယ်ပါ။')
      return
    }
    setSaving(true)
    setMsg('')
    try {
      const { error } = await supabase.rpc('rpc_post_inventory_adjustment', {
        p_request_id: requestId,
        p_idempotency_key: idempotencyKey,
        p_product_id: modal.product.id,
        p_delta: qtyNum,
        p_occurred_at: new Date(occurredAt + 'T12:00:00').toISOString(),
        p_reason: reason.trim(),
      })
      if (error) throw error
      closeModal()
      setMsg('')
      await fetchProducts()
    } catch (error) {
      console.error('[Inventory] stock adjustment failed:', error)
      const detail = error instanceof Error ? error.message.toLowerCase() : ''
      if (detail.includes('verified landed cost is missing')) {
        setMsg('ဤပစ္စည်း၏ Landing Cost မရှိသေးပါ။ မူလဝယ်ယူ/GRN အထောက်အထားဖြင့် ကုန်ကျစရိတ်ကို အရင်စစ်ဆေးဖြည့်သွင်းပါ။')
      } else if (detail.includes('accounting period is locked')) {
        setMsg('ရွေးချယ်ထားသော စာရင်းကာလကို Lock လုပ်ထားသည်။ ခွင့်ပြုချက်ရှိသူထံမှ ကာလဖွင့်ခွင့်ရယူပါ။')
      } else if (detail.includes('stock negative')) {
        setMsg('ကုန်လက်ကျန်ထက် ပိုမိုလျှော့ချ၍မရပါ။')
      } else {
        setMsg('ကုန်လက်ကျန် ပြင်ဆင်၍မရပါ။ Permission၊ ကုန်ကျစရိတ်နှင့် စာရင်းကာလကို စစ်ဆေးပါ။')
      }
    } finally {
      setSaving(false)
    }
  }

  return (
    <AppLayout>
      <main className="px-3 py-4 md:p-6 max-w-5xl mx-auto">
        <header className="mb-4 md:mb-5">
          <div className="flex items-center justify-between gap-3">
            <div><h1 className="text-xl md:text-2xl font-bold tracking-tight text-ink">ကုန်လက်ကျန်</h1></div>
            <a href="/pos" className="material-control text-xs font-semibold px-3 py-2 rounded-lg text-[var(--color-primary)]">{t.inv_back_pos}</a>
          </div>
        </header>

        {loadError && <div role="alert" className="mb-4 rounded-xl border border-danger-border bg-danger-bg px-4 py-3 text-sm text-danger">{loadError}</div>}

        {/* Low stock alert */}
        {lowStock.length > 0 && (
          <div className="mb-4 p-3 rounded-xl bg-surface-1 border border-danger-border">
            <p className="text-sm font-semibold text-danger mb-2"><TriangleAlert className="inline w-4 h-4 mr-1" />{t.inv_low_stock_alert} ({lowStock.length} {t.inv_items})</p>
            <div className="flex flex-wrap gap-1.5">
              {lowStock.map(p => (
                <span key={p.id} className="text-xs px-2 py-1 rounded-lg font-medium bg-danger-bg text-danger">
                  {p.name} ({p.stock_qty} {t.inv_remaining})
                </span>
              ))}
            </div>
          </div>
        )}

        {/* Search */}
        <div className="mb-4">
          <input type="search" placeholder={t.inv_search} value={search}
            onChange={e => setSearch(e.target.value)}
            autoComplete="off" inputMode="search"
            className="pos-search w-full p-3 rounded-xl text-sm outline-none bg-surface-1 border border-line text-ink"
            />
        </div>

        {loading ? (
          <div className="text-center py-12 text-ink-secondary">{t.loading}</div>
        ) : filtered.length === 0 ? (
          <div className="text-center py-12 text-ink-secondary">{t.no_data}</div>
        ) : (
          <>
            {/* Mobile: Card view */}
            <div className="md:hidden space-y-3">
              {filtered.map(p => {
                const isLow = p.stock_qty <= p.reorder_level
                return (
                  <div key={p.id} className={`rounded-xl p-4 bg-surface-1 border shadow-sm ${isLow ? 'border-danger-border' : 'border-line'}`}>
                    <div className="flex items-start justify-between mb-3">
                      <div className="flex-1 min-w-0 pr-2">
                        <p className="font-semibold text-sm text-ink">{p.name}</p>
                        <p className="text-xs mt-0.5 font-mono text-ink-secondary">{p.sku}</p>
                      </div>
                      <span className={`text-xs px-2 py-1 rounded-full font-medium ${isLow ? 'bg-danger-bg text-danger' : 'bg-success-bg text-success'}`}>
                        {isLow ? t.inv_status_low : t.inv_status_ok}
                      </span>
                    </div>
                    <div className="grid grid-cols-2 gap-2 mb-3">
                      <div className="rounded-lg p-2 text-center bg-canvas">
                        <p className="text-xs text-ink-secondary">Stock</p>
                        <p className={`text-lg font-bold ${isLow ? 'text-danger' : 'text-ink'}`}>{Number(p.stock_qty).toLocaleString()}</p>
                      </div>
                      <div className="rounded-lg p-2 text-center bg-canvas">
                        <p className="text-xs text-ink-secondary">Reorder</p>
                        <p className="text-lg font-bold text-ink-secondary">{Number(p.reorder_level).toLocaleString()}</p>
                      </div>
                    </div>
                    <div className="grid grid-cols-2 gap-2">
                      <button onClick={() => openModal('in', p)}
                        className="material-control min-h-[48px] py-2 rounded-xl text-xs font-semibold text-white bg-[var(--color-primary)] active:scale-95"
                       >
                        {t.inv_btn_stock_in}
                      </button>
                      <button onClick={() => openModal('adjust', p)}
                        className="material-control min-h-[48px] py-2 rounded-xl text-xs font-semibold bg-canvas border border-line text-ink active:scale-95"
                       >
                        {t.inv_btn_adjust}
                      </button>
                    </div>
                  </div>
                )
              })}
            </div>

            {/* Desktop: Table view */}
            <div className="hidden md:block rounded-xl shadow-sm overflow-x-auto bg-surface-1 border border-line"
             >
              <table className="w-full text-sm min-w-[600px]">
                <thead className="bg-canvas border-b border-line">
                  <tr>
                    <th className="text-left p-3 font-semibold text-ink-secondary">{t.inv_col_product}</th>
                    <th className="text-left p-3 font-semibold text-ink-secondary">SKU</th>
                    <th className="text-right p-3 font-semibold text-ink-secondary">{t.inv_col_stock}</th>
                    <th className="text-right p-3 font-semibold text-ink-secondary">{t.inv_col_reorder}</th>
                    <th className="text-center p-3 font-semibold text-ink-secondary">{t.inv_col_status}</th>
                    <th className="text-center p-3 font-semibold text-ink-secondary">{t.col_action}</th>
                  </tr>
                </thead>
                <tbody>
                  {filtered.map(p => (
                    <tr className="border-b border-line" key={p.id}>
                      <td className="p-3 font-medium text-ink">{p.name}</td>
                      <td className="p-3 text-ink-secondary">{p.sku}</td>
                      <td className="p-3 text-right font-bold text-ink">{Number(p.stock_qty).toLocaleString()}</td>
                      <td className="p-3 text-right text-ink-secondary">{Number(p.reorder_level).toLocaleString()}</td>
                      <td className="p-3 text-center">
                        <span className={`text-xs px-2 py-1 rounded-full font-medium ${p.stock_qty <= p.reorder_level ? 'bg-danger-bg text-danger' : 'bg-success-bg text-success'}`}>
                          {p.stock_qty <= p.reorder_level ? t.inv_status_low : t.inv_status_ok}
                        </span>
                      </td>
                      <td className="p-3 text-center">
                        <div className="flex gap-2 justify-center">
                          <button onClick={() => openModal('in', p)} className="px-3 py-1 rounded text-xs text-white bg-[var(--color-primary)] min-h-11 active:scale-95 hover:brightness-110">{t.inv_btn_stock_in}</button>
                          <button onClick={() => openModal('adjust', p)} className="px-3 py-1 rounded text-xs bg-canvas border border-line text-ink min-h-11 active:scale-95 hover:bg-surface-2">{t.inv_btn_adjust}</button>
                        </div>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </>
        )}
      </main>

      {/* Modal */}
      <ERPModal open={!!modal.type && !!modal.product}>{modal.type && modal.product && (
        <div className="fixed inset-0 bg-black/50 flex items-end sm:items-center z-50 p-3 sm:p-4">
          <div className="payment-task erp-mobile-form-sheet rounded-t-2xl sm:rounded-xl p-5 w-full max-w-sm shadow-xl bg-surface-1 text-ink"
           >
            <h2 className="text-lg font-bold mb-1">
              {modal.type === 'in' ? t.inv_modal_stock_in : t.inv_modal_adjust}
            </h2>
            <p className="text-sm mb-4 text-ink-secondary">{modal.product.name} ({t.inv_current_stock}: {modal.product.stock_qty})</p>
            <div className="mb-4">
              <label className="block text-sm font-medium mb-1 text-ink-secondary">
                {modal.type === 'in' ? t.inv_field_qty_in : t.inv_field_qty_adjust}
              </label>
              <input type="number" value={qty} onChange={e => setQty(e.target.value)}
                placeholder={modal.type === 'in' ? t.inv_placeholder_in : t.inv_placeholder_adjust}
                className="pos-search w-full min-h-[56px] p-3 rounded-lg text-lg outline-none bg-canvas border border-line text-ink"
                />
            </div>
            <div className="mb-4">
              <label className="block text-sm font-medium mb-1 text-ink-secondary">စာရင်းသွင်းသည့် ရက်စွဲ</label>
              <input type="date" value={occurredAt} onChange={e => setOccurredAt(e.target.value)}
                className="pos-search w-full min-h-[48px] p-3 rounded-lg text-sm outline-none bg-canvas border border-line text-ink" />
            </div>
            <div className="mb-4">
              <label className="block text-sm font-medium mb-1 text-ink-secondary">ပြင်ဆင်ရသည့် အကြောင်းပြချက်</label>
              <textarea value={reason} onChange={e => setReason(e.target.value)} maxLength={500} rows={3}
                placeholder="ဥပမာ - Physical stock count နှင့် system balance ကွာခြားမှု"
                className="pos-search w-full p-3 rounded-lg text-sm outline-none bg-canvas border border-line text-ink" />
            </div>
            {modal.product.landing_cost == null || Number(modal.product.landing_cost) <= 0 ? (
              <p className="text-xs text-warning mb-3">Landing Cost မရှိသေးပါ။ ကုန်ကျစရိတ်ကို စစ်ဆေးအတည်ပြုပြီးမှ စာရင်းသွင်းနိုင်ပါမည်။</p>
            ) : (
              <p className="text-xs text-ink-secondary mb-3">လက်ရှိ Landing Cost: K {Number(modal.product.landing_cost).toLocaleString()} / unit</p>
            )}
            {msg && <p className={'text-sm mb-3 ' + (msg.includes('✓') ? 'text-success' : 'text-danger')}>{msg}</p>}
            <div className="flex gap-2">
              <button onClick={() => !saving && closeModal()} disabled={saving} className="material-control flex-1 min-h-[52px] py-2.5 rounded-lg text-sm border border-line text-ink disabled:opacity-50"
               >{t.btn_cancel}</button>
              <button onClick={handleSubmit} disabled={saving} className="material-control flex-1 min-h-[52px] py-2.5 rounded-lg text-sm font-semibold text-white disabled:opacity-50 bg-[var(--color-primary)]"
               >
                {saving ? t.loading : t.btn_save}
              </button>
            </div>
          </div>
        </div>
      )}</ERPModal>
    </AppLayout>
  )
}
