'use client'
import ERPModal from '@/components/ui/ERPModal'
import ERPSelect from '@/components/ui/ERPSelect'
import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase'
import { getCompanyId } from '@/lib/getCompanyId'
import { getDb } from '@/lib/db'
import AppLayout from '@/components/layout/AppLayout'
import { useI18n } from '@/lib/i18n'
import { Landmark, Settings, Pencil, Trash2 } from 'lucide-react'
import Button from '@/components/ui/Button'
import ConfirmModal from '@/components/ui/ConfirmModal'
import { toEnglishNumber } from '@/lib/utils'
import { MoneyFlowOverview } from '@/components/finance/MoneyFlowUX'

interface BankAccountType { id: string; name: string; icon: string; company_id?: string | null }
interface BankAccount {
  id: string; account_name: string; account_number: string
  opening_balance: number; current_balance: number; is_active: boolean
  account_type_id: string; account_type?: BankAccountType
}

const EMPTY = { id: '', account_name: '', account_number: '', opening_balance: '', account_type_id: '', is_active: true }
const EMPTY_TYPE = { id: '', name: '', icon: '🏦' }

const ICON_OPTIONS = ['🏦','💵','💳','📱','🌊','🏧','💰','🏪']

export default function BankAccountsPage() {
  const { t } = useI18n()
  const supabase = createClient() // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS
  const [accounts, setAccounts] = useState<BankAccount[]>([])
  const [types, setTypes] = useState<BankAccountType[]>([])
  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState('')
  const [modal, setModal] = useState<{ open: boolean; mode: 'add'|'edit'; data: any }>({ open: false, mode: 'add', data: EMPTY })
  const [saving, setSaving] = useState(false)
  const [msg, setMsg] = useState('')
  const [confirmState, setConfirmState] = useState<{open:boolean;msg:string;cb:()=>void}>({open:false,msg:'',cb:()=>{}})
  const showConfirm = (m: string, cb: ()=>void) => setConfirmState({open:true,msg:m,cb})
  const hideConfirm = () => setConfirmState(s=>({...s,open:false}))

  // Account Type modal
  const [typeModal, setTypeModal] = useState<{open:boolean;data:any}>({open:false,data:EMPTY_TYPE})
  const [typeSaving, setTypeSaving] = useState(false)
  const [typeMsg, setTypeMsg] = useState('')
  const [showTypes, setShowTypes] = useState(false)

  const fetchAll = async () => {
    setLoading(true)
    setLoadError('')
    try {
      const companyId = await getCompanyId()
      if (!companyId) {
        setAccounts([])
        setTypes([])
        setLoadError('Company အချက်အလက် မရရှိပါ။ ပြန်လည် Login ဝင်ပြီး စစ်ဆေးပါ။')
        return
      }
      const [{ data: accs, error: accountError }, { data: tps, error: typeError }] = await Promise.all([
        supabase.from('bank_accounts').select('*, account_type:account_type_id(id,name,icon)')
          .eq('company_id', companyId).eq('is_deleted', false).order('account_name'),
        supabase.from('bank_account_types').select('*').eq('is_active', true)
          .or(`company_id.is.null,company_id.eq.${companyId}`).order('name'),
      ])
      if (accountError) throw accountError
      if (typeError) throw typeError
      setAccounts((accs as any) || [])
      setTypes(tps || [])
    } catch (error) {
      console.error('[Bank Accounts] load failed:', error)
      setAccounts([])
      setTypes([])
      setLoadError('ဘဏ်စာရင်းအချက်အလက် ရယူ၍မရပါ။ ခဏအကြာ ပြန်ကြိုးစားပါ။')
    } finally {
      setLoading(false)
    }
  }

  useEffect(() => { fetchAll() }, [])

  const totalBalance = accounts.reduce((s, a) => s + Number(a.current_balance || 0), 0)

  const openAdd = () => setModal({ open: true, mode: 'add', data: { ...EMPTY, account_type_id: types[0]?.id || '' } })
  const openEdit = (a: BankAccount) => setModal({ open: true, mode: 'edit', data: { ...a, opening_balance: String(a.opening_balance) } })
  const closeModal = () => { setModal({ open: false, mode: 'add', data: EMPTY }); setMsg('') }

  const handleSave = async () => {
    const d = modal.data
    if (!String(d.account_name || '').trim()) { setMsg((t as any).bank_err_name); return }
    if (!d.account_type_id) { setMsg((t as any).bank_err_type); return }
    setSaving(true)
    setMsg('')
    try {
      const companyId = await getCompanyId()
      if (!companyId) throw new Error('Missing company context')
      const result = modal.mode === 'add'
        ? await supabase.from('bank_accounts').insert({
            company_id: companyId, account_name: String(d.account_name).trim(),
            account_number: d.account_number || null,
            opening_balance: parseFloat(toEnglishNumber(d.opening_balance)) || 0,
            current_balance: parseFloat(toEnglishNumber(d.opening_balance)) || 0,
            account_type_id: d.account_type_id, is_active: d.is_active,
          })
        : await supabase.from('bank_accounts').update({
            account_name: String(d.account_name).trim(), account_number: d.account_number || null,
            account_type_id: d.account_type_id, is_active: d.is_active,
          }).eq('id', d.id).eq('company_id', companyId)
      if (result.error) throw result.error
      await fetchAll()
      closeModal()
    } catch (error) {
      console.error('[Bank Accounts] save failed:', error)
      setMsg('ဘဏ်စာရင်း သိမ်းဆည်း၍မရပါ။ အချက်အလက်များကို စစ်ဆေးပြီး ပြန်ကြိုးစားပါ။')
    } finally {
      setSaving(false)
    }
  }

  const handleDelete = (id: string) => {
    showConfirm(t.confirm_delete, async () => {
      try {
        const companyId = await getCompanyId()
        if (!companyId) throw new Error('Missing company context')
        const { error } = await supabase.from('bank_accounts').update({ is_deleted: true })
          .eq('id', id).eq('company_id', companyId)
        if (error) throw error
        await fetchAll()
      } catch (error) {
        console.error('[Bank Accounts] delete failed:', error)
        setLoadError('ဘဏ်စာရင်းကို ဖျက်၍မရပါ။ ပြန်ကြိုးစားပါ။')
      }
    })
  }

  // Account Type CRUD
  const saveType = async () => {
    const d = typeModal.data
    if (!d.name.trim()) { setTypeMsg('✗ Name ဖြည့်ပါ'); return }
    setTypeSaving(true); setTypeMsg('')
    const companyId2 = await getCompanyId()
    if (!companyId2) {
      setTypeMsg('✗ Company ID မရပါ')
      setTypeSaving(false)
      return
    }

    try {
      // Global defaults are immutable. Editing one creates a company-owned copy.
      const result = d.id && d.company_id === companyId2
        ? await supabase.from('bank_account_types').update({ name: d.name, icon: d.icon })
            .eq('id', d.id).eq('company_id', companyId2)
        : await supabase.from('bank_account_types').insert({ company_id: companyId2, name: d.name, icon: d.icon, is_active: true })
      if (result.error) throw result.error
      await fetchAll()
      setTypeModal({ open: false, data: EMPTY_TYPE })
      setTypeMsg('')
    } catch (error) {
      console.error('[Bank Accounts] type save failed:', error)
      setTypeMsg('Account Type သိမ်းဆည်း၍မရပါ။ ပြန်ကြိုးစားပါ။')
    } finally {
      setTypeSaving(false)
    }
  }

  const deleteType = (id: string) => {
    const target = types.find(type => type.id === id)
    if (!target?.company_id) {
      setTypeMsg('မူလ Default Type ကို တိုက်ရိုက်မပြင်/မဖျက်နိုင်ပါ။ ကိုယ့် Company အတွက် Copy ပြုလုပ်ပါ။')
      return
    }
    showConfirm('ဒီ Account Type ကို ဖျက်မှာ သေချာပါသလား?', async () => {
      try {
        const companyId = await getCompanyId()
        if (!companyId) throw new Error('Missing company context')
        const { error } = await supabase.from('bank_account_types').update({ is_active: false })
          .eq('id', id).eq('company_id', companyId)
        if (error) throw error
        await fetchAll()
      } catch (error) {
        console.error('[Bank Accounts] type delete failed:', error)
        setTypeMsg('Account Type ကို ဖျက်၍မရပါ။ ပြန်ကြိုးစားပါ။')
      }
    })
  }

  const d = modal.data

  return (
    <AppLayout>
      <div className="p-6 max-w-5xl mx-auto">
        <div className="flex items-center justify-between mb-6">
          <div>
            <h1 className="text-2xl font-bold text-ink">{(t as any).bank_title}</h1>
          </div>
          <div className="flex gap-2">
            <button onClick={() => setShowTypes(!showTypes)}
              className="px-4 py-2 min-h-11 bg-surface-3 hover:bg-surface-2 text-ink-secondary rounded-xl text-sm font-medium active:scale-95">
              <Settings className="inline w-4 h-4 mr-1.5 align-[-2px]" />{(t as any).bank_types_btn}
            </button>
            <Button variant="primary" size="md" onClick={openAdd}>
              {(t as any).bank_add}
            </Button>
          </div>
        </div>

        {loadError && <div role="alert" className="mb-4 rounded-xl border border-danger-border bg-danger-bg px-4 py-3 text-sm text-danger">{loadError}</div>}

        {/* Money Flow Overview */}
        <div className="mb-6">
          <MoneyFlowOverview
            totalBalance={totalBalance}
            activeAccounts={accounts.filter(a => a.is_active).length}
          />
        </div>

        {/* Account Types Drawer */}
        {showTypes && (
        <ERPModal open={showTypes} onClose={() => setShowTypes(false)} ariaLabel={(t as any).bank_types_btn}>
          <div className="fixed inset-0 z-40 flex flex-col sm:flex-row">
            <div className="flex-1 bg-black/30" onClick={() => setShowTypes(false)}/>
            <div className="w-full sm:max-w-sm bg-surface-1 shadow-2xl flex flex-col sm:h-full max-h-[85vh] sm:max-h-full overflow-hidden rounded-t-2xl sm:rounded-none">
              {/* Drawer Header */}
              <div className="flex items-center justify-between px-5 py-4 border-b">
                <h2 className="font-bold text-ink text-base"><Settings className="inline w-4 h-4 mr-1.5 align-[-2px]" />{(t as any).bank_types_btn}</h2>
                <button onClick={() => setShowTypes(false)} className="min-h-11 min-w-11 rounded-xl flex items-center justify-center text-ink-muted hover:bg-surface-2 hover:text-ink active:scale-95 text-xl" aria-label="Close">✕</button>
              </div>

              {/* Type Form */}
              <div className="px-5 py-4 border-b bg-surface-2">
                <p className="text-xs font-semibold text-ink-muted uppercase tracking-wider mb-3">
                  {typeModal.data.id ? (t as any).bank_type_edit : (t as any).bank_type_add}
                </p>
                <div className="space-y-3">
                  <input
                    value={typeModal.data.name}
                    onChange={e => setTypeModal(m => ({ ...m, data: { ...m.data, name: e.target.value } }))}
                    className="w-full p-2 border rounded-xl text-sm"
                    placeholder={(t as any).bank_type_placeholder}/>
                  <div className="flex gap-1.5 flex-wrap">
                    {ICON_OPTIONS.map(icon => (
                      <button key={icon} onClick={() => setTypeModal(m => ({ ...m, data: { ...m.data, icon } }))}
                        className={`min-h-11 min-w-11 rounded-xl text-lg flex items-center justify-center border-2 transition-all
                          ${typeModal.data.icon === icon ? 'border-blue-500 bg-info-bg' : 'border-line hover:border-line'}`}>
                        {icon}
                      </button>
                    ))}
                  </div>
                  {typeMsg && <p className="text-xs text-danger">{typeMsg}</p>}
                  <div className="flex gap-2">
                    {typeModal.data.id && (
                      <button onClick={() => !typeSaving && setTypeModal({open:false, data:EMPTY_TYPE})} disabled={typeSaving}
                        className="flex-1 py-2 border rounded-xl text-sm text-ink-muted disabled:opacity-50">
                        {t.cancel}
                      </button>
                    )}
                    <Button variant="primary" size="md" onClick={saveType} disabled={typeSaving} className="flex-1">
                      {typeSaving ? t.loading : typeModal.data.id ? (t as any).bank_type_update : (t as any).bank_type_add}
                    </Button>
                  </div>
                </div>
              </div>

              {/* Types List */}
              <div className="flex-1 overflow-y-auto px-5 py-4">
                <p className="text-xs font-semibold text-ink-muted uppercase tracking-wider mb-3">
                  {(t as any).bank_type_existing} ({types.length})
                </p>
                <div className="space-y-2">
                  {types.length === 0 && (
                    <p className="text-center text-ink-muted text-sm py-8">{t.no_data}</p>
                  )}
                  {types.map(tp => (
                    <div key={tp.id}
                      className={`flex items-center justify-between p-3 border rounded-xl transition-all
                        ${typeModal.data.id === tp.id ? 'border-blue-400 bg-info-bg' : 'hover:bg-surface-2'}`}>
                      <div className="flex items-center gap-2">
                        <span className="text-xl">{tp.icon}</span>
                        <span className="text-sm font-medium text-ink">{tp.name}</span>
                      </div>
                      <div className="flex gap-1">
                        <button onClick={() => setTypeModal({ open: true, data: { ...tp } })}
                          className="px-2.5 py-1.5 bg-yellow-500 text-white rounded-lg text-xs font-medium min-h-11 min-w-11 active:scale-95 hover:brightness-110" aria-label="Edit"><Pencil className="w-4 h-4 mx-auto" /></button>
                        <button onClick={() => deleteType(tp.id)}
                          className="px-2.5 py-1.5 bg-red-500 text-white rounded-lg text-xs font-medium min-h-11 min-w-11 active:scale-95 hover:brightness-110" aria-label="Delete"><Trash2 className="w-4 h-4 mx-auto" /></button>
                      </div>
                    </div>
                  ))}
                </div>
              </div>
            </div>
          </div>
        </ERPModal>
        )}

        {/* Accounts List */}
        {loading ? (
          <div className="text-center py-20 text-ink-muted">{t.loading}</div>
        ) : (
          <div className="grid gap-4">
            {accounts.length === 0 && (
              <div className="text-center py-16 text-ink-muted bg-surface-1 rounded-2xl">{(t as any).bank_empty}</div>
            )}
            {accounts.map(a => (
              <div key={a.id} className={`bg-surface-1 rounded-2xl p-5 shadow-sm flex items-center justify-between ${!a.is_active ? 'opacity-50' : ''}`}>
                <div className="flex items-center gap-4">
                  <div className="w-12 h-12 rounded-xl bg-info-bg flex items-center justify-center text-2xl">
                    {(a.account_type as any)?.icon || <Landmark className="w-6 h-6" />}
                  </div>
                  <div>
                    <p className="font-bold text-ink truncate max-w-[220px]">{a.account_name}</p>
                    <p className="text-xs text-ink-muted">{(a.account_type as any)?.name}</p>
                    {a.account_number && <p className="text-xs text-ink-muted truncate max-w-[220px]">{a.account_number}</p>}
                    {!a.is_active && <span className="text-xs text-danger">{(t as any).bank_inactive}</span>}
                  </div>
                </div>
                <div className="flex items-center gap-4">
                  <div className="text-right">
                    <p className="text-xl font-bold text-ink">{Number(a.current_balance).toLocaleString()}</p>
                    <p className="text-xs text-ink-muted">Ks</p>
                  </div>
                  <div className="flex gap-2">
                    <button onClick={() => openEdit(a)} className="px-3 py-1.5 bg-yellow-500 text-white rounded-xl text-xs min-h-11 active:scale-95 hover:brightness-110">{(t as any).bank_edit}</button>
                    <button onClick={() => handleDelete(a.id)} className="px-3 py-1.5 bg-red-500 text-white rounded-xl text-xs min-h-11 active:scale-95 hover:brightness-110">{(t as any).bank_delete}</button>
                  </div>
                </div>
              </div>
            ))}
          </div>
        )}
      </div>

      {/* Bank Account Modal */}
      <ERPModal open={!!modal.open}>{modal.open && (
        <div className="fixed inset-0 bg-black/50 flex items-end sm:items-center justify-center z-50 sm:p-4">
          <div className="erp-mobile-form-sheet bg-surface-1 rounded-t-2xl sm:rounded-2xl p-6 w-full sm:max-w-md shadow-2xl max-h-[90vh] overflow-y-auto">
            <div className="flex items-center justify-between mb-5">
              <h2 className="text-lg font-bold">{modal.mode === 'add' ? t.bank_modal_add : t.bank_modal_edit}</h2>
              <button onClick={closeModal} className="min-h-11 min-w-11 rounded-xl flex items-center justify-center text-ink-muted hover:bg-surface-2 hover:text-ink active:scale-95 text-xl" aria-label="Close">✕</button>
            </div>
            <div className="space-y-3">
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">{(t as any).bank_type}</label>
                <ERPSelect value={d.account_type_id} onChange={e => setModal(m => ({ ...m, data: { ...m.data, account_type_id: e.target.value } }))}
                  className="w-full p-2 border rounded-xl text-sm">
                  <option value="">{t.ar_select}</option>
                  {types.map(tp => <option key={tp.id} value={tp.id}>{tp.icon} {tp.name}</option>)}
                </ERPSelect>
              </div>
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">{(t as any).bank_name} *</label>
                <input type="text" value={d.account_name} onChange={e => setModal(m => ({ ...m, data: { ...m.data, account_name: e.target.value } }))}
                  className="w-full p-2 border rounded-xl text-sm" placeholder={(t as any).bank_name_placeholder}/>
              </div>
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">{(t as any).bank_number}</label>
                <input type="text" value={d.account_number} onChange={e => setModal(m => ({ ...m, data: { ...m.data, account_number: e.target.value } }))}
                  className="w-full p-2 border rounded-xl text-sm" placeholder={(t as any).bank_number_placeholder}/>
              </div>
              {modal.mode === 'add' && (
                <div>
                  <label className="block text-xs font-medium text-ink-secondary mb-1">{(t as any).bank_opening}</label>
                  <input type="text" value={d.opening_balance} onChange={e => setModal(m => ({ ...m, data: { ...m.data, opening_balance: toEnglishNumber(e.target.value) } }))}
                    className="w-full p-2 border rounded-xl text-sm" placeholder="0"/>
                </div>
              )}
              <div className="flex items-center justify-between p-3 bg-surface-2 rounded-xl">
                <span className="text-sm text-ink-secondary">{(t as any).bank_active}</span>
                <button onClick={() => setModal(m => ({ ...m, data: { ...m.data, is_active: !m.data.is_active } }))}
                  role="switch" aria-checked={d.is_active} aria-label={(t as any).bank_active} className={`relative inline-flex h-6 w-11 items-center rounded-full transition-colors ${d.is_active ? 'bg-[var(--color-primary)]' : 'bg-[color:var(--color-border)]'}`}>
                  <span className={`inline-block h-4 w-4 transform rounded-full bg-surface-1 transition-transform ${d.is_active ? 'translate-x-6' : 'translate-x-1'}`}/>
                </button>
              </div>
            </div>
            {msg && <p className="mt-3 text-sm text-danger">{msg}</p>}
            <div className="flex gap-2 mt-5">
              <button onClick={() => !saving && closeModal()} disabled={saving} className="flex-1 py-2 border border-line rounded-xl text-sm disabled:opacity-50 min-h-11">{t.cancel}</button>
              <Button variant="primary" size="md" onClick={handleSave} disabled={saving} className="flex-1">
                {saving ? t.settings_saving : t.save}
              </Button>
            </div>
          </div>
        </div>
      )}</ERPModal>



      <ConfirmModal open={confirmState.open} message={confirmState.msg}
        onConfirm={() => { hideConfirm(); confirmState.cb() }} onCancel={hideConfirm}/>
    </AppLayout>
  )
}
