'use client'
import { usePagePermission, usePageRequestGuard } from '@/lib/use-page-permission'
import ERPModal from '@/components/ui/ERPModal'
import Button from '@/components/ui/Button'
import ERPDatePicker from '@/components/ui/ERPDatePicker'
import ERPSelect from '@/components/ui/ERPSelect'
import { getCompanyId } from '@/lib/getCompanyId'
import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase'
import { getDb } from '@/lib/db'
import { toEnglishNumber } from '@/lib/utils'
import AppLayout from '@/components/layout/AppLayout'
import { useI18n } from '@/lib/i18n'
import { Search, Banknote, Landmark } from 'lucide-react'
import { clearPendingRequest, discardUnsubmittedRequest, getPendingRequestKey, markPendingRequestAttempted } from '@/lib/idempotency'
import ConfirmModal from '@/components/ui/ConfirmModal'
import { MoneyFlowMethodPicker, MoneyFlowImpact } from '@/components/finance/MoneyFlowUX'

interface Expense {
  id: string; expense_date: string; category: string
  description: string; amount: number; paid_by: string
  ref_type: string; bank_account_id: string | null; ledger_entry_group_id: string | null; is_voided: boolean; created_at: string
}

const getLocalDateInput = () => {
  const now = new Date()
  return new Date(now.getTime() - now.getTimezoneOffset() * 60000).toISOString().slice(0, 10)
}
const getLocalMonthInput = () => getLocalDateInput().slice(0, 7)

const EMPTY = {
  id: '', expense_date: getLocalDateInput(),
  category: '', description: '', amount: '', paid_by: 'cash', bank_account_id: '', ref_type: 'general'
}

export default function ExpensesPage() {
  const pageAccess = usePagePermission('expenses')
  const requestGuard = usePageRequestGuard()
  const { t } = useI18n()

  const CATEGORIES = [
    t.exp_cat_transport, t.exp_cat_office, t.exp_cat_utilities,
    t.exp_cat_salary, t.exp_cat_rent, t.exp_cat_comm,
    t.exp_cat_maintenance, t.exp_cat_ads, t.exp_cat_other,
  ]

  const [expenses, setExpenses] = useState<Expense[]>([])
  const [bankAccounts, setBankAccounts] = useState<{id:string;account_name:string;current_balance:number}[]>([])
  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState('')
  const [modal, setModal] = useState<{ open: boolean; mode: 'add'|'edit'; data: any }>({ open: false, mode: 'add', data: EMPTY })
  const [saving, setSaving] = useState(false)
  const [requestKey, setRequestKey] = useState<string | null>(null)
  const [msg, setMsg] = useState('')
  const [filterMonth, setFilterMonth] = useState(getLocalMonthInput())
  const [filterCategory, setFilterCategory] = useState('')
  const [customCats, setCustomCats] = useState<string[]>([])
  const [newCat, setNewCat] = useState('')
  const [showNewCat, setShowNewCat] = useState(false)
  const allCategories = [...CATEGORIES, ...customCats]
  const supabase = createClient() // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS
  const [confirmState, setConfirmState] = useState<{open:boolean;msg:string;cb:()=>void}>({open:false,msg:'',cb:()=>{}})
  const showConfirm = (msg: string, cb: ()=>void) => setConfirmState({open:true,msg,cb})
  const hideConfirm = () => setConfirmState(s=>({...s,open:false}))

  const fetchAll = async () => {
    if (!pageAccess.ready || !pageAccess.allowed) { setLoading(false); return }
    const requestId = requestGuard.begin()
    setLoading(true)
    setLoadError('')
    try {
      const cid = await getCompanyId()
      if (!requestGuard.isCurrent(requestId) || !pageAccess.ready || !pageAccess.allowed) return
      if (!cid) {
        setExpenses([])
        setBankAccounts([])
        setLoadError('Company အချက်အလက် မရရှိပါ။ ပြန်လည် Login ဝင်ပြီး စစ်ဆေးပါ။')
        return
      }
      const start = filterMonth + '-01'
      const [year, month] = filterMonth.split('-').map(Number)
      const lastDay = new Date(year, month, 0).getDate()
      const end = `${filterMonth}-${String(lastDay).padStart(2, '0')}`
      const [{ data, error }, { data: banks, error: bankError }] = await Promise.all([
        supabase.from('expenses').select('*').eq('company_id', cid)
          .eq('is_voided', false).gte('expense_date', start).lte('expense_date', end)
          .order('expense_date', { ascending: false }),
        supabase.from('bank_accounts').select('id,account_name,current_balance').eq('company_id', cid).eq('is_active', true).eq('is_deleted', false).order('account_name')
      ])
      if (error) throw error
      if (bankError) throw bankError
      const confirmedCompanyId = await getCompanyId()
      if (!requestGuard.isCurrent(requestId) || !pageAccess.ready || !pageAccess.allowed || confirmedCompanyId !== cid) return
      setExpenses(data || [])
      setBankAccounts(banks || [])
    } catch (error) {
      if (!requestGuard.isCurrent(requestId)) return
      console.error('[Expenses] load failed:', error)
      setExpenses([])
      setBankAccounts([])
      setLoadError('အသုံးစရိတ် အချက်အလက် ရယူ၍မရပါ။ ခဏအကြာ ပြန်ကြိုးစားပါ။')
    } finally {
      if (requestGuard.isCurrent(requestId)) setLoading(false)
    }
  }

  useEffect(() => {
    if (!pageAccess.ready || !pageAccess.allowed) { requestGuard.invalidate(); setExpenses([]); setBankAccounts([]); setLoading(false); return }
    void fetchAll()
    return () => requestGuard.invalidate()
  }, [filterMonth, pageAccess.ready, pageAccess.allowed])

  const totalExpenses = expenses.reduce((s, e) => s + Number(e.amount), 0)

  const byCategory = allCategories.map(cat => ({
    cat,
    total: expenses.filter(e => e.category === cat).reduce((s, e) => s + Number(e.amount), 0)
  })).filter(x => x.total > 0).sort((a, b) => b.total - a.total)

  // filter logic
  const filtered = filterCategory
    ? expenses.filter(e => e.category === filterCategory)
    : expenses

  const handleCategoryClick = (cat: string) => {
    setFilterCategory(prev => prev === cat ? '' : cat)
  }

  const openAdd = () => {
    if (!pageAccess.canActNow()) return
    setRequestKey(null)
    setModal({ open: true, mode: 'add', data: { ...EMPTY, category: CATEGORIES[0] } })
  }
  const openEdit = (e: Expense) => {
    if (!pageAccess.canActNow()) return
    if (e.ledger_entry_group_id) { setMsg('Posted expense ကို edit မလုပ်နိုင်ပါ။ Reversal flow သုံးရပါမည်။'); return }
    setModal({ open: true, mode: 'edit', data: { ...e, amount: e.amount.toString() } })
  }
  const closeModal = () => {
    discardUnsubmittedRequest('erp2:expense:pending', requestKey)
    setModal({ open: false, mode: 'add', data: EMPTY }); setRequestKey(null); setMsg('')
  }

  const handleSave = async () => {
    if (!pageAccess.canActNow()) { setMsg('လုပ်ပိုင်ခွင့် မရှိတော့ပါ။ ပြန်လည်စစ်ဆေးပါ။'); return }
    const d = modal.data
    const amount = Number(d.amount)
    if (!d.amount || !Number.isFinite(amount) || amount <= 0) { setMsg(t.exp_err_amount); return }
    if (d.paid_by === 'bank' && !d.bank_account_id) { setMsg('Bank account ရွေးပါ'); return }
    setSaving(true)
    setMsg('')
    let savedRequestKey: string | null = null
    try {
      const companyId = await getCompanyId()
      if (!pageAccess.canActNow()) throw new Error('Expense permission changed before save')
      if (!companyId) throw new Error('Missing company context')
      if (modal.mode === 'add') {
        const requestPayload = {
          p_expense_date: d.expense_date,
          p_category: d.category,
          p_description: d.description || null,
          p_amount: amount,
          p_paid_by: d.paid_by,
          p_bank_account_id: d.paid_by === 'bank' ? d.bank_account_id : null,
          p_ref_type: d.ref_type,
          p_ref_id: null,
        }
        const idempotencyKey = await getPendingRequestKey('erp2:expense:pending', requestPayload)
        if (!pageAccess.canActNow()) {
          discardUnsubmittedRequest('erp2:expense:pending', idempotencyKey)
          throw new Error('Expense permission changed before posting')
        }
        savedRequestKey = idempotencyKey
        setRequestKey(idempotencyKey)
        markPendingRequestAttempted('erp2:expense:pending', idempotencyKey)
        const { error } = await supabase.rpc('rpc_record_expense_v2', {
          p_idempotency_key: idempotencyKey,
          ...requestPayload,
        })
        if (error) throw error
      } else {
        if (!pageAccess.canActNow()) throw new Error('Expense permission changed before edit')
        if (d.ledger_entry_group_id) throw new Error('Posted expense cannot be edited')
        const payload = {
          company_id: companyId, expense_date: d.expense_date, category: d.category,
          description: d.description || null, amount,
          paid_by: d.paid_by, bank_account_id: d.paid_by === 'bank' ? (d.bank_account_id || null) : null, ref_type: d.ref_type,
        }
        const { error } = await supabase.from('expenses').update(payload)
          .eq('id', d.id).eq('company_id', companyId)
        if (error) throw error
      }
      if (modal.mode === 'add' && savedRequestKey) clearPendingRequest('erp2:expense:pending', savedRequestKey)
      if (!pageAccess.canActNow()) return
      closeModal()
      setMsg('')
      void fetchAll()
    } catch (error) {
      console.error('[Expenses] save failed:', error)
      setMsg('အသုံးစရိတ် သိမ်းဆည်း၍မရပါ။ ထပ်မံမလုပ်ဆောင်မီ စာရင်းကို ပြန်စစ်ပါ။')
    } finally {
      setSaving(false)
    }
  }

  const handleDelete = (id: string) => {
    if (!pageAccess.canActNow()) return
    const row = expenses.find(e => e.id === id)
    if (row?.ledger_entry_group_id) {
      setMsg('Posted expense ကို delete မလုပ်နိုင်ပါ။ Reversal flow သုံးရပါမည်.')
      return
    }
    showConfirm(t.exp_delete_confirm, async () => {
      try {
        const companyId = await getCompanyId()
        if (!pageAccess.canActNow()) throw new Error('Expense permission changed before delete')
        if (!companyId) throw new Error('Missing company context')
        const { error } = await supabase.from('expenses').delete()
          .eq('id', id).eq('company_id', companyId)
        if (error) throw error
        if (pageAccess.canActNow()) await fetchAll()
      } catch (error) {
        console.error('[Expenses] delete failed:', error)
        setLoadError('အသုံးစရိတ်မှတ်တမ်းကို ဖျက်၍မရပါ။ ပြန်ကြိုးစားပါ။')
      }
    })
  }

  const d = modal.data
  const filteredTotal = filtered.reduce((s, e) => s + Number(e.amount), 0)


  if (!pageAccess.ready) return <AppLayout><div role="status" className="p-6 text-sm text-ink-muted">လုပ်ပိုင်ခွင့် စစ်ဆေးနေပါသည်…</div></AppLayout>
  if (!pageAccess.allowed) return <AppLayout><div role="alert" className="p-6 text-sm text-danger">ဤစာမျက်နှာကို ကြည့်ရှုရန် သက်ဆိုင်ရာ Permission မရှိပါ။</div></AppLayout>

  return (
    <AppLayout>
      <div className="px-3 py-4 md:p-6 max-w-5xl mx-auto">
        <header className="mb-4"><div className="flex items-center justify-between gap-2"><div className="min-w-0"><h1 className="text-xl md:text-2xl font-bold tracking-tight whitespace-nowrap text-ink">အသုံးစရိတ်</h1></div>
          <div className="flex items-center gap-2 flex-nowrap shrink-0">
            <ERPDatePicker mode="month" aria-label={t.exp_field_date} className="material-control w-[112px] sm:w-auto min-h-[44px] px-2 sm:px-3 rounded-xl text-xs sm:text-sm p-2 border" value={filterMonth} onChange={e => { setFilterMonth(e.target.value); setFilterCategory('') }} />
            <Button variant="primary" size="sm" onClick={openAdd} className="whitespace-nowrap">
              {t.exp_add_btn}
            </Button>
          </div>
        </div>
        </header>

        {loadError && <div role="alert" className="mb-4 rounded-xl border border-danger-border bg-danger-bg px-4 py-3 text-sm text-danger">{loadError}</div>}

        {/* Summary Cards */}
        <div className="erp-stagger grid grid-cols-2 lg:grid-cols-4 gap-3 mb-6">
          {/* Total card */}
          <button
            onClick={() => setFilterCategory('')}
            className={`col-span-2 border rounded-xl p-4 text-left transition-all active:scale-[0.98] ${filterCategory === '' ? 'bg-danger-bg border-red-400 ring-2 ring-red-400' : 'bg-danger-bg border-danger-border hover:brightness-95'}`}>
            <div className="text-sm text-danger mb-1">{t.exp_monthly_total}</div>
            <div className="text-2xl font-bold text-danger">K {totalExpenses.toLocaleString()}</div>
            {filterCategory === '' && <div className="text-xs text-danger mt-1">{t.exp_filter_all}</div>}
          </button>

          {/* By category card */}
          <div className="col-span-2 bg-surface-1 rounded-xl border p-4">
            <div className="text-sm text-ink-muted mb-2">{t.exp_by_category}</div>
            {byCategory.length === 0 ? (
              <div className="text-ink-muted text-sm">{t.exp_no_data}</div>
            ) : byCategory.map(x => (
              <button key={x.cat}
                onClick={() => handleCategoryClick(x.cat)}
                className={`w-full flex justify-between text-xs mb-1 px-2 py-1 min-h-11 rounded transition-all active:scale-[0.98] ${filterCategory === x.cat ? 'bg-info-bg text-info font-bold ring-1 ring-[var(--color-info)]' : 'hover:bg-surface-3 text-ink-muted'}`}>
                <span className="truncate">{x.cat}</span>
                <span className="font-bold ml-2">K {x.total.toLocaleString()}</span>
              </button>
            ))}
          </div>
        </div>

        {/* Active filter indicator */}
        {filterCategory && (
          <div className="mb-3 flex items-center gap-2">
            <span className="text-sm text-info font-medium bg-info-bg px-3 py-1 rounded-full border border-info-border">
              <Search className="inline w-3.5 h-3.5 mr-1" />{filterCategory}
            </span>
            <button onClick={() => setFilterCategory('')}
              className="min-h-11 px-2 inline-flex items-center text-xs text-ink-muted hover:text-danger underline">
              {t.exp_filter_all}
            </button>
          </div>
        )}

        {/* Mobile Card View */}
        <div className="md:hidden space-y-3">
          {loading ? <p className="text-center text-ink-muted py-8">{t.loading}</p>
          : filtered.length === 0 ? <p className="text-center text-ink-muted py-8">{t.exp_no_data}</p>
          : filtered.map(e => (
            <div key={e.id} className="rounded-xl p-4 border-l-4 border-red-400 bg-surface-1 border border-line shadow-sm">
              <div className="flex justify-between items-start mb-2">
                <div>
                  <span className="text-xs font-medium bg-surface-3 text-ink-secondary px-2 py-0.5 rounded-full">{e.category}</span>
                  <p className="text-xs text-ink-muted mt-1">{e.expense_date} · {e.paid_by === 'cash' ? t.exp_paid_cash : t.exp_paid_bank}</p>
                </div>
                <p className="font-bold text-danger">K {Number(e.amount).toLocaleString()}</p>
              </div>
              {e.description && <p className="text-xs text-ink-muted mb-2">{e.description}</p>}
              <div className="flex gap-2">
                <button onClick={() => openEdit(e)} className="flex-1 py-1.5 bg-yellow-500 text-white rounded-lg text-xs min-h-11">{t.btn_edit}</button>
                <button onClick={() => handleDelete(e.id)} className="flex-1 py-1.5 bg-red-500 text-white rounded-lg text-xs min-h-11">{t.btn_delete}</button>
              </div>
            </div>
          ))}
          {filtered.length > 0 && (
            <div className="rounded-xl p-3 text-sm font-semibold flex justify-between bg-surface-1 border border-line shadow-sm">
              <span>{t.exp_footer_total} ({filtered.length} {t.exp_items})</span>
              <span className="text-danger">K {filteredTotal.toLocaleString()}</span>
            </div>
          )}
        </div>

        {/* Desktop Table */}
        <div className="hidden md:block bg-surface-1 rounded-xl shadow-sm overflow-x-auto">
          <table className="w-full text-sm min-w-[600px]">
            <thead className="bg-surface-2 border-b">
              <tr>
                <th className="text-left p-3 font-semibold text-ink-muted">{t.col_date}</th>
                <th className="text-left p-3 font-semibold text-ink-muted">{t.exp_col_category}</th>
                <th className="text-left p-3 font-semibold text-ink-muted">{t.exp_col_description}</th>
                <th className="text-left p-3 font-semibold text-ink-muted">{t.exp_col_paid_by}</th>
                <th className="text-right p-3 font-semibold text-ink-muted">{t.col_amount}</th>
                <th className="text-center p-3 font-semibold text-ink-muted">{t.col_action}</th>
              </tr>
            </thead>
            <tbody>
              {loading ? (
                <tr><td colSpan={6} className="text-center p-8 text-ink-muted">{t.loading}</td></tr>
              ) : filtered.length === 0 ? (
                <tr><td colSpan={6} className="text-center p-8 text-ink-muted">{t.exp_no_data}</td></tr>
              ) : filtered.map(e => (
                <tr key={e.id} className="border-b hover:bg-surface-2">
                  <td className="p-3 text-xs text-ink-muted">{e.expense_date}</td>
                  <td className="p-3 text-xs">{e.category}</td>
                  <td className="p-3 text-ink-muted">{e.description || '-'}</td>
                  <td className="p-3 text-xs">{e.paid_by === 'cash' ? t.exp_paid_cash : t.exp_paid_bank}</td>
                  <td className="p-3 text-right font-bold text-danger">K {Number(e.amount).toLocaleString()}</td>
                  <td className="p-3 text-center">
                    <div className="flex gap-1 justify-center">
                      <button onClick={() => openEdit(e)} className="px-2 py-1 bg-yellow-500 text-white rounded text-xs min-h-11 active:scale-95 hover:brightness-110">{t.btn_edit}</button>
                      <button onClick={() => handleDelete(e.id)} className="px-2 py-1 bg-red-500 text-white rounded text-xs min-h-11 active:scale-95 hover:brightness-110">{t.btn_delete}</button>
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
            {filtered.length > 0 && (
              <tfoot className="bg-surface-2 border-t">
                <tr>
                  <td colSpan={4} className="p-3 font-semibold">{t.exp_footer_total} ({filtered.length} {t.exp_items})</td>
                  <td className="p-3 text-right font-bold text-danger">K {filteredTotal.toLocaleString()}</td>
                  <td></td>
                </tr>
              </tfoot>
            )}
          </table>
        </div>
      </div>

      <ERPModal open={!!modal.open}>{modal.open && (
        <div className="fixed inset-0 bg-black bg-opacity-50 flex items-end md:items-center justify-center z-50 p-0 md:p-4">
          <div className="payment-task erp-mobile-form-sheet rounded-t-2xl md:rounded-xl p-4 md:p-6 w-full md:max-w-md shadow-xl max-h-[90vh] overflow-y-auto">
            <h2 className="text-lg font-bold mb-4">{modal.mode === 'add' ? t.exp_modal_add : t.exp_modal_edit}</h2>
            <div className="space-y-3">
              <div className="grid grid-cols-1 gap-3">
                <div>
                  <label className="block text-xs font-medium text-ink-secondary mb-1">{t.exp_field_date}</label>
                  <ERPDatePicker value={d.expense_date} onChange={e => setModal(m => ({ ...m, data: { ...m.data, expense_date: e.target.value } }))}
                    className="pos-search min-h-[48px] w-full p-2 rounded-xl text-sm" />
                </div>
                <div>
                  <MoneyFlowMethodPicker
                    value={d.paid_by}
                    onChange={(value) => setModal(m => ({ ...m, data: { ...m.data, paid_by: value, bank_account_id: value === 'bank' ? m.data.bank_account_id : '' } }))}
                    options={[
                      { value: 'cash', icon: <Banknote className="w-4 h-4" />, label: t.exp_paid_cash },
                      { value: 'bank', icon: <Landmark className="w-4 h-4" />, label: t.exp_paid_bank },
                    ]}
                  />
                </div>
              </div>

              {d.paid_by === 'bank' && (
                <div>
                  <label className="block text-xs font-medium text-ink-secondary mb-1">{t.exp_bank_account}</label>
                  <ERPSelect value={d.bank_account_id || ''} onChange={e => setModal(m => ({ ...m, data: { ...m.data, bank_account_id: e.target.value } }))}
                    className="pos-search min-h-[48px] w-full p-2 rounded-xl text-sm">
                    <option value="">{t.exp_bank_select}</option>
                    {bankAccounts.map(b => <option key={b.id} value={b.id}>{b.account_name} · K {Number(b.current_balance || 0).toLocaleString()}</option>)}
                  </ERPSelect>
                </div>
              )}

              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">{t.exp_field_category}</label>
                <div className="flex gap-1">
                  <ERPSelect value={d.category} onChange={e => setModal(m => ({ ...m, data: { ...m.data, category: e.target.value } }))}
                    className="pos-search min-h-[48px] flex-1 p-2 rounded-xl text-sm">
                    {allCategories.map(c => <option key={c} value={c}>{c}</option>)}
                  </ERPSelect>
                  <button type="button" onClick={() => { setShowNewCat(!showNewCat); setNewCat('') }}
                    aria-label={t.exp_new_cat_add}
                    className="material-control min-h-[48px] px-3 bg-green-600 text-white rounded-xl text-xs font-semibold whitespace-nowrap">{t.exp_new_cat_add}</button>
                  {!CATEGORIES.includes(d.category) && customCats.includes(d.category) && (
                    <button type="button" onClick={() => {
                      setCustomCats(prev => prev.filter(c => c !== d.category))
                      setModal(m => ({ ...m, data: { ...m.data, category: CATEGORIES[0] } }))
                    }} className="px-3 py-2 bg-red-500 text-white rounded-lg text-lg font-bold hover:bg-red-600 min-h-11">−</button>
                  )}
                </div>
              </div>

              {showNewCat && (
                <div className="flex gap-2 flex-wrap">
                  <input type="text" value={newCat} onChange={e => setNewCat(e.target.value)}
                    placeholder={t.exp_new_cat_placeholder}
                    className="flex-1 p-2 border rounded-lg text-sm border-green-400" autoFocus />
                  <button type="button" onClick={() => {
                    if (newCat.trim() && !allCategories.includes(newCat.trim())) {
                      setCustomCats(prev => [...prev, newCat.trim()])
                      setModal(m => ({ ...m, data: { ...m.data, category: newCat.trim() } }))
                    }
                    setNewCat(''); setShowNewCat(false)
                  }} className="px-3 py-2 bg-green-500 text-white rounded-lg text-sm min-h-11">{t.exp_new_cat_add}</button>
                  <button type="button" onClick={() => { setNewCat(''); setShowNewCat(false) }}
                    className="px-3 py-2 bg-surface-3 text-ink rounded-lg text-sm min-h-11">{t.exp_new_cat_cancel}</button>
                </div>
              )}

              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">{t.exp_field_description}</label>
                <input type="text" value={d.description} onChange={e => setModal(m => ({ ...m, data: { ...m.data, description: e.target.value } }))}
                  className="w-full p-2 border rounded-lg text-sm" placeholder={t.exp_desc_placeholder} />
              </div>

              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">{t.exp_field_amount}</label>
                <input type="text" inputMode="numeric" value={d.amount}
                  onChange={e => { const v = toEnglishNumber(e.target.value); if(/^[0-9.]*$/.test(v)) setModal(m => ({ ...m, data: { ...m.data, amount: v } })) }}
                  className="w-full p-2 border rounded-lg text-sm" placeholder="0" />
              </div>

              <MoneyFlowImpact
                direction="out"
                amount={Number(d.amount || 0)}
                routeLabel={d.paid_by === 'bank' ? t.exp_route_bank : t.exp_route_cash}
                accountLabel={d.paid_by === 'bank' ? (bankAccounts.find(b => b.id === d.bank_account_id)?.account_name || t.exp_bank_account) : t.exp_paid_cash}
                summaryTitle={t.exp_money_out}
                summarySubtitle={t.exp_account_impact}
                methodLabel={t.exp_payment_method}
                accountCaption={t.exp_account_caption}
                ariaLabel={t.exp_payment_impact}
                helper={d.paid_by === 'bank'
                  ? (d.bank_account_id ? t.exp_bank_helper : t.exp_bank_select)
                  : t.exp_cash_helper}
              />
            </div>

            {msg && <p className={'text-sm mt-3 ' + (msg.includes('✓') ? 'text-success' : 'text-danger')}>{msg}</p>}
            <div className="flex gap-2 mt-4">
              <button onClick={closeModal} disabled={saving} className="material-control flex-1 min-h-[52px] rounded-xl text-sm disabled:opacity-50">{t.btn_cancel}</button>
              <Button variant="primary" size="lg" onClick={handleSave} disabled={saving} className="flex-1">
                {saving ? t.loading : t.btn_save}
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
