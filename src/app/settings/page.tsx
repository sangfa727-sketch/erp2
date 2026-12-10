'use client'
import ERPModal from '@/components/ui/ERPModal'
import Image from 'next/image'
import ERPSelect from '@/components/ui/ERPSelect'
import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase'
import { getDb } from '@/lib/db'
import { toEnglishNumber } from '@/lib/utils'
import AppLayout from '@/components/layout/AppLayout'
import ConfirmModal from '@/components/ui/ConfirmModal'
import { useI18n } from '@/lib/i18n'
import { getCompanyId } from '@/lib/getCompanyId'
import { invalidateAuthProfileContext } from '@/lib/auth-profile-context'

const ALL_PAGES = [
  { key: 'pos', label: '🛒 POS' },
  { key: 'products', label: '📦 Products' },
  { key: 'inventory', label: '🏭 Inventory' },
  { key: 'customers', label: '👤 Customers' },
  { key: 'suppliers', label: '🏪 Suppliers' },
  { key: 'purchases', label: '📥 Purchases' },
  { key: 'grn', label: '📦 GRN' },
  { key: 'shipments', label: '🚚 Shipments' },
  { key: 'expenses', label: '💸 Expenses' },
  { key: 'reports', label: '📈 Reports' },
  { key: 'sales_return', label: '↩️ Sales Return' },
  { key: 'damaged_stock', label: '🗑️ Damaged Stock' },
  { key: 'ar', label: '📨 Receivables (AR)' },
  { key: 'ap', label: '📤 Payables (AP)' },
  { key: 'bank_accounts', label: '🏦 Bank Accounts' },
  { key: 'money_flow', label: '💰 Money Flow' },
  { key: 'employees', label: '👥 Employees' },
  { key: 'settings', label: '⚙️ Settings' },
  { key: 'support_chat', label: '💬 Support Chat' },
  { key: 'support_tickets', label: '🎫 Support Tickets' },
  { key: 'support_orders', label: '⏳ Support Orders' },
  { key: 'support_ai', label: '🤖 Support AI Config' },
  { key: 'support_contacts', label: '📋 Support Contacts' },
]

export default function SettingsPage() {
  const { t } = useI18n()
  const [appTheme, setAppTheme] = useState<{mode:string;primaryColor:string;fontSize:string}>({mode:'light',primaryColor:'blue',fontSize:'medium'})
  const [appearanceMsg, setAppearanceMsg] = useState('')
  const [hiddenMenus, setHiddenMenus] = useState<string[]>([])
  const [menuControlMsg, setMenuControlMsg] = useState('')
  const [tab, setTab] = useState<string | null>(null)
  const [showLogout, setShowLogout] = useState(false)
  const [showDeleteAccount, setShowDeleteAccount] = useState(false)
  const [deleteConfirmText, setDeleteConfirmText] = useState('')
  const [deleteCompanyConfirmText, setDeleteCompanyConfirmText] = useState('')
  const [deleting, setDeleting] = useState(false)

  const supabase = createClient()

  const handleLogout = async () => {
    localStorage.removeItem('staff_session')
    localStorage.removeItem('pin_lock_active')
    await supabase.auth.signOut()
    window.location.replace('/login')
  }

  const handleDeleteAccount = async () => {
    if (deleteConfirmText !== 'DELETE' || !company?.name?.trim() || deleteCompanyConfirmText.trim() !== company.name.trim()) return
    setDeleting(true)
    try {
      // Single secure RPC call - deletes everything including auth.users
      const { error } = await supabase.rpc('fn_delete_own_account')
      if (error) {
        setMsg('❌ ' + error.message)
        setDeleting(false)
        return
      }
      // Clear local storage
      localStorage.clear()
      document.cookie = 'staff_session=; path=/; max-age=0'
      window.location.replace('/login')
    } catch (e: any) {
      setMsg('❌ ' + e.message)
      setDeleting(false)
    }
  }
  const [msg, setMsg] = useState('')
  const [confirmState, setConfirmState] = useState<{open:boolean;msg:string;cb:()=>void}>({open:false,msg:'',cb:()=>{}})
  const showConfirm = (msg: string, cb: ()=>void) => setConfirmState({open:true,msg,cb})
  const hideConfirm = () => setConfirmState(s=>({...s,open:false}))

  const [company, setCompany] = useState<any>(null)
  const [compSaving, setCompSaving] = useState(false)
  const [users, setUsers] = useState<any[]>([])
  const [userModal, setUserModal] = useState<any>(null)
  const [userSaving, setUserSaving] = useState(false)
  const [pinUser, setPinUser] = useState('')
  const [newPin, setNewPin] = useState('')
  const [pinMsg, setPinMsg] = useState('')
  const [pinSaving, setPinSaving] = useState(false)
  const [receipt, setReceipt] = useState({ header: '', footer: '', show_logo: true })
  const [rcptSaving, setRcptSaving] = useState(false)
  const [uoms, setUoms] = useState<any[]>([])
  const [newUom, setNewUom] = useState('')
  const [uomMsg, setUomMsg] = useState('')
  const [roles, setRoles] = useState<any[]>([])
  const [roleModal, setRoleModal] = useState<any>(null)
  const [roleSaving, setRoleSaving] = useState(false)
  const [printer, setPrinter] = useState<any>({
    printer_type: 'browser', network_ip: '', network_port: 9100,
    paper_width: 80, paper_size: 'receipt', auto_print: false,
  })
  const [printerSaving, setPrinterSaving] = useState(false)
  const [printerMsg, setPrinterMsg] = useState('')

  const TABS = [
    { id: 'company', label: '🏢 ' + t.company },
    { id: 'users', label: '👥 ' + t.staff },
    { id: 'pin', label: '🔢 ' + t.pin },
    { id: 'receipt', label: '🧾 ' + t.receipt },
    { id: 'uom', label: '📐 ' + t.uom },
    { id: 'printer', label: '🖨️ ' + t.printer },
    { id: 'appearance', label: '🎨 ' + t.appearance },
    { id: 'menu_control', label: '☰ ' + t.menu_control },
  ]

  const savePrinter = async () => {
    setPrinterSaving(true); setPrinterMsg('')
    const rcptCompId = await getCompanyId()
    const payload = {
      company_id: rcptCompId, printer_type: printer.printer_type,
      network_ip: printer.network_ip || null, network_port: printer.network_port || 9100,
      paper_width: printer.paper_width || 80, auto_print: printer.auto_print || false,
      updated_at: new Date().toISOString(),
    }
    if (printer.id) {
      const { error } = await supabase.from('printer_settings').update(payload).eq('id', printer.id)
      setPrinterMsg(error ? '❌ ' + error.message : '✅ ' + t.save)
    } else {
      const { data, error } = await supabase.from('printer_settings').insert(payload).select().maybeSingle()
      if (data) setPrinter(data)
      setPrinterMsg(error ? '❌ ' + error.message : '✅ ' + t.save)
    }
    localStorage.setItem('print_size', printer.paper_size || 'receipt')
    setPrinterSaving(false); setTimeout(() => setPrinterMsg(''), 3000)
  }

  const fetchAll = async () => {
    const cid = await getCompanyId()
    if (!cid) { console.warn('No company_id found'); return }
    const supabaseClient = createClient()
    const [compRes, usrsRes, uomRes, rolesRes, printerRes, rcptRes] = await Promise.all([
      supabaseClient.from('companies').select('*').eq('id', cid).maybeSingle(),
      supabaseClient.from('profiles').select('id,full_name,username,role,role_id,permissions,auth_user_id,is_active,company_id').eq('company_id', cid).eq('is_deleted', false).order('full_name'),
      supabaseClient.from('uom').select('*').or(`company_id.is.null,company_id.eq.${cid}`).order('name'),
      supabaseClient.from('roles').select('*').eq('company_id', cid).order('name'),
      supabaseClient.from('printer_settings').select('*').eq('company_id', cid).maybeSingle(),
      supabaseClient.from('receipt_settings').select('*').eq('company_id', cid).maybeSingle(),
    ])
    setCompany(compRes.data)
    setUsers(usrsRes.data || [])
    setUoms(uomRes.data || [])
    setRoles(rolesRes.data || [])
    if (printerRes.data) setPrinter(printerRes.data)
    if (rcptRes.data) {
      const r = rcptRes.data
      setReceipt(prev => ({
        ...prev,
        ...(r.header !== undefined && { header: r.header }),
        ...(r.footer !== undefined && { footer: r.footer }),
        ...(r.show_logo !== undefined && { show_logo: r.show_logo }),
        ...(r.shop_name !== undefined && { shop_name: r.shop_name }),
        ...(r.shop_address !== undefined && { shop_address: r.shop_address }),
        ...(r.shop_phone !== undefined && { shop_phone: r.shop_phone }),
        ...(r.footer_text !== undefined && { footer_text: r.footer_text }),
      } as any))
    }
  }
  useEffect(() => { fetchAll() }, [])
  useEffect(() => {
    try {
      const savedTheme = localStorage.getItem('app_theme')
      if (savedTheme) setAppTheme(JSON.parse(savedTheme))
    } catch {}
    try {
      const savedMenus = localStorage.getItem('hidden_menus')
      if (savedMenus) setHiddenMenus(JSON.parse(savedMenus))
    } catch {}
  }, [])

  const saveCompany = async () => {
    if (compSaving || !company?.id) return
    setCompSaving(true)
    setMsg('')
    try {
      const { error } = await supabase.from('companies').update({
        name: company.name, address: company.address, phone: company.phone,
        email: company.email, allow_price_edit: company.allow_price_edit || false,
        logo_url: company.logo_url || null,
      }).eq('id', company.id)
      if (error) throw error
      // Sidebar caches the company profile by company ID. Notify the persistent
      // shell only after the database confirms the update.
      window.dispatchEvent(new CustomEvent('company-updated'))
      setMsg('✅ ' + t.save)
    } catch (error) {
      console.error('[Settings] company update failed:', error)
      setMsg('ကုမ္ပဏီအချက်အလက် သိမ်းဆည်း၍မရပါ။ ပြန်ကြိုးစားပါ။')
    } finally {
      setCompSaving(false)
      window.setTimeout(() => setMsg(''), 2000)
    }
  }

  const saveUser = async () => {
    if (!userModal) return
    setUserSaving(true)
    setMsg('')
    const u = userModal
    const normalizedUsername = String(u.username || '').trim().toLowerCase()
    const isStaffRole = !['admin', 'owner'].includes(String(u.role || '').trim().toLowerCase())
    if (isStaffRole && !normalizedUsername) {
      setMsg('❌ Staff Login ဝင်ရန် Username မဖြစ်မနေ ထည့်ပေးပါ။')
      setUserSaving(false)
      return
    }
    if (normalizedUsername && !/^[a-z0-9][a-z0-9._-]{0,49}$/.test(normalizedUsername)) {
      setMsg('❌ Username သည် အင်္ဂလိပ်အက္ခရာ၊ ဂဏန်း၊ dot, underscore, hyphen များဖြင့် ၁ မှ ၅၀ လုံး ဖြစ်ရမည်။')
      setUserSaving(false)
      return
    }
    try {
      const companyId = await getCompanyId()
      if (!companyId) {
        setMsg('❌ Company context မရရှိပါ')
        return
      }

      if (u.id) {
        const { data, error } = await supabase.from('profiles').update({
          full_name: u.full_name.trim(),
          username: normalizedUsername || null,
          role: u.role,
          role_id: u.role_id || null,
          permissions: String(u.role || '').trim().toLowerCase() === 'admin' ? null : (Array.isArray(u.permissions) ? u.permissions.filter((permission: string) => permission !== 'dashboard') : (u.permissions ?? null)),
        }).eq('id', u.id).eq('company_id', companyId).select('id').maybeSingle()
        if (error) {
          setMsg('❌ Staff data မသိမ်းနိုင်ပါ: ' + error.message)
          return
        }
        if (!data?.id) {
          setMsg('❌ Staff record မပြောင်းလဲပါ။ Company/Profile ကို ပြန်စစ်ပါ။')
          return
        }
      } else {
        const { data, error } = await supabase.from('profiles').insert({
          company_id: companyId,
          full_name: u.full_name.trim(),
          username: normalizedUsername || null,
          role: u.role,
          role_id: u.role_id || null,
          permissions: String(u.role || '').trim().toLowerCase() === 'admin' ? null : (Array.isArray(u.permissions) ? u.permissions.filter((permission: string) => permission !== 'dashboard') : (u.permissions ?? null)),
          // Auth identity is provisioned securely by the server on the staff member's first login.
          auth_user_id: null,
        }).select('id').single()
        if (error) {
          setMsg('❌ Staff account မဖန်တီးနိုင်ပါ: ' + error.message)
          return
        }
        if (!data?.id) {
          setMsg('❌ Staff account အသစ်၏ Database record ကို အတည်မပြုနိုင်ပါ။')
          return
        }
        setMsg('ဝန်ထမ်းအကောင့် ဖန်တီးပြီးပါပြီ။ Login မလုပ်မီ PIN သတ်မှတ်ပေးပါ။')
      }
      invalidateAuthProfileContext()
      window.dispatchEvent(new Event('permissions-updated'))
      setUserModal(null)
      await fetchAll()
    } catch (error) {
      setMsg('❌ ' + (error instanceof Error ? error.message : 'လုပ်ဆောင်မှု မအောင်မြင်ပါ'))
    } finally {
      setUserSaving(false)
    }
  }
  const deleteUser = (id: string) => {
    showConfirm(t.delete_staff_confirm, async () => {
      await supabase.from('profiles').delete().eq('id', id); await fetchAll()
    })
  }

  const saveRole = async () => {
    if (!roleModal) return
    setRoleSaving(true)
    setMsg('')
    const r = roleModal
    try {
      const companyId = await getCompanyId()
      if (!companyId) {
        setMsg('❌ Company context မရရှိပါ')
        return
      }
      if (r.id) {
        const { data, error } = await supabase.from('roles')
          .update({ name: r.name.trim(), permissions: (r.permissions || []).filter((permission: string) => permission !== 'dashboard') })
          .eq('id', r.id).eq('company_id', companyId).select('id').maybeSingle()
        if (error) {
          setMsg('❌ Role Permission မသိမ်းနိုင်ပါ: ' + error.message)
          return
        }
        if (!data?.id) {
          setMsg('❌ Role record မပြောင်းလဲပါ။ Company/Role ကို ပြန်စစ်ပါ။')
          return
        }
      } else {
        const { data, error } = await supabase.from('roles')
          .insert({ company_id: companyId, name: r.name.trim(), permissions: (r.permissions || []).filter((permission: string) => permission !== 'dashboard') })
          .select('id').single()
        if (error) {
          setMsg('❌ Role အသစ် မဖန်တီးနိုင်ပါ: ' + error.message)
          return
        }
        if (!data?.id) {
          setMsg('❌ Role အသစ်၏ Database record ကို အတည်မပြုနိုင်ပါ။')
          return
        }
      }
      invalidateAuthProfileContext()
      window.dispatchEvent(new Event('permissions-updated'))
      setRoleModal(null)
      await fetchAll()
      setMsg('✅ Role Permission သိမ်းဆည်းပြီးပါပြီ။')
    } catch (error) {
      setMsg('❌ ' + (error instanceof Error ? error.message : 'Role သိမ်းဆည်းမှု မအောင်မြင်ပါ'))
    } finally {
      setRoleSaving(false)
    }
  }

  const deleteRole = (id: string) => {
    showConfirm(t.delete_role_confirm, async () => {
      await supabase.from('roles').delete().eq('id', id); await fetchAll()
    })
  }

  const getEffectiveUserPermissions = (): string[] => {
    if (userModal?.permissions !== null && userModal?.permissions !== undefined) {
      return Array.isArray(userModal.permissions) ? userModal.permissions.filter((permission: string) => permission !== 'dashboard') : []
    }
    const inherited = roles.find((role: any) => role.id === userModal?.role_id)?.permissions
    return Array.isArray(inherited) ? inherited.filter((permission: string) => permission !== 'dashboard') : []
  }

  const togglePerm = (key: string) => {
    const perms: string[] = roleModal.permissions || []
    const updated = perms.includes(key) ? perms.filter((p:string) => p !== key) : [...perms, key]
    setRoleModal({ ...roleModal, permissions: updated })
  }

  const savePin = async () => {
    setPinMsg('')
    if (pinSaving) return
    if (!pinUser) { setPinMsg(t.pin_err_select); return }
    if (newPin.length !== 4 || !/^\d{4}$/.test(newPin)) { setPinMsg(t.pin_err_format); return }
    setPinSaving(true)
    try {
      const { data, error } = await supabase.rpc('set_staff_pin', { p_profile_id: pinUser, p_pin: newPin })
      if (error) {
        setPinMsg('❌ PIN မသိမ်းနိုင်ပါ: ' + error.message)
      } else if (data?.success !== true || data?.profile_id !== pinUser) {
        setPinMsg('❌ Database က PIN ပြောင်းလဲမှုကို အတည်မပြုနိုင်ပါ။')
      } else {
        setPinMsg('✅ PIN ပြောင်းလဲပြီး Database တွင် သိမ်းဆည်းပြီးပါပြီ။')
      }
    } catch (error) {
      setPinMsg('❌ ' + (error instanceof Error ? error.message : 'PIN သိမ်းဆည်းမှု မအောင်မြင်ပါ'))
    } finally {
      setNewPin('')
      setPinSaving(false)
    }
  }

  const addUom = async () => {
    setUomMsg('')
    const name = newUom.trim()
    if (!name) { setUomMsg(t.uom_err_empty); return }
    const rcptCompId = await getCompanyId()
    if (!rcptCompId) { setUomMsg('Company အချက်အလက် မရရှိပါ'); return }
    if (uoms.some(u => u.name.toLowerCase() === name.toLowerCase() && u.company_id === rcptCompId)) {
      setUomMsg(t.uom_err_exists)
      return
    }
    const { error } = await supabase.from('uom').insert({ company_id: rcptCompId, name })
    if (error) {
      console.error('[Settings] UOM create failed:', error)
      setUomMsg('ယူနစ်အသစ် ထည့်၍မရပါ။ ပြန်ကြိုးစားပါ။')
      return
    }
    setNewUom('')
    await fetchAll()
  }

  const deleteUom = (id: string) => {
    const target = uoms.find(u => u.id === id)
    showConfirm(t.delete_uom_confirm, async () => {
      try {
        const companyId = await getCompanyId()
        if (!companyId || !target || target.company_id !== companyId) {
          setUomMsg('မူလ Default Unit ကို တိုက်ရိုက်ဖျက်၍မရပါ။')
          return
        }
        const { error } = await supabase.from('uom').delete().eq('id', id).eq('company_id', companyId)
        if (error) throw error
        await fetchAll()
      } catch (error) {
        console.error('[Settings] UOM delete failed:', error)
        setUomMsg('ယူနစ်ကို ဖျက်၍မရပါ။ အသုံးပြုနေခြင်းရှိမရှိ စစ်ဆေးပါ။')
      }
    })
  }

  const setDefaultUom = async (id: string) => {
    setUomMsg('')
    try {
      const companyId = await getCompanyId()
      if (!companyId) throw new Error('Missing company context')
      const target = uoms.find(u => u.id === id)
      if (!target) throw new Error('Unit not found')
      let targetId = id
      if (target.company_id !== companyId) {
        const existing = uoms.find(u => u.company_id === companyId && u.name.toLowerCase() === String(target.name).toLowerCase())
        if (existing) {
          targetId = existing.id
        } else {
          const { data, error } = await supabase.from('uom')
            .insert({ company_id: companyId, name: target.name, is_default: false })
            .select('id').single()
          if (error) throw error
          targetId = data.id
        }
      }
      const { error: clearError } = await supabase.from('uom').update({ is_default: false }).eq('company_id', companyId)
      if (clearError) throw clearError
      const { error: setError } = await supabase.from('uom').update({ is_default: true })
        .eq('id', targetId).eq('company_id', companyId)
      if (setError) throw setError
      await fetchAll()
    } catch (error) {
      console.error('[Settings] UOM default update failed:', error)
      setUomMsg('မူလယူနစ် ပြောင်းလဲ၍မရပါ။ ပြန်ကြိုးစားပါ။')
    }
  }

  return (
    <AppLayout>
      <div className="p-6 max-w-5xl mx-auto">
        <div className="flex items-center justify-between mb-6">
          <h1 className="text-2xl font-bold" style={{color:'var(--color-text)'}}>{t.settings_title}</h1>
          <div className="flex items-center gap-2">
            {/* Logout button */}
            <button onClick={() => setShowLogout(true)}
              className="flex items-center gap-1.5 px-3 py-2 md:px-4 rounded-xl text-sm font-medium transition-all active:scale-95"
              style={{
                border: '1.5px solid #fed7aa',
                color: '#ea580c',
                backgroundColor: 'transparent',
              }}
              onMouseEnter={e => (e.currentTarget.style.backgroundColor='#fff7ed')}
              onMouseLeave={e => (e.currentTarget.style.backgroundColor='transparent')}>
              <span>🚪</span>
              <span className="hidden sm:inline">{t.logout}</span>
            </button>
            {/* Delete account button */}
            <button onClick={() => { setDeleteConfirmText(''); setDeleteCompanyConfirmText(''); setShowDeleteAccount(true) }}
              className="flex items-center gap-1.5 px-3 py-2 md:px-4 rounded-xl text-sm font-medium transition-all active:scale-95"
              style={{
                border: '1.5px solid #fecaca',
                color: '#dc2626',
                backgroundColor: 'transparent',
              }}
              onMouseEnter={e => (e.currentTarget.style.backgroundColor='#fef2f2')}
              onMouseLeave={e => (e.currentTarget.style.backgroundColor='transparent')}>
              <span>🗑️</span>
              <span className="hidden sm:inline">{t.delete_company}</span>
            </button>
          </div>
        </div>
        <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 gap-4">
          {TABS.map(tab_ => {
            const parts = tab_.label.split(' ')
            const emoji = parts[0]
            const label = parts.slice(1).join(' ')
            return (
              <button key={tab_.id} onClick={() => setTab(tab_.id)}
                className="flex flex-col items-center gap-3 p-5 rounded-2xl border-2 border-gray-200 bg-white hover:border-blue-400 hover:bg-blue-50 hover:shadow-lg transition-all duration-150 active:scale-95 group">
                <span className="text-3xl group-hover:scale-110 transition-transform">{emoji}</span>
                <span className="text-xs font-semibold text-gray-600 group-hover:text-blue-700 text-center">{label}</span>
                <span className="text-xs text-gray-300 group-hover:text-blue-400">tap to open</span>
              </button>
            )
          })}
        </div>
      </div>

      {tab && (
        <div className="fixed inset-0 z-50 flex justify-end">
          <div className="absolute inset-0 bg-black/40" onClick={() => setTab(null)} />
          <div className="relative w-full max-w-lg bg-white shadow-2xl flex flex-col h-full" style={{backgroundColor:'var(--color-card)'}}>
            <div className="flex items-center justify-between px-6 py-4 border-b flex-shrink-0" style={{borderColor:'var(--color-border)'}}>
              <h2 className="font-bold text-lg" style={{color:'var(--color-text)'}}>{TABS.find(tb => tb.id === tab)?.label}</h2>
              <button onClick={() => setTab(null)} className="w-9 h-9 rounded-full bg-gray-100 hover:bg-gray-200 flex items-center justify-center text-gray-500 text-lg">✕</button>
            </div>
            <div className="flex-1 overflow-y-auto p-6 space-y-4">

              {tab === 'company' && company && (
                <div className="space-y-4">
                  <div>
                    <label className="block text-xs font-medium text-gray-700 mb-2">{t.settings_logo}</label>
                    <div className="flex items-center gap-4">
                      {company.logo_url && <Image src={company.logo_url} alt="Logo" width={64} height={64} unoptimized className="w-16 h-16 object-contain rounded-lg border" />}
                      <div className="flex-1">
                        <input type="file" accept="image/*" id="logo_upload" className="hidden"
                          onChange={async (e) => {
                            const file = e.target.files?.[0]; if (!file) return
                            const fileExt = file.name.split('.').pop()
                            const fileName = `${company.id}.${fileExt}`
                            const { error } = await supabase.storage.from('company-logos').upload(fileName, file, { upsert: true })
                            if (error) { setMsg('❌ ' + error.message); return }
                            const { data: urlData } = supabase.storage.from('company-logos').getPublicUrl(fileName)
                            setCompany({ ...company, logo_url: urlData.publicUrl })
                            setMsg('✅ Logo — ' + t.btn_save); setTimeout(() => setMsg(''), 3000)
                          }} />
                        <label htmlFor="logo_upload" className="cursor-pointer px-4 py-2 bg-gray-100 hover:bg-gray-200 text-gray-700 rounded-lg text-sm inline-block">{t.settings_logo_select}</label>
                        {company.logo_url && (
                          <button onClick={() => setCompany({ ...company, logo_url: null })} className="ml-2 px-3 py-2 bg-red-100 text-red-600 rounded-lg text-sm">{t.settings_logo_delete}</button>
                        )}
                        <p className="text-xs text-gray-400 mt-1">{t.settings_logo_hint}</p>
                      </div>
                    </div>
                  </div>
                  <div>
                    <label className="block text-xs font-medium text-gray-700 mb-1">{t.settings_company_name}</label>
                    <input type="text" value={company.name || ''} onChange={e => setCompany({...company, name: e.target.value})} className="w-full p-2 border rounded-lg text-sm" />
                  </div>
                  <div>
                    <label className="block text-xs font-medium text-gray-700 mb-1">{t.settings_address}</label>
                    <textarea value={company.address || ''} onChange={e => setCompany({...company, address: e.target.value})} className="w-full p-2 border rounded-lg text-sm" rows={2} />
                  </div>
                  <div className="grid grid-cols-2 gap-3">
                    <div>
                      <label className="block text-xs font-medium text-gray-700 mb-1">{t.settings_phone}</label>
                      <input type="text" value={company.phone || ''} onChange={e => setCompany({...company, phone: toEnglishNumber(e.target.value)})} className="w-full p-2 border rounded-lg text-sm" />
                    </div>
                    <div>
                      <label className="block text-xs font-medium text-gray-700 mb-1">{t.email}</label>
                      <input type="text" value={company.email || ''} onChange={e => setCompany({...company, email: e.target.value})} className="w-full p-2 border rounded-lg text-sm" />
                    </div>
                  </div>
                  <div className="p-4 bg-gray-50 rounded-xl border border-gray-200">
                    <div className="flex items-center justify-between">
                      <div>
                        <p className="font-medium text-sm text-gray-800">{t.settings_allow_price_edit}</p>
                        <p className="text-xs text-gray-500 mt-0.5">{t.settings_allow_price_edit_desc}</p>
                      </div>
                      <button onClick={() => setCompany({...company, allow_price_edit: !company.allow_price_edit})}
                        className={`relative inline-flex h-6 w-11 items-center rounded-full transition-colors ${company.allow_price_edit ? 'bg-blue-600' : 'bg-gray-300'}`}>
                        <span className={`inline-block h-4 w-4 transform rounded-full bg-white transition-transform ${company.allow_price_edit ? 'translate-x-6' : 'translate-x-1'}`} />
                      </button>
                    </div>
                  </div>
                  {msg && <p className={'text-sm ' + (msg.includes('✅') ? 'text-green-600' : 'text-red-500')}>{msg}</p>}
                  <button onClick={async () => { await saveCompany(); setTab(null) }} disabled={compSaving} className="w-full py-2.5 bg-blue-600 text-white rounded-xl text-sm font-medium disabled:opacity-50">
                    {compSaving ? t.settings_saving : '💾 ' + t.save}
                  </button>
                </div>
              )}

              {tab === 'users' && (
                <div className="space-y-3">
                  <div className="flex justify-between items-center">
                    <p className="text-sm text-gray-500">{t.settings_users}</p>
                    <button onClick={() => setUserModal({ full_name: '', username: '', role: 'Sales', role_id: null, permissions: null })} className="px-3 py-2 bg-blue-600 text-white rounded-lg text-sm">{t.settings_user_add}</button>
                  </div>
                  {users.map(u => (
                    <div key={u.id} className="flex items-center justify-between p-3 border rounded-xl hover:bg-gray-50">
                      <div>
                        <p className="font-medium text-sm">{u.full_name}</p>
                        <div className="flex items-center gap-2 mt-0.5">
                          <span className={`px-2 py-0.5 rounded-full text-xs ${String(u.role || '').trim().toLowerCase() === 'admin' ? 'bg-purple-100 text-purple-700' : 'bg-blue-100 text-blue-700'}`}>{u.role}</span>
                          <span className="text-xs text-gray-400">
                            {['admin', 'owner'].includes(String(u.role || '').toLowerCase()) ? '📧 Admin' : '🔑 Staff PIN'}
                          </span>
                        </div>
                      </div>
                      <div className="flex gap-1">
                        <button onClick={() => setUserModal({id: u.id, full_name: u.full_name, username: u.username || '', role: u.role, role_id: u.role_id, permissions: u.permissions})} className="px-2 py-1 bg-yellow-500 text-white rounded text-xs">{t.settings_user_edit}</button>
                        <button onClick={() => deleteUser(u.id)} className="px-2 py-1 bg-red-500 text-white rounded text-xs">{t.settings_user_delete}</button>
                      </div>
                    </div>
                  ))}
                </div>
              )}

              {tab === 'pin' && (
                <div className="space-y-3">
                  <div>
                    <label className="block text-xs font-medium text-gray-700 mb-1">{t.settings_pin_select}</label>
                    <ERPSelect value={pinUser} onChange={e => setPinUser(e.target.value)} className="w-full p-2 border rounded-lg text-sm">
                      <option value="">{t.settings_pin_select_placeholder}</option>
                      {users.map(u => <option key={u.id} value={u.id}>{u.full_name} ({u.role})</option>)}
                    </ERPSelect>
                  </div>
                  <div>
                    <label className="block text-xs font-medium text-gray-700 mb-1">{t.settings_pin_new}</label>
                    <input type="password" inputMode="numeric" pattern="[0-9]{4}" autoComplete="new-password" maxLength={4} value={newPin}
                      onChange={e => setNewPin(toEnglishNumber(e.target.value).replace(/\D/g, '').slice(0, 4))}
                      className="w-full p-2 border rounded-lg text-sm tracking-widest text-center text-xl" placeholder="ဂဏန်း ၄ လုံးသာ" />
                  </div>
                  {pinMsg && <p className={'text-sm ' + (pinMsg.includes('✅') ? 'text-green-600' : 'text-red-500')}>{pinMsg}</p>}
                  <button onClick={savePin} disabled={pinSaving || newPin.length !== 4} className="w-full py-2.5 bg-blue-600 text-white rounded-xl text-sm font-medium disabled:opacity-50">{pinSaving ? t.settings_saving : t.settings_pin_btn}</button>
                </div>
              )}

              {tab === 'receipt' && (
                <div className="space-y-3">
                  <div>
                    <label className="block text-xs font-medium text-gray-700 mb-1">{t.settings_receipt_header}</label>
                    <textarea value={receipt.header} onChange={e => setReceipt({...receipt, header: e.target.value})} className="w-full p-2 border rounded-lg text-sm" rows={3} />
                  </div>
                  <div>
                    <label className="block text-xs font-medium text-gray-700 mb-1">{t.settings_receipt_footer}</label>
                    <textarea value={receipt.footer} onChange={e => setReceipt({...receipt, footer: e.target.value})} className="w-full p-2 border rounded-lg text-sm" rows={3} />
                  </div>
                  <div className="flex items-center gap-2">
                    <input type="checkbox" checked={receipt.show_logo} onChange={e => setReceipt({...receipt, show_logo: e.target.checked})} className="w-4 h-4" id="show_logo" />
                    <label htmlFor="show_logo" className="text-sm text-gray-700">{t.settings_receipt_show_logo}</label>
                  </div>
                  {msg && <p className="text-sm text-green-600">{msg}</p>}
                  <button onClick={async () => {
                    setRcptSaving(true); setMsg('')
                    const rcptCompId = await getCompanyId()
                    const existing = await supabase.from('receipt_settings').select('id').maybeSingle()
                    if (existing.data?.id) {
                      await supabase.from('receipt_settings').update({ header: receipt.header, footer: receipt.footer, show_logo: receipt.show_logo, updated_at: new Date().toISOString() }).eq('id', existing.data.id)
                    } else {
                      await supabase.from('receipt_settings').insert({ company_id: rcptCompId, header: receipt.header, footer: receipt.footer, show_logo: receipt.show_logo })
                    }
                    localStorage.setItem('receipt_settings', JSON.stringify(receipt))
                    setMsg('✅ ' + t.save); setRcptSaving(false); setTimeout(() => setMsg(''), 2000)
                  }} disabled={rcptSaving} className="w-full py-2.5 bg-blue-600 text-white rounded-xl text-sm font-medium disabled:opacity-50">
                    {rcptSaving ? t.settings_saving : '💾 ' + t.save}
                  </button>
                </div>
              )}

              {tab === 'uom' && (
                <div className="space-y-3">
                  <div className="flex gap-2">
                    <input type="text" value={newUom} onChange={e => setNewUom(e.target.value)}
                      className="flex-1 p-2 border rounded-lg text-sm" placeholder={t.settings_uom_placeholder}
                      onKeyDown={e => e.key === 'Enter' && addUom()} />
                    <button onClick={addUom} className="px-4 py-2 bg-blue-600 text-white rounded-lg text-sm">{t.add}</button>
                  </div>
                  {uomMsg && <p className={'text-sm ' + (uomMsg.includes('✅') ? 'text-green-600' : 'text-red-500')}>{uomMsg}</p>}
                  <div className="grid grid-cols-2 gap-2">
                    {uoms.map(u => (
                      <div key={u.id} className={`flex items-center justify-between p-3 rounded-lg border ${u.is_default ? 'border-blue-400 bg-blue-50' : 'border-gray-200'}`}>
                        <div>
                          <span className="font-medium text-sm">{u.name}</span>
                          {u.is_default && <span className="ml-2 text-xs text-blue-600">{t.settings_uom_default}</span>}
                        </div>
                        <div className="flex gap-1">
                          {!u.is_default && <button onClick={() => setDefaultUom(u.id)} className="px-2 py-1 bg-blue-100 text-blue-600 rounded text-xs">★</button>}
                          <button onClick={() => deleteUom(u.id)} className="px-2 py-1 bg-red-500 text-white rounded text-xs">{t.delete}</button>
                        </div>
                      </div>
                    ))}
                  </div>
                </div>
              )}

              {tab === 'printer' && (
                <div className="space-y-4">
                  <div>
                    <label className="block text-xs font-medium text-gray-700 mb-3">{t.settings_printer_type}</label>
                    <div className="grid grid-cols-3 gap-3">
                      {([
                        { type: 'browser', icon: '🌐', label: t.settings_printer_browser, desc: 'PDF/Normal' },
                        { type: 'network', icon: '📡', label: t.settings_printer_network, desc: 'IP Address' },
                        { type: 'escpos', icon: '🧾', label: t.settings_printer_escpos, desc: 'USB Thermal' },
                      ] as {type:string;icon:string;label:string;desc:string}[]).map(p => (
                        <button key={p.type} onClick={() => setPrinter({...printer, printer_type: p.type})}
                          className={`p-4 rounded-xl border-2 text-center transition-all ${printer.printer_type === p.type ? 'border-blue-500 bg-blue-50' : 'border-gray-200 hover:border-gray-300'}`}>
                          <div className="text-2xl mb-1">{p.icon}</div>
                          <div className="font-medium text-xs">{p.label}</div>
                          <div className="text-xs text-gray-500 mt-1">{p.desc}</div>
                        </button>
                      ))}
                    </div>
                  </div>
                  {printer.printer_type === 'network' && (
                    <div className="space-y-3 p-4 bg-green-50 rounded-xl">
                      <div className="grid grid-cols-3 gap-3">
                        <div className="col-span-2">
                          <label className="block text-xs font-medium text-gray-700 mb-1">{t.settings_printer_ip}</label>
                          <input type="text" value={printer.network_ip || ''} onChange={e => setPrinter({...printer, network_ip: e.target.value})} className="w-full p-2 border rounded-lg text-sm" placeholder="192.168.1.100" />
                        </div>
                        <div>
                          <label className="block text-xs font-medium text-gray-700 mb-1">{t.settings_printer_port}</label>
                          <input type="number" value={printer.network_port || 9100} onChange={e => setPrinter({...printer, network_port: parseInt(e.target.value)})} className="w-full p-2 border rounded-lg text-sm" />
                        </div>
                      </div>
                    </div>
                  )}
                  {printer.printer_type === 'browser' && (
                    <div className="p-4 bg-blue-50 rounded-xl">
                      <div className="flex items-center gap-2 mb-3">
                        <input type="checkbox" id="auto_print_b" checked={printer.auto_print} onChange={e => setPrinter({...printer, auto_print: e.target.checked})} className="w-4 h-4" />
                        <label htmlFor="auto_print_b" className="text-sm text-gray-700">{t.settings_printer_auto}</label>
                      </div>
                      <button onClick={() => window.print()} className="px-4 py-2 bg-blue-600 text-white rounded-lg text-sm">{t.settings_printer_test}</button>
                    </div>
                  )}
                  <div>
                    <label className="block text-xs font-medium text-gray-700 mb-1">{t.settings_printer_size}</label>
                    <ERPSelect value={printer.paper_size || 'receipt'} onChange={e => setPrinter({...printer, paper_size: e.target.value})} className="w-full p-2 border rounded-lg text-sm">
                      <option value="receipt">🧾 Receipt (80mm/58mm)</option>
                      <option value="a4">📄 A4</option>
                      <option value="letter">📄 Letter</option>
                      <option value="legal">📄 Legal</option>
                    </ERPSelect>
                  </div>
                  {printerMsg && <p className={'text-sm ' + (printerMsg.includes('✅') ? 'text-green-600' : 'text-red-500')}>{printerMsg}</p>}
                  <button onClick={savePrinter} disabled={printerSaving} className="w-full py-2.5 bg-blue-600 text-white rounded-xl text-sm font-medium disabled:opacity-50">
                    {printerSaving ? t.settings_saving : t.settings_printer_save}
                  </button>
                </div>
              )}

              {tab === 'appearance' && (
                <div className="space-y-5">
                  <div>
                    <label className="block text-sm font-semibold text-gray-700 mb-3">{t.theme}</label>
                    <div className="grid grid-cols-3 gap-3">
                      {([['light','☀️',t.theme_light,'#f9fafb'],['dark','🌙',t.theme_dark,'#1f2937'],['classic','🏛️',t.theme_classic,'#f5f0e8']] as [string,string,string,string][]).map(([val,icon,label,bg]) => (
                        <button key={val} onClick={() => setAppTheme(prev => ({...prev, mode: val}))}
                          className={`p-4 rounded-xl border-2 text-center transition-all ${appTheme.mode === val ? 'border-blue-500 ring-2 ring-blue-300' : 'border-gray-200'}`}
                          style={{backgroundColor: bg}}>
                          <div className="text-2xl mb-1">{icon}</div>
                          <div className="font-medium text-sm">{label}</div>
                        </button>
                      ))}
                    </div>
                  </div>
                  <div>
                    <label className="block text-sm font-semibold text-gray-700 mb-3">{t.primary_color}</label>
                    <div className="flex gap-3 flex-wrap">
                      {([['blue','#2563eb','Blue'],['green','#16a34a','Green'],['purple','#9333ea','Purple'],['orange','#f97316','Orange'],['red','#dc2626','Red'],['teal','#0d9488','Teal']] as [string,string,string][]).map(([val,hex,label]) => (
                        <button key={val} onClick={() => setAppTheme(prev => ({...prev, primaryColor: val}))}
                          className={`flex flex-col items-center gap-1 p-2 rounded-xl border-2 transition-all ${appTheme.primaryColor === val ? 'border-gray-800 scale-110' : 'border-transparent hover:border-gray-300'}`}>
                          <div className="w-10 h-10 rounded-full shadow-md" style={{backgroundColor: hex}} />
                          <span className="text-xs font-medium text-gray-600">{label}</span>
                        </button>
                      ))}
                    </div>
                  </div>
                  <div>
                    <label className="block text-sm font-semibold text-gray-700 mb-3">{t.font_size}</label>
                    <div className="grid grid-cols-3 gap-3">
                      {([['small',t.font_small,'text-sm'],['medium',t.font_medium,'text-base'],['large',t.font_large,'text-lg']] as [string,string,string][]).map(([val,label,cls]) => (
                        <button key={val} onClick={() => setAppTheme(prev => ({...prev, fontSize: val}))}
                          className={`p-4 rounded-xl border-2 text-center transition-all ${appTheme.fontSize === val ? 'border-blue-500 bg-blue-50' : 'border-gray-200'}`}>
                          <span className={'font-medium ' + cls}>{label}</span>
                        </button>
                      ))}
                    </div>
                  </div>
                  {appearanceMsg && <p className="text-sm text-green-600">{appearanceMsg}</p>}
                  <button onClick={() => {
                    localStorage.setItem('app_theme', JSON.stringify(appTheme))
                    document.documentElement.setAttribute('data-theme', appTheme.mode)
                    const colors: Record<string,string> = {blue:'#2563eb',green:'#16a34a',purple:'#9333ea',orange:'#f97316',red:'#dc2626',teal:'#0d9488'}
                    const fonts: Record<string,string> = {small:'13px',medium:'15px',large:'17px'}
                    const themes: Record<string,{bg:string;card:string;text:string;border:string;sidebar:string}> = {
                      light:{bg:'#f9fafb',card:'#ffffff',text:'#111827',border:'#e5e7eb',sidebar:'#111827'},
                      dark:{bg:'#1f2937',card:'#374151',text:'#f9fafb',border:'#4b5563',sidebar:'#030712'},
                      classic:{bg:'#f5f0e8',card:'#fefcf8',text:'#2c1a0e',border:'#d4b896',sidebar:'#3d2b1f'},
                    }
                    const theme = themes[appTheme.mode]
                    const root = document.documentElement
                    root.style.setProperty('--color-primary', colors[appTheme.primaryColor])
                    root.style.setProperty('--color-bg', theme.bg)
                    root.style.setProperty('--color-card', theme.card)
                    root.style.setProperty('--color-text', theme.text)
                    root.style.setProperty('--color-border', theme.border)
                    root.style.setProperty('--color-sidebar', theme.sidebar)
                    const sv: Record<string,Record<string,string>> = {
                      light:{'--sidebar-text':'#000000','--sidebar-hover-bg':'#F1F5F9','--sidebar-hover-text':'#0F172A','--sidebar-active-bg':'#0D9488','--sidebar-active-text':'#FFFFFF','--sidebar-border':'#CBD5E1','--sidebar-group-text':'#374151','--sidebar-title':'#000000','--sidebar-icon':'#374151'},
                      dark:{'--sidebar-text':'#CBD5E1','--sidebar-hover-bg':'#1f2937','--sidebar-hover-text':'#FFFFFF','--sidebar-active-bg':'#0D9488','--sidebar-active-text':'#FFFFFF','--sidebar-border':'#374151','--sidebar-group-text':'#6B7280','--sidebar-title':'#FFFFFF','--sidebar-icon':'#9CA3AF'},
                      classic:{'--sidebar-text':'#e8d5c4','--sidebar-hover-bg':'#5c4033','--sidebar-hover-text':'#fefcf8','--sidebar-active-bg':'#8b4513','--sidebar-active-text':'#FFFFFF','--sidebar-border':'#5c4033','--sidebar-group-text':'#a0836e','--sidebar-title':'#fefcf8','--sidebar-icon':'#a0836e'},
                    }
                    Object.entries(sv[appTheme.mode] || sv.light).forEach(([k,v]) => root.style.setProperty(k,v))
                    document.body.style.fontSize = fonts[appTheme.fontSize]
                    document.body.style.backgroundColor = theme.bg
                    document.body.style.color = theme.text
                    window.dispatchEvent(new Event('theme-updated'))
                    setAppearanceMsg('✅ ' + t.appearance_saved)
                    setTimeout(() => setAppearanceMsg(''), 2000)
                  }} className="w-full py-2.5 bg-blue-600 text-white rounded-xl text-sm font-medium">
                    💾 {t.btn_save}
                  </button>
                </div>
              )}

              {tab === 'menu_control' && (
                <div className="space-y-4">
                  <p className="text-sm text-gray-500">Sidebar မှာ မပြချင်တဲ့ menu တွေကို ဖျောက်နိုင်သည်</p>
                  <div className="grid grid-cols-2 gap-2">
                    {([
                      {key:'dashboard',icon:'📊',label:t.dashboard},{key:'pos',icon:'🛒',label:t.pos},
                      {key:'products',icon:'📦',label:t.products},{key:'inventory',icon:'🏭',label:t.inventory},
                      {key:'grn',icon:'📥',label:t.grn},{key:'customers',icon:'👤',label:t.customers},
                      {key:'suppliers',icon:'🏪',label:t.suppliers},{key:'purchases',icon:'🛍️',label:t.purchases},
                      {key:'shipments',icon:'🚚',label:t.shipments},{key:'expenses',icon:'💸',label:t.expenses},
                      {key:'reports',icon:'📈',label:t.reports},
                    ] as {key:string;icon:string;label:string}[]).map(item => {
                      const isHidden = hiddenMenus.includes(item.key)
                      return (
                        <label key={item.key} className={'flex items-center gap-2 p-3 rounded-xl border-2 cursor-pointer transition-all ' + (isHidden ? 'border-red-200 bg-red-50 opacity-60' : 'border-green-200 bg-green-50')}>
                          <input type="checkbox" checked={!isHidden}
                            onChange={() => setHiddenMenus(prev => prev.includes(item.key) ? prev.filter(k => k !== item.key) : [...prev, item.key])}
                            className="w-4 h-4" />
                          <span className="text-base">{item.icon}</span>
                          <span className="text-xs font-medium">{item.label}</span>
                        </label>
                      )
                    })}
                  </div>
                  {menuControlMsg && <p className="text-sm text-green-600">{menuControlMsg}</p>}
                  <button onClick={() => {
                    localStorage.setItem('hidden_menus', JSON.stringify(hiddenMenus))
                    window.dispatchEvent(new Event('menu-updated'))
                    setMenuControlMsg('✅ ' + t.menu_control_saved)
                    setTimeout(() => setMenuControlMsg(''), 2000)
                  }} className="w-full py-2.5 bg-blue-600 text-white rounded-xl text-sm font-medium">
                    💾 {t.btn_save}
                  </button>
                </div>
              )}

              {tab === 'roles' && (
                <div className="space-y-3">
                  <div className="flex justify-between items-center">
                    <p className="text-sm text-gray-500">{t.settings_role_title}</p>
                    <button onClick={() => setRoleModal({ name: '', permissions: [] })} className="px-3 py-2 bg-blue-600 text-white rounded-lg text-sm">{t.settings_role_add}</button>
                  </div>
                  {roles.map(r => (
                    <div key={r.id} className="border rounded-xl p-4 flex items-start justify-between">
                      <div>
                        <p className="font-bold text-gray-800">{r.name}</p>
                        <div className="flex flex-wrap gap-1 mt-2">
                          {(r.permissions || []).filter((p: string) => p !== 'dashboard').map((p: string) => (
                            <span key={p} className="text-xs bg-blue-100 text-blue-700 px-2 py-0.5 rounded-full">{ALL_PAGES.find(x => x.key === p)?.label || p}</span>
                          ))}
                        </div>
                      </div>
                      <div className="flex gap-2 ml-4">
                        <button onClick={() => setRoleModal({...r, permissions: r.permissions || []})} className="px-3 py-1 bg-yellow-500 text-white rounded text-xs">{t.settings_role_edit}</button>
                        <button onClick={() => deleteRole(r.id)} className="px-3 py-1 bg-red-500 text-white rounded text-xs">{t.settings_role_delete}</button>
                      </div>
                    </div>
                  ))}
                </div>
              )}

            </div>
          </div>
        </div>
      )}

      <ERPModal open={!!userModal}>{userModal && (
        <div className="fixed inset-0 bg-black/50 flex items-center justify-center z-[60] p-4">
          <div className="bg-white rounded-xl p-6 w-full max-w-md shadow-xl max-h-[90vh] overflow-y-auto">
            <h2 className="text-lg font-bold mb-4">{userModal.id ? t.settings_user_modal_edit : t.settings_user_modal_add}</h2>
            <div className="space-y-4">
              <div>
                <label className="block text-xs font-medium text-gray-700 mb-1">{t.settings_user_name}</label>
                <input type="text" value={userModal.full_name} onChange={e => setUserModal({...userModal, full_name: e.target.value})} className="w-full p-2 border rounded-lg text-sm" />
              </div>
              <div>
                <label className="block text-xs font-medium text-gray-700 mb-1">Login ဝင်ရန် Username{!['admin', 'owner'].includes(String(userModal.role || '').trim().toLowerCase()) ? ' *' : ''}</label>
                <input type="text" value={userModal.username || ''} onChange={e => setUserModal({...userModal, username: e.target.value})} className="w-full p-2 border rounded-lg text-sm" placeholder="ဥပမာ - staff, staff0001" autoCapitalize="none" autoCorrect="off" />
                <p className="text-xs text-gray-500 mt-1">ဒီ Username ကို Staff Login ဝင်ရာတွင် အသုံးပြုပါ။ Staff Name သည် စာရင်းနှင့် Accounting History တွင် လုပ်ဆောင်သူကို ဖော်ပြရန်သာ ဖြစ်ပြီး Name ဖြင့် Login ဝင်၍မရပါ။ Username သည် Company တစ်ခုအတွင်း မတူညီရပါ။</p>
              </div>
              {!userModal.id && (
                <p className="text-xs text-gray-500">
                  ဝန်ထမ်းအကောင့်ကို သိမ်းပြီးနောက် Settings → PIN tab မှာ PIN သတ်မှတ်ပေးပါ။
                </p>
              )}
              <div>
                <label className="block text-xs font-medium text-gray-700 mb-2">{t.settings_user_role}</label>
                <div className="flex gap-2 flex-wrap mb-3">
                  <button onClick={() => setUserModal({...userModal, role: 'Admin', role_id: null, permissions: ['all']})}
                    className={'px-3 py-1.5 rounded-lg text-xs font-medium border-2 transition-all ' + (String(userModal.role || '').trim().toLowerCase()==='admin' ? 'border-purple-500 bg-purple-50 text-purple-700' : 'border-gray-200 text-gray-600')}>
                    🔑 Admin
                  </button>
                  {roles.map((r:any) => (
                    <button key={r.id} onClick={() => setUserModal({...userModal, role: r.name, role_id: r.id, permissions: null})}
                      className={'px-3 py-1.5 rounded-lg text-xs font-medium border-2 transition-all ' + (userModal.role_id===r.id ? 'border-blue-500 bg-blue-50 text-blue-700' : 'border-gray-200 text-gray-600')}>
                      {r.name}
                    </button>
                  ))}
                </div>
                {userModal.role_id && userModal.permissions !== null && userModal.permissions !== undefined && (
                  <div className="mb-3 rounded-lg border border-amber-200 bg-amber-50 p-3">
                    <p className="text-xs text-amber-900">
                      ဤဝန်ထမ်းသည် Role Default Permission မဟုတ်ဘဲ သီးခြား Permission များကို အသုံးပြုနေသည်။ Role Permission ပြောင်းလဲမှုများသည် ဤဝန်ထမ်းထံ အလိုအလျောက် မသက်ရောက်ပါ။
                    </p>
                    <button
                      type="button"
                      onClick={() => setUserModal({ ...userModal, permissions: null })}
                      className="mt-2 rounded-md border border-amber-300 bg-white px-3 py-1.5 text-xs font-semibold text-amber-900 hover:bg-amber-100"
                    >
                      Role Default Permission သို့ ပြန်ထားမည်
                    </button>
                  </div>
                )}
                <div className={'grid grid-cols-2 gap-2 ' + (String(userModal.role || '').trim().toLowerCase()==='admin' ? 'opacity-40 pointer-events-none' : '')}>
                  {ALL_PAGES.map((p:any) => {
                    const perms = getEffectiveUserPermissions()
                    const checked = perms.includes('all') || perms.includes(p.key)
                    return (
                      <label key={p.key} className="flex items-center gap-2 p-2 border rounded-lg cursor-pointer hover:bg-gray-50">
                        <input type="checkbox" checked={checked}
                          onChange={() => {
                            const cur = getEffectiveUserPermissions()
                            const updated = cur.includes(p.key) ? cur.filter((x:string) => x !== p.key) : [...cur, p.key]
                            setUserModal({...userModal, permissions: updated})
                          }} className="w-4 h-4" />
                        <span className="text-xs">{p.label}</span>
                      </label>
                    )
                  })}
                </div>
              </div>
            </div>
            <div className="flex gap-2 mt-5">
              <button onClick={() => setUserModal(null)} className="flex-1 py-2 border rounded-lg text-sm">{t.cancel}</button>
              <button onClick={saveUser} disabled={userSaving} className="flex-1 py-2 bg-blue-600 text-white rounded-lg text-sm disabled:opacity-50">
                {userSaving ? t.settings_saving : '✅ ' + t.save}
              </button>
            </div>
          </div>
        </div>
      )}</ERPModal>

      <ERPModal open={!!roleModal}>{roleModal && (
        <div className="fixed inset-0 bg-black/50 flex items-center justify-center z-[60] p-4">
          <div className="bg-white rounded-xl p-6 w-full max-w-md shadow-xl max-h-[90vh] overflow-y-auto">
            <h3 className="font-bold text-lg mb-4">🔐 {roleModal.id ? t.settings_role_modal_edit : t.settings_role_modal_add}</h3>
            <div className="mb-4">
              <label className="block text-xs font-medium text-gray-700 mb-1">{t.settings_role_name}</label>
              <input type="text" value={roleModal.name} onChange={e => setRoleModal({...roleModal, name: e.target.value})} className="w-full p-2 border rounded-lg text-sm" />
            </div>
            <div className="mb-4">
              <label className="block text-xs font-medium text-gray-700 mb-2">{t.settings_role_permissions}</label>
              <div className="grid grid-cols-2 gap-2">
                {ALL_PAGES.map(p => (
                  <label key={p.key} className="flex items-center gap-2 p-2 border rounded-lg cursor-pointer hover:bg-gray-50">
                    <input type="checkbox" checked={(roleModal.permissions || []).includes(p.key)} onChange={() => togglePerm(p.key)} className="w-4 h-4" />
                    <span className="text-sm">{p.label}</span>
                  </label>
                ))}
              </div>
            </div>
            <div className="flex gap-2">
              <button onClick={() => setRoleModal(null)} className="flex-1 py-2 border rounded-lg text-sm">{t.cancel}</button>
              <button onClick={saveRole} disabled={roleSaving || !roleModal.name} className="flex-1 py-2 bg-blue-600 text-white rounded-lg text-sm disabled:opacity-50">
                {roleSaving ? t.settings_saving : '✅ ' + t.save}
              </button>
            </div>
          </div>
        </div>
      )}</ERPModal>

      {/* Logout Confirm */}
      {showLogout && (
        <div className="fixed inset-0 bg-black/50 flex items-center justify-center z-[70] p-4">
          <div className="bg-white rounded-2xl p-6 w-full max-w-sm shadow-2xl text-center">
            <div className="text-5xl mb-3">🚪</div>
            <h2 className="font-bold text-lg mb-2" style={{color:'var(--color-text)'}}>{t.logout_confirm}</h2>
            <p className="text-sm text-gray-400 mb-5">{t.logout_confirm_desc}</p>
            <div className="flex gap-3">
              <button onClick={() => setShowLogout(false)}
                className="flex-1 py-2.5 border-2 rounded-xl text-sm font-medium" style={{borderColor:'var(--color-border)',color:'var(--color-text)'}}>
                {t.cancel}
              </button>
              <button onClick={handleLogout}
                className="flex-1 py-2.5 bg-orange-500 text-white rounded-xl text-sm font-medium">
                🚪 {t.logout}
              </button>
            </div>
          </div>
        </div>
      )}

      {/* Delete Account Confirm */}
      {showDeleteAccount && (
        <div className="fixed inset-0 bg-black/50 flex items-center justify-center z-[70] p-4">
          <div className="bg-white rounded-2xl p-6 w-full max-w-sm shadow-2xl">
            <div className="text-center mb-4">
              <div className="text-5xl mb-3">⚠️</div>
              <h2 className="font-bold text-lg text-red-600">{t.delete_company}</h2>
              <p className="text-sm text-gray-500 mt-2">{t.delete_company_warning}</p>
              <p className="text-sm font-bold text-red-700 mt-2">{company?.name || '—'}</p>
            </div>
            <div className="mb-4 p-3 bg-red-50 rounded-xl border border-red-200 space-y-3">
              <div>
                <p className="text-xs text-red-600 font-medium mb-2">{t.type_company_name_to_confirm}</p>
                <input type="text" value={deleteCompanyConfirmText}
                  onChange={e => setDeleteCompanyConfirmText(e.target.value)}
                  className="w-full p-2 border border-red-300 rounded-lg text-sm"
                  placeholder={company?.name || ''} autoComplete="off" />
              </div>
              <div>
                <p className="text-xs text-red-600 font-medium mb-2">{t.type_delete_to_confirm}</p>
              <input type="text" value={deleteConfirmText}
                onChange={e => setDeleteConfirmText(e.target.value)}
                className="w-full p-2 border border-red-300 rounded-lg text-sm text-center font-bold tracking-widest"
                placeholder="DELETE" autoComplete="off" />
              </div>
            </div>
            <div className="flex gap-3">
              <button onClick={() => { setShowDeleteAccount(false); setDeleteConfirmText(''); setDeleteCompanyConfirmText('') }}
                className="flex-1 py-2.5 border-2 rounded-xl text-sm font-medium">
                {t.cancel}
              </button>
              <button onClick={handleDeleteAccount}
                disabled={deleteConfirmText !== 'DELETE' || !company?.name?.trim() || deleteCompanyConfirmText.trim() !== company.name.trim() || deleting}
                className="flex-1 py-2.5 bg-red-600 text-white rounded-xl text-sm font-medium disabled:opacity-40">
                {deleting ? t.deleting : '🗑️ ' + t.delete_company}
              </button>
            </div>
          </div>
        </div>
      )}

      <ConfirmModal open={confirmState.open} message={confirmState.msg}
        onConfirm={() => { hideConfirm(); confirmState.cb() }} onCancel={hideConfirm} />
    </AppLayout>
  )
}
