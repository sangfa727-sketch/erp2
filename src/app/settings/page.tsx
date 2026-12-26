'use client'
import ERPModal from '@/components/ui/ERPModal'
import Button from '@/components/ui/Button'
import Image from 'next/image'
import ERPSelect from '@/components/ui/ERPSelect'
import { useEffect, useRef, useState } from 'react'
import { createClient } from '@/lib/supabase'
import { getDb } from '@/lib/db'
import { toEnglishNumber } from '@/lib/utils'
import AppLayout from '@/components/layout/AppLayout'
import ConfirmModal from '@/components/ui/ConfirmModal'
import CurrencySettingsPanel from '@/components/settings/CurrencySettingsPanel'
import { useI18n } from '@/lib/i18n'
import { getCompanyId } from '@/lib/getCompanyId'
import { LogOut, Trash2, Mail, KeyRound, Lock, AlertTriangle, Building2, Users, Hash, Receipt, Ruler, Printer, Palette, Menu, ShieldCheck, Globe, Wifi, Sun, Moon, Landmark, LayoutDashboard, ShoppingCart, Package, Factory, PackagePlus, User, Store, ShoppingBag, Truck, Wallet, TrendingUp, Undo2, ArrowDownLeft, ArrowUpRight, Banknote, Settings, MessageCircle, Ticket, Clock, Bot, Contact } from 'lucide-react'
import type { LucideIcon } from 'lucide-react'
import { getAuthProfileContext, invalidateAuthProfileContext } from '@/lib/auth-profile-context'

const ADMIN_PERMISSION_TEMPLATES: Record<string, { label: string; permissions: string[] }> = {
  operations: { label: 'Operations Admin', permissions: ['pos','products','inventory','customers','suppliers','purchases','grn','shipments','sales_return','damaged_stock','employees'] },
  hr: { label: 'HR Admin', permissions: ['employees','hr_salary'] },
  finance: { label: 'Finance Admin', permissions: ['finance','expenses','reports','ar','ap','bank_accounts','money_flow'] },
  support: { label: 'Support Admin', permissions: ['support_chat','support_tickets','support_orders','support_contacts'] },
  custom: { label: 'Custom', permissions: [] },
}

const SPECIAL_ACTION_PERMISSIONS = [
  { key: 'purchase_currency_classify', label: 'Purchase Currency Classification' },
  { key: 'purchase_reconciliation_prepare', label: 'Purchase Reconciliation — Prepare' },
  { key: 'purchase_reconciliation_review', label: 'Purchase Reconciliation — Independent Review' },
]

const ALL_PAGES = [
  { key: 'pos', icon: ShoppingCart, label: 'POS' },
  { key: 'products', icon: Package, label: 'Products' },
  { key: 'inventory', icon: Factory, label: 'Inventory' },
  { key: 'customers', icon: User, label: 'Customers' },
  { key: 'suppliers', icon: Store, label: 'Suppliers' },
  { key: 'purchases', icon: ShoppingBag, label: 'Purchases' },
  { key: 'grn', icon: PackagePlus, label: 'GRN' },
  { key: 'shipments', icon: Truck, label: 'Shipments' },
  { key: 'expenses', icon: Wallet, label: 'Expenses' },
  { key: 'reports', icon: TrendingUp, label: 'Reports' },
  { key: 'audit_trail', icon: ShieldCheck, label: 'Audit Trail' },
  { key: 'sales_return', icon: Undo2, label: 'Sales Return' },
  { key: 'damaged_stock', icon: Trash2, label: 'Damaged Stock' },
  { key: 'ar', icon: ArrowDownLeft, label: 'Receivables (AR)' },
  { key: 'ap', icon: ArrowUpRight, label: 'Payables (AP)' },
  { key: 'bank_accounts', icon: Landmark, label: 'Bank Accounts' },
  { key: 'money_flow', icon: Banknote, label: 'Money Flow' },
  { key: 'finance', icon: Banknote, label: 'Finance Operations (FX)' },
  { key: 'employees', icon: Users, label: 'Employees' },
  { key: 'hr_salary', icon: Banknote, label: 'HR Salary & Payroll' },
  { key: 'settings', icon: Settings, label: 'Settings' },
  { key: 'support_chat', icon: MessageCircle, label: 'Support Chat' },
  { key: 'support_tickets', icon: Ticket, label: 'Support Tickets' },
  { key: 'support_orders', icon: Clock, label: 'Support Orders' },
  { key: 'support_ai', icon: Bot, label: 'Support AI Config' },
  { key: 'support_contacts', icon: Contact, label: 'Support Contacts' },
]

const getCompanyLogoStoragePath = (logoUrl: string | null | undefined, companyId: string) => {
  if (!logoUrl || !companyId) return null
  try {
    const url = new URL(logoUrl)
    const marker = '/storage/v1/object/public/company-logos/'
    const markerIndex = url.pathname.indexOf(marker)
    if (markerIndex < 0) return null
    const objectPath = decodeURIComponent(url.pathname.slice(markerIndex + marker.length))
    // Only delete the flat, company-prefixed object keys used by this feature.
    if (!objectPath || objectPath.includes('..') || objectPath.startsWith('/') || !objectPath.startsWith(`${companyId}.`)) return null
    return objectPath
  } catch {
    return null
  }
}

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
    localStorage.setItem('erp_manual_logout', '1')
    window.dispatchEvent(new CustomEvent('erp_manual_logout_started'))
    try {
      const { error } = await supabase.auth.signOut()
      if (error) {
        const { error: localError } = await supabase.auth.signOut({ scope: 'local' })
        if (localError) throw localError
      }
      // Keep the marker until /login mounts; SIGNED_OUT must not activate PIN lock.
      window.location.replace('/login')
    } catch (error) {
      console.error('[Settings] sign-out failed:', error)
      localStorage.removeItem('erp_manual_logout')
      window.dispatchEvent(new CustomEvent('erp_manual_logout_failed'))
      setMsg('✗ အကောင့်ထွက်၍မရပါ။ ပြန်ကြိုးစားပါ။')
    }
  }

  const handleDeleteAccount = async () => {
    if (deleteConfirmText !== 'DELETE' || !company?.name?.trim() || deleteCompanyConfirmText.trim() !== company.name.trim()) return
    setDeleting(true)
    try {
      // Single secure RPC call - deletes everything including auth.users
      const { error } = await supabase.rpc('fn_delete_own_account')
      if (error) {
        setMsg('✗ ' + error.message)
        setDeleting(false)
        return
      }
      // Clear local storage
      localStorage.clear()
      document.cookie = 'staff_session=; path=/; max-age=0'
      window.location.replace('/login')
    } catch (e: any) {
      setMsg('✗ ' + e.message)
      setDeleting(false)
    }
  }
  const [msg, setMsg] = useState('')
  const [fetchError, setFetchError] = useState('')
  const [settingsLoading, setSettingsLoading] = useState(true)
  // The card grid shows skeletons only until the first load resolves. Later
  // refetches (after saving a user, UOM, role, ...) must not flip the grid
  // back to skeletons — the revealed cards stay put for a smooth transition.
  const [cardsRevealed, setCardsRevealed] = useState(false)
  const settingsLoadRequestRef = useRef(0)
  const actorContextLoadedRef = useRef(false)
  const [confirmState, setConfirmState] = useState<{open:boolean;msg:string;cb:()=>void}>({open:false,msg:'',cb:()=>{}})
  const showConfirm = (msg: string, cb: ()=>void) => setConfirmState({open:true,msg,cb})
  const hideConfirm = () => setConfirmState(s=>({...s,open:false}))

  const [company, setCompany] = useState<any>(null)
  const [logoUploading, setLogoUploading] = useState(false)
  const [logoRemoving, setLogoRemoving] = useState(false)
  const [logoPreviewUrl, setLogoPreviewUrl] = useState<string | null>(null)
  const [logoCleanupPaths, setLogoCleanupPaths] = useState<string[]>([])
  useEffect(() => () => {
    if (logoPreviewUrl?.startsWith('blob:')) URL.revokeObjectURL(logoPreviewUrl)
  }, [logoPreviewUrl])
  const [actorIsOwner, setActorIsOwner] = useState(false)
  const [actorIsAdmin, setActorIsAdmin] = useState(false)
  const [actorPermissions, setActorPermissions] = useState<string[]>([])
  const [actorAssignedPermissions, setActorAssignedPermissions] = useState<string[]>([])
  const [actorPermissionCeiling, setActorPermissionCeiling] = useState<string[]>([])
  const [ceilingSaving, setCeilingSaving] = useState(false)
  const [activeAdminCount, setActiveAdminCount] = useState<number | null>(null)
  const [compSaving, setCompSaving] = useState(false)
  const [timezoneSaving, setTimezoneSaving] = useState(false)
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
    { id: 'company', icon: Building2, label: t.company },
    { id: 'currency', icon: Globe, label: 'Currency & Exchange Rates' },
    { id: 'users', icon: Users, label: t.staff },
    { id: 'pin', icon: Hash, label: t.pin },
    { id: 'receipt', icon: Receipt, label: t.receipt },
    { id: 'uom', icon: Ruler, label: t.uom },
    { id: 'printer', icon: Printer, label: t.printer },
    { id: 'appearance', icon: Palette, label: t.appearance },
    { id: 'menu_control', icon: Menu, label: t.menu_control },
    { id: 'roles', icon: ShieldCheck, label: t.role_management },
  ]
  const canManageStaff = actorIsOwner || (actorIsAdmin && actorPermissions.includes('employees'))
  const canAssignPermission = (permission: string) => actorIsOwner || (actorIsAdmin && (actorPermissions.includes('all') || actorPermissions.includes(permission)))
  const getPermissionLabel = (key: string) => {
    const localizedLabel = (t as any)[key]
    return localizedLabel || ALL_PAGES.find(page => page.key === key)?.label || key
  }

  const canManageFxRates = actorIsOwner || actorPermissions.includes('finance') || actorPermissions.includes('all')
  const visibleTabs = TABS.filter(tab => {
    if (tab.id === 'currency') return actorIsOwner || canManageFxRates
    if (['users', 'pin', 'roles'].includes(tab.id)) return canManageStaff
    // Admins who can open Settings only through the employees exception must not
    // inherit access to company, receipt, printer, UOM, appearance, or menu controls.
    if (actorIsAdmin && !actorPermissions.includes('settings')) return false
    return true
  })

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
      setPrinterMsg(error ? '✗ ' + error.message : '✓ ' + t.save)
    } else {
      const { data, error } = await supabase.from('printer_settings').insert(payload).select().maybeSingle()
      if (data) setPrinter(data)
      setPrinterMsg(error ? '✗ ' + error.message : '✓ ' + t.save)
    }
    localStorage.setItem('print_size', printer.paper_size || 'receipt')
    setPrinterSaving(false); setTimeout(() => setPrinterMsg(''), 3000)
  }

  const fetchAll = async (requestedTab: string | null = tab) => {
    const requestId = ++settingsLoadRequestRef.current
    setSettingsLoading(true)
    try {
      setFetchError('')
      const cid = await getCompanyId()
      if (requestId !== settingsLoadRequestRef.current) return
      if (!cid) throw new Error('Company context is unavailable')

      if (!actorContextLoadedRef.current) {
        const actorContext = await getAuthProfileContext(true)
        if (requestId !== settingsLoadRequestRef.current) return
        setActorIsOwner(actorContext?.isOwner === true)
        setActorIsAdmin(actorContext?.isAdmin === true)
        setActorPermissions(Array.isArray(actorContext?.permissions) ? actorContext.permissions : [])
        setActorAssignedPermissions(Array.isArray(actorContext?.assignedPermissions) ? actorContext.assignedPermissions : [])
        setActorPermissionCeiling(Array.isArray(actorContext?.permissionCeiling) ? actorContext.permissionCeiling : [])
        actorContextLoadedRef.current = true
      }

      const supabaseClient = createClient()
      const companyQuery = supabaseClient.from('companies').select('*').eq('id', cid).maybeSingle()

      // Load only the data needed by the opened Settings tab. Fetch the
      // company record in parallel with tab-specific data to avoid serial waits.
      if (requestedTab && ['users', 'pin', 'roles'].includes(requestedTab)) {
        const [companyRes, usrsRes, rolesRes, templateRes] = await Promise.all([
          companyQuery,
          supabaseClient.from('profiles').select('id,full_name,username,role,role_id,permissions,auth_user_id,is_active,company_id').eq('company_id', cid).eq('is_deleted', false).order('full_name'),
          supabaseClient.from('roles').select('*').or(`company_id.is.null,company_id.eq.${cid}`).order('name'),
          supabaseClient.from('profiles').select('id,admin_permission_template').eq('company_id', cid).eq('is_deleted', false),
        ])
        if (companyRes.error) throw companyRes.error
        if (usrsRes.error) throw usrsRes.error
        if (rolesRes.error) throw rolesRes.error
        if (requestId !== settingsLoadRequestRef.current) return
        setCompany(companyRes.data)
        let profileRows = usrsRes.data || []
        // Keep the existing Staff list usable on Preview environments where the
        // optional permission-template migration has not been applied yet.
        if (!templateRes?.error && Array.isArray(templateRes?.data)) {
          const templateById = new Map(templateRes.data.map((row: any) => [row.id, row.admin_permission_template]))
          profileRows = profileRows.map((row: any) => ({ ...row, admin_permission_template: templateById.get(row.id) || 'custom' }))
        } else {
          profileRows = profileRows.map((row: any) => ({ ...row, admin_permission_template: 'custom' }))
        }
        setUsers(profileRows)
        setRoles(rolesRes.data || [])
      } else if (requestedTab === 'uom') {
        const [companyRes, uomRes] = await Promise.all([
          companyQuery,
          supabaseClient.from('uom').select('*').or(`company_id.is.null,company_id.eq.${cid}`).order('name'),
        ])
        if (companyRes.error) throw companyRes.error
        if (uomRes.error) throw uomRes.error
        if (requestId !== settingsLoadRequestRef.current) return
        setCompany(companyRes.data)
        setUoms(uomRes.data || [])
      } else if (requestedTab === 'printer') {
        const [companyRes, printerRes] = await Promise.all([
          companyQuery,
          supabaseClient.from('printer_settings').select('*').eq('company_id', cid).maybeSingle(),
        ])
        if (companyRes.error) throw companyRes.error
        if (printerRes.error) throw printerRes.error
        if (requestId !== settingsLoadRequestRef.current) return
        setCompany(companyRes.data)
        if (printerRes.data) setPrinter(printerRes.data)
      } else if (requestedTab === 'receipt') {
        const [companyRes, receiptRes] = await Promise.all([
          companyQuery,
          supabaseClient.from('receipt_settings').select('*').eq('company_id', cid).maybeSingle(),
        ])
        if (companyRes.error) throw companyRes.error
        if (receiptRes.error) throw receiptRes.error
        if (requestId !== settingsLoadRequestRef.current) return
        setCompany(companyRes.data)
        const receiptData = receiptRes.data
        if (receiptData) {
          setReceipt(prev => ({
            ...prev,
            ...(receiptData.header !== undefined && { header: receiptData.header }),
            ...(receiptData.footer !== undefined && { footer: receiptData.footer }),
            ...(receiptData.show_logo !== undefined && { show_logo: receiptData.show_logo }),
            ...(receiptData.shop_name !== undefined && { shop_name: receiptData.shop_name }),
            ...(receiptData.shop_address !== undefined && { shop_address: receiptData.shop_address }),
            ...(receiptData.shop_phone !== undefined && { shop_phone: receiptData.shop_phone }),
            ...(receiptData.footer_text !== undefined && { footer_text: receiptData.footer_text }),
          } as any))
        }
      } else {
        const { data, error } = await companyQuery
        if (error) throw error
        if (requestId !== settingsLoadRequestRef.current) return
        setCompany(data)
        if (requestedTab === 'company') {
          const { data: adminProfiles, error: adminProfilesError } = await supabaseClient
            .from('profiles')
            .select('role,is_active,is_deleted')
            .eq('company_id', cid)
          if (adminProfilesError) throw adminProfilesError
          if (requestId !== settingsLoadRequestRef.current) return
          setActiveAdminCount((adminProfiles || []).filter((profile: any) =>
            String(profile.role || '').trim().toLowerCase() === 'admin'
            && profile.is_active !== false
            && profile.is_deleted !== true
          ).length)
        }
      }
    } catch (e) {
      if (requestId !== settingsLoadRequestRef.current) return
      console.error('Settings load failed', e)
      setFetchError('Settings ကို load လုပ်၍မရပါ။ ပြန်ကြိုးစားပါ။')
    } finally {
      if (requestId === settingsLoadRequestRef.current) {
        setSettingsLoading(false)
        setCardsRevealed(true)
      }
    }
  }

  const openTab = (nextTab: string) => {
    setTab(nextTab)
    void fetchAll(nextTab)
  }

  useEffect(() => {
    void fetchAll(null)
    return () => { settingsLoadRequestRef.current += 1 }
  }, [])
  useEffect(() => {
    if (!tab) return
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') setTab(null) }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [tab])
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

  const saveAdminCeiling = async () => {
    if (!actorIsOwner || ceilingSaving || !company?.id) return
    setCeilingSaving(true)
    setMsg('')
    try {
      const ceiling = Array.isArray(company.admin_permission_ceiling)
        ? company.admin_permission_ceiling.filter((permission: unknown): permission is string =>
            typeof permission === 'string' && permission !== 'all' && permission !== 'dashboard'
          )
        : []
      const { data, error } = await supabase.from('companies')
        .update({ admin_permission_ceiling: ceiling })
        .eq('id', company.id)
        .select('id,admin_permission_ceiling')
        .maybeSingle()
      if (error || !data) throw error || new Error('Permission Ceiling သိမ်းဆည်းမှုကို အတည်မပြုနိုင်ပါ')
      setCompany((current: any) => ({ ...current, admin_permission_ceiling: data.admin_permission_ceiling }))
      invalidateAuthProfileContext()
      actorContextLoadedRef.current = false
      window.dispatchEvent(new Event('permissions-updated'))
      setMsg('✓ Admin Permission Ceiling သိမ်းဆည်းပြီးပါပြီ')
    } catch (error) {
      console.error('[Settings] Admin ceiling update failed:', error)
      const reason = error instanceof Error ? error.message : 'Unknown database error'
      setMsg(`✗ Admin Permission Ceiling မသိမ်းနိုင်ပါ: ${reason}`)
    } finally {
      setCeilingSaving(false)
    }
  }

  const saveCompany = async () => {
    if (compSaving || !company?.id) return
    setCompSaving(true)
    setMsg('')
    try {
      const { data: savedCompany, error } = await supabase.from('companies').update({
        name: company.name, address: company.address, phone: company.phone,
        email: company.email, allow_price_edit: company.allow_price_edit || false,
        logo_url: company.logo_url || null,
      }).eq('id', company.id).select('id').maybeSingle()
      if (error) throw error
      if (!savedCompany?.id) throw new Error('Company update could not be confirmed')
      // Clean up only old, company-prefixed logo objects after the DB points at
      // the new logo. A cleanup failure must not undo the saved company profile.
      const currentLogoPath = getCompanyLogoStoragePath(company.logo_url, company.id)
      const staleLogoPaths = logoCleanupPaths.filter(path => path !== currentLogoPath)
      if (staleLogoPaths.length) {
        const { error: cleanupError } = await supabase.storage.from('company-logos').remove(staleLogoPaths)
        if (cleanupError) {
          setMsg('✓ Company အချက်အလက် သိမ်းပြီးပါပြီ။ Logo အဟောင်း Storage cleanup မအောင်မြင်ပါ။')
        } else {
          setLogoCleanupPaths([])
          setMsg('✓ ' + t.save)
        }
      } else {
        setLogoCleanupPaths([])
        setMsg('✓ ' + t.save)
      }
      // Sidebar caches the company profile by company ID. Notify only after DB confirmation.
      window.dispatchEvent(new CustomEvent('company-updated'))
    } catch (error) {
      console.error('[Settings] company update failed:', error)
      setMsg('ကုမ္ပဏီအချက်အလက် သိမ်းဆည်း၍မရပါ။ ပြန်ကြိုးစားပါ။')
    } finally {
      setCompSaving(false)
      window.setTimeout(() => setMsg(''), 2000)
    }
  }

  const saveCompanyTimezone = async () => {
    if (!actorIsOwner || timezoneSaving || !company?.id) return
    const requestedTimezone = String(company.accounting_timezone || '').trim()
    setTimezoneSaving(true)
    setMsg('')
    try {
      const { data, error } = await supabase.rpc('rpc_owner_set_company_timezone', {
        p_timezone: requestedTimezone,
      })
      if (error) throw error
      if (data?.success !== true || data?.accounting_timezone !== requestedTimezone) {
        throw new Error('Database က Company Timezone ပြောင်းလဲမှုကို အတည်မပြုနိုင်ပါ။')
      }
      setCompany((current: any) => ({ ...current, accounting_timezone: data.accounting_timezone }))
      window.dispatchEvent(new CustomEvent('company-updated'))
      setMsg('✓ Accounting Timezone သိမ်းဆည်းပြီးပါပြီ')
    } catch (error) {
      const reason = error instanceof Error ? error.message : 'Unknown database error'
      console.error('[Settings] accounting timezone update failed:', error)
      setMsg('✗ Accounting Timezone မသိမ်းနိုင်ပါ: ' + reason)
    } finally {
      setTimezoneSaving(false)
    }
  }

  const saveUser = async () => {
    if (!userModal) return
    setUserSaving(true)
    setMsg('')
    const u = userModal
    const requestedPin = String(u.pin || '').trim()
    const pinConfirmation = String(u.pin_confirmation || '').trim()
    const normalizedUsername = String(u.username || '').trim().toLowerCase()
    const requiresUsername = true
    if (requiresUsername && !normalizedUsername) {
      setMsg('✗ Staff Login ဝင်ရန် Username မဖြစ်မနေ ထည့်ပေးပါ။')
      setUserSaving(false)
      return
    }
    if (normalizedUsername && !/^[a-z0-9][a-z0-9._-]{0,49}$/.test(normalizedUsername)) {
      setMsg('✗ Username သည် အင်္ဂလိပ်အက္ခရာ၊ ဂဏန်း၊ dot, underscore, hyphen များဖြင့် ၁ မှ ၅၀ လုံး ဖြစ်ရမည်။')
      setUserSaving(false)
      return
    }
    if ((!u.id || requestedPin) && !/^\d{4}$/.test(requestedPin)) {
      setMsg('✗ PIN သည် ဂဏန်း ၄ လုံး ဖြစ်ရမည်။')
      setUserSaving(false)
      return
    }
    if (requestedPin !== pinConfirmation) {
      setMsg('✗ PIN နှင့် အတည်ပြု PIN မကိုက်ညီပါ။')
      setUserSaving(false)
      return
    }
    try {
      const companyId = company?.id || await getCompanyId()
      if (!companyId) {
        setMsg('✗ Company context မရရှိပါ')
        return
      }

      const ownerManagingAdmin = actorIsOwner && String(u.role || '').trim().toLowerCase() === 'admin'

      let savedProfileId = u.id || null
      if (u.id) {
        const { data, error } = await supabase.from('profiles').update({
          full_name: (u.full_name || '').trim(),
          username: normalizedUsername || null,
          role: u.role,
          role_id: u.role_id || null,
          ...(!ownerManagingAdmin ? { permissions: Array.isArray(u.permissions) ? u.permissions.filter((permission: string) => permission !== 'dashboard') : (u.permissions ?? null) } : {}),
          ...(String(u.role || '').trim().toLowerCase() === 'admin' ? { admin_permission_template: u.admin_permission_template || 'custom' } : {}),
        }).eq('id', u.id).eq('company_id', companyId).select('id').maybeSingle()
        if (error) {
          setMsg('✗ Staff data မသိမ်းနိုင်ပါ: ' + error.message)
          return
        }
        if (!data?.id) {
          setMsg('✗ Staff record မပြောင်းလဲပါ။ Company/Profile ကို ပြန်စစ်ပါ။')
          return
        }
        savedProfileId = data.id
      } else {
        const { data, error } = await supabase.from('profiles').insert({
          company_id: companyId,
          full_name: (u.full_name || '').trim(),
          username: normalizedUsername || null,
          role: u.role,
          role_id: u.role_id || null,
          permissions: ownerManagingAdmin ? [] : (Array.isArray(u.permissions) ? u.permissions.filter((permission: string) => permission !== 'dashboard') : (u.permissions ?? null)),
          ...(String(u.role || '').trim().toLowerCase() === 'admin' ? { admin_permission_template: u.admin_permission_template || 'custom' } : {}),
          // Omit auth_user_id entirely: authenticated INSERT is intentionally
          // limited to non-secret columns; the trusted server links Auth later.
        }).select('id').single()
        if (error) {
          setMsg('✗ Staff account မဖန်တီးနိုင်ပါ: ' + error.message)
          return
        }
        if (!data?.id) {
          setMsg('✗ Staff account အသစ်၏ Database record ကို အတည်မပြုနိုင်ပါ။')
          return
        }
        savedProfileId = data.id
      }
      // Profile creation and PIN/permission RPCs are separate requests. Keep the
      // created ID in the modal so a later RPC failure can be retried as an update
      // instead of inserting a duplicate Staff/Admin profile.
      if (!u.id && savedProfileId) setUserModal({ ...u, id: savedProfileId })
      if (ownerManagingAdmin) {
        if (!savedProfileId) throw new Error('Admin profile ID မရရှိပါ')
        const { data: permissionResult, error: permissionError } = await supabase.rpc('rpc_owner_set_admin_permissions', {
          p_profile_id: savedProfileId,
          p_permissions: Array.isArray(u.permissions) ? u.permissions.filter((permission: string) => permission !== 'dashboard') : [],
        })
        if (permissionError) throw new Error('Admin Permission မသိမ်းနိုင်ပါ: ' + permissionError.message)
        if (permissionResult?.success !== true || permissionResult?.profile_id !== savedProfileId) {
          throw new Error('Database က Admin Permission ပြောင်းလဲမှုကို အတည်မပြုနိုင်ပါ။')
        }
        if (Array.isArray(permissionResult.admin_permission_ceiling)) {
          setCompany((current: any) => ({ ...current, admin_permission_ceiling: permissionResult.admin_permission_ceiling }))
        }
      }
      if (requestedPin) {
        if (!savedProfileId) throw new Error('Staff profile ID မရရှိပါ')
        const { data: pinResult, error: pinError } = await supabase.rpc('set_staff_pin', {
          p_profile_id: savedProfileId,
          p_pin: requestedPin,
        })
        if (pinError) throw new Error('PIN မသိမ်းနိုင်ပါ: ' + pinError.message)
        if (pinResult?.success !== true || pinResult?.profile_id !== savedProfileId) {
          throw new Error('Database က PIN ပြောင်းလဲမှုကို အတည်မပြုနိုင်ပါ။')
        }
      }
      invalidateAuthProfileContext()
      actorContextLoadedRef.current = false
      window.dispatchEvent(new Event('permissions-updated'))
      // Update the visible Staff list locally. A full Settings refetch previously
      // reloaded seven unrelated datasets after every save and made account
      // creation feel slow even after the database writes had completed.
      // Never copy the PIN fields into the visible profile list or React state.
      const safeUserFields = { ...u }
      delete safeUserFields.pin
      delete safeUserFields.pin_confirmation
      const savedUser = {
        ...safeUserFields,
        id: savedProfileId,
        company_id: companyId,
        full_name: (u.full_name || '').trim(),
        username: normalizedUsername,
        role: u.role,
        role_id: u.role_id || null,
        permissions: ownerManagingAdmin
          ? (Array.isArray(u.permissions) ? u.permissions.filter((permission: string) => permission !== 'dashboard') : [])
          : (Array.isArray(u.permissions) ? u.permissions.filter((permission: string) => permission !== 'dashboard') : (u.permissions ?? null)),
        ...(String(u.role || '').trim().toLowerCase() === 'admin' ? { admin_permission_template: u.admin_permission_template || 'custom' } : {}),
        is_active: u.is_active !== false,
        is_deleted: false,
      }
      setUsers(current => {
        const existingIndex = current.findIndex(profile => profile.id === savedProfileId)
        if (existingIndex < 0) return [...current, savedUser].sort((a, b) => String(a.full_name || '').localeCompare(String(b.full_name || '')))
        return current.map(profile => profile.id === savedProfileId ? { ...profile, ...savedUser } : profile)
      })
      setMsg(u.id ? '✓ Admin/Staff Permission များ သိမ်းဆည်းပြီးပါပြီ။' : '✓ ဝန်ထမ်းအကောင့် ဖန်တီးပြီးပါပြီ။ PIN သတ်မှတ်ပြီးပါပြီ။')
      setUserModal(null)
    } catch (error) {
      const reason = error instanceof Error ? error.message : 'လုပ်ဆောင်မှု မအောင်မြင်ပါ'
      console.error('[Settings] user/profile permission save failed:', error)
      setMsg('✗ ' + reason)
    } finally {
      setUserSaving(false)
    }
  }
  const deleteUser = (id: string) => {
    showConfirm(t.delete_staff_confirm, async () => {
      setMsg('')
      try {
        const { data, error } = await supabase.from('profiles')
          .delete()
          .eq('id', id)
          .eq('company_id', company?.id)
          .select('id')
          .maybeSingle()
        if (error) throw error
        if (!data?.id) {
          throw new Error('Profile ကို ဖျက်မရပါ။ လုပ်ပိုင်ခွင့်နှင့် Company ကို ပြန်စစ်ပါ။')
        }
        // The database lifecycle trigger recomputes the Admin ceiling in the
        // same transaction as the profile deletion; refresh the displayed value.
        invalidateAuthProfileContext()
        actorContextLoadedRef.current = false
        window.dispatchEvent(new Event('permissions-updated'))
        await fetchAll()
        setMsg('✓ Staff/Admin profile ကို ဖျက်ပြီး Permission များ ပြန်လည်စစ်ဆေးပြီးပါပြီ။')
      } catch (error) {
        const reason = error instanceof Error ? error.message : 'Unknown database error'
        setMsg('✗ Profile ဖျက်၍မရပါ: ' + reason)
      }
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
        setMsg('✗ Company context မရရှိပါ')
        return
      }
      if (String(r.name || '').trim().toLowerCase() === 'admin') {
        setMsg('✗ Admin သည် သီးခြား System Role ဖြစ်သောကြောင့် Role Template အဖြစ် ဖန်တီး/ပြင်ဆင်၍မရပါ။')
        return
      }
      if (r.id) {
        const { data, error } = await supabase.from('roles')
          .update({ name: r.name.trim(), permissions: (r.permissions || []).filter((permission: string) => permission !== 'dashboard') })
          .eq('id', r.id).eq('company_id', companyId).select('id').maybeSingle()
        if (error) {
          setMsg('✗ Role Permission မသိမ်းနိုင်ပါ: ' + error.message)
          return
        }
        if (!data?.id) {
          setMsg('✗ Role record မပြောင်းလဲပါ။ Company/Role ကို ပြန်စစ်ပါ။')
          return
        }
      } else {
        const { data, error } = await supabase.from('roles')
          .insert({ company_id: companyId, name: r.name.trim(), permissions: (r.permissions || []).filter((permission: string) => permission !== 'dashboard') })
          .select('id').single()
        if (error) {
          setMsg('✗ Role အသစ် မဖန်တီးနိုင်ပါ: ' + error.message)
          return
        }
        if (!data?.id) {
          setMsg('✗ Role အသစ်၏ Database record ကို အတည်မပြုနိုင်ပါ။')
          return
        }
      }
      invalidateAuthProfileContext()
      actorContextLoadedRef.current = false
      window.dispatchEvent(new Event('permissions-updated'))
      setRoleModal(null)
      await fetchAll()
      setMsg('✓ Role Permission သိမ်းဆည်းပြီးပါပြီ။')
    } catch (error) {
      setMsg('✗ ' + (error instanceof Error ? error.message : 'Role သိမ်းဆည်းမှု မအောင်မြင်ပါ'))
    } finally {
      setRoleSaving(false)
    }
  }

  const deleteRole = (id: string) => {
    showConfirm(t.delete_role_confirm, async () => {
      try {
        const companyId = await getCompanyId()
        if (!companyId) {
          setMsg('✗ Company ကို အတည်မပြုနိုင်ပါ။ Role မဖျက်ခဲ့ပါ။')
          return
        }

        const { data, error } = await supabase.from('roles')
          .delete()
          .eq('id', id)
          .eq('company_id', companyId)
          .select('id')
          .maybeSingle()

        if (error) throw error
        if (!data?.id) {
          setMsg('✗ Role ကို မဖျက်နိုင်ပါ။ အသုံးပြုနေခြင်း သို့မဟုတ် ခွင့်ပြုချက်မရှိခြင်း ဖြစ်နိုင်သည်။')
          return
        }

        invalidateAuthProfileContext()
        actorContextLoadedRef.current = false
        window.dispatchEvent(new Event('permissions-updated'))
        await fetchAll()
        setMsg('✓ Role ကို ဖျက်ပြီးပါပြီ။')
      } catch (error) {
        setMsg('✗ Role ဖျက်ခြင်း မအောင်မြင်ပါ: ' + (error instanceof Error ? error.message : 'မသိရှိသော Database Error'))
      }
    })
  }

  // Admin is a reserved system role, not a company-defined Role Template.
  const selectableRoles = roles
    .filter((role: any) => String(role.name || '').trim().toLowerCase() !== 'admin')
    .filter((role: any) => actorIsOwner || (
      actorIsAdmin &&
      Array.isArray(role.permissions) &&
      role.permissions.every((permission: unknown) =>
        typeof permission === 'string' &&
        (permission === 'dashboard' || actorPermissions.includes(permission))
      )
    ))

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
        setPinMsg('✗ PIN မသိမ်းနိုင်ပါ: ' + error.message)
      } else if (data?.success !== true || data?.profile_id !== pinUser) {
        setPinMsg('✗ Database က PIN ပြောင်းလဲမှုကို အတည်မပြုနိုင်ပါ။')
      } else {
        setPinMsg('✓ PIN ပြောင်းလဲပြီး Database တွင် သိမ်းဆည်းပြီးပါပြီ။')
      }
    } catch (error) {
      setPinMsg('✗ ' + (error instanceof Error ? error.message : 'PIN သိမ်းဆည်းမှု မအောင်မြင်ပါ'))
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
          <h1 className="text-2xl font-bold text-[var(--color-text)]">{t.settings_title}</h1>
          <div className="flex items-center gap-2">
            {/* Logout button */}
            <button onClick={() => setShowLogout(true)}
              className="flex items-center gap-1.5 px-3 py-2 md:px-4 rounded-xl text-sm font-medium transition-all active:scale-95 border-[1.5px] border-warning-border text-warning bg-transparent hover:bg-warning-bg">
              <LogOut className="w-4 h-4" />
              <span className="hidden sm:inline">{t.logout}</span>
            </button>
            {/* Company deletion is an Owner-only destructive operation. */}
            {actorIsOwner && (
              <button onClick={() => { setDeleteConfirmText(''); setDeleteCompanyConfirmText(''); setShowDeleteAccount(true) }}
                className="flex items-center gap-1.5 px-3 py-2 md:px-4 rounded-xl text-sm font-medium transition-all active:scale-95 border-[1.5px] border-danger-border text-danger bg-transparent hover:bg-danger-bg">
                <Trash2 className="w-4 h-4" />
                <span className="hidden sm:inline">{t.delete_company}</span>
              </button>
            )}
          </div>
        </div>
        {actorIsAdmin && (
          <section aria-label="Admin လုပ်ပိုင်ခွင့်အခြေအနေ" className="mb-5 rounded-xl border border-violet-200 bg-violet-50/60 p-4 space-y-3">
            <div>
              <h2 className="text-sm font-bold text-violet-950">သင့် Admin အကောင့်၏ လုပ်ပိုင်ခွင့်များ</h2>
              <p className="mt-1 text-xs text-violet-800">Owner က သတ်မှတ်ထားသော Ceiling နှင့် သင့်အကောင့်သို့ ပေးအပ်ထားသော Permission နှစ်ခုလုံးကို ဖြတ်သန်းပြီး လက်ရှိအသုံးပြုနိုင်သည့် လုပ်ဆောင်ချက်များဖြစ်သည်။</p>
            </div>
            <div>
              <p className="mb-2 text-xs font-semibold text-violet-900">လက်ရှိ အသုံးပြုနိုင်သည်</p>
              <div className="flex flex-wrap gap-2">
                {actorPermissions.filter((key) => key !== 'dashboard' && key !== 'all').map((key) => (
                  <span key={key} className="rounded-full border border-violet-200 bg-white px-3 py-1 text-xs font-medium text-violet-950">{getPermissionLabel(key)}</span>
                ))}
                {actorPermissions.filter((key) => key !== 'dashboard' && key !== 'all').length === 0 && (
                  <span className="text-xs text-violet-800">Dashboard သာ အသုံးပြုနိုင်ပါသည်။</span>
                )}
              </div>
            </div>
            <details className="border-t border-violet-200 pt-2">
              <summary className="cursor-pointer text-xs font-medium text-violet-900">သတ်မှတ်ပေးထားသော Permission နှင့် Ceiling ကန့်သတ်ချက်ကို ကြည့်ရန်</summary>
              <div className="mt-3 space-y-2">
                <div>
                  <p className="mb-1 text-xs font-semibold text-violet-900">Admin အကောင့်သို့ ပေးအပ်ထားသော Permission</p>
                  <p className="text-xs text-violet-800">{actorAssignedPermissions.filter(key => key !== 'dashboard' && key !== 'all').map(getPermissionLabel).join('၊ ') || 'မရှိသေးပါ'}</p>
                </div>
                <div>
                  <p className="mb-1 text-xs font-semibold text-violet-900">Owner သတ်မှတ်ထားသော Permission Ceiling</p>
                  <p className="text-xs text-violet-800">{actorPermissionCeiling.map(getPermissionLabel).join('၊ ') || 'ခွင့်ပြုထားသော Module မရှိသေးပါ'}</p>
                </div>
                <p className="text-xs text-violet-800">လက်ရှိအသုံးပြုနိုင်သည့်စာရင်းသည် Admin ကိုယ်တိုင်ရရှိထားသော Permission နှင့် Owner သတ်မှတ်ထားသော Ceiling နှစ်ခုလုံး၏ ဆုံချက်ဖြစ်သည်။</p>
              </div>
            </details>
          </section>
        )}
        {fetchError && <div role="alert" className="mb-4 rounded-xl border border-danger-border bg-danger-bg px-4 py-3 text-sm text-danger">{fetchError}</div>}
        {settingsLoading && !cardsRevealed ? (
          <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 gap-4" role="status" aria-live="polite" aria-label="Settings အချက်အလက်များ ဖတ်နေသည်" aria-busy="true">
            {Array.from({ length: 9 }, (_, index) => (
              <div key={index} className="min-h-[132px] rounded-2xl border-2 border-line bg-surface-1 p-5 flex flex-col items-center justify-center gap-3">
                <div className="h-8 w-8 rounded-lg bg-surface-3 animate-pulse" />
                <div className="h-3 w-20 max-w-full rounded bg-surface-3 animate-pulse" />
                <div className="h-2 w-14 rounded bg-surface-3 animate-pulse" />
              </div>
            ))}
            <p className="col-span-full text-center text-xs text-ink-muted">သင့်အကောင့်၏ လုပ်ပိုင်ခွင့်နှင့် Settings များကို စစ်ဆေးနေသည်...</p>
          </div>
        ) : (
          <div className="erp-stagger grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 gap-4" aria-busy="false">
            {visibleTabs.map(tab_ => {
              const TabIcon = tab_.icon
              return (
                <button key={tab_.id} onClick={() => openTab(tab_.id)} aria-label={tab_.label}
                  className="flex flex-col items-center gap-3 p-5 rounded-2xl border-2 border-line bg-surface-1 hover:border-blue-400 hover:bg-info-bg hover:shadow-lg transition-all duration-150 active:scale-95 group">
                  <TabIcon className="w-8 h-8 text-ink-muted group-hover:text-info group-hover:scale-110 transition-all" />
                  <span className="text-xs font-semibold text-ink-muted group-hover:text-info text-center">{tab_.label}</span>
                  <span className="text-xs text-ink-muted group-hover:text-info">tap to open</span>
                </button>
              )
            })}
          </div>
        )}
      </div>

      {tab && (
        <div className="fixed inset-0 z-50 flex justify-end">
          <div className="absolute inset-0 bg-black/40" onClick={() => setTab(null)} />
          <div className="relative w-full max-w-lg bg-surface-1 shadow-2xl flex flex-col h-full">
            <div className="flex items-center justify-between px-6 py-4 border-b flex-shrink-0 border-line">
              <h2 className="font-bold text-lg text-[var(--color-text)]">{TABS.find(tb => tb.id === tab)?.label}</h2>
              <button onClick={() => setTab(null)} aria-label="Close" className="min-h-11 min-w-11 rounded-full bg-surface-3 hover:bg-surface-2 flex items-center justify-center text-ink-muted text-lg">✕</button>
            </div>
            <div className="flex-1 overflow-y-auto p-6 space-y-4">
              {fetchError && <p role="alert" className="rounded-lg border border-danger-border bg-danger-bg px-3 py-2 text-sm text-danger">{fetchError}</p>}
              {settingsLoading && <p role="status" className="text-xs text-ink-muted text-center">Settings အချက်အလက်များ ဖတ်နေသည်...</p>}

              {tab === 'currency' && (
                <CurrencySettingsPanel canConfigure={actorIsOwner} canManageRates={canManageFxRates} />
              )}

              {tab === 'company' && company && (
                <div className="space-y-4">
                  <div>
                    <label className="block text-xs font-medium text-ink-secondary mb-2">{t.settings_logo}</label>
                    <div className="space-y-3">
                      <div className="w-full min-h-44 max-h-56 rounded-xl border border-line bg-surface-2 p-3 flex items-center justify-center overflow-hidden">
                        {(logoPreviewUrl || company.logo_url) ? (
                          <Image
                            key={logoPreviewUrl || company.logo_url}
                            src={logoPreviewUrl || company.logo_url}
                            alt="Company logo preview"
                            width={640}
                            height={320}
                            unoptimized
                            className="block w-full h-48 object-contain"
                          />
                        ) : (
                          <div className="text-center text-ink-muted">
                            <Building2 className="mx-auto mb-2 h-10 w-10 opacity-50" />
                            <p className="text-xs">Logo မရွေးရသေးပါ</p>
                          </div>
                        )}
                      </div>
                      <div className="flex flex-wrap items-center gap-2">
                        <input
                          type="file"
                          accept="image/png,image/jpeg,image/webp"
                          id="logo_upload"
                          className="hidden"
                          disabled={logoUploading || logoRemoving}
                          onChange={async (event) => {
                            const input = event.currentTarget
                            const file = input.files?.[0]
                            if (!file) return
                            const allowedTypes: Record<string, string> = {
                              'image/png': 'png',
                              'image/jpeg': 'jpg',
                              'image/webp': 'webp',
                            }
                            if (!allowedTypes[file.type]) {
                              setMsg('✗ PNG, JPG သို့မဟုတ် WEBP ပုံဖိုင်သာ ထည့်နိုင်ပါသည်။')
                              input.value = ''
                              return
                            }
                            if (file.size > 5 * 1024 * 1024) {
                              setMsg('✗ Logo ဖိုင်အရွယ်အစားသည် 5 MB ထက် မကျော်ရပါ။')
                              input.value = ''
                              return
                            }
                            if (!company?.id) {
                              setMsg('✗ Company အချက်အလက် မရရှိပါ။')
                              input.value = ''
                              return
                            }
                            const previewObjectUrl = URL.createObjectURL(file)
                            setLogoPreviewUrl(previewObjectUrl)
                            setLogoUploading(true)
                            setMsg('Logo upload လုပ်နေပါသည်...')
                            try {
                              const fileName = `${company.id}.${allowedTypes[file.type]}`
                              const previousPath = getCompanyLogoStoragePath(company.logo_url, company.id)
                              const { error } = await supabase.storage.from('company-logos').upload(fileName, file, {
                                upsert: true,
                                cacheControl: '3600',
                                contentType: file.type,
                              })
                              if (error) throw error
                              const { data: urlData } = supabase.storage.from('company-logos').getPublicUrl(fileName)
                              if (!urlData?.publicUrl) throw new Error('Logo public URL မရရှိပါ။')
                              const versionedPublicUrl = new URL(urlData.publicUrl)
                              versionedPublicUrl.searchParams.set('v', String(Date.now()))
                              const savedLogoUrl = versionedPublicUrl.toString()
                              setCompany((current: any) => current?.id === company.id
                                ? { ...current, logo_url: savedLogoUrl }
                                : current)
                              setLogoPreviewUrl(savedLogoUrl)
                              if (previousPath && previousPath !== fileName) {
                                setLogoCleanupPaths(current => Array.from(new Set([...current, previousPath])))
                              }
                              setMsg('✓ Logo upload ပြီးပါပြီ။ Company အချက်အလက်များနှင့်အတူ Save လုပ်ပါ။')
                            } catch (error) {
                              console.error('[Settings] company logo upload failed:', error)
                              setMsg('✗ Logo upload မအောင်မြင်ပါ။ ဖိုင်အမျိုးအစား၊ Storage permission နှင့် Internet ကို စစ်ဆေးပြီး ပြန်ကြိုးစားပါ။')
                            } finally {
                              setLogoUploading(false)
                              input.value = ''
                            }
                          }}
                        />
                        <label
                          htmlFor="logo_upload"
                          aria-disabled={logoUploading || logoRemoving}
                          className={`px-4 py-2 rounded-lg text-sm inline-flex items-center gap-2 ${logoUploading || logoRemoving ? 'opacity-50 cursor-not-allowed' : 'cursor-pointer bg-surface-3 text-ink-secondary hover:bg-surface-2'}`}
                        >
                          {logoUploading ? <><span className="h-4 w-4 rounded-full border-2 border-current border-t-transparent animate-spin" /> Uploading...</> : t.settings_logo_select}
                        </label>
                        {company.logo_url && (
                          <button
                            type="button"
                            disabled={logoUploading || logoRemoving}
                            onClick={async () => {
                              if (!company?.id || !company.logo_url || logoRemoving || logoUploading) return
                              setLogoRemoving(true)
                              setMsg('')
                              const previousLogoUrl = company.logo_url
                              try {
                                const { data, error } = await supabase.from('companies')
                                  .update({ logo_url: null })
                                  .eq('id', company.id)
                                  .select('id')
                                  .maybeSingle()
                                if (error) throw error
                                if (!data?.id) throw new Error('Company logo removal could not be confirmed')
                                setCompany((current: any) => current?.id === company.id
                                  ? { ...current, logo_url: null }
                                  : current)
                                setLogoPreviewUrl(null)
                                window.dispatchEvent(new CustomEvent('company-updated'))
                                const currentObjectPath = getCompanyLogoStoragePath(previousLogoUrl, company.id)
                                const objectPaths = Array.from(new Set([
                                  ...(currentObjectPath ? [currentObjectPath] : []),
                                  ...logoCleanupPaths,
                                ]))
                                if (objectPaths.length) {
                                  const { error: storageError } = await supabase.storage.from('company-logos').remove(objectPaths)
                                  if (storageError) {
                                    console.error('[Settings] company logo Storage cleanup failed:', storageError)
                                    setLogoCleanupPaths(objectPaths)
                                    setMsg('✓ Company မှ Logo ဖယ်ရှားပြီးပါပြီ။ Storage file cleanup မအောင်မြင်ပါ။')
                                  } else {
                                    setLogoCleanupPaths([])
                                    setMsg('✓ Logo ကို ဖယ်ရှားပြီးပါပြီ။')
                                  }
                                } else {
                                  setLogoCleanupPaths([])
                                  setMsg('✓ Company မှ Logo ဖယ်ရှားပြီးပါပြီ။ Storage path ကို အတည်မပြုနိုင်သဖြင့် file ကို မဖျက်ခဲ့ပါ။')
                                }
                              } catch (error) {
                                console.error('[Settings] company logo removal failed:', error)
                                setMsg('✗ Logo ဖယ်ရှား၍မရပါ။ Database နှင့် Storage permission ကို စစ်ဆေးပါ။')
                              } finally {
                                setLogoRemoving(false)
                              }
                            }}
                            className="px-3 py-2 bg-danger-bg text-danger rounded-lg text-sm min-h-11 disabled:opacity-50"
                          >
                            {logoRemoving ? <><span className="inline-block h-4 w-4 mr-1 rounded-full border-2 border-current border-t-transparent animate-spin" /> Removing...</> : t.settings_logo_delete}
                          </button>
                        )}
                      </div>
                      {logoUploading || logoRemoving ? (
                        <p role="status" aria-live="polite" className="text-xs text-info flex items-center gap-2">
                          <span className="h-3.5 w-3.5 rounded-full border-2 border-current border-t-transparent animate-spin" />
                          {logoUploading ? 'Logo upload လုပ်နေပါသည်...' : 'Logo ဖယ်ရှားနေပါသည်...'}
                        </p>
                      ) : null}
                      <p className="text-xs text-ink-muted">{t.settings_logo_hint} PNG/JPG/WEBP · Max 5 MB</p>
                    </div>
                  </div>
                  <div>
                    <label className="block text-xs font-medium text-ink-secondary mb-1">{t.settings_company_name}</label>
                    <input type="text" value={company.name || ''} onChange={e => setCompany({...company, name: e.target.value})} className="w-full p-2 border rounded-lg text-sm" />
                  </div>
                  <div>
                    <label className="block text-xs font-medium text-ink-secondary mb-1">{t.settings_address}</label>
                    <textarea value={company.address || ''} onChange={e => setCompany({...company, address: e.target.value})} className="w-full p-2 border rounded-lg text-sm" rows={2} />
                  </div>
                  <div className="grid grid-cols-2 gap-3">
                    <div>
                      <label className="block text-xs font-medium text-ink-secondary mb-1">{t.settings_phone}</label>
                      <input type="text" value={company.phone || ''} onChange={e => setCompany({...company, phone: toEnglishNumber(e.target.value)})} className="w-full p-2 border rounded-lg text-sm" />
                    </div>
                    <div>
                      <label className="block text-xs font-medium text-ink-secondary mb-1">{t.email}</label>
                      <input type="text" value={company.email || ''} onChange={e => setCompany({...company, email: e.target.value})} className="w-full p-2 border rounded-lg text-sm" />
                    </div>
                  </div>
                  <section className="rounded-xl border border-line bg-surface-2 p-4 space-y-3">
                    <div>
                      <p className="font-medium text-sm text-ink">Accounting Timezone</p>
                      <p className="mt-1 text-xs text-ink-muted">စာရင်းရက်စွဲနှင့် Accounting Period စစ်ဆေးမှုများတွင် ဤကုမ္ပဏီ၏ Timezone ကို အသုံးပြုမည်။ IANA Timezone အမည်ကို ထည့်ပါ။ ဥပမာ Asia/Yangon, Asia/Singapore, America/New_York။</p>
                    </div>
                    <input
                      type="text"
                      value={company.accounting_timezone || 'Asia/Yangon'}
                      onChange={event => setCompany({ ...company, accounting_timezone: event.target.value })}
                      disabled={!actorIsOwner || timezoneSaving}
                      placeholder="Asia/Yangon"
                      autoComplete="off"
                      spellCheck={false}
                      aria-label="Company accounting timezone"
                      className="w-full rounded-lg border border-line bg-surface-1 p-2 text-sm disabled:opacity-60"
                    />
                    {!actorIsOwner && <p className="text-xs text-ink-muted">Timezone ပြောင်းလဲခွင့်ကို Company Owner သာ ရရှိသည်။</p>}
                    {actorIsOwner && (
                      <Button onClick={saveCompanyTimezone} disabled={timezoneSaving || !String(company.accounting_timezone || '').trim()} className="w-full">
                        {timezoneSaving ? t.settings_saving : 'Accounting Timezone သိမ်းမည်'}
                      </Button>
                    )}
                  </section>
                  <div className="p-4 bg-surface-2 rounded-xl border border-line">
                    <div className="flex items-center justify-between">
                      <div>
                        <p className="font-medium text-sm text-ink">{t.settings_allow_price_edit}</p>
                        <p className="text-xs text-ink-muted mt-0.5">{t.settings_allow_price_edit_desc}</p>
                      </div>
                      <button onClick={() => setCompany({...company, allow_price_edit: !company.allow_price_edit})}
                        role="switch" aria-checked={!!company.allow_price_edit} aria-label={t.settings_allow_price_edit}
                        className={`relative inline-flex h-6 w-11 items-center rounded-full transition-colors ${company.allow_price_edit ? 'bg-[var(--color-primary)]' : 'bg-surface-3'}`}>
                        <span className={`inline-block h-4 w-4 transform rounded-full bg-surface-1 transition-transform ${company.allow_price_edit ? 'translate-x-6' : 'translate-x-1'}`} />
                      </button>
                    </div>
                  </div>
                  {msg && <p className={'text-sm ' + (msg.includes('✓') ? 'text-success' : 'text-danger')}>{msg}</p>}
                  {!actorIsOwner && (
                    <div role="status" className="rounded-xl border border-warning-border bg-warning-bg p-3 text-xs text-warning">
                      Admin Permission Ceiling ကို ပြင်ဆင်ရန် Owner အကောင့်ဖြင့် ဝင်ထားရပါမည်။ Owner ဖြစ်ပါက အကောင့်အခန်းကဏ္ဍကို အတည်ပြုမရခြင်း သို့မဟုတ် လိုအပ်သော Database migration မရှိသေးခြင်းကို စစ်ဆေးပါ။
                    </div>
                  )}
                  {actorIsOwner && !Array.isArray(company.admin_permission_ceiling) && (
                    <div role="alert" className="rounded-xl border border-danger-border bg-danger-bg p-3 text-xs text-danger">
                      Admin Permission Ceiling Database schema မရရှိသေးပါ။ Permission များကို လုံခြုံရေးအရ ပိတ်ထားသည်။ Migration history ကို စစ်ဆေးပြီးမှ ပြင်ဆင်နိုင်ပါမည်။
                    </div>
                  )}
                  {actorIsOwner && (
                    <section className="rounded-xl border border-[color:var(--color-violet-border)] bg-[color:var(--color-violet-bg)] p-4 space-y-3">
                      <div>
                        <h3 className="text-sm font-semibold text-[color:var(--color-violet)]">Admin Permission Ceiling</h3>
                        <p className="mt-1 text-xs text-[color:var(--color-violet)]">Admin အားလုံးအတွက် Owner က သတ်မှတ်ပေးသော တူညီသည့် အများဆုံးလုပ်ပိုင်ခွင့်ဖြစ်သည်။ Dashboard ကို အလိုအလျောက် ခွင့်ပြုထားသည်။</p>
                        <p className="mt-2 text-xs text-[color:var(--color-violet)]">ဤ Ceiling သည် Admin ကို Permission ပေးခြင်းမဟုတ်ပါ။ Admin တစ်ဦးချင်းစီ ရရှိထားသော Permission နှင့် ဆုံသည့်အပိုင်းကိုသာ အသုံးပြုခွင့်ရှိသည်။ Owner နှင့် Staff ၏ လက်ရှိလုပ်ပိုင်ခွင့်ကို တိုက်ရိုက်မပြောင်းလဲပါ။</p>
                      </div>
                      {activeAdminCount !== null && (
                        <div role="status" aria-live="polite" className="rounded-lg border border-[color:var(--color-violet-border)] bg-surface-1 px-3 py-2 text-xs">
                          <p className="font-semibold">လက်ရှိ အသက်ဝင်သော Admin — {activeAdminCount} ဦး</p>
                          {activeAdminCount === 0 ? (
                            <p className="mt-1 text-ink-muted">Admin အကောင့်မရှိသေးသောကြောင့် ယခု Ceiling ပြောင်းလဲမှုသည် လက်ရှိအသုံးပြုသူတစ်ဦး၏ Access ကို မပြောင်းလဲပါ။ နောင် Admin တစ်ဦး ဖန်တီးပြီး Permission သတ်မှတ်သည့်အခါမှ အများဆုံးကန့်သတ်ချက်အဖြစ် သက်ရောက်ပါမည်။</p>
                          ) : (
                            <p className="mt-1 text-ink-muted">လက်ရှိ Ceiling တွင် Module {Array.isArray(company.admin_permission_ceiling) ? company.admin_permission_ceiling.length : 0} ခု ခွင့်ပြုထားသည်။ Admin တစ်ဦးချင်းစီအတွက် သတ်မှတ်ထားသော Permission ကိုလည်း သီးခြားပေးရန် လိုအပ်သည်။</p>
                          )}
                        </div>
                      )}
                      <div className="grid grid-cols-1 sm:grid-cols-2 gap-2">
                        {ALL_PAGES.filter(page => !['dashboard','support_ai'].includes(page.key)).map(page => (
                          <label key={page.key} className="flex items-center gap-2 rounded-lg bg-surface-1 px-3 py-2 text-sm">
                            <input
                              type="checkbox"
                              checked={Array.isArray(company.admin_permission_ceiling) && company.admin_permission_ceiling.includes(page.key)}
                              onChange={event => {
                                const current = Array.isArray(company.admin_permission_ceiling) ? company.admin_permission_ceiling : []
                                const next = event.target.checked
                                  ? Array.from(new Set([...current, page.key]))
                                  : current.filter((permission: string) => permission !== page.key)
                                setCompany({ ...company, admin_permission_ceiling: next })
                              }}
                            />
                            <span>{page.label}</span>
                          </label>
                        ))}
                        {SPECIAL_ACTION_PERMISSIONS.map(permission => (
                          <label key={permission.key} className="flex items-center gap-2 rounded-lg bg-surface-1 px-3 py-2 text-sm">
                            <input type="checkbox" checked={Array.isArray(company.admin_permission_ceiling) && company.admin_permission_ceiling.includes(permission.key)}
                              onChange={event => {
                                const current = Array.isArray(company.admin_permission_ceiling) ? company.admin_permission_ceiling : []
                                const next = event.target.checked ? Array.from(new Set([...current, permission.key])) : current.filter((value: string) => value !== permission.key)
                                setCompany({ ...company, admin_permission_ceiling: next })
                              }} />
                            <span>{permission.label}</span>
                          </label>
                        ))}
                      </div>
                      <Button onClick={saveAdminCeiling} disabled={ceilingSaving || !Array.isArray(company.admin_permission_ceiling)} className="w-full">
                        {ceilingSaving ? t.settings_saving : 'Admin Permission Ceiling သိမ်းမည်'}
                      </Button>
                    </section>
                  )}
                  <Button onClick={async () => { await saveCompany(); setTab(null) }} disabled={compSaving} className="w-full">
                    {compSaving ? t.settings_saving : t.save}
                  </Button>
                </div>
              )}

              {tab === 'company' && !company && (<p className="text-sm text-ink-muted py-8 text-center">{t.loading}</p>)}

              {tab === 'users' && canManageStaff && (
                <div className="space-y-3">
                  <div className="flex justify-between items-center">
                    <p className="text-sm text-ink-muted">{t.settings_users}</p>
                    <Button size="sm" disabled={settingsLoading} onClick={() => setUserModal({ full_name: '', username: '', role: 'Sales', role_id: null, permissions: null })}>{t.settings_user_add}</Button>
                  </div>
                  {settingsLoading ? (
                    <div className="space-y-2" role="status" aria-label="ဝန်ထမ်းစာရင်း ဖတ်နေသည်">
                      {[0, 1, 2].map(item => <div key={item} className="h-[68px] rounded-xl border border-line bg-surface-2 animate-pulse" />)}
                      <p className="text-xs text-ink-muted text-center">ဝန်ထမ်းအချက်အလက်များ ဖတ်နေသည်...</p>
                    </div>
                  ) : users.length === 0 ? (
                    <p className="py-8 text-center text-sm text-ink-muted">ဝန်ထမ်းအကောင့် မရှိသေးပါ။</p>
                  ) : users.map(u => (
                    <div key={u.id} className="flex items-center justify-between p-3 border rounded-xl hover:bg-surface-2">
                      <div>
                        <p className="font-medium text-sm">{u.full_name}</p>
                        <div className="flex items-center gap-2 mt-0.5">
                          <span className={`px-2 py-0.5 rounded-full text-xs ${String(u.role || '').trim().toLowerCase() === 'admin' ? 'bg-violet-bg text-violet' : 'bg-info-bg text-info'}`}>{u.role}</span>
                          <span className="text-xs text-ink-muted">
                            <><KeyRound className="inline w-3.5 h-3.5 mr-1" />{String(u.role || '').trim().toLowerCase() === 'owner' ? 'Owner PIN Login' : 'PIN Login'}</>
                          </span>
                        </div>
                      </div>
                      <div className="flex gap-1">
                        <button disabled={['admin', 'owner'].includes(String(u.role || '').trim().toLowerCase()) && !actorIsOwner} onClick={() => setUserModal({id: u.id, full_name: u.full_name, username: u.username || '', role: u.role, role_id: u.role_id, permissions: u.permissions, admin_permission_template: u.admin_permission_template || 'custom'})} className="px-2 py-1 bg-yellow-500 text-white rounded text-xs min-h-11 active:scale-95 hover:brightness-110 disabled:opacity-40 disabled:cursor-not-allowed">{t.settings_user_edit}</button>
                        <button disabled={['admin', 'owner'].includes(String(u.role || '').trim().toLowerCase()) && !actorIsOwner} onClick={() => deleteUser(u.id)} className="px-2 py-1 bg-red-500 text-white rounded text-xs min-h-11 active:scale-95 hover:brightness-110 disabled:opacity-40 disabled:cursor-not-allowed">{t.settings_user_delete}</button>
                      </div>
                    </div>
                  ))}
                </div>
              )}

              {tab === 'pin' && canManageStaff && (
                <div className="space-y-3">
                  <div>
                    <label className="block text-xs font-medium text-ink-secondary mb-1">{t.settings_pin_select}</label>
                    <ERPSelect value={pinUser} onChange={e => setPinUser(e.target.value)} className="w-full p-2 border rounded-lg text-sm">
                      <option value="">{t.settings_pin_select_placeholder}</option>
                      {users.filter(u => actorIsOwner || !['admin', 'owner'].includes(String(u.role || '').trim().toLowerCase())).map(u => <option key={u.id} value={u.id}>{u.full_name} ({u.role})</option>)}
                    </ERPSelect>
                  </div>
                  <div>
                    <label className="block text-xs font-medium text-ink-secondary mb-1">{t.settings_pin_new}</label>
                    <input type="password" inputMode="numeric" pattern="[0-9]{4}" autoComplete="new-password" maxLength={4} value={newPin}
                      onChange={e => setNewPin(toEnglishNumber(e.target.value).replace(/\D/g, '').slice(0, 4))}
                      className="w-full p-2 border rounded-lg text-sm tracking-widest text-center text-xl" placeholder="ဂဏန်း ၄ လုံးသာ" />
                  </div>
                  {pinMsg && <p className={'text-sm ' + (pinMsg.includes('✓') ? 'text-success' : 'text-danger')}>{pinMsg}</p>}
                  <Button onClick={savePin} disabled={pinSaving || newPin.length !== 4} className="w-full">{pinSaving ? t.settings_saving : t.settings_pin_btn}</Button>
                </div>
              )}

              {tab === 'receipt' && (
                <div className="space-y-3">
                  <div>
                    <label className="block text-xs font-medium text-ink-secondary mb-1">{t.settings_receipt_header}</label>
                    <textarea value={receipt.header} onChange={e => setReceipt({...receipt, header: e.target.value})} className="w-full p-2 border rounded-lg text-sm" rows={3} />
                  </div>
                  <div>
                    <label className="block text-xs font-medium text-ink-secondary mb-1">{t.settings_receipt_footer}</label>
                    <textarea value={receipt.footer} onChange={e => setReceipt({...receipt, footer: e.target.value})} className="w-full p-2 border rounded-lg text-sm" rows={3} />
                  </div>
                  <div className="flex items-center gap-2">
                    <input type="checkbox" checked={receipt.show_logo} onChange={e => setReceipt({...receipt, show_logo: e.target.checked})} className="w-4 h-4" id="show_logo" />
                    <label htmlFor="show_logo" className="text-sm text-ink-secondary">{t.settings_receipt_show_logo}</label>
                  </div>
                  {msg && <p className="text-sm text-success">{msg}</p>}
                  <Button onClick={async () => {
                    setRcptSaving(true); setMsg('')
                    const rcptCompId = await getCompanyId()
                    const existing = await supabase.from('receipt_settings').select('id').eq('company_id', rcptCompId).maybeSingle()
                    if (existing.data?.id) {
                      await supabase.from('receipt_settings').update({ header: receipt.header, footer: receipt.footer, show_logo: receipt.show_logo, updated_at: new Date().toISOString() }).eq('id', existing.data.id)
                    } else {
                      await supabase.from('receipt_settings').insert({ company_id: rcptCompId, header: receipt.header, footer: receipt.footer, show_logo: receipt.show_logo })
                    }
                    localStorage.setItem('receipt_settings', JSON.stringify(receipt))
                    setMsg('✓ ' + t.save); setRcptSaving(false); setTimeout(() => setMsg(''), 2000)
                  }} disabled={rcptSaving} className="w-full">
                    {rcptSaving ? t.settings_saving : t.save}
                  </Button>
                </div>
              )}

              {tab === 'uom' && (
                <div className="space-y-3">
                  <div className="flex gap-2">
                    <input type="text" value={newUom} onChange={e => setNewUom(e.target.value)}
                      className="flex-1 p-2 border rounded-lg text-sm" placeholder={t.settings_uom_placeholder}
                      onKeyDown={e => e.key === 'Enter' && addUom()} />
                    <Button size="sm" onClick={addUom}>{t.add}</Button>
                  </div>
                  {uomMsg && <p className={'text-sm ' + (uomMsg.includes('✓') ? 'text-success' : 'text-danger')}>{uomMsg}</p>}
                  <div className="grid grid-cols-2 gap-2">
                    {uoms.map(u => (
                      <div key={u.id} className={`flex items-center justify-between p-3 rounded-lg border ${u.is_default ? 'border-blue-400 bg-info-bg' : 'border-line'}`}>
                        <div>
                          <span className="font-medium text-sm">{u.name}</span>
                          {u.is_default && <span className="ml-2 text-xs text-info">{t.settings_uom_default}</span>}
                        </div>
                        <div className="flex gap-1">
                          {!u.is_default && <button onClick={() => setDefaultUom(u.id)} aria-label={t.settings_uom_default} className="px-2 py-1 bg-info-bg text-info rounded text-xs min-h-11 min-w-11 hover:brightness-95 active:scale-95">★</button>}
                          <button onClick={() => deleteUom(u.id)} className="px-2 py-1 bg-red-500 text-white rounded text-xs min-h-11 active:scale-95 hover:brightness-110">{t.delete}</button>
                        </div>
                      </div>
                    ))}
                  </div>
                </div>
              )}

              {tab === 'printer' && (
                <div className="space-y-4">
                  <div>
                    <label className="block text-xs font-medium text-ink-secondary mb-3">{t.settings_printer_type}</label>
                    <div className="grid grid-cols-1 sm:grid-cols-3 gap-3">
                      {([
                        { type: 'browser', icon: Globe, label: t.settings_printer_browser, desc: 'PDF/Normal' },
                        { type: 'network', icon: Wifi, label: t.settings_printer_network, desc: 'IP Address' },
                        { type: 'escpos', icon: Receipt, label: t.settings_printer_escpos, desc: 'USB Thermal' },
                      ] as {type:string;icon:LucideIcon;label:string;desc:string}[]).map(p => (
                        <button key={p.type} onClick={() => setPrinter({...printer, printer_type: p.type})}
                          className={`p-4 rounded-xl border-2 text-center transition-all ${printer.printer_type === p.type ? 'border-info bg-info-bg' : 'border-line hover:border-line'}`}>
                          <p.icon className="w-6 h-6 mx-auto mb-1" />
                          <div className="font-medium text-xs">{p.label}</div>
                          <div className="text-xs text-ink-muted mt-1">{p.desc}</div>
                        </button>
                      ))}
                    </div>
                  </div>
                  {printer.printer_type === 'network' && (
                    <div className="space-y-3 p-4 bg-success-bg rounded-xl">
                      <div className="grid grid-cols-1 sm:grid-cols-3 gap-3">
                        <div className="col-span-2">
                          <label className="block text-xs font-medium text-ink-secondary mb-1">{t.settings_printer_ip}</label>
                          <input type="text" value={printer.network_ip || ''} onChange={e => setPrinter({...printer, network_ip: e.target.value})} className="w-full p-2 border rounded-lg text-sm" placeholder="192.168.1.100" />
                        </div>
                        <div>
                          <label className="block text-xs font-medium text-ink-secondary mb-1">{t.settings_printer_port}</label>
                          <input type="number" value={printer.network_port || 9100} onChange={e => setPrinter({...printer, network_port: parseInt(e.target.value)})} className="w-full p-2 border rounded-lg text-sm" />
                        </div>
                      </div>
                    </div>
                  )}
                  {printer.printer_type === 'browser' && (
                    <div className="p-4 bg-info-bg rounded-xl">
                      <div className="flex items-center gap-2 mb-3">
                        <input type="checkbox" id="auto_print_b" checked={printer.auto_print} onChange={e => setPrinter({...printer, auto_print: e.target.checked})} className="w-4 h-4" />
                        <label htmlFor="auto_print_b" className="text-sm text-ink-secondary">{t.settings_printer_auto}</label>
                      </div>
                      <Button size="sm" onClick={() => window.print()}>{t.settings_printer_test}</Button>
                    </div>
                  )}
                  <div>
                    <label className="block text-xs font-medium text-ink-secondary mb-1">{t.settings_printer_size}</label>
                    <ERPSelect value={printer.paper_size || 'receipt'} onChange={e => setPrinter({...printer, paper_size: e.target.value})} className="w-full p-2 border rounded-lg text-sm">
                      <option value="receipt">Receipt (80mm/58mm)</option>
                      <option value="a4">A4</option>
                      <option value="letter">Letter</option>
                      <option value="legal">Legal</option>
                    </ERPSelect>
                  </div>
                  {printerMsg && <p className={'text-sm ' + (printerMsg.includes('✓') ? 'text-success' : 'text-danger')}>{printerMsg}</p>}
                  <Button onClick={savePrinter} disabled={printerSaving} className="w-full">
                    {printerSaving ? t.settings_saving : t.settings_printer_save}
                  </Button>
                </div>
              )}

              {tab === 'appearance' && (
                <div className="space-y-5">
                  <div>
                    <label className="block text-sm font-semibold text-ink-secondary mb-3">{t.theme}</label>
                    <div className="grid grid-cols-1 sm:grid-cols-3 gap-3">
                      {([['light',Sun,t.theme_light,'#f9fafb'],['dark',Moon,t.theme_dark,'#1f2937'],['classic',Landmark,t.theme_classic,'#f5f0e8']] as [string,LucideIcon,string,string][]).map(([val,Icon,label,bg]) => (
                        <button key={val} onClick={() => setAppTheme(prev => ({...prev, mode: val}))}
                          className={`p-4 rounded-xl border-2 text-center transition-all ${appTheme.mode === val ? 'border-info ring-2 ring-info-border' : 'border-line'}`}
                          style={{backgroundColor: bg}}>
                          <Icon className="w-6 h-6 mx-auto mb-1" />
                          <div className="font-medium text-sm">{label}</div>
                        </button>
                      ))}
                    </div>
                  </div>
                  <div>
                    <label className="block text-sm font-semibold text-ink-secondary mb-3">{t.primary_color}</label>
                    <div className="flex gap-3 flex-wrap">
                      {([['blue','#2563eb','Blue'],['green','#16a34a','Green'],['purple','#9333ea','Purple'],['orange','#f97316','Orange'],['red','#dc2626','Red']] as [string,string,string][]).map(([val,hex,label]) => (
                        <button key={val} onClick={() => setAppTheme(prev => ({...prev, primaryColor: val}))}
                          className={`flex flex-col items-center gap-1 p-2 min-h-11 rounded-xl border-2 transition-all ${appTheme.primaryColor === val ? 'border-ink scale-110' : 'border-transparent hover:border-line'}`}>
                          <div className="w-10 h-10 rounded-full shadow-md" style={{backgroundColor: hex}} />
                          <span className="text-xs font-medium text-ink-muted">{label}</span>
                        </button>
                      ))}
                    </div>
                  </div>
                  <div>
                    <label className="block text-sm font-semibold text-ink-secondary mb-3">{t.font_size}</label>
                    <div className="grid grid-cols-1 sm:grid-cols-3 gap-3">
                      {([['small',t.font_small,'text-sm'],['medium',t.font_medium,'text-base'],['large',t.font_large,'text-lg']] as [string,string,string][]).map(([val,label,cls]) => (
                        <button key={val} onClick={() => setAppTheme(prev => ({...prev, fontSize: val}))}
                          className={`p-4 rounded-xl border-2 text-center transition-all ${appTheme.fontSize === val ? 'border-info bg-info-bg' : 'border-line'}`}>
                          <span className={'font-medium ' + cls}>{label}</span>
                        </button>
                      ))}
                    </div>
                  </div>
                  {appearanceMsg && <p className="text-sm text-success">{appearanceMsg}</p>}
                  <Button onClick={() => {
                    // ThemeApplier owns the palette (canonical values in
                    // src/lib/theme.ts). Saving only persists the choice and
                    // notifies it — a second, divergent palette here used to
                    // leave mixed colors until the next full reload.
                    localStorage.setItem('app_theme', JSON.stringify(appTheme))
                    window.dispatchEvent(new Event('theme-updated'))
                    setAppearanceMsg('✓ ' + t.appearance_saved)
                    setTimeout(() => setAppearanceMsg(''), 2000)
                  }} className="w-full">
                    {t.btn_save}
                  </Button>
                </div>
              )}

              {tab === 'menu_control' && (
                <div className="space-y-4">
                  <p className="text-sm text-ink-muted">Sidebar မှာ မပြချင်တဲ့ menu တွေကို ဖျောက်နိုင်သည်</p>
                  <div className="grid grid-cols-2 gap-2">
                    {([
                      {key:'dashboard',icon:LayoutDashboard,label:t.dashboard},{key:'pos',icon:ShoppingCart,label:t.pos},
                      {key:'products',icon:Package,label:t.products},{key:'inventory',icon:Factory,label:t.inventory},
                      {key:'grn',icon:PackagePlus,label:t.grn},{key:'customers',icon:User,label:t.customers},
                      {key:'suppliers',icon:Store,label:t.suppliers},{key:'purchases',icon:ShoppingBag,label:t.purchases},
                      {key:'shipments',icon:Truck,label:t.shipments},{key:'expenses',icon:Wallet,label:t.expenses},
                      {key:'reports',icon:TrendingUp,label:t.reports},
                    ] as {key:string;icon:LucideIcon;label:string}[]).map(item => {
                      const isHidden = hiddenMenus.includes(item.key)
                      return (
                        <label key={item.key} className={'flex items-center gap-2 p-3 rounded-xl border-2 cursor-pointer transition-all ' + (isHidden ? 'border-danger-border bg-danger-bg opacity-60' : 'border-success-border bg-success-bg')}>
                          <input type="checkbox" checked={!isHidden}
                            onChange={() => setHiddenMenus(prev => prev.includes(item.key) ? prev.filter(k => k !== item.key) : [...prev, item.key])}
                            className="w-4 h-4" />
                          <item.icon className="w-4 h-4 shrink-0" />
                          <span className="text-xs font-medium">{item.label}</span>
                        </label>
                      )
                    })}

                  </div>
                  {menuControlMsg && <p className="text-sm text-success">{menuControlMsg}</p>}
                  <Button onClick={() => {
                    localStorage.setItem('hidden_menus', JSON.stringify(hiddenMenus))
                    window.dispatchEvent(new Event('menu-updated'))
                    setMenuControlMsg('✓ ' + t.menu_control_saved)
                    setTimeout(() => setMenuControlMsg(''), 2000)
                  }} className="w-full">
                    {t.btn_save}
                  </Button>
                </div>
              )}

              {tab === 'roles' && canManageStaff && (
                <div className="space-y-3">
                  <div className="flex justify-between items-center">
                    <p className="text-sm text-ink-muted">{t.settings_role_title}</p>
                    <Button size="sm" onClick={() => setRoleModal({ name: '', permissions: [] })}>{t.settings_role_add}</Button>
                  </div>
                  {selectableRoles.map(r => (
                    <div key={r.id} className="border rounded-xl p-4 flex items-start justify-between">
                      <div>
                        <p className="font-bold text-ink">{r.name}</p>
                        <div className="flex flex-wrap gap-1 mt-2">
                          {(r.permissions || []).filter((p: string) => p !== 'dashboard').map((p: string) => (
                            <span key={p} className="text-xs bg-info-bg text-info px-2 py-0.5 rounded-full">{ALL_PAGES.find(x => x.key === p)?.label || p}</span>
                          ))}
                        </div>
                      </div>
                      <div className="flex gap-2 ml-4 items-center">
                        {r.company_id === company?.id ? (
                          <>
                            <button onClick={() => setRoleModal({...r, permissions: r.permissions || []})} className="px-3 py-1 bg-yellow-500 text-white rounded text-xs min-h-11 active:scale-95 hover:brightness-110">{t.settings_role_edit}</button>
                            <button onClick={() => deleteRole(r.id)} className="px-3 py-1 bg-red-500 text-white rounded text-xs min-h-11 active:scale-95 hover:brightness-110">{t.settings_role_delete}</button>
                          </>
                        ) : (
                          <span className="text-xs text-ink-muted border border-line rounded-lg px-2 py-1">Global Template · Read-only</span>
                        )}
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
          <div className="bg-surface-1 rounded-xl p-6 w-full max-w-md shadow-xl max-h-[90vh] overflow-y-auto">
            <h2 className="text-lg font-bold mb-4">{userModal.id ? t.settings_user_modal_edit : t.settings_user_modal_add}</h2>
            <div className="space-y-4">
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">{t.settings_user_name}</label>
                <input type="text" value={userModal.full_name} onChange={e => setUserModal({...userModal, full_name: e.target.value})} className="w-full p-2 border rounded-lg text-sm" />
              </div>
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-1">Login ဝင်ရန် Username *</label>
                <input type="text" value={userModal.username || ''} onChange={e => setUserModal({...userModal, username: e.target.value})} className="w-full p-2 border rounded-lg text-sm" placeholder="ဥပမာ - staff, staff0001" autoCapitalize="none" autoCorrect="off" />
                <p className="text-xs text-ink-muted mt-1">ဒီ Username ကို Staff/Admin PIN Login ဝင်ရာတွင် အသုံးပြုပါ။ Name သည် စာရင်းနှင့် Accounting History တွင် လုပ်ဆောင်သူကို ဖော်ပြရန်သာ ဖြစ်သည်။ Username သည် Company တစ်ခုအတွင်း မတူညီရပါ။</p>
              </div>
              <div className="rounded-lg border border-line bg-surface-2 p-3 space-y-3">
                <div>
                  <label className="block text-xs font-medium text-ink-secondary mb-1">{userModal.id ? 'PIN အသစ် (မပြောင်းလိုပါက အလွတ်ထားပါ)' : 'PIN သတ်မှတ်ရန် *'}</label>
                  <input type="password" inputMode="numeric" pattern="[0-9]{4}" maxLength={4} autoComplete="new-password"
                    value={userModal.pin || ''}
                    onChange={e => setUserModal({ ...userModal, pin: toEnglishNumber(e.target.value).replace(/\D/g, '').slice(0, 4) })}
                    className="w-full p-2 border rounded-lg text-sm tracking-widest text-center" placeholder="ဂဏန်း ၄ လုံး" />
                </div>
                <div>
                  <label className="block text-xs font-medium text-ink-secondary mb-1">PIN အတည်ပြုရန်{!userModal.id ? ' *' : ''}</label>
                  <input type="password" inputMode="numeric" pattern="[0-9]{4}" maxLength={4} autoComplete="new-password"
                    value={userModal.pin_confirmation || ''}
                    onChange={e => setUserModal({ ...userModal, pin_confirmation: toEnglishNumber(e.target.value).replace(/\D/g, '').slice(0, 4) })}
                    className="w-full p-2 border rounded-lg text-sm tracking-widest text-center" placeholder="PIN ကို ထပ်ထည့်ပါ" />
                </div>
                <p className="text-xs text-ink-muted">လက်ရှိ PIN ကို ပြန်မဖော်ပြပါ။ PIN အသစ်မထည့်ပါက လက်ရှိ PIN မပြောင်းလဲပါ။</p>
              </div>
              <div>
                <label className="block text-xs font-medium text-ink-secondary mb-2">{t.settings_user_role}</label>
                <div className="flex gap-2 flex-wrap mb-3">
                  <button disabled={!actorIsOwner} onClick={() => setUserModal({...userModal, role: 'Admin', role_id: null, permissions: [], admin_permission_template: 'custom'})}
                    className={'px-3 py-1.5 min-h-11 rounded-lg text-xs font-medium border-2 transition-all ' + (String(userModal.role || '').trim().toLowerCase()==='admin' ? 'border-violet-border bg-violet-bg text-violet' : 'border-line text-ink-muted')}>
                    <KeyRound className="inline w-4 h-4 mr-1" />Admin
                  </button>
                  {selectableRoles.map((r:any) => (
                    <button key={r.id} onClick={() => setUserModal({...userModal, role: r.name, role_id: r.id, permissions: null})}
                      className={'px-3 py-1.5 min-h-11 rounded-lg text-xs font-medium border-2 transition-all ' + (userModal.role_id===r.id ? 'border-info bg-info-bg text-info' : 'border-line text-ink-muted')}>
                      {r.name}
                    </button>
                  ))}
                </div>
                {userModal.role_id && userModal.permissions !== null && userModal.permissions !== undefined && (
                  <div className="mb-3 rounded-lg border border-warning-border bg-warning-bg p-3">
                    <p className="text-xs text-warning">
                      ဤဝန်ထမ်းသည် Role Default Permission မဟုတ်ဘဲ သီးခြား Permission များကို အသုံးပြုနေသည်။ Role Permission ပြောင်းလဲမှုများသည် ဤဝန်ထမ်းထံ အလိုအလျောက် မသက်ရောက်ပါ။
                    </p>
                    <button
                      type="button"
                      onClick={() => setUserModal({ ...userModal, permissions: null })}
                      className="mt-2 rounded-md border border-warning-border bg-surface-1 px-3 py-1.5 text-xs font-semibold text-warning hover:bg-warning-bg min-h-11"
                    >
                      Role Default Permission သို့ ပြန်ထားမည်
                    </button>
                  </div>
                )}
                {String(userModal.role || '').trim().toLowerCase() === 'admin' ? (
                  <div className="space-y-3 rounded-lg border border-[color:var(--color-violet-border)] bg-[color:var(--color-violet-bg)] p-3">
                    <div>
                      <p className="text-xs font-semibold text-[color:var(--color-violet)]">Admin Template</p>
                      <select value={userModal.admin_permission_template || 'custom'} disabled={!actorIsOwner}
                        onChange={event => {
                          const template = event.target.value
                          const ceiling = Array.isArray(company?.admin_permission_ceiling) ? company.admin_permission_ceiling : []
                          const preset = ADMIN_PERMISSION_TEMPLATES[template]?.permissions || []
                          setUserModal({
                            ...userModal,
                            admin_permission_template: template,
                            permissions: actorIsOwner ? preset : preset.filter(permission => ceiling.includes(permission)),
                          })
                        }} className="mt-1 w-full rounded-lg border border-[color:var(--color-violet-border)] bg-surface-1 p-2 text-sm">
                        {Object.entries(ADMIN_PERMISSION_TEMPLATES).map(([key, template]) => <option key={key} value={key}>{template.label}</option>)}
                      </select>
                    </div>
                    <div>
                      <p className="text-xs font-semibold text-[color:var(--color-violet)]">Individual Permission</p>
                      <p className="mt-1 mb-2 text-xs text-[color:var(--color-violet)]">{actorIsOwner ? 'Owner သည် System Permission အားလုံးကို Admin တစ်ဦးချင်းစီအတွက် လွတ်လပ်စွာ ရွေးချယ်နိုင်သည်။ သိမ်းဆည်းသော Permission များကို Company Ceiling ထဲသို့ လုံခြုံစွာ ထည့်သွင်းပြီး Admin အကောင့်သို့သာ တစ်ဦးချင်း ခွင့်ပြုမည်။' : 'Owner က သင့် Admin အကောင့်သို့ ခွင့်ပြုထားသော Permission များကိုသာ ရွေးနိုင်သည်။ Dashboard ကို အလိုအလျောက် ခွင့်ပြုထားသည်။'}</p>
                      {!actorIsOwner && (
                        <p role="status" className="mb-2 rounded-lg border border-warning-border bg-warning-bg p-2 text-xs text-warning">
                          Admin Permission ပြင်ဆင်ခွင့်သည် Owner သာဖြစ်သည်။ Owner အကောင့်ဖြင့် ဝင်ထားကြောင်း စစ်ဆေးပါ။
                        </p>
                      )}
                      {actorIsOwner && !Array.isArray(company?.admin_permission_ceiling) && (
                        <p role="alert" className="mb-2 rounded-lg border border-danger-border bg-danger-bg p-2 text-xs text-danger">
                          Database Permission Ceiling schema မရှိသေးသောကြောင့် Checkbox များကို ပိတ်ထားသည်။ Migration မပြီးမချင်း Permission များကို မဖွင့်နိုင်ပါ။
                        </p>
                      )}
                      <div className="grid grid-cols-2 gap-2">
                        {ALL_PAGES.map((page:any) => {
                          const ceiling = Array.isArray(company?.admin_permission_ceiling) ? company.admin_permission_ceiling : []
                          const selected = Array.isArray(userModal.permissions) ? userModal.permissions : []
                          const allowed = actorIsOwner || ceiling.includes(page.key)
                          return (
                            <label key={page.key} className={`flex items-center gap-2 rounded-lg border px-2 py-2 text-xs ${allowed ? 'bg-surface-1' : 'bg-surface-2 opacity-50'}`}>
                              <input type="checkbox" disabled={!actorIsOwner || !allowed} checked={selected.includes(page.key)}
                                onChange={event => {
                                  const next = event.target.checked ? [...selected, page.key] : selected.filter((permission:string) => permission !== page.key)
                                  setUserModal({ ...userModal, permissions: Array.from(new Set(next)), admin_permission_template: 'custom' })
                                }} />
                              <page.icon className="h-4 w-4 shrink-0" /><span>{page.label}</span>
                            </label>
                          )
                        })}
                         {SPECIAL_ACTION_PERMISSIONS.map(permission => {
                           const ceiling = Array.isArray(company?.admin_permission_ceiling) ? company.admin_permission_ceiling : []
                           const selected = Array.isArray(userModal.permissions) ? userModal.permissions : []
                           const allowed = actorIsOwner || ceiling.includes(permission.key)
                           return <label key={permission.key} className={`flex items-center gap-2 rounded-lg border px-2 py-2 text-xs ${allowed ? 'bg-surface-1' : 'bg-surface-2 opacity-50'}`}>
                             <input type="checkbox" disabled={!actorIsOwner || !allowed} checked={selected.includes(permission.key)}
                               onChange={event => {
                                 const next = event.target.checked ? [...selected, permission.key] : selected.filter((value: string) => value !== permission.key)
                                 setUserModal({ ...userModal, permissions: Array.from(new Set(next)), admin_permission_template: 'custom' })
                               }} />
                             <span>{permission.label}</span>
                           </label>
                         })}
                      </div>
                    </div>
                  </div>
                ) : (
                  <div className="grid grid-cols-2 gap-2">
                    {ALL_PAGES.map((p:any) => {
                      const perms = getEffectiveUserPermissions()
                      const checked = perms.includes('all') || perms.includes(p.key)
                      const allowed = canAssignPermission(p.key)
                      return (
                        <label key={p.key} className={`flex items-center gap-2 p-2 border rounded-lg ${allowed ? 'cursor-pointer hover:bg-surface-2' : 'opacity-50'}`}>
                          <input type="checkbox" checked={checked} disabled={!allowed && !checked}
                            onChange={() => {
                              const cur = getEffectiveUserPermissions()
                              const updated = cur.includes(p.key) ? cur.filter((x:string) => x !== p.key) : [...cur, p.key]
                              setUserModal({...userModal, permissions: updated})
                            }} className="w-4 h-4" />
                          <p.icon className="w-4 h-4 shrink-0" /><span className="text-xs">{p.label}</span>
                        </label>
                      )
                    })}
                     {SPECIAL_ACTION_PERMISSIONS.map(permission => {
                       const perms = getEffectiveUserPermissions()
                       const checked = perms.includes('all') || perms.includes(permission.key)
                       const allowed = canAssignPermission(permission.key)
                       return <label key={permission.key} className={`flex items-center gap-2 p-2 border rounded-lg ${allowed ? 'cursor-pointer hover:bg-surface-2' : 'opacity-50'}`}>
                         <input type="checkbox" checked={checked} disabled={!allowed && !checked}
                           onChange={() => {
                             const current = getEffectiveUserPermissions()
                             const updated = current.includes(permission.key) ? current.filter((value: string) => value !== permission.key) : [...current, permission.key]
                             setUserModal({ ...userModal, permissions: updated })
                           }} className="w-4 h-4" />
                         <span className="text-xs">{permission.label}</span>
                       </label>
                     })}
                  </div>
                )}
              </div>
            </div>
            {msg && (
              <p role="status" aria-live="polite" className={'mt-3 rounded-lg border px-3 py-2 text-sm ' + (msg.startsWith('✗') ? 'border-danger-border bg-danger-bg text-danger' : 'border-success-border bg-success-bg text-success')}>
                {msg}
              </p>
            )}
            <div className="flex gap-2 mt-5">
              <button onClick={() => setUserModal(null)} disabled={userSaving} className="flex-1 py-2 border border-line rounded-lg text-sm min-h-11 disabled:opacity-50 disabled:cursor-not-allowed">{t.cancel}</button>
              <Button onClick={saveUser} disabled={userSaving} className="flex-1">
                {userSaving ? t.settings_saving : t.save}
              </Button>
            </div>
          </div>
        </div>
      )}</ERPModal>

      <ERPModal open={!!roleModal}>{roleModal && (
        <div className="fixed inset-0 bg-black/50 flex items-center justify-center z-[60] p-4">
          <div className="bg-surface-1 rounded-xl p-6 w-full max-w-md shadow-xl max-h-[90vh] overflow-y-auto">
            <h3 className="font-bold text-lg mb-4"><Lock className="inline w-5 h-5 mr-1.5 align-[-2px]" />{roleModal.id ? t.settings_role_modal_edit : t.settings_role_modal_add}</h3>
            <div className="mb-4">
              <label className="block text-xs font-medium text-ink-secondary mb-1">{t.settings_role_name}</label>
              <input type="text" value={roleModal.name} onChange={e => setRoleModal({...roleModal, name: e.target.value})} className="w-full p-2 border rounded-lg text-sm" />
            </div>
            <div className="mb-4">
              <label className="block text-xs font-medium text-ink-secondary mb-2">{t.settings_role_permissions}</label>
              <div className="grid grid-cols-2 gap-2">
                {ALL_PAGES.map(p => {
                  const checked = (roleModal.permissions || []).includes(p.key)
                  const allowed = canAssignPermission(p.key)
                  return (
                    <label key={p.key} className={`flex items-center gap-2 p-2 border rounded-lg ${allowed ? 'cursor-pointer hover:bg-surface-2' : 'opacity-50'}`}>
                      <input type="checkbox" checked={checked} disabled={!allowed && !checked} onChange={() => togglePerm(p.key)} className="w-4 h-4" />
                      <p.icon className="w-4 h-4 shrink-0" /><span className="text-sm">{p.label}</span>
                    </label>
                  )
                })}
                 {SPECIAL_ACTION_PERMISSIONS.map(permission => {
                   const checked = (roleModal.permissions || []).includes(permission.key)
                   const allowed = canAssignPermission(permission.key)
                   return <label key={permission.key} className={`flex items-center gap-2 p-2 border rounded-lg ${allowed ? 'cursor-pointer hover:bg-surface-2' : 'opacity-50'}`}>
                     <input type="checkbox" checked={checked} disabled={!allowed && !checked} onChange={() => togglePerm(permission.key)} className="w-4 h-4" />
                     <span className="text-sm">{permission.label}</span>
                   </label>
                 })}
              </div>
            </div>
            <div className="flex gap-2">
              <button onClick={() => setRoleModal(null)} className="flex-1 py-2 border border-line rounded-lg text-sm min-h-11">{t.cancel}</button>
              <Button onClick={saveRole} disabled={roleSaving || !roleModal.name} className="flex-1">
                {roleSaving ? t.settings_saving : t.save}
              </Button>
            </div>
          </div>
        </div>
      )}</ERPModal>

      {/* Logout Confirm */}
      {showLogout && (
      <ERPModal open={showLogout} onClose={() => setShowLogout(false)} ariaLabel={t.logout_confirm}>
        <div className="fixed inset-0 bg-black/50 flex items-center justify-center z-[70] p-4">
          <div className="bg-surface-1 rounded-2xl p-6 w-full max-w-sm shadow-2xl text-center">
            <LogOut className="w-12 h-12 mx-auto mb-3 text-warning" />
            <h2 className="font-bold text-lg mb-2 text-[var(--color-text)]">{t.logout_confirm}</h2>
            <p className="text-sm text-ink-muted mb-5">{t.logout_confirm_desc}</p>
            <div className="flex gap-3">
              <button onClick={() => setShowLogout(false)}
                className="flex-1 py-2.5 min-h-11 border-2 rounded-xl text-sm font-medium border-line text-ink active:scale-95">
                {t.cancel}
              </button>
              <button onClick={handleLogout}
                className="flex-1 py-2.5 min-h-11 bg-orange-500 text-white rounded-xl text-sm font-medium active:scale-95 hover:brightness-110">
                <LogOut className="inline w-4 h-4 mr-1" />{t.logout}
              </button>
            </div>
          </div>
        </div>
      </ERPModal>
      )}

      {/* Delete Account Confirm */}
      {showDeleteAccount && (
      <ERPModal open={showDeleteAccount} onClose={() => { setShowDeleteAccount(false); setDeleteConfirmText(''); setDeleteCompanyConfirmText('') }} ariaLabel={t.delete_company}>
        <div className="fixed inset-0 bg-black/50 flex items-center justify-center z-[70] p-4">
          <div className="bg-surface-1 rounded-2xl p-6 w-full max-w-sm shadow-2xl">
            <div className="text-center mb-4">
              <AlertTriangle className="w-12 h-12 mx-auto mb-3 text-danger" />
              <h2 className="font-bold text-lg text-danger">{t.delete_company}</h2>
              <p className="text-sm text-ink-muted mt-2">{t.delete_company_warning}</p>
              <p className="text-sm font-bold text-danger mt-2">{company?.name || '—'}</p>
            </div>
            <div className="mb-4 p-3 bg-danger-bg rounded-xl border border-danger-border space-y-3">
              <div>
                <p className="text-xs text-danger font-medium mb-2">{t.type_company_name_to_confirm}</p>
                <input type="text" value={deleteCompanyConfirmText}
                  onChange={e => setDeleteCompanyConfirmText(e.target.value)}
                  className="w-full p-2 border border-red-300 rounded-lg text-sm"
                  placeholder={company?.name || ''} autoComplete="off" />
              </div>
              <div>
                <p className="text-xs text-danger font-medium mb-2">{t.type_delete_to_confirm}</p>
              <input type="text" value={deleteConfirmText}
                onChange={e => setDeleteConfirmText(e.target.value)}
                className="w-full p-2 border border-red-300 rounded-lg text-sm text-center font-bold tracking-widest"
                placeholder="DELETE" autoComplete="off" />
              </div>
            </div>
            <div className="flex gap-3">
              <button onClick={() => { setShowDeleteAccount(false); setDeleteConfirmText(''); setDeleteCompanyConfirmText('') }}
                className="flex-1 py-2.5 min-h-11 border-2 rounded-xl text-sm font-medium active:scale-95">
                {t.cancel}
              </button>
              <button onClick={handleDeleteAccount}
                disabled={deleteConfirmText !== 'DELETE' || !company?.name?.trim() || deleteCompanyConfirmText.trim() !== company.name.trim() || deleting}
                className="flex-1 py-2.5 min-h-11 bg-red-600 text-white rounded-xl text-sm font-medium active:scale-95 hover:brightness-110 disabled:opacity-40">
                {deleting ? t.deleting : <><Trash2 className="inline w-4 h-4 mr-1" />{t.delete_company}</>}
              </button>
            </div>
          </div>
        </div>
      </ERPModal>
      )}

      <ConfirmModal open={confirmState.open} message={confirmState.msg}
        onConfirm={() => { hideConfirm(); confirmState.cb() }} onCancel={hideConfirm} />
    </AppLayout>
  )
}
