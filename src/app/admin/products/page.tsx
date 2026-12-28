'use client'
import { usePagePermission } from '@/lib/use-page-permission'
import ERPModal from '@/components/ui/ERPModal'
import ERPSelect from '@/components/ui/ERPSelect'
import { getCompanyId } from '@/lib/getCompanyId'
import { useEffect, useRef, useState } from 'react'
import AppLayout from '@/components/layout/AppLayout'
import { useI18n } from '@/lib/i18n'
import { ShoppingCart, TriangleAlert } from 'lucide-react'
import { createClient } from '@/lib/supabase'
import { getDb } from '@/lib/db'

interface Product {
  id: string; name: string; sku: string; stock_qty: number
  reorder_level: number; selling_price: number; base_cost: number; landing_cost: number | null
  category_id: number | null; unit: string
}
interface Category { id: number; name: string }
interface ProductsPageResult { products: Product[]; total_count: number; total_stock: number; stock_value: number; missing_landed_cost_count: number; low_stock_count: number }
interface OpeningStockEntry {
  id: string; product_id: string; quantity: number; landing_unit_cost: number;
  occurred_at: string; reversed_at: string | null
}

const toEngNum = (s: string) => s.replace(/[၀-၉]/g, d => String('၀၁၂၃၄၅၆၇၈၉'.indexOf(d)))
const EMPTY = { id: '', name: '', sku: '', reorder_level: 5, selling_price: 0, base_cost: 0, category_id: null, unit: 'ခု' }
const localDateInput = () => {
  const now = new Date()
  return new Date(now.getTime() - now.getTimezoneOffset() * 60000).toISOString().slice(0, 10)
}

export default function AdminProductsPage() {
  const pageAccess = usePagePermission('products')
  const pageAccessRef = useRef(pageAccess)
  pageAccessRef.current = pageAccess
  const { t } = useI18n()
  const [products, setProducts] = useState<Product[]>([])
  const [categories, setCategories] = useState<Category[]>([])
  const [openingProductIds, setOpeningProductIds] = useState<string[]>([])
  const [openingEntries, setOpeningEntries] = useState<OpeningStockEntry[]>([])
  const [uoms, setUoms] = useState<string[]>([])
  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState('')
  const [categorySaving, setCategorySaving] = useState(false)
  const [modal, setModal] = useState<{ open: boolean; mode: 'add' | 'edit'; data: any }>({ open: false, mode: 'add', data: EMPTY })
  const [saving, setSaving] = useState(false)
  const [msg, setMsg] = useState('')
  const [search, setSearch] = useState('')
  const [page, setPage] = useState(1)
  const pageSize = 50
  const [totalCount, setTotalCount] = useState(0)
  const [totalStock, setTotalStock] = useState(0)
  const [totalValue, setTotalValue] = useState(0)
  const [missingLandedCostCount, setMissingLandedCostCount] = useState(0)
  const [lowStockCount, setLowStockCount] = useState(0)
  const fetchRequestRef = useRef(0)
  const [showCatModal, setShowCatModal] = useState(false)
  const [openingModal, setOpeningModal] = useState<{open:boolean;product:Product|null;quantity:string;unitCost:string;occurredAt:string;notes:string;requestId:string;idempotencyKey:string}>({
    open:false,product:null,quantity:'',unitCost:'',occurredAt:'',notes:'',requestId:'',idempotencyKey:''
  })
  const [openingSaving, setOpeningSaving] = useState(false)
  const [openingMsg, setOpeningMsg] = useState('')
  const [reverseModal, setReverseModal] = useState<{open:boolean;entry:OpeningStockEntry|null;reason:string;occurredAt:string;requestId:string;idempotencyKey:string}>({
    open:false,entry:null,reason:'',occurredAt:'',requestId:'',idempotencyKey:''
  })
  const [reverseSaving, setReverseSaving] = useState(false)
  const [reverseMsg, setReverseMsg] = useState('')
  const [newCatName, setNewCatName] = useState('')
  const supabase = createClient()
  const [archiveModal, setArchiveModal] = useState<{open:boolean;id:string;reason:string;error:string;saving:boolean}>({open:false,id:'',reason:'',error:'',saving:false})

  const fetchAll = async (targetPage = page, targetSearch = search) => {
    if (!pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
    const request = ++fetchRequestRef.current
    setLoading(true); setLoadError('')
    try {
      const cid = await getCompanyId()
      if (!cid) {
        if (request !== fetchRequestRef.current) return
        setProducts([]); setCategories([]); setOpeningProductIds([]); setOpeningEntries([]); setUoms(['ခု'])
        setTotalCount(0); setTotalStock(0); setTotalValue(0); setMissingLandedCostCount(0); setLowStockCount(0)
        setLoadError('Company အချက်အလက် မရရှိပါ။ ပြန်လည် Login ဝင်ပြီး စစ်ဆေးပါ။'); return
      }
      const [{data: productResult,error: productError},{data: cats,error: categoryError},{data: uomData,error: uomError}] = await Promise.all([
        supabase.rpc('rpc_admin_products_page_v1',{p_company_id:cid,p_search:targetSearch.trim(),p_page:targetPage,p_page_size:pageSize}),
        supabase.from('categories').select('id,name').eq('company_id',cid).order('name'),
        supabase.from('uom').select('name').order('name'),
      ])
      if (productError) throw productError
      if (categoryError) throw categoryError
      if (uomError) console.warn('[Products] unit list unavailable; using default unit:',uomError)
      const result = productResult as ProductsPageResult
      const pageProducts = Array.isArray(result?.products) ? result.products : []
      const pageIds = pageProducts.map(p=>p.id)
      let activeOpeningEntries: OpeningStockEntry[] = []
      if (pageIds.length) {
        const {data,error} = await supabase.from('opening_stock_entries').select('id,product_id,quantity,landing_unit_cost,occurred_at,reversed_at').eq('company_id',cid).is('reversed_at',null).in('product_id',pageIds)
        if (error) throw error
        activeOpeningEntries = (data || []) as OpeningStockEntry[]
      }
      const confirmedCompanyId = await getCompanyId()
      if (confirmedCompanyId !== cid) throw new Error('Active company changed during Products refresh')
      if (!pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
      if (request !== fetchRequestRef.current || !pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
      setProducts(pageProducts); setTotalCount(Number(result?.total_count || 0)); setTotalStock(Number(result?.total_stock || 0))
      setTotalValue(Number(result?.stock_value || 0)); setMissingLandedCostCount(Number(result?.missing_landed_cost_count || 0)); setLowStockCount(Number(result?.low_stock_count || 0))
      setCategories(cats || []); setOpeningEntries(activeOpeningEntries); setOpeningProductIds(activeOpeningEntries.map(e=>e.product_id))
      setUoms(uomData?.length ? uomData.map((u:any)=>u.name) : ['ခု'])
    } catch (error) {
      console.error('[Products] load failed:',error)
      if (request !== fetchRequestRef.current || !pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
      setProducts([]); setCategories([]); setOpeningProductIds([]); setOpeningEntries([])
      setTotalCount(0); setTotalStock(0); setTotalValue(0); setMissingLandedCostCount(0); setLowStockCount(0)
      setLoadError('ကုန်ပစ္စည်းအချက်အလက် ရယူ၍မရပါ။ ခဏအကြာ ပြန်ကြိုးစားပါ။')
    } finally { if (request === fetchRequestRef.current) setLoading(false) }
  }

  useEffect(() => {
    if (!pageAccess.ready || !pageAccess.allowed) { fetchRequestRef.current += 1; setProducts([]); setCategories([]); setOpeningProductIds([]); setOpeningEntries([]); setUoms(['ခု']); setTotalCount(0); setTotalStock(0); setTotalValue(0); setMissingLandedCostCount(0); setLowStockCount(0); setModal({open:false,mode:'add',data:EMPTY}); setOpeningModal(s=>({...s,open:false,product:null})); setReverseModal(s=>({...s,open:false,entry:null})); setArchiveModal(s=>({...s,open:false,id:''})); setLoadError(''); setLoading(false); return }
    const timer = window.setTimeout(() => { void fetchAll(page,search) }, 250)
    return () => { window.clearTimeout(timer); fetchRequestRef.current += 1 }
  }, [pageAccess.ready,pageAccess.allowed,page,search])

  const openAdd = () => setModal({ open: true, mode: 'add', data: { ...EMPTY } })
  const openEdit = (p: Product) => setModal({ open: true, mode: 'edit', data: { ...p, reason: '' } })
  const closeModal = () => { setModal({ open: false, mode: 'add', data: EMPTY }); setMsg('') }

  const handleSave = async () => {
    const d = modal.data
    if (!String(d.name || '').trim()) { setMsg(t.prod_err_name); return }
    if (modal.mode === 'edit' && (!String(d.reason || '').trim() || String(d.reason).trim().length > 500)) { setMsg(t.prod_reason_required); return }
    if (!Number.isFinite(Number(d.selling_price)) || Number(d.selling_price) <= 0) { setMsg(t.prod_err_price); return }
    if ((modal.mode === 'add' && (!Number.isFinite(Number(d.base_cost || 0)) || Number(d.base_cost || 0) < 0))
      || !Number.isFinite(Number(d.reorder_level ?? 5)) || Number(d.reorder_level ?? 5) < 0) {
      setMsg('ဈေးနှုန်း၊ ကုန်လက်ကျန်နှင့် သတ်မှတ်ချက်များကို မှန်ကန်စွာ ဖြည့်ပါ')
      return
    }
    setSaving(true)
    setMsg('')
    try {
      const companyId = await getCompanyId()
      if (!companyId) { setMsg(t.prod_err_company); return }
      const values = {
        name: String(d.name).trim(),
        selling_price: Number(d.selling_price),
        reorder_level: Number(d.reorder_level ?? 5),
        category_id: d.category_id ? Number(d.category_id) : null,
        unit: d.unit || 'ခု',
      }
      const result = modal.mode === 'add'
        ? await supabase.rpc('rpc_create_product_manual', {
            p_name: values.name,
            p_unit: values.unit,
            p_sku: null,
            p_selling_price: values.selling_price,
            p_base_cost: Number(d.base_cost || 0),
            p_reorder_level: values.reorder_level,
            p_category_id: values.category_id,
          })
        : await supabase.rpc('rpc_update_product_manual', {
            p_product_id: d.id,
            p_name: values.name,
            p_selling_price: values.selling_price,
            p_reorder_level: values.reorder_level,
            p_category_id: values.category_id,
            p_unit: values.unit,
            p_reason: String(d.reason).trim(),
          })
      if (result.error) throw result.error
      closeModal()
      setMsg('')
      void fetchAll()
    } catch (error) {
      console.error('[Products] save failed:', error)
      setMsg('သိမ်းဆည်း၍မရပါ။ အချက်အလက်များကို စစ်ဆေးပြီး ပြန်ကြိုးစားပါ။')
    } finally {
      setSaving(false)
    }
  }

  const handleDelete = (id: string) => {
    setArchiveModal({open:true,id,reason:'',error:'',saving:false})
  }

  const handleArchive = async () => {
    if (archiveModal.saving) return
    const id = archiveModal.id
    const reason = archiveModal.reason.trim()
    if (!id) return
    if (!reason || reason.length > 500) {
      setArchiveModal(s=>({...s,error:t.prod_reason_required}))
      return
    }
    setArchiveModal(s=>({...s,saving:true,error:''}))
    try {
      const companyId = await getCompanyId()
      if (!companyId) throw new Error('Missing company context')
      const { error } = await supabase.rpc('rpc_archive_product_manual', {
        p_product_id: id,
        p_reason: reason,
      })
      if (error) throw error
      setArchiveModal({open:false,id:'',reason:'',error:'',saving:false})
      await fetchAll()
    } catch (error) {
      console.error('[Products] archive failed:', error)
      const detail = error && typeof error === 'object' && 'message' in error
        ? String((error as { message?: unknown }).message || '') : ''
      let message = 'ကုန်ပစ္စည်းကို Archive မလုပ်နိုင်ပါ။ ခွင့်ပြုချက်နှင့် စာရင်းအခြေအနေကို စစ်ဆေးပါ။'
      if (detail.includes('non-zero stock')) {
        message = 'လက်ကျန်ပမာဏ ရှိနေသဖြင့် Archive မလုပ်နိုင်ပါ။ Stock ကို စာရင်းညှိပြီးမှ ဆက်လုပ်ပါ။'
      } else if (detail.includes('outstanding purchase quantity')) {
        message = 'အဝယ်အရေအတွက် လက်ခံရန် ကျန်နေသေးသဖြင့် Archive မလုပ်နိုင်ပါ။ Purchase ကို အရင်ပြီးစီးစေပါ။'
      } else if (detail.includes('unresolved damaged stock')) {
        message = 'မဖြေရှင်းရသေးသော Damaged Stock ရှိနေသဖြင့် Archive မလုပ်နိုင်ပါ။ Damage disposition ကို အရင်ပြီးစီးစေပါ။'
      }
      setArchiveModal(s=>({...s,error:message}))
    } finally {
      setArchiveModal(s=>s.open?{...s,saving:false}:s)
    }
  }

  const handleAddCategory = async () => {
    const name = newCatName.trim()
    if (!name || categorySaving) return
    setCategorySaving(true)
    setMsg('')
    try {
      const companyId = await getCompanyId()
      if (!companyId) throw new Error('Missing company context')
      const { error } = await supabase.from('categories').insert({ name, company_id: companyId })
      if (error) throw error
      setNewCatName('')
      await fetchAll()
    } catch (error) {
      console.error('[Products] category create failed:', error)
      setMsg('အမျိုးအစား အသစ်ထည့်၍မရပါ။ အမည်ထပ်နေခြင်းရှိမရှိ စစ်ဆေးပါ။')
    } finally {
      setCategorySaving(false)
    }
  }

  const openOpeningStock = (product: Product) => {
    setOpeningMsg('')
    setOpeningModal({
      open:true,product,quantity:'',unitCost:'',
      occurredAt:localDateInput(),notes:'',
      requestId:crypto.randomUUID(),idempotencyKey:crypto.randomUUID()
    })
  }

  const handlePostOpeningStock = async () => {
    const p = openingModal.product
    const quantity = Number(toEngNum(openingModal.quantity))
    const unitCost = Number(toEngNum(openingModal.unitCost))
    if (!p) return
    if (!Number.isFinite(quantity) || quantity <= 0 || !Number.isFinite(unitCost) || unitCost <= 0) {
      setOpeningMsg('အဖွင့်လက်ကျန် အရေအတွက်နှင့် တစ်ယူနစ် Landing Cost ကို သုညထက်ကြီးသော တန်ဖိုးဖြင့် ဖြည့်ပါ။')
      return
    }
    if (!openingModal.occurredAt) {
      setOpeningMsg('စာရင်းစတင်သည့် ရက်စွဲကို ရွေးချယ်ပါ။')
      return
    }
    setOpeningSaving(true)
    setOpeningMsg('')
    try {
      const companyId = await getCompanyId()
      if (!companyId) throw new Error('Missing company context')
      const { error } = await supabase.rpc('rpc_post_opening_stock', {
        p_request_id: openingModal.requestId,
        p_idempotency_key: openingModal.idempotencyKey,
        p_product_id: p.id,
        p_quantity: quantity,
        p_landing_unit_cost: unitCost,
        p_occurred_at: new Date(openingModal.occurredAt + 'T12:00:00').toISOString(),
        p_notes: openingModal.notes.trim() || null,
      })
      if (error) throw error
      setOpeningModal(s => ({...s,open:false,product:null}))
      await fetchAll()
    } catch (error) {
      console.error('[Products] opening stock posting failed:', error)
      const reason = error instanceof Error ? error.message.toLowerCase() : ''
      if (reason.includes('prior inventory activity')) {
        setOpeningMsg('ဤပစ္စည်းတွင် ယခင် Purchase / GRN / Sales / Stock Adjustment မှတ်တမ်းရှိပြီးဖြစ်သောကြောင့် Opening Stock မတင်နိုင်ပါ။ မူလလုပ်ငန်းစဉ်မှတစ်ဆင့်သာ ဆက်လက်ဆောင်ရွက်ပါ။')
      } else if (reason.includes('accounting period is locked')) {
        setOpeningMsg('ရွေးချယ်ထားသော စာရင်းကာလကို Lock လုပ်ထားသည်။ ခွင့်ပြုချက်ရှိသူထံမှ ကာလဖွင့်ခွင့်ရယူပါ။')
      } else {
        setOpeningMsg('Opening Stock မတင်နိုင်ပါ။ Permission၊ Cost နှင့် Product အခြေအနေကို စစ်ဆေးပါ။')
      }
    } finally {
      setOpeningSaving(false)
    }
  }

  const openReverseOpeningStock = (entry: OpeningStockEntry) => {
    setReverseMsg('')
    setReverseModal({
      open:true,entry,reason:'',occurredAt:localDateInput(),
      requestId:crypto.randomUUID(),idempotencyKey:crypto.randomUUID()
    })
  }

  const handleReverseOpeningStock = async () => {
    const entry = reverseModal.entry
    const reason = reverseModal.reason.trim()
    if (!entry) return
    if (!reason || reason.length > 500) {
      setReverseMsg('ပြန်လည်ပယ်ဖျက်ရသည့် အကြောင်းပြချက်ကို စာလုံး ၅၀၀ အတွင်း ဖြည့်ပါ။')
      return
    }
    if (!reverseModal.occurredAt) {
      setReverseMsg('ပြန်လည်စာရင်းသွင်းသည့် ရက်စွဲကို ရွေးချယ်ပါ။')
      return
    }
    setReverseSaving(true)
    setReverseMsg('')
    try {
      const { error } = await supabase.rpc('rpc_reverse_opening_stock', {
        p_request_id: reverseModal.requestId,
        p_idempotency_key: reverseModal.idempotencyKey,
        p_opening_stock_id: entry.id,
        p_reason: reason,
        p_occurred_at: new Date(reverseModal.occurredAt + 'T12:00:00').toISOString(),
      })
      if (error) throw error
      setReverseModal(s => ({...s,open:false,entry:null}))
      await fetchAll()
    } catch (error) {
      console.error('[Products] opening stock reversal failed:', error)
      const reasonText = error instanceof Error ? error.message.toLowerCase() : ''
      if (reasonText.includes('downstream inventory activity') || reasonText.includes('stock or landed cost has changed')) {
        setReverseMsg('ဤစာရင်းနောက်ပိုင်း Purchase / GRN / Sales / Adjustment လုပ်ဆောင်ချက်ရှိနေသောကြောင့် တိုက်ရိုက်ပြန်မပယ်နိုင်ပါ။ မူလလုပ်ငန်းစဉ်ကို စစ်ဆေးပြီး Correction လုပ်ပါ။')
      } else if (reasonText.includes('accounting period is locked')) {
        setReverseMsg('ရွေးချယ်ထားသော စာရင်းကာလကို Lock လုပ်ထားသည်။ ခွင့်ပြုချက်ရှိသူထံမှ ကာလဖွင့်ခွင့်ရယူပါ။')
      } else {
        setReverseMsg('Opening Stock ကို ပြန်မပယ်နိုင်ပါ။ Permission၊ Journal နှင့် Product အခြေအနေကို စစ်ဆေးပါ။')
      }
    } finally {
      setReverseSaving(false)
    }
  }

  const filtered = products
  const totalPages = Math.max(1,Math.ceil(totalCount/pageSize))
  const getCatName = (id: number | null) => categories.find(c => c.id === id)?.name || '-'

  if (!pageAccess.ready) return <AppLayout><div role="status" className="p-6 text-sm text-ink-muted">လုပ်ပိုင်ခွင့် စစ်ဆေးနေပါသည်…</div></AppLayout>
  if (!pageAccess.allowed) return <AppLayout><div role="alert" className="p-6 text-sm text-danger">ဤစာမျက်နှာကို ကြည့်ရှုရန် သက်ဆိုင်ရာ Permission မရှိပါ။</div></AppLayout>

  return (
    <AppLayout>
      <div className="px-3 py-4 md:p-6 max-w-5xl mx-auto">
        {/* Header */}
        <div className="flex items-center justify-between gap-3 mb-4">
          <h1 className="text-xl md:text-2xl font-bold text-ink">{t.prod_title}</h1>
          <div className="flex gap-2 items-center">
            <button onClick={() => setShowCatModal(true)}
              className="material-control min-h-[48px] text-xs px-3 py-2 rounded-xl font-medium transition-colors hover:opacity-80 bg-canvas border border-line text-ink"
             >
              {t.prod_cat_btn}
            </button>
            <button onClick={openAdd}
              className="material-control min-h-[48px] text-xs px-4 py-2 rounded-xl font-medium text-white transition-colors hover:opacity-90 bg-[var(--color-primary)]"
             >
              {t.prod_add_btn}
            </button>
          </div>
        </div>

        {loadError && <div role="alert" className="mb-4 rounded-xl border border-danger-border bg-danger-bg px-4 py-3 text-sm text-danger">{loadError}</div>}

        {/* Compact operational summary */}
        <div className="grid grid-cols-2 xl:grid-cols-4 gap-2.5 md:gap-3 mb-4">
          <div className="min-w-0 rounded-xl border p-3 md:p-4 bg-surface-1 border-line">
            <div className="text-xs font-medium mb-1 truncate text-ink-secondary">{(t as any).prod_total || 'Products'}</div>
            <div className="text-xl md:text-2xl font-semibold tabular-nums text-ink">{totalCount}</div>
          </div>
          <div className="min-w-0 rounded-xl border p-3 md:p-4 bg-surface-1 border-line">
            <div className="text-xs font-medium mb-1 truncate text-ink-secondary">{(t as any).prod_total_stock || 'Total Stock'}</div>
            <div className="text-xl md:text-2xl font-semibold tabular-nums text-ink">{totalStock.toLocaleString()}</div>
          </div>
          <div className="min-w-0 rounded-xl border p-3 md:p-4 bg-surface-1 border-line">
            <div className="text-xs font-medium mb-1 truncate text-ink-secondary">{(t as any).prod_stock_value || 'Stock Value'}</div>
            <div className="text-lg md:text-xl font-semibold tabular-nums truncate text-ink">K {totalValue.toLocaleString()}</div>
            {missingLandedCostCount > 0 && <p className="text-[11px] text-warning mt-1">{missingLandedCostCount} ခု Cost စစ်ဆေးရန်</p>}
          </div>
          <div className={`min-w-0 rounded-xl border p-3 md:p-4 bg-surface-1 ${lowStockCount > 0 ? 'border-danger-border' : 'border-line'}`}>
            <div className={`text-xs font-medium mb-1 truncate ${lowStockCount > 0 ? 'text-danger' : 'text-ink-secondary'}`}>{(t as any).prod_low_stock || 'Low Stock'}</div>
            <div className={`text-xl md:text-2xl font-semibold tabular-nums ${lowStockCount > 0 ? 'text-danger' : 'text-ink'}`}>{lowStockCount}</div>
          </div>
        </div>

        {/* Search */}
        <div className="mb-4">
          <input type="text" placeholder={t.btn_search} value={search} onChange={e => { setSearch(e.target.value); setPage(1) }}
            className="pos-search w-full min-h-[48px] p-3 rounded-xl text-sm outline-none transition-all bg-surface-1 border border-line text-ink"
            />
        </div>

        {loading ? (
          <div className="rounded-2xl p-12 text-center bg-surface-1 border border-line shadow-md">
            <p className="text-ink-secondary">{t.loading}</p>
          </div>
        ) : filtered.length === 0 ? (
          <div className="rounded-2xl p-12 text-center bg-surface-1 border border-line shadow-md">
            <p className="text-ink-secondary">{t.prod_no_products}</p>
          </div>
        ) : (
          <>
            {/* Mobile: Card view - Floating Style */}
            <div className="md:hidden space-y-3">
              {filtered.map(p => {
                const isLow = Number(p.stock_qty) <= Number(p.reorder_level)
                return (
                  <div key={p.id} data-vocab-row="product" className={`rounded-xl p-4 transition-all bg-surface-1 border border-line border-l-4 shadow-md ${isLow ? 'border-l-danger' : 'border-l-success'}`}>
                    <div className="flex items-start justify-between mb-3">
                      <div className="flex-1 min-w-0 pr-2">
                        <p className="font-bold text-sm text-ink">{p.name}</p>
                        <p className="text-xs mt-0.5 text-ink-secondary">{p.sku} · {getCatName(p.category_id)} · {p.unit}</p>
                      </div>
                      <div className="flex gap-1.5 flex-shrink-0">
                        {openingEntries.find(entry => entry.product_id === p.id) ? (
                          <button onClick={() => openReverseOpeningStock(openingEntries.find(entry => entry.product_id === p.id)!)}
                            className="material-control min-h-[44px] px-2 py-1.5 rounded-xl text-xs font-medium border border-line text-ink">Reverse</button>
                        ) : Number(p.stock_qty) === 0 && !openingProductIds.includes(p.id) ? (
                          <button onClick={() => openOpeningStock(p)}
                            className="material-control min-h-[44px] px-2 py-1.5 rounded-xl text-xs font-medium border border-line text-ink">Opening</button>
                        ) : null}
                        <button onClick={() => openEdit(p)}
                          className="material-control min-h-[44px] px-3 py-1.5 rounded-xl text-xs font-medium text-white transition-colors hover:opacity-90 active:scale-95 bg-amber-500"
                         >{t.btn_edit}</button>
                        <button onClick={() => handleDelete(p.id)}
                          className="px-3 py-1.5 rounded-xl text-xs font-medium text-white transition-all active:scale-95 hover:opacity-90 bg-red-500 min-h-11"
                         >{t.btn_archive}</button>
                      </div>
                    </div>
                    <div className="grid grid-cols-3 gap-2">
                      <div className="rounded-xl p-2.5 text-center bg-canvas">
                        <p className="text-xs mb-0.5 text-ink-secondary">ရောင်းစျေး</p>
                        <p className="text-sm font-bold text-[var(--color-primary)]">K {Number(p.selling_price).toLocaleString()}</p>
                      </div>
                      <div className="rounded-xl p-2.5 text-center bg-canvas">
                        <p className="text-xs mb-0.5 text-ink-secondary">ဝယ်စျေး</p>
                        <p className="text-sm font-bold text-ink">K {Number(p.base_cost).toLocaleString()}</p>
                      </div>
                      <div className="rounded-xl p-2.5 text-center bg-canvas">
                        <p className="text-xs mb-0.5 text-ink-secondary">Stock</p>
                        <p className={`text-sm font-bold ${isLow ? 'text-danger' : 'text-ink'}`}>{Number(p.stock_qty).toLocaleString()}</p>
                      </div>
                    </div>
                  </div>
                )
              })}
            </div>

            {/* Desktop: Table view - Floating Style */}
            <div className="hidden md:block rounded-xl overflow-hidden bg-surface-1 border border-line shadow-md">
              <div className="p-4 border-b bg-canvas border-line">
                <h2 className="font-bold text-ink"><ShoppingCart className="inline w-5 h-5 mr-1.5 align-[-2px]" />{(t as any).prod_list_title || 'Product List'}</h2>
              </div>
              <div className="overflow-x-auto">
                <table className="w-full text-sm min-w-[600px]">
                  <thead className="bg-canvas border-b border-line">
                    <tr>
                      <th className="text-left p-3 font-semibold text-ink-secondary">{t.col_name}</th>
                      <th className="text-left p-3 font-semibold text-ink-secondary">{t.prod_col_category}</th>
                      <th className="text-right p-3 font-semibold text-ink-secondary">{t.prod_col_sell_price}</th>
                      <th className="text-right p-3 font-semibold text-ink-secondary">{t.prod_col_cost}</th>
                      <th className="text-right p-3 font-semibold text-ink-secondary">{t.prod_col_stock}</th>
                      <th className="text-center p-3 font-semibold text-ink-secondary">{t.col_action}</th>
                    </tr>
                  </thead>
                  <tbody>
                    {filtered.map(p => {
                      const isLow = Number(p.stock_qty) <= Number(p.reorder_level)
                      return (
                        <tr key={p.id} data-vocab-row="product" className="transition-colors border-b border-line">
                          <td className="p-3">
                            <p className="font-medium text-ink">{p.name}</p>
                            <p className="text-xs mt-0.5 text-ink-secondary">{p.sku} · {p.unit}</p>
                          </td>
                          <td className="p-3 text-xs text-ink-secondary">{getCatName(p.category_id)}</td>
                          <td className="p-3 text-right font-bold text-[var(--color-primary)]">K {Number(p.selling_price).toLocaleString()}</td>
                          <td className="p-3 text-right text-ink-secondary">K {Number(p.base_cost).toLocaleString()}</td>
                          <td className={`p-3 text-right font-bold ${isLow ? 'text-danger' : 'text-ink'}`}>
                            {Number(p.stock_qty).toLocaleString()}
                            {isLow && <TriangleAlert className="inline w-3.5 h-3.5 ml-1 text-warning" aria-label="Low stock" />}
                          </td>
                          <td className="p-3 text-center">
                            <div className="flex gap-1.5 justify-center">
                              {openingEntries.find(entry => entry.product_id === p.id) ? (
                                <button onClick={() => openReverseOpeningStock(openingEntries.find(entry => entry.product_id === p.id)!)}
                                  className="material-control px-2 py-1.5 rounded-lg text-xs font-medium border border-line text-ink min-h-11">Reverse</button>
                              ) : Number(p.stock_qty) === 0 && !openingProductIds.includes(p.id) ? (
                                <button onClick={() => openOpeningStock(p)}
                                  className="material-control px-2 py-1.5 rounded-lg text-xs font-medium border border-line text-ink min-h-11">Opening</button>
                              ) : null}
                              <button onClick={() => openEdit(p)} 
                                className="px-3 py-1.5 rounded-lg text-xs font-medium text-white transition-colors hover:opacity-90 bg-amber-500 min-h-11 active:scale-95"
                               >{t.btn_edit}</button>
                              <button onClick={() => handleDelete(p.id)} 
                                className="px-3 py-1.5 rounded-lg text-xs font-medium text-white transition-colors hover:opacity-90 bg-red-500 min-h-11 active:scale-95"
                               >{t.btn_archive}</button>
                            </div>
                          </td>
                        </tr>
                      )
                    })}
                  </tbody>
                </table>
              </div>
            </div>
          </>
        )}

        {!loading && totalCount > 0 && (
          <div className="mt-4 flex flex-col sm:flex-row items-center justify-between gap-3">
            <p className="text-xs text-ink-secondary">{((page-1)*pageSize)+1}–{Math.min(page*pageSize,totalCount)} / {totalCount} ခု</p>
            <div className="flex items-center gap-2">
              <button type="button" onClick={()=>setPage(p=>Math.max(1,p-1))} disabled={page<=1 || loading} className="material-control min-h-[44px] px-4 rounded-lg border border-line text-sm text-ink disabled:opacity-40">ယခင်</button>
              <span className="text-xs text-ink-secondary">{page} / {totalPages}</span>
              <button type="button" onClick={()=>setPage(p=>Math.min(totalPages,p+1))} disabled={page>=totalPages || loading} className="material-control min-h-[44px] px-4 rounded-lg border border-line text-sm text-ink disabled:opacity-40">နောက်</button>
            </div>
          </div>
        )}
      </div>
      {/* Add/Edit Modal - Enhanced Style */}
      <ERPModal open={!!modal.open}>{modal.open && (
        <div className="fixed inset-0 bg-black/50 backdrop-blur-sm flex items-end md:items-center justify-center z-50 p-0 md:p-4">
          <div className="payment-task erp-mobile-form-sheet w-full md:max-w-md max-h-[92vh] overflow-y-auto rounded-t-2xl md:rounded-2xl p-5 bg-surface-1 text-ink shadow-2xl"
           >
            <h2 className="text-lg font-bold mb-4">{modal.mode === 'add' ? t.prod_modal_add : t.prod_modal_edit}</h2>
            <div className="space-y-3">
              <div>
                <label className="block text-xs font-medium mb-1 text-ink-secondary">{t.prod_field_name}</label>
                <input type="text" value={modal.data.name || ''} data-vocab-input="product" onChange={e => setModal(m => ({ ...m, data: { ...m.data, name: e.target.value } }))}
                  className="pos-search w-full min-h-[48px] p-3 rounded-xl text-sm outline-none transition-all focus:ring-2 focus:ring-blue-500 bg-canvas border border-line text-ink"

                  placeholder={t.prod_name_placeholder} />
              </div>
              <div>
                <label className="block text-xs font-medium mb-1 text-ink-secondary">{t.prod_field_category}</label>
                <ERPSelect value={modal.data.category_id || ''} onChange={e => setModal(m => ({ ...m, data: { ...m.data, category_id: e.target.value || null } }))}
                  className="pos-search w-full min-h-[48px] p-3 rounded-xl text-sm outline-none transition-all bg-canvas border border-line text-ink"
                 >
                  <option value="">{t.prod_no_category}</option>
                  {categories.map(c => <option key={c.id} value={c.id}>{c.name}</option>)}
                </ERPSelect>
              </div>
              <div className={modal.mode === 'add' ? "grid grid-cols-2 gap-3" : "grid grid-cols-1 gap-3"}>
                <div>
                  <label className="block text-xs font-medium mb-1 text-ink-secondary">{t.prod_field_sell_price}</label>
                  <input type="text" inputMode="numeric" value={modal.data.selling_price || ''} onChange={e => setModal(m => ({ ...m, data: { ...m.data, selling_price: Number(toEngNum(e.target.value)) } }))}
                    className="w-full p-2.5 rounded-xl text-sm outline-none transition-all focus:ring-2 focus:ring-blue-500 bg-canvas border border-line text-ink"
                    placeholder="0" />
                </div>
                {modal.mode === 'add' && (
                  <div>
                    <label className="block text-xs font-medium mb-1 text-ink-secondary">{t.prod_field_cost}</label>
                    <input type="text" inputMode="numeric" value={modal.data.base_cost || ''} onChange={e => setModal(m => ({ ...m, data: { ...m.data, base_cost: Number(toEngNum(e.target.value)) } }))}
                      className="w-full p-2.5 rounded-xl text-sm outline-none transition-all focus:ring-2 focus:ring-blue-500 bg-canvas border border-line text-ink"
                      placeholder="0" />
                  </div>
                )}
              </div>
              {modal.mode === 'add' && (
                <p className="text-xs text-ink-secondary rounded-lg bg-canvas border border-line p-3">
                  Product အသစ်သည် Stock 0 ဖြင့် စတင်မည်။ Cost သည် Purchase reference cost သာဖြစ်ပြီး Inventory Valuation မဟုတ်ပါ။ အဖွင့်လက်ကျန်နှင့် Landing Cost ကို Opening Stock ဖြင့် သီးခြားအတည်ပြုတင်ပါ။
                </p>
              )}
              {modal.mode === 'edit' && (
                <p className="text-xs text-ink-secondary rounded-lg bg-canvas border border-line p-3">
                  Cost နှင့် Stock ကို Product Master မှ တိုက်ရိုက်မပြင်နိုင်ပါ။ Purchase/GRN၊ Opening Stock သို့မဟုတ် Inventory Adjustment မှသာ စာရင်းထိန်းချုပ်မှုဖြင့် ပြောင်းလဲနိုင်သည်။
                </p>
              )}
              {modal.mode === 'edit' && (
                <div>
                  <label className="block text-xs font-medium mb-1 text-ink-secondary">{t.prod_edit_reason_label}</label>
                  <textarea maxLength={500} required value={modal.data.reason || ''} onChange={e => setModal(m => ({...m,data:{...m.data,reason:e.target.value}}))}
                    className="w-full min-h-20 p-3 rounded-xl text-sm outline-none focus:ring-2 focus:ring-blue-500 bg-canvas border border-line text-ink"
                    placeholder={t.prod_edit_reason_placeholder} />
                </div>
              )}
              <div className="grid grid-cols-2 gap-3">
                <div>
                  <label className="block text-xs font-medium mb-1 text-ink-secondary">{t.prod_field_reorder}</label>
                  <input type="text" inputMode="numeric" value={modal.data.reorder_level || ''} onChange={e => setModal(m => ({ ...m, data: { ...m.data, reorder_level: Number(toEngNum(e.target.value)) } }))}
                    className="w-full p-2.5 rounded-xl text-sm outline-none transition-all focus:ring-2 focus:ring-blue-500 bg-canvas border border-line text-ink"
                    placeholder="5" />
                </div>
                <div>
                  <label className="block text-xs font-medium mb-1 text-ink-secondary">{t.prod_field_unit}</label>
                  {modal.mode === 'add' ? (
                    <ERPSelect value={modal.data.unit || 'ခု'} onChange={e => setModal(m => ({ ...m, data: { ...m.data, unit: e.target.value } }))}
                      className="w-full p-2.5 rounded-xl text-sm outline-none transition-all bg-canvas border border-line text-ink"
                     >
                      {uoms.map(u => <option key={u} value={u}>{u}</option>)}
                    </ERPSelect>
                  ) : (
                    <>
                      <p className="w-full p-2.5 rounded-xl text-sm bg-canvas border border-line text-ink">{modal.data.unit || 'ခု'}</p>
                      <p className="mt-1 text-xs text-ink-secondary">{t.prod_unit_immutable_note}</p>
                    </>
                  )}
                </div>
              </div>
            </div>
            {msg && <p className={'text-sm mt-3 ' + (msg.includes('✓') ? 'text-success' : 'text-danger')}>{msg}</p>}
            <div className="flex gap-2 mt-4">
              <button onClick={() => !saving && closeModal()} disabled={saving} className="material-control flex-1 min-h-[52px] disabled:opacity-50 py-2.5 rounded-xl text-sm font-medium transition-colors border border-line text-ink"
               >{t.btn_cancel}</button>
              <button onClick={handleSave} disabled={saving} className="material-control flex-1 min-h-[52px] py-2.5 rounded-xl text-sm font-medium text-white disabled:opacity-50 transition-colors hover:opacity-90 bg-[var(--color-primary)]"
               >
                {saving ? t.loading : '✓ ' + t.btn_save}
              </button>
            </div>
          </div>
        </div>
      )}</ERPModal>

      <ERPModal open={reverseModal.open}>{reverseModal.open && (
        <div className="fixed inset-0 bg-black/50 backdrop-blur-sm flex items-center justify-center z-[61] p-4">
          <div className="payment-task erp-mobile-form-sheet rounded-2xl p-5 w-full max-w-md bg-surface-1 text-ink shadow-2xl">
            <h2 className="text-lg font-bold mb-1">Opening Stock ပြန်လည်ပယ်ဖျက်ရန်</h2>
            <p className="text-sm text-ink-secondary mb-3">
              {reverseModal.entry?.product_id} · Qty {reverseModal.entry?.quantity} · Cost {reverseModal.entry?.landing_unit_cost}
            </p>
            <p className="text-xs text-ink-secondary rounded-lg bg-canvas border border-line p-3 mb-3">
              နောက်ဆက်တွဲ Stock Movement မရှိသေးမှသာ Reverse လုပ်နိုင်သည်။ Reverse ပြီးပါက မူလ Journal ကို မဖျက်ဘဲ ပြောင်းပြန် Journal တင်ပြီး Product ၏ မူလတန်ဖိုးကို ပြန်ထားမည်။
            </p>
            <label className="block text-xs font-medium mb-1 text-ink-secondary">ပြန်လည်ပယ်ဖျက်သည့် ရက်စွဲ</label>
            <input type="date" value={reverseModal.occurredAt}
              onChange={e=>setReverseModal(s=>({...s,occurredAt:e.target.value}))}
              className="w-full min-h-12 p-3 rounded-xl bg-canvas border border-line text-ink mb-3" />
            <label className="block text-xs font-medium mb-1 text-ink-secondary">အကြောင်းပြချက် (မဖြစ်မနေ)</label>
            <textarea value={reverseModal.reason} maxLength={500}
              onChange={e=>setReverseModal(s=>({...s,reason:e.target.value}))}
              className="w-full min-h-24 p-3 rounded-xl bg-canvas border border-line text-ink" />
            {reverseMsg && <p role="alert" className="text-sm text-danger mt-3">{reverseMsg}</p>}
            <div className="flex gap-2 mt-4">
              <button onClick={()=>!reverseSaving&&setReverseModal(s=>({...s,open:false}))} disabled={reverseSaving}
                className="material-control flex-1 min-h-12 rounded-xl border border-line text-ink">{t.prod_archive_cancel}</button>
              <button onClick={handleReverseOpeningStock} disabled={reverseSaving}
                className="material-control flex-1 min-h-12 rounded-xl text-white bg-[var(--color-primary)] disabled:opacity-50">
                {reverseSaving?'ပြန်ပယ်နေသည်…':'Reverse လုပ်မည်'}
              </button>
            </div>
          </div>
        </div>
      )}</ERPModal>

      <ERPModal open={openingModal.open}>{openingModal.open && (
        <div className="fixed inset-0 bg-black/50 backdrop-blur-sm flex items-center justify-center z-[60] p-4">
          <div className="payment-task erp-mobile-form-sheet rounded-2xl p-5 w-full max-w-md bg-surface-1 text-ink shadow-2xl">
            <h2 className="text-lg font-bold mb-1">Opening Stock တင်သွင်းရန်</h2>
            <p className="text-sm text-ink-secondary mb-4">{openingModal.product?.name} · {openingModal.product?.sku}</p>
            <div className="space-y-3">
              <div>
                <label className="block text-xs font-medium mb-1 text-ink-secondary">အဖွင့်လက်ကျန် အရေအတွက်</label>
                <input type="number" min="0" step="0.0001" value={openingModal.quantity}
                  onChange={e=>setOpeningModal(s=>({...s,quantity:e.target.value}))}
                  className="w-full min-h-12 p-3 rounded-xl bg-canvas border border-line text-ink" />
              </div>
              <div>
                <label className="block text-xs font-medium mb-1 text-ink-secondary">တစ်ယူနစ် Landing Cost</label>
                <input type="number" min="0" step="0.0001" value={openingModal.unitCost}
                  onChange={e=>setOpeningModal(s=>({...s,unitCost:e.target.value}))}
                  className="w-full min-h-12 p-3 rounded-xl bg-canvas border border-line text-ink" />
              </div>
              <div>
                <label className="block text-xs font-medium mb-1 text-ink-secondary">စာရင်းစတင်သည့် ရက်စွဲ</label>
                <input type="date" value={openingModal.occurredAt}
                  onChange={e=>setOpeningModal(s=>({...s,occurredAt:e.target.value}))}
                  className="w-full min-h-12 p-3 rounded-xl bg-canvas border border-line text-ink" />
              </div>
              <div>
                <label className="block text-xs font-medium mb-1 text-ink-secondary">အထောက်အထား / မှတ်ချက်</label>
                <textarea value={openingModal.notes} maxLength={1000}
                  onChange={e=>setOpeningModal(s=>({...s,notes:e.target.value}))}
                  className="w-full min-h-20 p-3 rounded-xl bg-canvas border border-line text-ink" />
              </div>
              <p className="text-xs text-ink-secondary rounded-lg bg-canvas border border-line p-3">
                စာရင်းတင်ပြီးပါက Dr 1200 Inventory / Cr 3000 Opening Balance Equity ဖြင့် Journal တင်မည်။ အတည်ပြုပြီးသော Opening Stock ကို ထပ်မံတင်၍မရပါ။
              </p>
            </div>
            {openingMsg && <p role="alert" className="text-sm text-danger mt-3">{openingMsg}</p>}
            <div className="flex gap-2 mt-4">
              <button onClick={()=>!openingSaving&&setOpeningModal(s=>({...s,open:false}))} disabled={openingSaving}
                className="material-control flex-1 min-h-12 rounded-xl border border-line text-ink">မလုပ်တော့ပါ</button>
              <button onClick={handlePostOpeningStock} disabled={openingSaving}
                className="material-control flex-1 min-h-12 rounded-xl text-white bg-[var(--color-primary)] disabled:opacity-50">
                {openingSaving?'တင်သွင်းနေသည်…':'Opening Stock တင်မည်'}
              </button>
            </div>
          </div>
        </div>
      )}</ERPModal>

      {/* Category Modal - Enhanced Style */}
      <ERPModal open={showCatModal}>{showCatModal && (
        <div className="fixed inset-0 bg-black/50 backdrop-blur-sm flex items-center justify-center z-50 p-4">
          <div className="payment-task erp-mobile-form-sheet rounded-t-2xl sm:rounded-2xl p-5 w-full max-w-sm bg-surface-1 text-ink shadow-2xl"
           >
            <h2 className="text-lg font-bold mb-4">{t.prod_cat_modal_title}</h2>
            <div className="flex gap-2 mb-4">
              <input type="text" value={newCatName} onChange={e => setNewCatName(e.target.value)}
                placeholder={t.prod_cat_placeholder}
                className="pos-search flex-1 min-h-[48px] p-3 rounded-xl text-sm outline-none transition-all focus:ring-2 focus:ring-purple-500 bg-canvas border border-line text-ink"
                />
              <button onClick={handleAddCategory} disabled={categorySaving || !newCatName.trim()}
                className="material-control min-h-[48px] px-4 py-2.5 rounded-xl text-sm font-medium text-white transition-colors hover:opacity-90 bg-purple-600 disabled:opacity-50"
               >{categorySaving ? t.loading : t.prod_cat_add_btn}</button>
            </div>
            <div className="space-y-2 max-h-48 overflow-y-auto">
              {categories.length === 0 ? (
                <p className="text-sm text-center py-4 text-ink-secondary">{t.prod_cat_empty}</p>
              ) : categories.map(c => (
                <div key={c.id} className="flex items-center p-3 rounded-xl bg-canvas"
                 >
                  <span className="text-sm text-ink">{c.name}</span>
                </div>
              ))}
            </div>
            <button onClick={() => setShowCatModal(false)}
              className="material-control mt-4 w-full min-h-[52px] py-2.5 rounded-xl text-sm font-medium transition-colors border border-line text-ink"
             >{t.prod_cat_close}</button>
          </div>
        </div>
      )}</ERPModal>
      {archiveModal.open && (
        <div className="fixed inset-0 z-[100] flex items-center justify-center bg-black/50 p-4" role="dialog" aria-modal="true" aria-labelledby="archive-reason-title">
          <div className="w-full max-w-md rounded-2xl border border-line bg-surface-1 p-5 shadow-xl">
            <h2 id="archive-reason-title" className="text-lg font-semibold text-ink">{t.btn_archive}</h2>
            <p className="mt-2 text-sm text-ink-secondary">{t.prod_archive_confirm}</p>
            <label className="mt-4 mb-1 block text-xs font-medium text-ink-secondary">{t.prod_archive_reason_label}</label>
            <textarea autoFocus maxLength={500} disabled={archiveModal.saving} value={archiveModal.reason} onChange={e=>setArchiveModal(s=>({...s,reason:e.target.value}))}
              className="w-full min-h-24 rounded-xl border border-line bg-canvas p-3 text-sm text-ink outline-none focus:ring-2 focus:ring-blue-500 disabled:opacity-60"
              placeholder={t.prod_archive_reason_placeholder} />
            {archiveModal.error && <p role="alert" className="mt-3 text-sm text-danger">{archiveModal.error}</p>}
            <div className="mt-4 grid grid-cols-2 gap-3">
              <button type="button" disabled={archiveModal.saving} onClick={()=>setArchiveModal({open:false,id:'',reason:'',error:'',saving:false})} className="min-h-11 rounded-xl border border-line px-3 text-sm text-ink disabled:opacity-50">{t.prod_archive_cancel}</button>
              <button type="button" disabled={archiveModal.saving || !archiveModal.reason.trim()} onClick={()=>void handleArchive()} className="min-h-11 rounded-xl bg-red-500 px-3 text-sm font-medium text-white disabled:opacity-50">{archiveModal.saving ? 'Archive လုပ်နေသည်…' : t.prod_archive_action}</button>
            </div>
          </div>
        </div>
      )}
    </AppLayout>
  )
}
