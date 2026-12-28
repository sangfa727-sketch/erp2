'use client'
import { usePagePermission } from '@/lib/use-page-permission'
import ERPModal from '@/components/ui/ERPModal'
import ERPDatePicker from '@/components/ui/ERPDatePicker'
import { useEffect, useRef, useState } from 'react'
import { getCompanyId } from '@/lib/getCompanyId'
import { createClient } from '@/lib/supabase'
import { getDb } from '@/lib/db'
import AppLayout from '@/components/layout/AppLayout'
import { useI18n } from '@/lib/i18n'
import { Phone, Calendar, StickyNote, Banknote } from 'lucide-react'
import Button from '@/components/ui/Button'
import ConfirmModal from '@/components/ui/ConfirmModal'
import { toEnglishNumber } from '@/lib/utils'
import { getAuthProfileContext } from '@/lib/auth-profile-context'
import { clearPendingRequest, discardUnsubmittedRequest, getPendingRequestKey, markPendingRequestAttempted } from '@/lib/idempotency'

const getLocalDateInput = () => {
  const now = new Date()
  return new Date(now.getTime() - now.getTimezoneOffset() * 60000).toISOString().slice(0, 10)
}

const EMPLOYEE_PAGE_SIZE = 50

const EMPTY = {
  id: '', full_name: '', position: '', phone: '',
  join_date: getLocalDateInput(),
  base_salary: '', salary_change_reason: 'Initial salary', notes: '', is_active: true
}

export default function EmployeesPage() {
  const pageAccess = usePagePermission('employees')
  const pageAccessRef = useRef(pageAccess)
  pageAccessRef.current = pageAccess
  const supabase = createClient() // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS
  const { t } = useI18n()
  const tAny = t as any
  const [employees, setEmployees] = useState<any[]>([])
  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState('')
  const [companyId, setCompanyId] = useState('')
  const [permissionsReady, setPermissionsReady] = useState(false)
  const [canManageSalary, setCanManageSalary] = useState(false)
  const [canPaySalary, setCanPaySalary] = useState(false)
  const [canUseSalaryBank, setCanUseSalaryBank] = useState(false)
  const [salaryBankAccounts, setSalaryBankAccounts] = useState<any[]>([])
  const [salaryBankAccountsLoading, setSalaryBankAccountsLoading] = useState(false)
  const [salaryRequestKey, setSalaryRequestKey] = useState<string | null>(null)
  const [salaryHistoryModal, setSalaryHistoryModal] = useState<any>(null)
  const salaryHistoryRequestRef = useRef(0)
  const [modal, setModal] = useState<any>(null)
  const [salaryModal, setSalaryModal] = useState<any>(null)
  const [saving, setSaving] = useState(false)
  const [msg, setMsg] = useState('')
  const [search, setSearch] = useState('')
  const [debouncedSearch, setDebouncedSearch] = useState('')
  const [totalCount, setTotalCount] = useState(0)
  const [activeCount, setActiveCount] = useState(0)
  const [page, setPage] = useState(0)
  const requestSequenceRef = useRef(0)
  const permissionRequestRef = useRef(0)
  const [confirmState, setConfirmState] = useState<{open:boolean;msg:string;cb:()=>void}>({open:false,msg:'',cb:()=>{}})
  const showConfirm = (m:string,cb:()=>void) => setConfirmState({open:true,msg:m,cb})
  const hideConfirm = () => setConfirmState(s=>({...s,open:false}))

  const fetchAll = async () => {
    if (!permissionsReady || !pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
    const requestSequence = ++requestSequenceRef.current
    setLoading(true)
    setLoadError('')
    try {
      const cid = await getCompanyId()
      if (!cid) {
        if (requestSequence !== requestSequenceRef.current) return
        setCompanyId('')
        setEmployees([])
        setTotalCount(0)
        setActiveCount(0)
        setLoadError('Company အချက်အလက် မရရှိပါ။ ပြန်လည် Login ဝင်ပြီး စစ်ဆေးပါ။')
        return
      }

      const safeSearch = debouncedSearch
        .replace(/[,().%_*\\"]/g, ' ')
        .replace(/\s+/g, ' ')
        .trim()
        .slice(0, 100)
      const start = page * EMPLOYEE_PAGE_SIZE
      let employeesQuery = supabase.from('employees')
        .select('id,full_name,position,phone,join_date,notes,is_active', { count: 'exact' })
        .eq('company_id', cid)
        .order('full_name', { ascending: true })
        .order('id', { ascending: true })
        .range(start, start + EMPLOYEE_PAGE_SIZE - 1)
      if (debouncedSearch.trim() && !safeSearch) {
        employeesQuery = employeesQuery.eq('id', '00000000-0000-0000-0000-000000000000')
      } else if (safeSearch) {
        employeesQuery = employeesQuery.or(`full_name.ilike.%${safeSearch}%,position.ilike.%${safeSearch}%`)
      }

      const [{ data, error, count }, { count: activeEmployeeCount, error: activeCountError }] = await Promise.all([
        employeesQuery,
        supabase.from('employees').select('id', { count: 'exact', head: true })
          .eq('company_id', cid).eq('is_active', true),
      ])
      if (requestSequence !== requestSequenceRef.current || !pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
      if (error) throw error
      if (activeCountError) throw activeCountError

      const salaryByEmployee = new Map<string, { base_salary: number; effective_from: string; change_reason: string }>()
      if (canManageSalary && (data || []).length > 0) {
        const { data: salaryRows, error: salaryError } = await supabase
          .from('employee_salary_profiles')
          .select('employee_id,base_salary,effective_from,change_reason')
          .eq('company_id', cid)
          .in('employee_id', (data || []).map((employee: any) => employee.id))
        if (salaryError) throw salaryError
        for (const salaryRow of salaryRows || []) {
          salaryByEmployee.set(salaryRow.employee_id, {
            base_salary: Number(salaryRow.base_salary || 0),
            effective_from: salaryRow.effective_from || '',
            change_reason: salaryRow.change_reason || '',
          })
        }
      }

      const confirmedCompanyId = await getCompanyId()
      if (requestSequence !== requestSequenceRef.current || !pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
      if (confirmedCompanyId !== cid) throw new Error('Active company changed during Employees refresh')

      setCompanyId(cid)
      setEmployees((data || []).map((employee: any) => {
        if (!canManageSalary) return employee
        const salary = salaryByEmployee.get(employee.id)
        return { ...employee, base_salary: salary?.base_salary ?? 0, salary_effective_from: salary?.effective_from || '', salary_change_reason: salary?.change_reason || '' }
      }))
      setTotalCount(count || 0)
      setActiveCount(activeEmployeeCount || 0)

      const lastPage = Math.max(0, Math.ceil((count || 0) / EMPLOYEE_PAGE_SIZE) - 1)
      if (page > lastPage) setPage(lastPage)
    } catch (error) {
      if (requestSequence !== requestSequenceRef.current || !pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
      console.error('[Employees] load failed:', error)
      setEmployees([])
      setTotalCount(0)
      setActiveCount(0)
      setLoadError('ဝန်ထမ်းစာရင်း ရယူ၍မရပါ။ ခဏအကြာ ပြန်ကြိုးစားပါ။')
    } finally {
      if (requestSequence === requestSequenceRef.current) setLoading(false)
    }
  }

  useEffect(() => {
    let active = true
    const refreshPermissions = async () => {
      const requestId = ++permissionRequestRef.current
      salaryHistoryRequestRef.current += 1
      setPermissionsReady(false)
      setCanManageSalary(false)
      setCanPaySalary(false)
      setCanUseSalaryBank(false)
      setSalaryBankAccounts([])
      setSalaryBankAccountsLoading(false)
      setEmployees(current => current.map(employee => {
        const safeEmployee = { ...employee }
        delete safeEmployee.base_salary
        delete safeEmployee.salary_effective_from
        delete safeEmployee.salary_change_reason
        return safeEmployee
      }))
      setSalaryHistoryModal(null)
      setSalaryModal(null)

      const context = await getAuthProfileContext(true)
      if (!active || requestId !== permissionRequestRef.current) return
      const permissions = context?.permissions || []
      const hasAll = context?.isOwner === true || permissions.includes('all')
      const salaryAccess = hasAll || (permissions.includes('employees') && permissions.includes('hr_salary'))
      setCanManageSalary(salaryAccess)
      setCanPaySalary(salaryAccess && (hasAll || permissions.includes('expenses')))
      setCanUseSalaryBank(salaryAccess && (hasAll || permissions.includes('bank_accounts')))
      setPermissionsReady(true)
    }

    const handlePermissionsUpdated = () => { void refreshPermissions() }
    void refreshPermissions()
    window.addEventListener('permissions-updated', handlePermissionsUpdated)
    return () => {
      active = false
      permissionRequestRef.current += 1
      window.removeEventListener('permissions-updated', handlePermissionsUpdated)
    }
  }, [])

  useEffect(() => {
    const timeout = setTimeout(() => {
      setPage(0)
      setDebouncedSearch(search.trim())
    }, 250)
    return () => clearTimeout(timeout)
  }, [search])

  useEffect(() => {
    if (!pageAccess.ready || !pageAccess.allowed) {
      requestSequenceRef.current += 1
      salaryHistoryRequestRef.current += 1
      setEmployees([])
      setTotalCount(0)
      setActiveCount(0)
      setCompanyId('')
      setSalaryBankAccounts([])
      setSalaryHistoryModal(null)
      setSalaryModal(null)
      setConfirmState(state => ({...state,open:false}))
      setLoadError('')
      setLoading(false)
      return
    }
    void fetchAll()
    return () => { requestSequenceRef.current += 1 }
  }, [page, debouncedSearch, permissionsReady, canManageSalary, pageAccess.ready, pageAccess.allowed])

  const handleSave = async () => {
    if (!String(modal?.full_name || '').trim()) { setMsg(tAny.emp_err_name); return }
    const salary = Number(modal.base_salary || 0)
    if (canManageSalary && (!Number.isFinite(salary) || salary < 0)) { setMsg('အခြေခံလစာကို မှန်ကန်စွာ ထည့်ပါ'); return }
    setSaving(true)
    setMsg('')
    try {
      const cid = await getCompanyId()
      if (!cid) throw new Error('Missing company context')
      const payload = {
        company_id: cid,
        full_name: String(modal.full_name).trim(),
        position: modal.position||null,
        phone: modal.phone||null,
        join_date: modal.join_date||null,
        notes: modal.notes||null,
        is_active: modal.is_active,
      }
      const updatePayload = {
        full_name: payload.full_name,
        position: payload.position,
        phone: payload.phone,
        join_date: payload.join_date,
        notes: payload.notes,
        is_active: payload.is_active,
      }
      const result = modal.id
        ? await supabase.from('employees').update(updatePayload).eq('id', modal.id).eq('company_id', cid).select('id').maybeSingle()
        : await supabase.from('employees').insert(payload).select('id').single()
      if (result.error) throw result.error
      if (modal.id && !result.data?.id) throw new Error('Employee record မတွေ့ပါ သို့မဟုတ် ပြင်ဆင်ခွင့်မရှိပါ')
      const savedEmployeeId = result.data?.id || modal.id
      if (!savedEmployeeId) throw new Error('Employee record ID မရရှိပါ')
      if (canManageSalary) {
        const { error: salaryError } = await supabase.from('employee_salary_profiles').upsert({
          company_id: cid,
          employee_id: savedEmployeeId,
          base_salary: salary,
          effective_from: modal.salary_effective_from || getLocalDateInput(),
          change_reason: String(modal.salary_change_reason || '').trim() || 'Salary update',
        }, { onConflict: 'employee_id' })
        if (salaryError) {
          setModal({ ...modal, id: savedEmployeeId })
          throw new Error('ဝန်ထမ်းအချက်အလက် သိမ်းပြီးပါပြီ။ လစာအချက်အလက် မသိမ်းနိုင်သေးပါ။ ပြန်သိမ်းပါ။')
        }
      }
      setModal(null)
      setMsg('')
      void fetchAll()
    } catch (error) {
      console.error('[Employees] save failed:', error)
      setMsg(error instanceof Error ? error.message : 'ဝန်ထမ်းအချက်အလက် သိမ်းဆည်း၍မရပါ။ ပြန်ကြိုးစားပါ။')
    } finally {
      setSaving(false)
    }
  }

  const handleDelete = (id:string) => {
    showConfirm(tAny.emp_delete_confirm, async()=>{
      try {
        const cid = await getCompanyId()
        if (!cid) throw new Error('Missing company context')
        const { error } = await supabase.from('employees').delete().eq('id', id).eq('company_id', cid)
        if (error) throw error
        await fetchAll()
      } catch (error) {
        console.error('[Employees] delete failed:', error)
        setLoadError('ဝန်ထမ်းမှတ်တမ်းကို ဖျက်၍မရပါ။ ပြန်ကြိုးစားပါ။')
      }
    })
  }

  const closeSalaryModal = () => {
    discardUnsubmittedRequest('erp2:employee-salary:pending', salaryRequestKey)
    setSalaryRequestKey(null)
    setSalaryModal(null)
    setMsg('')
  }

  const handlePaySalary = async () => {
    if (!canPaySalary || !salaryModal) return
    const amt = Number(salaryModal.amount||0)
    if (!Number.isFinite(amt) || amt <= 0) { setMsg(tAny.emp_err_amount); return }
    if (salaryModal.paid_by === 'bank' && !canUseSalaryBank) {
      setMsg('Bank Account အသုံးပြုခွင့် မရှိပါ။')
      return
    }
    if (salaryModal.paid_by === 'bank' && !salaryModal.bank_account_id) {
      setMsg('Bank Account ကို ရွေးချယ်ပါ။')
      return
    }
    setSaving(true)
    setMsg('')
    try {
      const cid = await getCompanyId()
      if (!cid) throw new Error('Missing company context')
      const desc = `${salaryModal.type==='salary'?tAny.emp_pay_salary:tAny.emp_pay_bonus} - ${salaryModal.emp_name}${salaryModal.note?' ('+salaryModal.note+')':''}`
      const requestPayload = {
        p_expense_date: salaryModal.date,
        p_category: salaryModal.type === 'salary' ? (tAny.exp_cat_salary || 'လစာ') : 'Bonus',
        p_description: desc,
        p_amount: amt,
        p_paid_by: salaryModal.paid_by || 'cash',
        p_bank_account_id: salaryModal.paid_by === 'bank' ? salaryModal.bank_account_id : null,
        p_ref_type: 'employee',
        p_ref_id: salaryModal.emp_id,
      }
      const idempotencyKey = await getPendingRequestKey('erp2:employee-salary:pending', requestPayload)
      setSalaryRequestKey(idempotencyKey)
      markPendingRequestAttempted('erp2:employee-salary:pending', idempotencyKey)
      const { error } = await supabase.rpc('rpc_record_expense_v2', {
        p_idempotency_key: idempotencyKey,
        ...requestPayload,
      })
      if (error) throw error
      clearPendingRequest('erp2:employee-salary:pending', idempotencyKey)
      setSalaryRequestKey(null)
      setSalaryModal(null)
      setMsg('')
      void fetchAll()
    } catch (error) {
      console.error('[Employees] salary expense failed:', error)
      setMsg(error instanceof Error ? error.message : 'လစာ/Bonus ငွေပေးချေမှု မအောင်မြင်ပါ။ စာရင်းကို ပြန်စစ်ပြီးမှ ထပ်ကြိုးစားပါ။')
    } finally {
      setSaving(false)
    }
  }

  const openSalaryHistory = async (employee: any) => {
    if (!canManageSalary || !pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
    const requestId = ++salaryHistoryRequestRef.current
    setSalaryHistoryModal({ employee_name: employee.full_name, rows: [], loading: true, error: '' })
    try {
      const cid = await getCompanyId()
      if (!cid) throw new Error('Missing company context')
      const { data, error } = await supabase.from('employee_salary_history')
        .select('id,base_salary,effective_from,change_reason,created_at')
        .eq('company_id', cid).eq('employee_id', employee.id)
        .order('created_at', { ascending: false }).limit(50)
      if (error) throw error
      if (requestId !== salaryHistoryRequestRef.current || !pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
      setSalaryHistoryModal({ employee_name: employee.full_name, rows: data || [], loading: false, error: '' })
    } catch (error) {
      if (requestId !== salaryHistoryRequestRef.current || !pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
      console.error('[Employees] salary history load failed:', error)
      setSalaryHistoryModal({ employee_name: employee.full_name, rows: [], loading: false, error: 'လစာပြောင်းလဲမှုမှတ်တမ်း ရယူ၍မရပါ။' })
    }
  }

  const closeSalaryHistory = () => {
    salaryHistoryRequestRef.current += 1
    setSalaryHistoryModal(null)
  }

  const filtered = employees
  const totalPages = Math.max(1, Math.ceil(totalCount / EMPLOYEE_PAGE_SIZE))

  if (!pageAccess.ready) return <AppLayout><div role="status" className="p-6 text-sm text-ink-muted">လုပ်ပိုင်ခွင့် စစ်ဆေးနေပါသည်…</div></AppLayout>
  if (!pageAccess.allowed) return <AppLayout><div role="alert" className="p-6 text-sm text-danger">ဤစာမျက်နှာကို ကြည့်ရှုရန် သက်ဆိုင်ရာ Permission မရှိပါ။</div></AppLayout>

  return (
    <AppLayout>
      <div className="p-4 md:p-6 max-w-5xl mx-auto">
        <div className="flex items-center justify-between mb-4">
          <div>
            <h1 className="text-xl md:text-2xl font-bold text-ink">{tAny.page_employees}</h1>
            <span className="inline-flex mt-1 rounded-full px-2 py-0.5 text-xs font-medium bg-canvas text-ink-secondary">{activeCount} ဦး</span>
          </div>
          <Button variant="primary" size="md" onClick={()=>setModal({...EMPTY})}>{tAny.emp_add_btn}</Button>
        </div>

        {loadError && <div role="alert" className="mb-4 flex items-center justify-between gap-3 rounded-xl border border-danger-border bg-danger-bg px-4 py-3 text-sm text-danger"><span>{loadError}</span><button type="button" onClick={fetchAll} disabled={loading} className="shrink-0 px-3 py-1.5 rounded-lg bg-danger text-white text-xs font-medium min-h-11 active:scale-95 hover:brightness-110 disabled:opacity-50">{tAny.retry || 'ပြန်ကြိုးစားပါ'}</button></div>}

        <div className="mb-4">
          <input type="text" aria-label={tAny.search_placeholder||'ရှာပါ...'} placeholder={tAny.search_placeholder||'ရှာပါ...'} value={search}
            onChange={e=>setSearch(e.target.value)} className="w-full p-2 border rounded-lg text-sm" />
        </div>

        {msg&&<p className={'mb-3 text-sm '+(msg.includes('✓')?'text-success':'text-danger')}>{msg}</p>}

        {/* Mobile Card View */}
        <div className="md:hidden space-y-3">
          {loading ? <p className="text-center text-ink-muted py-8">{t.loading}</p>
          : filtered.length===0 ? <p className="text-center text-ink-muted py-8">{tAny.emp_no_data}</p>
          : filtered.map(e=>(
            <div key={e.id} className={`erp-mobile-record-card bg-surface-1 rounded-xl shadow-sm p-4 border-l-4 ${e.is_active?'border-green-400':'border-line'}`}>
              <div className="flex justify-between items-start mb-2">
                <div>
                  <p className="font-bold text-ink">{e.full_name}</p>
                  <p className="text-xs text-ink-muted">{e.position||'-'}</p>
                  {e.phone&&<p className="text-xs text-ink-muted"><Phone className="inline w-3.5 h-3.5 mr-1" />{e.phone}</p>}
                </div>
                <div className="text-right">
                  {e.base_salary>0&&<p className="text-sm font-bold text-info">K {Number(e.base_salary).toLocaleString()}</p>}
                  {!e.is_active&&<span className="text-xs text-danger">{tAny.emp_inactive}</span>}
                </div>
              </div>
              {e.join_date&&<p className="text-xs text-ink-muted mb-2"><Calendar className="inline w-3.5 h-3.5 mr-1" />{e.join_date}</p>}
              {e.notes&&<p className="text-xs text-ink-muted mb-2"><StickyNote className="inline w-3.5 h-3.5 mr-1" />{e.notes}</p>}
              <div className="flex flex-wrap gap-2">
                {canManageSalary && <button onClick={()=>void openSalaryHistory(e)} className="flex-1 py-1.5 border border-line rounded-lg text-xs min-h-11">Salary History</button>}
                {canPaySalary && <button onClick={()=>setSalaryModal({emp_id:e.id,emp_name:e.full_name,amount:String(e.base_salary||''),type:'salary',date:getLocalDateInput(),paid_by:'cash',bank_account_id:'',note:''})}
                  className="flex-1 py-1.5 bg-green-500 text-white rounded-lg text-xs min-h-11 active:scale-95 hover:brightness-110">{tAny.emp_pay_btn}</button>}
                <button onClick={()=>setModal({...e,base_salary:String(e.base_salary||''),salary_effective_from:e.salary_effective_from||getLocalDateInput(),salary_change_reason:e.salary_change_reason||''})}
                  className="flex-1 py-1.5 bg-yellow-500 text-white rounded-lg text-xs min-h-11 active:scale-95 hover:brightness-110">{t.btn_edit}</button>
                <button onClick={()=>handleDelete(e.id)}
                  className="px-3 py-1.5 bg-red-500 text-white rounded-lg text-xs min-h-11 active:scale-95 hover:brightness-110">{t.btn_delete}</button>
              </div>
            </div>
          ))}
        </div>

        {/* Desktop Table */}
        <div className="hidden md:block bg-surface-1 rounded-xl shadow-sm overflow-x-auto">
          <table className="w-full text-sm min-w-[600px]">
            <thead className="bg-surface-2 border-b">
              <tr>
                <th className="text-left p-3 font-semibold text-ink-muted">{t.col_name}</th>
                <th className="text-left p-3 font-semibold text-ink-muted">{tAny.emp_position}</th>
                <th className="text-left p-3 font-semibold text-ink-muted">{tAny.emp_phone}</th>
                <th className="text-left p-3 font-semibold text-ink-muted">{tAny.emp_join_date}</th>
                <th className="text-right p-3 font-semibold text-ink-muted">{tAny.emp_salary}</th>
                <th className="text-center p-3 font-semibold text-ink-muted">{tAny.emp_status}</th>
                <th className="text-center p-3 font-semibold text-ink-muted">{t.col_action}</th>
              </tr>
            </thead>
            <tbody>
              {loading?(<tr><td colSpan={7} className="text-center p-8 text-ink-muted">{t.loading}</td></tr>)
              :filtered.length===0?(<tr><td colSpan={7} className="text-center p-8 text-ink-muted">{tAny.emp_no_data}</td></tr>)
              :filtered.map(e=>(
                <tr key={e.id} className={`border-b hover:bg-surface-2 ${!e.is_active?'opacity-50':''}`}>
                  <td className="p-3 font-medium">
                    {e.full_name}
                    {e.notes&&<p className="text-xs text-ink-muted truncate max-w-32">{e.notes}</p>}
                  </td>
                  <td className="p-3 text-ink-muted">{e.position||'-'}</td>
                  <td className="p-3 text-ink-muted">{e.phone||'-'}</td>
                  <td className="p-3 text-xs text-ink-muted">{e.join_date||'-'}</td>
                  <td className="p-3 text-right font-bold text-info">
                    {e.base_salary>0?'K '+Number(e.base_salary).toLocaleString():'-'}
                  </td>
                  <td className="p-3 text-center">
                    <span className={`text-xs px-2 py-1 rounded-full ${e.is_active?'bg-success-bg text-success':'bg-surface-3 text-ink-muted'}`}>
                      {e.is_active?tAny.emp_active:tAny.emp_inactive}
                    </span>
                  </td>
                  <td className="p-3 text-center">
                    <div className="flex gap-1 justify-center">
                      {canManageSalary && <button onClick={()=>void openSalaryHistory(e)} className="px-2 py-1 border border-line rounded text-xs min-h-11">History</button>}
                      {canPaySalary && <button onClick={()=>setSalaryModal({emp_id:e.id,emp_name:e.full_name,amount:String(e.base_salary||''),type:'salary',date:getLocalDateInput(),paid_by:'cash',bank_account_id:'',note:''})}
                        className="px-2 py-1 bg-green-500 text-white rounded text-xs min-h-11 min-w-11 active:scale-95 hover:brightness-110" aria-label={tAny.emp_pay_btn}><Banknote className="w-4 h-4 mx-auto" /></button>}
                      <button onClick={()=>setModal({...e,base_salary:String(e.base_salary||''),salary_effective_from:e.salary_effective_from||getLocalDateInput(),salary_change_reason:e.salary_change_reason||''})}
                        className="px-2 py-1 bg-yellow-500 text-white rounded text-xs min-h-11 active:scale-95 hover:brightness-110">{t.btn_edit}</button>
                      <button onClick={()=>handleDelete(e.id)}
                        className="px-2 py-1 bg-red-500 text-white rounded text-xs min-h-11 active:scale-95 hover:brightness-110">{t.btn_delete}</button>
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <div className="mt-4 flex flex-wrap items-center justify-between gap-3 rounded-xl border border-line bg-surface-1 px-3 py-3">
          <p className="text-xs text-ink-secondary">
            {totalCount.toLocaleString()} ဦးထဲမှ {(totalCount === 0 ? 0 : page * EMPLOYEE_PAGE_SIZE + 1).toLocaleString()}–{Math.min((page + 1) * EMPLOYEE_PAGE_SIZE, totalCount).toLocaleString()} ဦး
            {' · '}စာမျက်နှာ {page + 1} / {totalPages}
          </p>
          <div className="flex gap-2">
            <button type="button" onClick={() => setPage(current => Math.max(0, current - 1))}
              disabled={loading || page === 0}
              className="min-h-10 rounded-lg border border-line px-3 text-sm disabled:opacity-40">
              နောက်သို့
            </button>
            <button type="button" onClick={() => setPage(current => Math.min(totalPages - 1, current + 1))}
              disabled={loading || page >= totalPages - 1}
              className="min-h-10 rounded-lg border border-line px-3 text-sm disabled:opacity-40">
              ရှေ့သို့
            </button>
          </div>
        </div>
      </div>

      {/* Employee Modal */}
      <ERPModal open={!!modal} onClose={() => setModal(null)} ariaLabel={modal?.id ? tAny.emp_edit_title : tAny.emp_add_title}>{modal&&(
        <div className="fixed inset-0 bg-black bg-opacity-50 flex items-end md:items-center justify-center z-50">
          <div className="erp-mobile-form-sheet bg-surface-1 rounded-t-2xl md:rounded-xl p-5 w-full md:max-w-md shadow-xl max-h-[90vh] overflow-y-auto">
            <h2 className="text-lg font-bold mb-4">{modal.id?tAny.emp_edit_title:tAny.emp_add_title}</h2>
            <div className="space-y-3">
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">{t.col_name} *</label>
                <input type="text" value={modal.full_name||''} onChange={e=>setModal({...modal,full_name:e.target.value})}
                  className="w-full p-2.5 border rounded-lg text-sm" />
              </div>
              <div className="grid grid-cols-2 gap-3">
                <div>
                  <label className="block text-xs font-medium text-ink-secondary mb-1">{tAny.emp_position}</label>
                  <input type="text" value={modal.position||''} onChange={e=>setModal({...modal,position:e.target.value})}
                    className="w-full p-2.5 border rounded-lg text-sm" placeholder="e.g. Cashier" />
                </div>
                <div>
                  <label className="block text-xs font-medium text-ink-secondary mb-1">{tAny.emp_phone}</label>
                  <input type="text" value={modal.phone||''} onChange={e=>setModal({...modal,phone:toEnglishNumber(e.target.value)})}
                    className="w-full p-2.5 border rounded-lg text-sm" />
                </div>
              </div>
              <div className="grid grid-cols-2 gap-3">
                <div>
                  <label className="block text-xs font-medium text-ink-secondary mb-1">{tAny.emp_join_date}</label>
                  <ERPDatePicker value={modal.join_date||''} onChange={e=>setModal({...modal,join_date:e.target.value})}
                    className="w-full p-2.5 border rounded-lg text-sm" />
                </div>
                {canManageSalary && <div>
                  <label className="block text-xs font-medium text-ink-secondary mb-1">{tAny.emp_salary} (K)</label>
                  <input type="text" value={modal.base_salary||''} onChange={e=>{const v=toEnglishNumber(e.target.value);if(/^\d*$/.test(v))setModal({...modal,base_salary:v})}}
                    className="w-full p-2.5 border rounded-lg text-sm" placeholder="0" />
                </div>}
              </div>
              {canManageSalary && <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">လစာ စတင်သက်ရောက်မည့်ရက်</label>
                <ERPDatePicker value={modal.salary_effective_from||getLocalDateInput()} onChange={e=>setModal({...modal,salary_effective_from:e.target.value})}
                  className="w-full p-2.5 border rounded-lg text-sm" />
                <label className="block text-xs font-medium text-ink-secondary mb-1 mt-3">လစာပြောင်းလဲရသည့်အကြောင်းရင်း</label>
                <input type="text" maxLength={500} value={modal.salary_change_reason||''} onChange={e=>setModal({...modal,salary_change_reason:e.target.value})}
                  className="w-full p-2.5 border rounded-lg text-sm" placeholder="Initial salary / Annual review / Promotion" />
              </div>}
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">{tAny.emp_notes}</label>
                <textarea value={modal.notes||''} onChange={e=>setModal({...modal,notes:e.target.value})}
                  className="w-full p-2.5 border rounded-lg text-sm" rows={2} />
              </div>
              <label className="flex items-center gap-3 p-3 border rounded-lg cursor-pointer hover:bg-surface-2">
                <input type="checkbox" checked={modal.is_active} onChange={e=>setModal({...modal,is_active:e.target.checked})}
                  className="w-4 h-4" />
                <span className="text-sm">{tAny.emp_active_label}</span>
              </label>
            </div>
            {msg&&<p className={'text-sm mt-3 '+(msg.includes('✓')?'text-success':'text-danger')}>{msg}</p>}
            <div className="flex gap-2 mt-4">
              <button onClick={()=>!saving && (setModal(null),setMsg(''))} disabled={saving} className="flex-1 py-2.5 border rounded-lg text-sm disabled:opacity-50 min-h-11">{t.btn_cancel}</button>
              <Button variant="primary" size="md" onClick={handleSave} disabled={saving} className="flex-1">
                {saving?t.settings_saving:t.btn_save}
              </Button>
            </div>
          </div>
        </div>
      )}</ERPModal>

      {/* Salary Modal */}
      <ERPModal open={!!salaryModal} onClose={closeSalaryModal} ariaLabel={tAny.emp_pay_title}>{salaryModal&&(
        <div className="fixed inset-0 bg-black bg-opacity-50 flex items-end md:items-center justify-center z-50">
          <div className="bg-surface-1 rounded-t-2xl md:rounded-xl p-5 w-full md:max-w-md shadow-xl">
            <h2 className="text-lg font-bold mb-1"><Banknote className="inline w-5 h-5 mr-1.5 align-[-2px]" />{salaryModal.emp_name}</h2>
            <p className="text-xs text-ink-muted mb-4">{tAny.emp_pay_subtitle}</p>
            <div className="space-y-3">
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-2">{tAny.emp_pay_type}</label>
                <div className="flex gap-2">
                  {(['salary','bonus'] as const).map(v=>(
                    <button key={v} onClick={()=>setSalaryModal({...salaryModal,type:v})} aria-pressed={salaryModal.type===v}
                      className={`flex-1 py-2 min-h-11 rounded-lg text-xs font-medium border ${salaryModal.type===v?'bg-[var(--color-primary)] text-white border-[var(--color-primary)]':'bg-surface-1'}`}>
                      {v==='salary'?tAny.emp_pay_salary:tAny.emp_pay_bonus}
                    </button>
                  ))}
                </div>
              </div>
              <div className="grid grid-cols-2 gap-3">
                <div>
                  <label className="block text-xs font-medium text-ink-secondary mb-1">{t.col_date}</label>
                  <ERPDatePicker value={salaryModal.date} onChange={e=>setSalaryModal({...salaryModal,date:e.target.value})}
                    className="w-full p-2.5 border rounded-lg text-sm" />
                </div>
                <div>
                  <label className="block text-xs font-medium text-ink-secondary mb-1">{tAny.emp_pay_amount}</label>
                  <input type="text" value={salaryModal.amount} onChange={e=>{const v=toEnglishNumber(e.target.value);if(/^\d*$/.test(v))setSalaryModal({...salaryModal,amount:v})}}
                    className="w-full p-2.5 border rounded-lg text-sm" placeholder="0" />
                </div>
              </div>
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-2">{tAny.emp_pay_method}</label>
                <div className="flex gap-2">
                  {(['cash','bank'] as const).map(v=>(
                    <button key={v} disabled={v === 'bank' && !canUseSalaryBank} onClick={()=>{
                      setSalaryModal({...salaryModal,paid_by:v})
                      if (v === 'bank' && salaryBankAccounts.length === 0 && !salaryBankAccountsLoading) {
                        setSalaryBankAccountsLoading(true)
                        void (async () => {
                          const cid = await getCompanyId()
                          if (!cid) throw new Error('Missing company context')
                          const { data, error } = await supabase.from('bank_accounts')
                            .select('id,account_name').eq('company_id', cid)
                            .eq('is_active', true).eq('is_deleted', false).order('account_name')
                          if (error) throw error
                          setSalaryBankAccounts(data || [])
                          if (!data?.length) setMsg('အသုံးပြုနိုင်သော Bank Account မရှိပါ။')
                        })().catch(error => {
                          console.error('[Employees] bank account lookup failed:', error)
                          setMsg('Bank Account စာရင်း ရယူ၍မရပါ။')
                        }).finally(() => setSalaryBankAccountsLoading(false))
                      }
                    }} aria-pressed={salaryModal.paid_by===v}
                      className={`flex-1 py-2 min-h-11 rounded-lg text-xs font-medium border ${salaryModal.paid_by===v?'bg-green-600 text-white border-green-600':'bg-surface-1'}`}>
                      {v==='cash'?tAny.emp_pay_cash:tAny.emp_pay_bank}
                    </button>
                  ))}
                </div>
              </div>
              {salaryModal.paid_by === 'bank' && <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">Bank Account</label>
                <select value={salaryModal.bank_account_id || ''} onChange={e=>setSalaryModal({...salaryModal,bank_account_id:e.target.value})}
                  disabled={salaryBankAccountsLoading} className="w-full p-2.5 border rounded-lg text-sm">
                  <option value="">{salaryBankAccountsLoading ? 'Loading...' : 'Bank Account ရွေးပါ'}</option>
                  {salaryBankAccounts.map((account:any)=><option key={account.id} value={account.id}>{account.account_name}</option>)}
                </select>
              </div>}
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">{tAny.emp_pay_note}</label>
                <input type="text" value={salaryModal.note||''} onChange={e=>setSalaryModal({...salaryModal,note:e.target.value})}
                  className="w-full p-2.5 border rounded-lg text-sm" placeholder={tAny.emp_pay_note_ph} />
              </div>
            </div>
            {msg&&<p className={'text-sm mt-3 '+(msg.includes('✓')?'text-success':'text-danger')}>{msg}</p>}
            <div className="flex gap-2 mt-4">
              <button onClick={()=>!saving && closeSalaryModal()} disabled={saving} className="flex-1 py-2.5 border rounded-lg text-sm disabled:opacity-50 min-h-11">{t.btn_cancel}</button>
              <button onClick={handlePaySalary} disabled={saving} className="flex-1 py-2.5 bg-green-600 text-white rounded-lg text-sm disabled:opacity-50 min-h-11">
                {saving?t.settings_saving:tAny.emp_pay_confirm}
              </button>
            </div>
          </div>
        </div>
      )}</ERPModal>

      <ERPModal open={!!salaryHistoryModal} onClose={closeSalaryHistory} ariaLabel="Salary History">
        {salaryHistoryModal && <div className="fixed inset-0 bg-black/50 flex items-end md:items-center justify-center z-50">
          <div className="bg-surface-1 rounded-t-2xl md:rounded-xl p-5 w-full md:max-w-lg shadow-xl max-h-[85vh] overflow-y-auto">
            <h2 className="text-lg font-bold mb-3">Salary History — {salaryHistoryModal.employee_name}</h2>
            {salaryHistoryModal.loading ? <p className="py-6 text-center text-ink-muted">{t.loading}</p>
              : salaryHistoryModal.error ? <p role="alert" className="py-4 text-sm text-danger">{salaryHistoryModal.error}</p>
              : salaryHistoryModal.rows.length === 0 ? <p className="py-6 text-center text-ink-muted">လစာပြောင်းလဲမှု မှတ်တမ်းမရှိပါ။</p>
              : <div className="space-y-2">
                {salaryHistoryModal.rows.map((row:any) => <div key={row.id} className="rounded-lg border border-line p-3">
                  <div className="flex items-start justify-between gap-3">
                    <p className="font-semibold text-info">K {Number(row.base_salary).toLocaleString()}</p>
                    <p className="text-xs text-ink-muted">{row.effective_from}</p>
                  </div>
                  <p className="text-sm text-ink-secondary mt-1">{row.change_reason || 'Salary update'}</p>
                  <p className="text-xs text-ink-muted mt-1">{new Date(row.created_at).toLocaleString()}</p>
                </div>)}
              </div>}
            <button onClick={closeSalaryHistory} className="w-full mt-4 py-2.5 border border-line rounded-lg text-sm min-h-11">{t.btn_cancel}</button>
          </div>
        </div>}
      </ERPModal>

      <ConfirmModal open={confirmState.open} message={confirmState.msg}
        onConfirm={()=>{hideConfirm();confirmState.cb()}} onCancel={hideConfirm} />
    </AppLayout>
  )
}
