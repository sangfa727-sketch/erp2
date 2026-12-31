'use client'
import ERPModal from '@/components/ui/ERPModal'
import { getCompanyId } from '@/lib/getCompanyId'
import { useEffect, useRef, useState } from 'react'
import { createClient } from '@/lib/supabase'
import { getDb } from '@/lib/db'
import { toEnglishNumber } from '@/lib/utils'
import AppLayout from '@/components/layout/AppLayout'
import { usePagePermission, usePageRequestGuard } from '@/lib/use-page-permission'
import { useI18n } from '@/lib/i18n'
import { Store, Pencil } from 'lucide-react'
import Button from '@/components/ui/Button'
import ConfirmModal from '@/components/ui/ConfirmModal'

const EMPTY = { id: '', contact_name: '', phone: '', address: '', current_balance: 0, credit_limit: 0, internal_remarks: '' }

export default function SuppliersPage() {
  const pageAccess = usePagePermission('suppliers')
  const apAccess = usePagePermission('ap')
  const apAccessRef = useRef(apAccess)
  apAccessRef.current = apAccess
  const requestGuard = usePageRequestGuard()
  const pageAccessRef = useRef(pageAccess)
  pageAccessRef.current = pageAccess
  const { t } = useI18n()
  const supabase = createClient()
  const [contacts, setContacts] = useState<any[]>([])
  const [companyId, setCompanyId] = useState<string>('')
  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState('')
  const [search, setSearch] = useState('')
  const [totalCount, setTotalCount] = useState(0)
  const [totalBalance, setTotalBalance] = useState(0)
  const [totalWithDebt, setTotalWithDebt] = useState(0)
  const [page, setPage] = useState(1)
  const [hasMore, setHasMore] = useState(false)
  const createRequestKeyRef = useRef<string | null>(null)
  const [modal, setModal] = useState<any>(null)
  const [saving, setSaving] = useState(false)
  const saveRequestRef = useRef(0)
  const [msg, setMsg] = useState('')
  const [confirmState, setConfirmState] = useState<{open:boolean;msg:string;cb:()=>void}>({open:false,msg:'',cb:()=>{}})
  const showConfirm = (msg: string, cb: ()=>void) => setConfirmState({open:true,msg,cb})
  const hideConfirm = () => setConfirmState(s=>({...s,open:false}))

  const fetchAll = async (requestedPage = 1, append = false, searchTerm = search) => {
    if (!pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
    const requestId = requestGuard.begin()
    setLoading(true)
    setLoadError('')
    try {
      const cid = await getCompanyId()
      if (!requestGuard.isCurrent(requestId) || !pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
      if (!cid) {
        setCompanyId('')
        setContacts([])
        setTotalCount(0)
        setTotalBalance(0)
        setTotalWithDebt(0)
        setHasMore(false)
        setLoadError('Company အချက်အလက် မရရှိပါ။ ပြန်လည် Login ဝင်ပြီး စစ်ဆေးပါ။')
        return
      }
      setCompanyId(cid)
      const { data, error } = await supabase.rpc('rpc_contacts_page_v1', {
        p_company_id: cid, p_contact_type: 'Supplier', p_search: searchTerm,
        p_blacklist_only: false, p_page: requestedPage, p_page_size: 50,
      })
      if (error) throw error
      const activeCompanyId = await getCompanyId()
      if (!requestGuard.isCurrent(requestId) || !pageAccessRef.current.ready || !pageAccessRef.current.allowed || activeCompanyId !== cid) return
      const rows = Array.isArray(data?.contacts) ? data.contacts : []
      setContacts(previous => append ? [...previous.filter(row => !rows.some((item:any) => item.id === row.id)), ...rows] : rows)
      setTotalCount(Number(data?.total_count || 0))
      setTotalBalance(Number(data?.total_balance || 0))
      setTotalWithDebt(Number(data?.total_with_debt || 0))
      setPage(requestedPage)
      setHasMore(requestedPage * 50 < Number(data?.total_count || 0))
    } catch (error) {
      if (!requestGuard.isCurrent(requestId) || !pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
      console.error('[Suppliers] load failed:', error)
      setLoadError('Supplier အချက်အလက် ရယူ၍မရပါ။ ခဏအကြာ ပြန်ကြိုးစားပါ။')
    } finally {
      if (requestGuard.isCurrent(requestId)) setLoading(false)
    }
  }
  useEffect(() => {
    if (!pageAccess.ready || !pageAccess.allowed) {
      requestGuard.invalidate()
      saveRequestRef.current += 1
      setSaving(false)
      setContacts([]); setTotalCount(0); setTotalBalance(0); setTotalWithDebt(0)
      setHasMore(false); setCompanyId(''); setModal(null); setConfirmState(state => ({...state, open:false})); setMsg(''); setLoading(false)
      return
    }
    const timer = setTimeout(() => { void fetchAll(1, false, search) }, 250)
    return () => { clearTimeout(timer); requestGuard.invalidate() }
  }, [search, pageAccess.ready, pageAccess.allowed])

  const handleSave = async () => {
    if (!pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
    if (!String(modal?.contact_name || '').trim()) { setMsg('နာမည် ထည့်ပါ'); return }
    const saveRequestId = ++saveRequestRef.current
    setSaving(true)
    setMsg('')
    try {
      const cid = await getCompanyId()
      if (saveRequestId !== saveRequestRef.current || !pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
      if (!cid) throw new Error('Missing company context')
      const payload = {
        contact_name: String(modal.contact_name).trim(), contact_type: 'Supplier',
        phone: modal.phone || null, address: modal.address || null,
        ...(apAccessRef.current.canActNow() ? { credit_limit: Number(modal.credit_limit || 0) } : {}),
        internal_remarks: modal.internal_remarks || null,
      }
      if (modal.id) {
        if (saveRequestId !== saveRequestRef.current || !pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
        const { data, error } = await supabase.rpc('rpc_update_supplier_v1', {
          p_contact_id: modal.id, p_contact_name: payload.contact_name,
          p_phone: payload.phone, p_address: payload.address,
          p_internal_remarks: payload.internal_remarks,
          p_credit_limit: apAccessRef.current.canActNow() ? Number(modal.credit_limit || 0) : null,
        })
        if (error) throw error
        if (!data?.success) throw new Error('Supplier profile update did not complete')
      } else {
        if (saveRequestId !== saveRequestRef.current || !pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
        const requestKey = createRequestKeyRef.current || crypto.randomUUID()
        createRequestKeyRef.current = requestKey
        const { data, error } = await supabase.rpc('rpc_create_contact_v1', {
          p_idempotency_key: requestKey,
          p_contact_name: payload.contact_name,
          p_contact_type: 'Supplier',
          p_phone: payload.phone,
          p_address: payload.address,
          p_credit_limit: Number(payload.credit_limit || 0),
          p_credit_days: 0,
          p_internal_remarks: payload.internal_remarks,
        })
        if (error) throw error
        if (!data?.success || !data?.contact?.id) throw new Error('Contact creation did not return a saved record')
        createRequestKeyRef.current = null
      }
      if (saveRequestId !== saveRequestRef.current || !pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
      setModal(null)
      setMsg('')
      void fetchAll()
    } catch (error) {
      if (saveRequestId !== saveRequestRef.current || !pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
      console.error('[Suppliers] save failed:', error)
      setMsg('Supplier အချက်အလက် သိမ်းဆည်း၍မရပါ။ ပြန်လည်ကြိုးစားပါ။')
    } finally {
      if (saveRequestId === saveRequestRef.current) setSaving(false)
    }
  }

  const handleDelete = (id: string) => {
    if (!pageAccessRef.current.ready || !pageAccessRef.current.allowed || !apAccessRef.current.canActNow()) return
    showConfirm('Supplier ဖျက်မှာ သေချာလား?', async () => {
      if (!pageAccessRef.current.ready || !pageAccessRef.current.allowed || !apAccessRef.current.canActNow()) return
      try {
        if (!companyId) throw new Error('Missing company context')
        if (!apAccessRef.current.canActNow()) return
        const { data, error } = await supabase.rpc('rpc_delete_supplier_v1', { p_contact_id: id })
        if (error) throw error
        if (!pageAccessRef.current.ready || !pageAccessRef.current.allowed || !apAccessRef.current.canActNow()) return
        if (!data?.success) throw new Error('Supplier record was not found or was already deleted')
        setContacts(previous => previous.filter(contact => contact.id !== id))
        await fetchAll()
      } catch (error) {
        console.error('[Suppliers] delete failed:', error)
        setLoadError('Supplier ကို ဖျက်၍မရပါ။ ပြန်ကြိုးစားပါ။')
      }
    })
  }

  const filtered = contacts

  if (!pageAccess.ready) return <AppLayout><div role="status" className="p-6 text-sm text-ink-muted">လုပ်ပိုင်ခွင့် စစ်ဆေးနေပါသည်…</div></AppLayout>
  if (!pageAccess.allowed) return <AppLayout><div role="alert" className="p-6 text-sm text-danger">ဤစာမျက်နှာကို ကြည့်ရှုရန် သက်ဆိုင်ရာ Permission မရှိပါ။</div></AppLayout>

  return (
    <AppLayout>
      <div className="px-3 py-4 md:p-6 max-w-5xl mx-auto">
        <div className="flex items-center justify-between gap-3 mb-4">
          <h1 className="text-xl md:text-2xl font-bold text-ink"><Store className="inline w-6 h-6 mr-1.5 align-[-3px]" />{t.page_suppliers}</h1>
          <Button variant="primary" size="md" onClick={() => { createRequestKeyRef.current = crypto.randomUUID(); setMsg(''); setModal({...EMPTY}) }}>
            {t.btn_add}
          </Button>
        </div>

        {loadError && <div role="alert" className="mb-4 rounded-xl border border-danger-border bg-danger-bg px-4 py-3 text-sm text-danger">{loadError}</div>}

        <div className="rounded-xl border p-3 md:p-4 mb-4 bg-surface-1 border-line">
          <div className="flex items-center justify-between gap-4">
            <div className="min-w-0">
              <div className="text-xs font-medium mb-1 text-ink-secondary">{(t as any).supp_total_title || 'Total Suppliers'}</div>
              <div className="text-2xl font-semibold tabular-nums text-ink">{totalCount}</div>
            </div>
            {apAccess.allowed && <div className="text-right min-w-0">
              <div className="text-xs text-ink-secondary">{totalWithDebt > 0 ? ((t as any).supp_debt_count || 'Payable') : ((t as any).supp_no_debt || 'No payables')}</div>
              <div className={`text-sm font-semibold tabular-nums ${totalWithDebt > 0 ? 'text-warning' : 'text-ink'}`}>{totalWithDebt > 0 ? `${totalWithDebt} · K ${totalBalance.toLocaleString()}` : '—'}</div>
            </div>}
          </div>
        </div>

        {/* Search */}
        <div className="mb-4">
          <input type="text" placeholder={(t as any).search_placeholder || t.search_placeholder} value={search}
            onChange={e => setSearch(e.target.value)} 
            className="pos-search min-h-[48px] w-full p-2.5 rounded-xl text-sm transition-all bg-surface-1 border border-line text-ink"
            />
        </div>

        {/* Mobile Card View - Floating Style */}
        <div className="md:hidden space-y-3">
          {loading && contacts.length === 0 ? (
            <div className="rounded-2xl p-8 text-center bg-surface-1 border border-line shadow-md">
              <p className="text-ink-secondary">{t.loading}</p>
            </div>
          ) : filtered.length === 0 ? (
            <div className="rounded-2xl p-8 text-center bg-surface-1 border border-line shadow-md">
              <p className="text-ink-secondary">{t.no_data}</p>
            </div>
          ) : filtered.map(c => (
            <div key={c.id} 
              className={`erp-mobile-record-card rounded-xl p-4 transition-all bg-surface-1 border border-line border-l-4 shadow-md ${apAccess.allowed && Number(c.current_balance) > 0 ? 'border-l-warning' : 'border-l-success'}`}>
              <div className="flex justify-between items-start mb-3">
                <div>
                  <p className="font-bold text-ink">{c.contact_name}</p>
                  <p className="text-xs mt-0.5 text-ink-secondary">{c.phone || '-'}</p>
                  {c.address && <p className="text-xs mt-0.5 text-ink-secondary">{c.address}</p>}
                </div>
                {apAccess.allowed && <div className="text-right">
                  <span className={`font-bold text-sm ${Number(c.current_balance) > 0 ? 'text-danger' : ''}`}
                    style={Number(c.current_balance) <= 0 ? {color:'var(--color-text-secondary)'} : {}}>
                    K {Number(c.current_balance).toLocaleString()}
                  </span>
                </div>}
              </div>
              <div className="flex gap-2">
                <button onClick={() => setModal({...c})} 
                  className="material-control flex-1 min-h-[48px] bg-yellow-500 text-white rounded-xl text-xs font-medium hover:bg-yellow-600 transition-colors">
                  {t.btn_edit}
                </button>
                {apAccess.allowed && <button onClick={() => handleDelete(c.id)} 
                  className="material-control flex-1 min-h-[48px] bg-red-500 text-white rounded-xl text-xs font-medium hover:bg-red-600 transition-colors">
                  {t.btn_delete}
                </button>}
              </div>
            </div>
          ))}
        </div>

        {/* Desktop Table - Floating Style */}
        <div className="hidden md:block rounded-xl overflow-hidden bg-surface-1 border border-line shadow-md">
          <div className="p-4 border-b bg-canvas border-line">
            <h2 className="font-bold text-ink"><Store className="inline w-5 h-5 mr-1.5 align-[-2px]" />{(t as any).supp_list_title || 'Supplier List'}</h2>
          </div>
          <div className="overflow-x-auto">
            <table className="w-full text-sm min-w-[600px]">
              <thead className="bg-canvas border-b border-line">
                <tr>
                  <th className="text-left p-3 font-semibold text-ink-secondary">{t.col_name}</th>
                  <th className="text-left p-3 font-semibold text-ink-secondary">{t.col_phone}</th>
                  <th className="text-left p-3 font-semibold text-ink-secondary">{t.col_address}</th>
                  {apAccess.allowed && <th className="text-right p-3 font-semibold text-ink-secondary">{t.col_balance}</th>}
                  <th className="text-center p-3 font-semibold text-ink-secondary">{t.col_action}</th>
                </tr>
              </thead>
              <tbody>
                {loading && contacts.length === 0 ? (
                  <tr><td colSpan={apAccess.allowed ? 5 : 4} className="text-center p-8 text-ink-secondary">{t.loading}</td></tr>
                ) : filtered.length === 0 ? (
                  <tr><td colSpan={apAccess.allowed ? 5 : 4} className="text-center p-8 text-ink-secondary">{t.no_data}</td></tr>
                ) : filtered.map(c => (
                  <tr key={c.id} 
                    className="transition-colors border-b border-line">
                    <td className="p-3 font-medium text-ink">{c.contact_name}</td>
                    <td className="p-3 text-ink-secondary">{c.phone || '-'}</td>
                    <td className="p-3 text-xs text-ink-secondary">{c.address || '-'}</td>
                    {apAccess.allowed && <td className={`p-3 text-right font-bold ${Number(c.current_balance) > 0 ? 'text-danger' : ''}`}
                      style={Number(c.current_balance) <= 0 ? {color:'var(--color-text-secondary)'} : {}}>
                      K {Number(c.current_balance).toLocaleString()}
                    </td>}
                    <td className="p-3 text-center">
                      <div className="flex gap-1 justify-center">
                        <button onClick={() => setModal({...c})} 
                          className="px-3 py-1.5 bg-yellow-500 text-white rounded-lg text-xs font-medium hover:bg-yellow-600 transition-colors min-h-11 active:scale-95">
                          {t.btn_edit}
                        </button>
                        {apAccess.allowed && <button onClick={() => handleDelete(c.id)} 
                          className="px-3 py-1.5 bg-red-500 text-white rounded-lg text-xs font-medium hover:bg-red-600 transition-colors min-h-11 active:scale-95">
                          {t.btn_delete}
                        </button>}
                      </div>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </div>
        {hasMore && (
          <div className="flex justify-center mt-4">
            <button onClick={() => void fetchAll(page + 1, true)} disabled={loading}
              className="min-h-11 px-5 rounded-xl border border-line text-sm text-ink disabled:opacity-50">
              {loading ? t.loading : 'နောက်ထပ် 50 ခု ကြည့်ရန်'}
            </button>
          </div>
        )}
      </div>

      {/* Modal - Enhanced Style */}
      <ERPModal open={!!modal}>{modal && (
        <div className="fixed inset-0 bg-black/50 backdrop-blur-sm flex items-end md:items-center justify-center z-50 p-0 md:p-4">
          <div className="payment-task erp-mobile-form-sheet w-full md:max-w-md max-h-[92vh] overflow-y-auto rounded-t-2xl md:rounded-2xl p-5 bg-surface-1 shadow-2xl"
           >
            <h2 className="text-lg font-bold mb-4 text-ink">
              {modal.id ? <><Pencil className="inline w-4 h-4 mr-1" />{t.btn_edit}</> : '+ ' + t.page_suppliers}
            </h2>
            <div className="space-y-3">
              <div>
                <label className="block text-xs font-medium mb-1 text-ink-secondary">{t.col_name} *</label>
                <input type="text" value={modal.contact_name||''} onChange={e => setModal({...modal, contact_name: e.target.value})}
                  className="w-full p-2.5 rounded-xl text-sm transition-all focus:ring-2 focus:ring-blue-500 bg-canvas border border-line text-ink"
                  />
              </div>
              <div>
                <label className="block text-xs font-medium mb-1 text-ink-secondary">{t.col_phone}</label>
                <input type="text" value={modal.phone||''} onChange={e => setModal({...modal, phone: toEnglishNumber(e.target.value)})}
                  className="w-full p-2.5 rounded-xl text-sm transition-all focus:ring-2 focus:ring-blue-500 bg-canvas border border-line text-ink"
                  />
              </div>
              <div>
                <label className="block text-xs font-medium mb-1 text-ink-secondary">{t.col_address}</label>
                <textarea value={modal.address||''} onChange={e => setModal({...modal, address: e.target.value})}
                  className="w-full p-2.5 rounded-xl text-sm transition-all focus:ring-2 focus:ring-blue-500 bg-canvas border border-line text-ink"
                  rows={2} />
              </div>
              {apAccess.allowed && <div>
                <label className="block text-xs font-medium mb-1 text-ink-secondary">Credit Limit (K)</label>
                <input type="number" value={modal.credit_limit||''} onChange={e => setModal({...modal, credit_limit: Number(e.target.value)})}
                  className="w-full p-2.5 rounded-xl text-sm transition-all focus:ring-2 focus:ring-blue-500 bg-canvas border border-line text-ink"
                  placeholder="0" />
              </div>}
              <div>
                <label className="block text-xs font-medium mb-1 text-ink-secondary">{t.col_remarks}</label>
                <input type="text" value={modal.internal_remarks||''} onChange={e => setModal({...modal, internal_remarks: e.target.value})}
                  className="w-full p-2.5 rounded-xl text-sm transition-all focus:ring-2 focus:ring-blue-500 bg-canvas border border-line text-ink"
                  />
              </div>
            </div>
            {msg && <p className={'text-sm mt-3 ' + (msg.includes('✓') ? 'text-success' : 'text-danger')}>{msg}</p>}
            <div className="flex gap-2 mt-4">
              <button onClick={() => !saving && (setModal(null), setMsg(''))} disabled={saving} 
                className="material-control flex-1 min-h-[52px] rounded-xl text-sm font-medium transition-colors border border-line text-ink disabled:opacity-50"
               >
                {t.btn_cancel}
              </button>
              <Button variant="primary" size="lg" onClick={handleSave} disabled={saving} className="flex-1">
                {saving ? 'သိမ်းနေသည်...' : '✓ ' + t.btn_save}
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
