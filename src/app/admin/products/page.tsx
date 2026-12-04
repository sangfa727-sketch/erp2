'use client'
import { getCompanyId } from '@/lib/getCompanyId'
import { useEffect, useState } from 'react'
import AppLayout from '@/components/layout/AppLayout'
import { useI18n } from '@/lib/i18n'
import ConfirmModal from '@/components/ui/ConfirmModal'
import { createClient } from '@/lib/supabase'
import { getDb } from '@/lib/db'

interface Product {
  id: string; name: string; sku: string; stock_qty: number
  reorder_level: number; selling_price: number; base_cost: number
  category_id: string | null; unit: string
}
interface Category { id: string; name: string }

const toEngNum = (s: string) => s.replace(/[၀-၉]/g, d => String('၀၁၂၃၄၅၆၇၈၉'.indexOf(d)))
const EMPTY = { id: '', name: '', sku: '', stock_qty: 0, reorder_level: 5, selling_price: 0, base_cost: 0, category_id: null, unit: 'ခု' }

export default function AdminProductsPage() {
  const { t } = useI18n()
  const [products, setProducts] = useState<Product[]>([])
  const [categories, setCategories] = useState<Category[]>([])
  const [uoms, setUoms] = useState<string[]>([])
  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState('')
  const [categorySaving, setCategorySaving] = useState(false)
  const [modal, setModal] = useState<{ open: boolean; mode: 'add' | 'edit'; data: any }>({ open: false, mode: 'add', data: EMPTY })
  const [saving, setSaving] = useState(false)
  const [msg, setMsg] = useState('')
  const [search, setSearch] = useState('')
  const [showCatModal, setShowCatModal] = useState(false)
  const [newCatName, setNewCatName] = useState('')
  const supabase = createClient()
  const [confirmState, setConfirmState] = useState<{open:boolean;msg:string;cb:()=>void}>({open:false,msg:'',cb:()=>{}})
  const showConfirm = (msg: string, cb: ()=>void) => setConfirmState({open:true,msg,cb})
  const hideConfirm = () => setConfirmState(s=>({...s,open:false}))

  const fetchAll = async () => {
    setLoading(true)
    setLoadError('')
    try {
      const cid = await getCompanyId()
      if (!cid) {
        setProducts([])
        setCategories([])
        setUoms(['ခု'])
        setLoadError('Company အချက်အလက် မရရှိပါ။ ပြန်လည် Login ဝင်ပြီး စစ်ဆေးပါ။')
        return
      }
      const [{ data: prods, error: productError }, { data: cats, error: categoryError }, { data: uomData, error: uomError }] = await Promise.all([
        supabase.from('products').select('*').eq('company_id', cid).eq('is_deleted', false).order('name'),
        supabase.from('product_categories').select('id,name').eq('company_id', cid).order('name'),
        supabase.from('uom').select('name').order('name')
      ])
      if (productError) throw productError
      if (categoryError) throw categoryError
      if (uomError) throw uomError
      setProducts(prods || [])
      setCategories(cats || [])
      setUoms(uomData?.length ? uomData.map((u: any) => u.name) : ['ခု'])
    } catch (error) {
      console.error('[Products] load failed:', error)
      setProducts([])
      setCategories([])
      setLoadError('ကုန်ပစ္စည်းအချက်အလက် ရယူ၍မရပါ။ ခဏအကြာ ပြန်ကြိုးစားပါ။')
    } finally {
      setLoading(false)
    }
  }

  useEffect(() => { fetchAll() }, [])

  const openAdd = () => setModal({ open: true, mode: 'add', data: { ...EMPTY } })
  const openEdit = (p: Product) => setModal({ open: true, mode: 'edit', data: { ...p } })
  const closeModal = () => { setModal({ open: false, mode: 'add', data: EMPTY }); setMsg('') }

  const handleSave = async () => {
    const d = modal.data
    if (!String(d.name || '').trim()) { setMsg(t.prod_err_name); return }
    if (!Number.isFinite(Number(d.selling_price)) || Number(d.selling_price) <= 0) { setMsg(t.prod_err_price); return }
    if (!Number.isFinite(Number(d.base_cost || 0)) || Number(d.base_cost || 0) < 0
      || !Number.isFinite(Number(d.reorder_level ?? 5)) || Number(d.reorder_level ?? 5) < 0
      || (modal.mode === 'add' && (!Number.isFinite(Number(d.stock_qty || 0)) || Number(d.stock_qty || 0) < 0))) {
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
        base_cost: Number(d.base_cost || 0),
        reorder_level: Number(d.reorder_level ?? 5),
        category_id: d.category_id || null,
        unit: d.unit || 'ခု',
      }
      const result = modal.mode === 'add'
        ? await supabase.from('products').insert({ ...values, stock_qty: Number(d.stock_qty || 0), company_id: companyId })
        : await supabase.from('products').update(values).eq('id', d.id).eq('company_id', companyId)
      if (result.error) throw result.error
      if (modal.mode === 'edit' && result.count === 0) throw new Error('Product update was not confirmed')
      setMsg('✅')
      await fetchAll()
      window.setTimeout(closeModal, 500)
    } catch (error) {
      console.error('[Products] save failed:', error)
      setMsg('သိမ်းဆည်း၍မရပါ။ အချက်အလက်များကို စစ်ဆေးပြီး ပြန်ကြိုးစားပါ။')
    } finally {
      setSaving(false)
    }
  }

  const handleDelete = (id: string) => {
    showConfirm(t.prod_delete_confirm, async () => {
      try {
        const companyId = await getCompanyId()
        if (!companyId) throw new Error('Missing company context')
        const { error } = await supabase.from('products').update({ is_deleted: true })
          .eq('id', id).eq('company_id', companyId)
        if (error) throw error
        await fetchAll()
      } catch (error) {
        console.error('[Products] delete failed:', error)
        setMsg('ကုန်ပစ္စည်းကို ဖျက်၍မရပါ။ ပြန်လည်ကြိုးစားပါ။')
      }
    })
  }

  const handleAddCategory = async () => {
    const name = newCatName.trim()
    if (!name || categorySaving) return
    setCategorySaving(true)
    setMsg('')
    try {
      const companyId = await getCompanyId()
      if (!companyId) throw new Error('Missing company context')
      const { error } = await supabase.from('product_categories').insert({ name, company_id: companyId })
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

  const filtered = products.filter(p =>
    p.name.toLowerCase().includes(search.toLowerCase()) ||
    (p.sku || '').toLowerCase().includes(search.toLowerCase())
  )
  const getCatName = (id: string | null) => categories.find(c => c.id === id)?.name || '-'

  // Calculate totals
  const totalStock = filtered.reduce((sum, p) => sum + Number(p.stock_qty || 0), 0)
  const totalValue = filtered.reduce((sum, p) => sum + (Number(p.stock_qty || 0) * Number(p.base_cost || 0)), 0)
  const lowStockCount = filtered.filter(p => Number(p.stock_qty) <= Number(p.reorder_level)).length

  return (
    <AppLayout>
      <div className="px-3 py-4 md:p-6 max-w-5xl mx-auto">
        {/* Header */}
        <div className="flex items-center justify-between gap-3 mb-4">
          <h1 className="text-xl md:text-2xl font-bold" style={{color:'var(--color-text)'}}>🛒 {t.prod_title}</h1>
          <div className="flex gap-2 items-center">
            <button onClick={() => setShowCatModal(true)}
              className="material-control min-h-[48px] text-xs px-3 py-2 rounded-xl font-medium transition-colors hover:opacity-80"
              style={{backgroundColor:'var(--color-bg)', border:'1px solid var(--color-border)', color:'var(--color-text)'}}>
              {t.prod_cat_btn}
            </button>
            <button onClick={openAdd}
              className="material-control min-h-[48px] text-xs px-4 py-2 rounded-xl font-medium text-white transition-colors hover:opacity-90"
              style={{backgroundColor:'var(--color-primary)'}}>
              {t.prod_add_btn}
            </button>
          </div>
        </div>

        {loadError && <div role="alert" className="mb-4 rounded-xl border border-red-200 bg-red-50 px-4 py-3 text-sm text-red-700">{loadError}</div>}

        {/* Summary Cards - Floating Style */}
        <div className="grid grid-cols-2 md:grid-cols-4 gap-3 mb-4">
          {/* Total Products */}
          <div className="material-control rounded-xl p-4" style={{
            background: 'linear-gradient(135deg, #eff6ff, #dbeafe)',
            border: '1px solid #bfdbfe',
            boxShadow: '0 4px 20px rgba(59,130,246,0.1), 0 1px 4px rgba(0,0,0,0.05)'
          }}>
            <div className="text-xs font-medium text-blue-600 mb-1">🛒 {(t as any).prod_total || 'Products'}</div>
            <div className="text-2xl font-bold text-blue-700">{filtered.length}</div>
          </div>

          {/* Total Stock */}
          <div className="rounded-2xl p-4" style={{
            background: 'linear-gradient(135deg, #f0fdf4, #dcfce7)',
            border: '1px solid #bbf7d0',
            boxShadow: '0 4px 20px rgba(34,197,94,0.1), 0 1px 4px rgba(0,0,0,0.05)'
          }}>
            <div className="text-xs font-medium text-green-600 mb-1">📦 {(t as any).prod_total_stock || 'Total Stock'}</div>
            <div className="text-2xl font-bold text-green-700">{totalStock.toLocaleString()}</div>
          </div>

          {/* Stock Value */}
          <div className="rounded-2xl p-4" style={{
            background: 'linear-gradient(135deg, #faf5ff, #f3e8ff)',
            border: '1px solid #e9d5ff',
            boxShadow: '0 4px 20px rgba(147,51,234,0.1), 0 1px 4px rgba(0,0,0,0.05)'
          }}>
            <div className="text-xs font-medium text-purple-600 mb-1">💰 {(t as any).prod_stock_value || 'Stock Value'}</div>
            <div className="text-xl font-bold text-purple-700">K {totalValue.toLocaleString()}</div>
          </div>

          {/* Low Stock */}
          <div className="rounded-2xl p-4" style={{
            background: lowStockCount > 0 ? 'linear-gradient(135deg, #fef2f2, #fee2e2)' : 'linear-gradient(135deg, #f0fdf4, #dcfce7)',
            border: lowStockCount > 0 ? '1px solid #fecaca' : '1px solid #bbf7d0',
            boxShadow: lowStockCount > 0 ? '0 4px 20px rgba(239,68,68,0.1), 0 1px 4px rgba(0,0,0,0.05)' : '0 4px 20px rgba(34,197,94,0.1), 0 1px 4px rgba(0,0,0,0.05)'
          }}>
            <div className={`text-xs font-medium mb-1 ${lowStockCount > 0 ? 'text-red-600' : 'text-green-600'}`}>
              ⚠️ {(t as any).prod_low_stock || 'Low Stock'}
            </div>
            <div className={`text-2xl font-bold ${lowStockCount > 0 ? 'text-red-700' : 'text-green-700'}`}>{lowStockCount}</div>
          </div>
        </div>

        {/* Search */}
        <div className="mb-4">
          <input type="text" placeholder={t.btn_search} value={search} onChange={e => setSearch(e.target.value)}
            className="pos-search w-full min-h-[48px] p-3 rounded-xl text-sm outline-none transition-all"
            style={{
              backgroundColor:'var(--color-card)', 
              border:'1px solid var(--color-border)', 
              color:'var(--color-text)'
            }} />
        </div>

        {loading ? (
          <div className="rounded-2xl p-12 text-center" style={{
            background:'var(--color-card)',
            border:'1px solid var(--color-border)',
            boxShadow:'0 4px 20px rgba(0,0,0,0.06)'
          }}>
            <p style={{color:'var(--color-text-sub)'}}>{t.loading}</p>
          </div>
        ) : filtered.length === 0 ? (
          <div className="rounded-2xl p-12 text-center" style={{
            background:'var(--color-card)',
            border:'1px solid var(--color-border)',
            boxShadow:'0 4px 20px rgba(0,0,0,0.06)'
          }}>
            <p style={{color:'var(--color-text-sub)'}}>{t.prod_no_products}</p>
          </div>
        ) : (
          <>
            {/* Mobile: Card view - Floating Style */}
            <div className="md:hidden space-y-3">
              {filtered.map(p => {
                const isLow = Number(p.stock_qty) <= Number(p.reorder_level)
                return (
                  <div key={p.id} data-vocab-row="product" className="material-control rounded-xl p-4 transition-all active:scale-[0.99]"
                    style={{
                      backgroundColor:'var(--color-card)', 
                      border:'1px solid var(--color-border)',
                      borderLeft: `4px solid ${isLow ? '#ef4444' : '#22c55e'}`,
                      boxShadow:'0 4px 20px rgba(0,0,0,0.06), 0 1px 4px rgba(0,0,0,0.04)'
                    }}>
                    <div className="flex items-start justify-between mb-3">
                      <div className="flex-1 min-w-0 pr-2">
                        <p className="font-bold text-sm" style={{color:'var(--color-text)'}}>{p.name}</p>
                        <p className="text-xs mt-0.5" style={{color:'var(--color-text-sub)'}}>{p.sku} · {getCatName(p.category_id)} · {p.unit}</p>
                      </div>
                      <div className="flex gap-1.5 flex-shrink-0">
                        <button onClick={() => openEdit(p)}
                          className="material-control min-h-[44px] px-3 py-1.5 rounded-xl text-xs font-medium text-white transition-colors hover:opacity-90"
                          style={{backgroundColor:'#f59e0b'}}>{t.btn_edit}</button>
                        <button onClick={() => handleDelete(p.id)}
                          className="px-3 py-1.5 rounded-xl text-xs font-medium text-white transition-colors hover:opacity-90"
                          style={{backgroundColor:'#ef4444'}}>{t.btn_delete}</button>
                      </div>
                    </div>
                    <div className="grid grid-cols-3 gap-2">
                      <div className="rounded-xl p-2.5 text-center" style={{backgroundColor:'var(--color-bg)'}}>
                        <p className="text-xs mb-0.5" style={{color:'var(--color-text-sub)'}}>ရောင်းစျေး</p>
                        <p className="text-sm font-bold" style={{color:'var(--color-primary)'}}>K {Number(p.selling_price).toLocaleString()}</p>
                      </div>
                      <div className="rounded-xl p-2.5 text-center" style={{backgroundColor:'var(--color-bg)'}}>
                        <p className="text-xs mb-0.5" style={{color:'var(--color-text-sub)'}}>ဝယ်စျေး</p>
                        <p className="text-sm font-bold" style={{color:'var(--color-text)'}}>K {Number(p.base_cost).toLocaleString()}</p>
                      </div>
                      <div className="rounded-xl p-2.5 text-center" style={{backgroundColor:'var(--color-bg)'}}>
                        <p className="text-xs mb-0.5" style={{color:'var(--color-text-sub)'}}>Stock</p>
                        <p className="text-sm font-bold" style={{color: isLow ? '#ef4444' : 'var(--color-text)'}}>{Number(p.stock_qty).toLocaleString()}</p>
                      </div>
                    </div>
                  </div>
                )
              })}
            </div>

            {/* Desktop: Table view - Floating Style */}
            <div className="hidden md:block material-control rounded-xl overflow-hidden" style={{
              backgroundColor:'var(--color-card)', 
              border:'1px solid var(--color-border)',
              boxShadow:'0 4px 20px rgba(0,0,0,0.06), 0 1px 4px rgba(0,0,0,0.04)'
            }}>
              <div className="p-4 border-b" style={{background:'var(--color-bg)', borderColor:'var(--color-border)'}}>
                <h2 className="font-bold" style={{color:'var(--color-text)'}}>🛒 {(t as any).prod_list_title || 'Product List'}</h2>
              </div>
              <div className="overflow-x-auto">
                <table className="w-full text-sm">
                  <thead style={{backgroundColor:'var(--color-bg)', borderBottom:'1px solid var(--color-border)'}}>
                    <tr>
                      <th className="text-left p-3 font-semibold" style={{color:'var(--color-text-sub)'}}>{t.col_name}</th>
                      <th className="text-left p-3 font-semibold" style={{color:'var(--color-text-sub)'}}>{t.prod_col_category}</th>
                      <th className="text-right p-3 font-semibold" style={{color:'var(--color-text-sub)'}}>{t.prod_col_sell_price}</th>
                      <th className="text-right p-3 font-semibold" style={{color:'var(--color-text-sub)'}}>{t.prod_col_cost}</th>
                      <th className="text-right p-3 font-semibold" style={{color:'var(--color-text-sub)'}}>{t.prod_col_stock}</th>
                      <th className="text-center p-3 font-semibold" style={{color:'var(--color-text-sub)'}}>{t.col_action}</th>
                    </tr>
                  </thead>
                  <tbody>
                    {filtered.map(p => {
                      const isLow = Number(p.stock_qty) <= Number(p.reorder_level)
                      return (
                        <tr key={p.id} data-vocab-row="product" className="transition-colors cursor-pointer"
                          style={{borderBottom:'1px solid var(--color-border)'}}
                          onMouseEnter={e => e.currentTarget.style.background = 'var(--color-bg)'}
                          onMouseLeave={e => e.currentTarget.style.background = 'transparent'}>
                          <td className="p-3">
                            <p className="font-medium" style={{color:'var(--color-text)'}}>{p.name}</p>
                            <p className="text-xs mt-0.5" style={{color:'var(--color-text-sub)'}}>{p.sku} · {p.unit}</p>
                          </td>
                          <td className="p-3 text-xs" style={{color:'var(--color-text-sub)'}}>{getCatName(p.category_id)}</td>
                          <td className="p-3 text-right font-bold" style={{color:'var(--color-primary)'}}>K {Number(p.selling_price).toLocaleString()}</td>
                          <td className="p-3 text-right" style={{color:'var(--color-text-sub)'}}>K {Number(p.base_cost).toLocaleString()}</td>
                          <td className="p-3 text-right font-bold" style={{color: isLow ? '#ef4444' : 'var(--color-text)'}}>
                            {Number(p.stock_qty).toLocaleString()}
                            {isLow && <span className="ml-1 text-xs">⚠️</span>}
                          </td>
                          <td className="p-3 text-center">
                            <div className="flex gap-1.5 justify-center">
                              <button onClick={() => openEdit(p)} 
                                className="px-3 py-1.5 rounded-lg text-xs font-medium text-white transition-colors hover:opacity-90" 
                                style={{backgroundColor:'#f59e0b'}}>{t.btn_edit}</button>
                              <button onClick={() => handleDelete(p.id)} 
                                className="px-3 py-1.5 rounded-lg text-xs font-medium text-white transition-colors hover:opacity-90" 
                                style={{backgroundColor:'#ef4444'}}>{t.btn_delete}</button>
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
      </div>

      {/* Add/Edit Modal - Enhanced Style */}
      {modal.open && (
        <div className="fixed inset-0 bg-black/50 backdrop-blur-sm flex items-end md:items-center justify-center z-50 p-0 md:p-4">
          <div className="payment-task w-full md:max-w-md max-h-[92vh] overflow-y-auto rounded-t-2xl md:rounded-2xl p-5"
            style={{
              backgroundColor:'var(--color-card)', 
              color:'var(--color-text)',
              boxShadow: '0 25px 50px -12px rgba(0,0,0,0.25)'
            }}>
            <h2 className="text-lg font-bold mb-4">{modal.mode === 'add' ? t.prod_modal_add : t.prod_modal_edit}</h2>
            <div className="space-y-3">
              <div>
                <label className="block text-xs font-medium mb-1" style={{color:'var(--color-text-sub)'}}>{t.prod_field_name}</label>
                <input type="text" value={modal.data.name || ''} data-vocab-input="product" onChange={e => setModal(m => ({ ...m, data: { ...m.data, name: e.target.value } }))}
                  className="pos-search w-full min-h-[48px] p-3 rounded-xl text-sm outline-none transition-all focus:ring-2 focus:ring-blue-500"
                  style={{backgroundColor:'var(--color-bg)', border:'1px solid var(--color-border)', color:'var(--color-text)'}}
                  placeholder={t.prod_name_placeholder} />
              </div>
              <div>
                <label className="block text-xs font-medium mb-1" style={{color:'var(--color-text-sub)'}}>{t.prod_field_category}</label>
                <select value={modal.data.category_id || ''} onChange={e => setModal(m => ({ ...m, data: { ...m.data, category_id: e.target.value || null } }))}
                  className="pos-search w-full min-h-[48px] p-3 rounded-xl text-sm outline-none transition-all"
                  style={{backgroundColor:'var(--color-bg)', border:'1px solid var(--color-border)', color:'var(--color-text)'}}>
                  <option value="">{t.prod_no_category}</option>
                  {categories.map(c => <option key={c.id} value={c.id}>{c.name}</option>)}
                </select>
              </div>
              <div className="grid grid-cols-2 gap-3">
                <div>
                  <label className="block text-xs font-medium mb-1" style={{color:'var(--color-text-sub)'}}>{t.prod_field_sell_price}</label>
                  <input type="text" inputMode="numeric" value={modal.data.selling_price || ''} onChange={e => setModal(m => ({ ...m, data: { ...m.data, selling_price: Number(toEngNum(e.target.value)) } }))}
                    className="w-full p-2.5 rounded-xl text-sm outline-none transition-all focus:ring-2 focus:ring-blue-500"
                    style={{backgroundColor:'var(--color-bg)', border:'1px solid var(--color-border)', color:'var(--color-text)'}} placeholder="0" />
                </div>
                <div>
                  <label className="block text-xs font-medium mb-1" style={{color:'var(--color-text-sub)'}}>{t.prod_field_cost}</label>
                  <input type="text" inputMode="numeric" value={modal.data.base_cost || ''} onChange={e => setModal(m => ({ ...m, data: { ...m.data, base_cost: Number(toEngNum(e.target.value)) } }))}
                    className="w-full p-2.5 rounded-xl text-sm outline-none transition-all focus:ring-2 focus:ring-blue-500"
                    style={{backgroundColor:'var(--color-bg)', border:'1px solid var(--color-border)', color:'var(--color-text)'}} placeholder="0" />
                </div>
              </div>
              {modal.mode === 'add' && (
                <div>
                  <label className="block text-xs font-medium mb-1" style={{color:'var(--color-text-sub)'}}>{t.prod_field_initial_stock}</label>
                  <input type="text" inputMode="numeric" value={modal.data.stock_qty || ''} onChange={e => setModal(m => ({ ...m, data: { ...m.data, stock_qty: Number(toEngNum(e.target.value)) } }))}
                    className="w-full p-2.5 rounded-xl text-sm outline-none transition-all focus:ring-2 focus:ring-blue-500"
                    style={{backgroundColor:'var(--color-bg)', border:'1px solid var(--color-border)', color:'var(--color-text)'}} placeholder="0" />
                </div>
              )}
              <div className="grid grid-cols-2 gap-3">
                <div>
                  <label className="block text-xs font-medium mb-1" style={{color:'var(--color-text-sub)'}}>{t.prod_field_reorder}</label>
                  <input type="text" inputMode="numeric" value={modal.data.reorder_level || ''} onChange={e => setModal(m => ({ ...m, data: { ...m.data, reorder_level: Number(toEngNum(e.target.value)) } }))}
                    className="w-full p-2.5 rounded-xl text-sm outline-none transition-all focus:ring-2 focus:ring-blue-500"
                    style={{backgroundColor:'var(--color-bg)', border:'1px solid var(--color-border)', color:'var(--color-text)'}} placeholder="5" />
                </div>
                <div>
                  <label className="block text-xs font-medium mb-1" style={{color:'var(--color-text-sub)'}}>{t.prod_field_unit}</label>
                  <select value={modal.data.unit || 'ခု'} onChange={e => setModal(m => ({ ...m, data: { ...m.data, unit: e.target.value } }))}
                    className="w-full p-2.5 rounded-xl text-sm outline-none transition-all"
                    style={{backgroundColor:'var(--color-bg)', border:'1px solid var(--color-border)', color:'var(--color-text)'}}>
                    {uoms.map(u => <option key={u} value={u}>{u}</option>)}
                  </select>
                </div>
              </div>
            </div>
            {msg && <p className={'text-sm mt-3 ' + (msg.includes('✅') ? 'text-green-600' : 'text-red-500')}>{msg}</p>}
            <div className="flex gap-2 mt-4">
              <button onClick={closeModal} className="material-control flex-1 min-h-[52px] py-2.5 rounded-xl text-sm font-medium transition-colors"
                style={{border:'1px solid var(--color-border)', color:'var(--color-text)'}}>{t.btn_cancel}</button>
              <button onClick={handleSave} disabled={saving} className="material-control flex-1 min-h-[52px] py-2.5 rounded-xl text-sm font-medium text-white disabled:opacity-50 transition-colors hover:opacity-90"
                style={{backgroundColor:'var(--color-primary)'}}>
                {saving ? t.loading : '✅ ' + t.btn_save}
              </button>
            </div>
          </div>
        </div>
      )}

      {/* Category Modal - Enhanced Style */}
      {showCatModal && (
        <div className="fixed inset-0 bg-black/50 backdrop-blur-sm flex items-center justify-center z-50 p-4">
          <div className="payment-task rounded-t-2xl sm:rounded-2xl p-5 w-full max-w-sm"
            style={{
              backgroundColor:'var(--color-card)', 
              color:'var(--color-text)',
              boxShadow: '0 25px 50px -12px rgba(0,0,0,0.25)'
            }}>
            <h2 className="text-lg font-bold mb-4">{t.prod_cat_modal_title}</h2>
            <div className="flex gap-2 mb-4">
              <input type="text" value={newCatName} onChange={e => setNewCatName(e.target.value)}
                placeholder={t.prod_cat_placeholder}
                className="pos-search flex-1 min-h-[48px] p-3 rounded-xl text-sm outline-none transition-all focus:ring-2 focus:ring-purple-500"
                style={{backgroundColor:'var(--color-bg)', border:'1px solid var(--color-border)', color:'var(--color-text)'}} />
              <button onClick={handleAddCategory} disabled={categorySaving || !newCatName.trim()}
                className="material-control min-h-[48px] px-4 py-2.5 rounded-xl text-sm font-medium text-white transition-colors hover:opacity-90"
                style={{backgroundColor:'#9333ea'}}>{categorySaving ? t.loading : t.prod_cat_add_btn}</button>
            </div>
            <div className="space-y-2 max-h-48 overflow-y-auto">
              {categories.length === 0 ? (
                <p className="text-sm text-center py-4" style={{color:'var(--color-text-sub)'}}>{t.prod_cat_empty}</p>
              ) : categories.map(c => (
                <div key={c.id} className="flex items-center p-3 rounded-xl"
                  style={{backgroundColor:'var(--color-bg)'}}>
                  <span className="text-sm" style={{color:'var(--color-text)'}}>{c.name}</span>
                </div>
              ))}
            </div>
            <button onClick={() => setShowCatModal(false)}
              className="material-control mt-4 w-full min-h-[52px] py-2.5 rounded-xl text-sm font-medium transition-colors"
              style={{border:'1px solid var(--color-border)', color:'var(--color-text)'}}>{t.prod_cat_close}</button>
          </div>
        </div>
      )}
      <ConfirmModal open={confirmState.open} message={confirmState.msg}
        onConfirm={()=>{hideConfirm();confirmState.cb()}} onCancel={hideConfirm} />
    </AppLayout>
  )
}
