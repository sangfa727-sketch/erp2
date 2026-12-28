'use client'
import { usePagePermission } from '@/lib/use-page-permission'
import ERPModal from '@/components/ui/ERPModal'
import { getCompanyId } from '@/lib/getCompanyId'
import { useEffect, useRef, useState } from 'react'
import AppLayout from '@/components/layout/AppLayout'
import { useI18n } from '@/lib/i18n'
import { TriangleAlert } from 'lucide-react'
import { createClient } from '@/lib/supabase'
import { getDb } from '@/lib/db'

interface Product {
  id: string; name: string; sku: string; stock_qty: number
  reorder_level: number; selling_price: number; base_cost: number; landing_cost: number | null
}
interface ModalState { type: 'adjust' | null; product: Product | null }
interface InventoryPageResult { products: Product[]; total_count: number; low_stock_count: number; low_stock_preview: Product[] }
interface AdjustmentEntry {
  id: string; product_id: string; quantity_delta: number; previous_quantity: number;
  new_quantity: number; landed_unit_cost: number; adjustment_value: number;
  occurred_at: string; reason: string; reversed_at: string | null; created_at: string;
  journal_entry_group_id: string; reversal_reason: string | null;
  created_by_profile?: { full_name: string }[] | null; reversed_by_profile?: { full_name: string }[] | null;
  product?: { name: string; sku: string }[] | null
}

const localDateInput = () => {
  const now = new Date()
  return new Date(now.getTime() - now.getTimezoneOffset() * 60000).toISOString().slice(0, 10)
}

export default function InventoryPage() {
  const pageAccess = usePagePermission('inventory')
  const pageAccessRef = useRef(pageAccess)
  pageAccessRef.current = pageAccess
  const { t } = useI18n()
  const [products, setProducts] = useState<Product[]>([])
  const [lowStockPreview, setLowStockPreview] = useState<Product[]>([])
  const [lowStockCount, setLowStockCount] = useState(0)
  const [totalCount, setTotalCount] = useState(0)
  const [page, setPage] = useState(1)
  const pageSize = 50
  const totalPages = Math.max(1, Math.ceil(totalCount / pageSize))
  const requestSequence = useRef(0)
  const [adjustments, setAdjustments] = useState<AdjustmentEntry[]>([])
  const [canReverse, setCanReverse] = useState(false)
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
  const [reverseModal, setReverseModal] = useState<{open:boolean;entry:AdjustmentEntry|null;reason:string;occurredAt:string;requestId:string;idempotencyKey:string}>({
    open:false,entry:null,reason:'',occurredAt:'',requestId:'',idempotencyKey:''
  })
  const [reverseSaving, setReverseSaving] = useState(false)
  const [reverseMsg, setReverseMsg] = useState('')
  const supabase = createClient() // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS

  const fetchProducts = async (targetPage = page, targetSearch = search) => {
    if (!pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
    const request = ++requestSequence.current
    setLoading(true)
    setLoadError('')
    try {
      const cid = await getCompanyId()
      if (!cid) {
        if (request !== requestSequence.current) return
        setProducts([])
        setAdjustments([])
        setLowStockPreview([])
        setLowStockCount(0)
        setTotalCount(0)
        setCanReverse(false)
        setLoadError('Company အချက်အလက် မရရှိပါ။ ပြန်လည် Login ဝင်ပြီး စစ်ဆေးပါ။')
        return
      }
      const [{ data: productResult, error: productError }, { data: adjustmentRows, error: adjustmentError }, settingsPermission] = await Promise.all([
        supabase.rpc('rpc_inventory_products_page', {
          p_company_id: cid,
          p_search: targetSearch.trim(),
          p_page: targetPage,
          p_page_size: pageSize,
        }),
        supabase.from('inventory_adjustment_entries')
          .select('id,product_id,quantity_delta,previous_quantity,new_quantity,landed_unit_cost,adjustment_value,occurred_at,reason,reversed_at,reversal_reason,created_at,journal_entry_group_id,product:products!inventory_adjustment_entries_product_id_fkey(name,sku),created_by_profile:profiles!inventory_adjustment_entries_created_by_fkey(full_name),reversed_by_profile:profiles!inventory_adjustment_entries_reversed_by_fkey(full_name)')
          .eq('company_id', cid).order('created_at', { ascending: false }).limit(100),
        supabase.rpc('fn_has_manual_permission', { p_required_permissions: ['settings'] }),
      ])
      if (productError) throw productError
      if (adjustmentError) throw adjustmentError
      const confirmedCompanyId = await getCompanyId()
      if (confirmedCompanyId !== cid) throw new Error('Active company changed during Inventory refresh')
      if (request !== requestSequence.current || !pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
      const result = productResult as InventoryPageResult
      setProducts(Array.isArray(result?.products) ? result.products : [])
      setTotalCount(Number(result?.total_count || 0))
      setLowStockCount(Number(result?.low_stock_count || 0))
      setLowStockPreview(Array.isArray(result?.low_stock_preview) ? result.low_stock_preview : [])
      setAdjustments((adjustmentRows || []) as AdjustmentEntry[])
      setCanReverse(!settingsPermission.error && settingsPermission.data === true)
    } catch (error) {
      console.error('[Inventory] load failed:', error)
      if (request !== requestSequence.current || !pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
      setProducts([])
      setAdjustments([])
      setLowStockPreview([])
      setLowStockCount(0)
      setTotalCount(0)
      setCanReverse(false)
      setLoadError('ကုန်လက်ကျန် အချက်အလက် ရယူ၍မရပါ။ ခဏအကြာ ပြန်ကြိုးစားပါ။')
    } finally {
      if (request === requestSequence.current) setLoading(false)
    }
  }

  useEffect(() => {
    if (!pageAccess.ready || !pageAccess.allowed) { requestSequence.current += 1; setProducts([]); setAdjustments([]); setLowStockPreview([]); setLowStockCount(0); setTotalCount(0); setCanReverse(false); setModal({type:null,product:null}); setReverseModal(s=>({...s,open:false,entry:null})); setLoadError(''); setLoading(false); return }
    const timer = window.setTimeout(() => { void fetchProducts(page, search) }, 250)
    return () => { window.clearTimeout(timer); requestSequence.current += 1 }
  }, [pageAccess.ready,pageAccess.allowed,page,search])

  const openModal = (product: Product) => {
    setModal({ type: 'adjust', product })
    setQty('')
    setReason('')
    setOccurredAt(localDateInput())
    setRequestId(crypto.randomUUID())
    setIdempotencyKey(crypto.randomUUID())
    setMsg('')
  }
  const closeModal = () => setModal({ type: null, product: null })

  const openReverse = (entry: AdjustmentEntry) => {
    setReverseMsg('')
    setReverseModal({
      open:true,entry,reason:'',occurredAt:localDateInput(),
      requestId:crypto.randomUUID(),idempotencyKey:crypto.randomUUID()
    })
  }

  const handleReverse = async () => {
    const entry = reverseModal.entry
    const reasonText = reverseModal.reason.trim()
    if (!entry || reverseSaving) return
    if (!reasonText || reasonText.length > 500 || !reverseModal.occurredAt) {
      setReverseMsg('ပြန်လည်ပယ်ဖျက်ရသည့် အကြောင်းပြချက်နှင့် ရက်စွဲကို ဖြည့်ပါ။')
      return
    }
    setReverseSaving(true)
    setReverseMsg('')
    try {
      const { error } = await supabase.rpc('rpc_reverse_inventory_adjustment', {
        p_request_id: reverseModal.requestId,
        p_idempotency_key: reverseModal.idempotencyKey,
        p_adjustment_id: entry.id,
        p_occurred_at: new Date(reverseModal.occurredAt + 'T12:00:00').toISOString(),
        p_reason: reasonText,
      })
      if (error) throw error
      setReverseModal(s => ({...s,open:false,entry:null}))
      await fetchProducts()
    } catch (error) {
      console.error('[Inventory] adjustment reversal failed:', error)
      const detail = error instanceof Error ? error.message.toLowerCase() : ''
      if (detail.includes('downstream inventory activity') || detail.includes('stock or landed cost has changed')) {
        setReverseMsg('ဤပြင်ဆင်မှုနောက်ပိုင်း Stock လှုပ်ရှားမှုရှိနေသောကြောင့် တိုက်ရိုက်ပြန်မပယ်နိုင်ပါ။ မူလစာရင်းများကို စစ်ဆေးပါ။')
      } else if (detail.includes('accounting period is locked')) {
        setReverseMsg('ရွေးချယ်ထားသော စာရင်းကာလကို Lock လုပ်ထားသည်။ ခွင့်ပြုချက်ရှိသူထံမှ ကာလဖွင့်ခွင့်ရယူပါ။')
      } else {
        setReverseMsg('ပြင်ဆင်မှုကို ပြန်မပယ်နိုင်ပါ။ Settings Permission နှင့် မူလစာရင်းအခြေအနေကို စစ်ဆေးပါ။')
      }
    } finally {
      setReverseSaving(false)
    }
  }

  const handleSubmit = async () => {
    if (!modal.product || !qty || saving) return
    const qtyNum = Number(qty)
    if (!Number.isFinite(qtyNum) || qtyNum === 0) {
      setMsg(t.inv_err_qty)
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

  if (!pageAccess.ready) return <AppLayout><div role="status" className="p-6 text-sm text-ink-muted">လုပ်ပိုင်ခွင့် စစ်ဆေးနေပါသည်…</div></AppLayout>
  if (!pageAccess.allowed) return <AppLayout><div role="alert" className="p-6 text-sm text-danger">ဤစာမျက်နှာကို ကြည့်ရှုရန် သက်ဆိုင်ရာ Permission မရှိပါ။</div></AppLayout>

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
        {lowStockCount > 0 && (
          <div className="mb-4 p-3 rounded-xl bg-surface-1 border border-danger-border">
            <p className="text-sm font-semibold text-danger mb-2"><TriangleAlert className="inline w-4 h-4 mr-1" />{t.inv_low_stock_alert} ({lowStockCount} {t.inv_items})</p>
            <div className="flex flex-wrap gap-1.5">
              {lowStockPreview.map(p => (
                <span key={p.id} className="text-xs px-2 py-1 rounded-lg font-medium bg-danger-bg text-danger">
                  {p.name} ({Number(p.stock_qty || 0).toLocaleString()} {t.inv_remaining})
                </span>
              ))}
              {lowStockCount > lowStockPreview.length && (
                <span className="text-xs px-2 py-1 text-ink-secondary">နှင့် အခြား {lowStockCount - lowStockPreview.length} ခု</span>
              )}
            </div>
          </div>
        )}

        {/* Search */}
        <div className="mb-4">
          <input type="search" placeholder={t.inv_search} value={search}
            onChange={e => { setSearch(e.target.value); setPage(1) }}
            autoComplete="off" inputMode="search"
            className="pos-search w-full p-3 rounded-xl text-sm outline-none bg-surface-1 border border-line text-ink"
            />
          <p className="mt-1.5 text-xs text-ink-secondary">ပစ္စည်းအမည် သို့မဟုတ် SKU အတွင်းရှိ စာသားဖြင့် ရှာနိုင်သည်။</p>
        </div>

        {loading ? (
          <div className="text-center py-12 text-ink-secondary">{t.loading}</div>
        ) : products.length === 0 ? (
          <div className="text-center py-12 text-ink-secondary">{t.no_data}</div>
        ) : (
          <>
            {/* Mobile: Card view */}
            <div className="md:hidden space-y-3">
              {products.map(p => {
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
                    <div className="grid grid-cols-1 gap-2">
                      
                      <button onClick={() => openModal(p)}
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
                  {products.map(p => (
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
                          
                          <button onClick={() => openModal(p)} className="px-3 py-1 rounded text-xs text-white bg-[var(--color-primary)] min-h-11 active:scale-95 hover:brightness-110">{t.inv_btn_adjust}</button>
                        </div>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </>
        )}
        {!loading && totalCount > 0 && (
          <div className="mt-4 flex flex-col sm:flex-row items-center justify-between gap-3">
            <p className="text-xs text-ink-secondary">
              {((page - 1) * pageSize) + 1}–{Math.min(page * pageSize, totalCount)} / {totalCount} {t.inv_items}
            </p>
            <div className="flex items-center gap-2">
              <button type="button" onClick={() => setPage(p => Math.max(1, p - 1))} disabled={page <= 1 || loading}
                className="material-control min-h-[44px] px-4 rounded-lg border border-line text-sm text-ink disabled:opacity-40">ယခင်</button>
              <span className="text-xs text-ink-secondary">{page} / {totalPages}</span>
              <button type="button" onClick={() => setPage(p => Math.min(totalPages, p + 1))} disabled={page >= totalPages || loading}
                className="material-control min-h-[44px] px-4 rounded-lg border border-line text-sm text-ink disabled:opacity-40">နောက်</button>
            </div>
          </div>
        )}
      </main>

      <section className="px-3 pb-6 md:px-6 max-w-5xl mx-auto">
        <div className="rounded-xl border border-line bg-surface-1 overflow-hidden">
          <div className="p-4 border-b border-line">
            <h2 className="font-semibold text-ink">Inventory Adjustment History</h2>
            <p className="text-xs text-ink-secondary mt-1">နောက်ဆုံး ပြင်ဆင်မှုမှတ်တမ်း ၁၀၀ ခု</p>
          </div>
          {adjustments.length === 0 ? (
            <p className="p-5 text-sm text-ink-secondary">ပြင်ဆင်မှုမှတ်တမ်း မရှိသေးပါ။</p>
          ) : (
            <div className="divide-y divide-line">
              {adjustments.map(entry => (
                <div key={entry.id} className="p-4 flex flex-col sm:flex-row sm:items-center gap-3 justify-between">
                  <div className="min-w-0">
                    <p className="font-medium text-sm text-ink">{entry.product?.[0]?.name || 'Product'} <span className="text-xs text-ink-secondary">({entry.product?.[0]?.sku || '-'})</span></p>
                    <p className="text-xs text-ink-secondary mt-1">{Number(entry.quantity_delta)>0 ? 'Surplus' : 'Shrinkage'} · {new Date(entry.occurred_at).toLocaleDateString()} · {entry.reason}</p>
                    <p className="text-xs mt-1 text-ink-secondary">
                      {Number(entry.previous_quantity).toLocaleString()} → {Number(entry.new_quantity).toLocaleString()} · {Number(entry.quantity_delta) > 0 ? '+' : ''}{Number(entry.quantity_delta).toLocaleString()} units · K {Number(entry.adjustment_value).toLocaleString()}
                    </p>
                    <p className="text-xs text-ink-secondary mt-1">By {entry.created_by_profile?.[0]?.full_name || 'Staff'} · Journal {entry.journal_entry_group_id.slice(0,8)}</p>
                    {entry.reversed_at && <p className="text-xs text-danger mt-1">Reversed · {new Date(entry.reversed_at).toLocaleDateString()} · {entry.reversed_by_profile?.[0]?.full_name || 'Staff'} · {entry.reversal_reason}</p>}
                  </div>
                  {canReverse && !entry.reversed_at && (
                    <button onClick={() => openReverse(entry)} className="material-control min-h-[44px] px-3 rounded-lg text-xs font-semibold border border-line text-ink hover:bg-canvas">
                      Reverse
                    </button>
                  )}
                </div>
              ))}
            </div>
          )}
        </div>
      </section>

      {/* Modal */}
      <ERPModal open={!!modal.type && !!modal.product}>{modal.type && modal.product && (
        <div className="fixed inset-0 bg-black/50 flex items-end sm:items-center z-50 p-3 sm:p-4">
          <div className="payment-task erp-mobile-form-sheet rounded-t-2xl sm:rounded-xl p-5 w-full max-w-sm shadow-xl bg-surface-1 text-ink"
           >
            <h2 className="text-lg font-bold mb-1">{t.inv_modal_adjust}</h2>
            <p className="text-xs text-ink-secondary mb-3">ဤနေရာသည် ကုန်လက်ကျန်ကွာခြားမှု (Surplus / Shrinkage) အတွက်သာ ဖြစ်သည်။ ဝယ်ယူလက်ခံမှုကို GRN မှတစ်ဆင့်၊ ပျက်စီးကုန်ကို Damaged Stock မှတစ်ဆင့် မှတ်တမ်းတင်ပါ။</p>
            <p className="text-sm mb-4 text-ink-secondary">{modal.product.name} ({t.inv_current_stock}: {modal.product.stock_qty})</p>
            <div className="mb-4">
              <label className="block text-sm font-medium mb-1 text-ink-secondary">
                {t.inv_field_qty_adjust}
              </label>
              <input type="number" value={qty} onChange={e => setQty(e.target.value)}
                placeholder={t.inv_placeholder_adjust}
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

      <ERPModal open={reverseModal.open && !!reverseModal.entry}>
        {reverseModal.open && reverseModal.entry && (
          <div className="fixed inset-0 bg-black/50 flex items-end sm:items-center z-50 p-3 sm:p-4">
            <div className="payment-task erp-mobile-form-sheet rounded-t-2xl sm:rounded-xl p-5 w-full max-w-sm shadow-xl bg-surface-1 text-ink">
              <h2 className="text-lg font-bold mb-1">Reverse Inventory Adjustment</h2>
              <p className="text-sm text-ink-secondary mb-4">{reverseModal.entry.product?.[0]?.name || 'Product'} · {Number(reverseModal.entry.quantity_delta) > 0 ? '+' : ''}{Number(reverseModal.entry.quantity_delta).toLocaleString()} units</p>
              <div className="mb-4">
                <label className="block text-sm font-medium mb-1 text-ink-secondary">Reversal Date</label>
                <input type="date" value={reverseModal.occurredAt} onChange={e => setReverseModal(s => ({...s,occurredAt:e.target.value}))}
                  className="pos-search w-full min-h-[48px] p-3 rounded-lg text-sm outline-none bg-canvas border border-line text-ink" />
              </div>
              <div className="mb-4">
                <label className="block text-sm font-medium mb-1 text-ink-secondary">Reversal Reason</label>
                <textarea value={reverseModal.reason} onChange={e => setReverseModal(s => ({...s,reason:e.target.value}))} maxLength={500} rows={3}
                  className="pos-search w-full p-3 rounded-lg text-sm outline-none bg-canvas border border-line text-ink" />
              </div>
              {reverseMsg && <p role="alert" className="text-sm text-danger mb-3">{reverseMsg}</p>}
              <div className="flex gap-2">
                <button onClick={() => !reverseSaving && setReverseModal(s => ({...s,open:false,entry:null}))} disabled={reverseSaving}
                  className="material-control flex-1 min-h-[52px] rounded-lg text-sm border border-line text-ink disabled:opacity-50">Cancel</button>
                <button onClick={handleReverse} disabled={reverseSaving}
                  className="material-control flex-1 min-h-[52px] rounded-lg text-sm font-semibold text-white disabled:opacity-50 bg-[var(--color-primary)]">
                  {reverseSaving ? t.loading : 'Confirm Reversal'}
                </button>
              </div>
            </div>
          </div>
        )}
      </ERPModal>
    </AppLayout>
  )
}
