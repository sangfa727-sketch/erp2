'use client'
import ERPModal from '@/components/ui/ERPModal'
import Button from '@/components/ui/Button'
import ERPSelect from '@/components/ui/ERPSelect'
import { useEffect, useState, type FormEvent } from 'react'
import { createClient } from '@/lib/supabase'
import { getCompanyId } from '@/lib/getCompanyId'
import AppLayout from '@/components/layout/AppLayout'
import { useI18n } from '@/lib/i18n'
import { CircleCheck, ClipboardList, PackageX, StickyNote, Undo2, Warehouse } from 'lucide-react'

const STATUS_COLORS: Record<string,string> = {
  pending: 'erp-record-pill--warning',
  posted: 'erp-record-pill--success',
  void: 'erp-record-pill--danger',
}

export default function DamagedStockPage() {
  const supabase = createClient() // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS
  const { t } = useI18n()
  const tAny = t as any
  const [items, setItems] = useState<any[]>([])
  const [supplierReturns, setSupplierReturns] = useState<any[]>([])
  const [bankAccounts, setBankAccounts] = useState<any[]>([])
  const [canManageDamage, setCanManageDamage] = useState(false)
  const [canManagePurchases, setCanManagePurchases] = useState(false)
  const [canManagePos, setCanManagePos] = useState(false)
  const [returnCaseAction, setReturnCaseAction] = useState<any | null>(null)
  const [returnCaseActionType, setReturnCaseActionType] = useState<'accepted'|'credit_note_confirmed'|'refund_recorded'|'offset_recorded'|'rejected'|'physical_return_received'>('accepted')
  const [returnCaseQuantity, setReturnCaseQuantity] = useState('')
  const [returnCaseAmount, setReturnCaseAmount] = useState('')
  const [returnCaseReference, setReturnCaseReference] = useState('')
  const [returnCaseBankId, setReturnCaseBankId] = useState('')
  const [returnCaseNote, setReturnCaseNote] = useState('')
  const [returnCaseRequestKey, setReturnCaseRequestKey] = useState('')
  const [returnCaseAttempted, setReturnCaseAttempted] = useState(false)
  const [returnCaseSubmitting, setReturnCaseSubmitting] = useState(false)
  const [returnCaseError, setReturnCaseError] = useState('')
  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState('')
  const [loadedCompanyId, setLoadedCompanyId] = useState<string | null>(null)
  const [returningItem, setReturningItem] = useState<any | null>(null)
  const [returnQuantity, setReturnQuantity] = useState('')
  const [returnNote, setReturnNote] = useState('')
  const [returnRequestKey, setReturnRequestKey] = useState('')
  const [returnAttempted, setReturnAttempted] = useState(false)
  const [returning, setReturning] = useState(false)
  const [returnError, setReturnError] = useState('')
  const [resellingItem, setResellingItem] = useState<any | null>(null)
  const [resaleQuantity, setResaleQuantity] = useState('')
  const [resalePrice, setResalePrice] = useState('')
  const [resaleNote, setResaleNote] = useState('')
  const [resaleRequestKey, setResaleRequestKey] = useState('')
  const [resaleAttempted, setResaleAttempted] = useState(false)
  const [reselling, setReselling] = useState(false)
  const [resaleError, setResaleError] = useState('')

  const fetchAll = async () => {
    setLoading(true)
    setLoadError('')
    let requestedCompanyId: string | null = null
    try {
      const cid = await getCompanyId()
      requestedCompanyId = cid || null
      if (!cid) {
        setItems([])
        setSupplierReturns([])
        setBankAccounts([])
        setCanManageDamage(false)
        setCanManagePurchases(false)
        setCanManagePos(false)
        setLoadedCompanyId(null)
        setLoadError('Company အချက်အလက် မရရှိပါ။ ပြန်လည် Login ဝင်ပြီး စစ်ဆေးပါ။')
        return
      }
      const [damageResult, returnResult, damagePermission, purchasePermission, posPermission] = await Promise.all([
        supabase.from('damaged_stock')
          .select('*,product:product_id(name,unit,selling_price),supplier:supplier_id(contact_name)')
          .eq('company_id', cid).order('created_at',{ascending:false}),
        supabase.from('damaged_stock_supplier_returns')
          .select('*,supplier:supplier_id(contact_name),events:damaged_stock_supplier_return_events(action,quantity,amount,reference,created_at)')
          .eq('company_id', cid).order('created_at',{ascending:false}),
        supabase.rpc('fn_has_manual_permission', { p_required_permissions: ['damaged_stock'] }),
        supabase.rpc('fn_has_manual_permission', { p_required_permissions: ['purchases'] }),
        supabase.rpc('fn_has_manual_permission', { p_required_permissions: ['pos'] }),
      ])
      if (damageResult.error) throw damageResult.error
      if (returnResult.error) throw returnResult.error
      const canPurchase = !purchasePermission.error && purchasePermission.data === true
      let bankAccountsSnapshot: any[] = []
      // Bank-account SELECT is gated by purchases/finance module permissions.
      // Keep all fetched rows local until the tenant identity is revalidated.
      if (canPurchase) {
        const { data: banks, error: bankError } = await supabase.from('bank_accounts')
          .select('id,account_name').eq('company_id', cid)
          .eq('is_active', true).eq('is_deleted', false)
        if (bankError) {
          console.error('[Damaged Stock] bank account lookup unavailable:', bankError)
        } else {
          bankAccountsSnapshot = banks || []
        }
      }
      const initialCompanyId = cid
      requestedCompanyId = null
      const confirmedCompanyId = await getCompanyId()
      if (confirmedCompanyId !== initialCompanyId) throw new Error('Active company changed during Damaged Stock refresh')
      requestedCompanyId = initialCompanyId
      // Commit the complete same-tenant snapshot only after every required read finishes.
      setItems(damageResult.data || [])
      setSupplierReturns(returnResult.data || [])
      setBankAccounts(bankAccountsSnapshot)
      setCanManageDamage(!damagePermission.error && damagePermission.data === true)
      setCanManagePurchases(canPurchase)
      setCanManagePos(!posPermission.error && posPermission.data === true)
      setLoadedCompanyId(cid)
    } catch (error) {
      console.error('[Damaged Stock] load failed:', error)
      // Preserve same-tenant read snapshots, but fail closed on every management action.
      // Never retain another tenant's rows when identity changes or cannot be verified.
      if (!requestedCompanyId || requestedCompanyId !== loadedCompanyId) {
        setItems([])
        setSupplierReturns([])
        setBankAccounts([])
        setLoadedCompanyId(null)
      }
      setCanManageDamage(false)
      setCanManagePurchases(false)
      setCanManagePos(false)
      setLoadError('ပျက်စီးကုန်ပစ္စည်းနှင့် Supplier Return အချက်အလက် ရယူ၍မရပါ။ ခဏအကြာ ပြန်ကြိုးစားပါ။')
    } finally {
      setLoading(false)
    }
  }
  useEffect(()=>{fetchAll()},[])

  const totalLoss = items.reduce((s,i)=>s + Number(i.qty_remaining ?? i.qty ?? 0) * Number(i.landed_unit_cost ?? i.unit_cost ?? 0),0)

  const openSupplierReturn = (item: any) => {
    setReturningItem(item)
    setReturnQuantity(String(item.qty_remaining ?? item.qty ?? 0))
    setReturnNote('')
    setReturnRequestKey(crypto.randomUUID ? crypto.randomUUID() : `dmg-return-${Date.now()}-${Math.random().toString(36).slice(2)}`)
    setReturnAttempted(false)
    setReturnError('')
  }

  const openDiscountedResale = (item: any) => {
    setResellingItem(item)
    setResaleQuantity(String(item.qty_remaining ?? item.qty ?? 0))
    setResalePrice('')
    setResaleNote('')
    setResaleRequestKey(crypto.randomUUID ? crypto.randomUUID() : `dmg-resale-${Date.now()}-${Math.random().toString(36).slice(2)}`)
    setResaleAttempted(false)
    setResaleError('')
  }

  const submitDiscountedResale = async (event: FormEvent) => {
    event.preventDefault()
    if (!resellingItem || reselling) return
    const quantity = Number(resaleQuantity)
    const unitPrice = Number(resalePrice)
    const remaining = Number(resellingItem.qty_remaining ?? resellingItem.qty ?? 0)
    const standardPrice = Number(resellingItem.product?.selling_price ?? 0)
    if (!Number.isFinite(quantity) || quantity <= 0 || quantity > remaining || Math.round(quantity * 100) !== quantity * 100) {
      setResaleError('ရောင်းချမည့် အရေအတွက်သည် လက်ကျန် Quarantine အရေအတွက်ထက် မကျော်ရပါ (ဒဿမ ၂ နေရာအထိ)')
      return
    }
    if (!Number.isFinite(unitPrice) || unitPrice <= 0 || unitPrice >= standardPrice || Math.round(unitPrice * 100) !== unitPrice * 100) {
      setResaleError('ရောင်းဈေးသည် ပုံမှန်ရောင်းဈေးထက် နိမ့်ပြီး ဒဿမ ၂ နေရာအထိ ဖြစ်ရပါမည်')
      return
    }
    setReselling(true)
    setResaleAttempted(true)
    setResaleError('')
    const idempotencyKey = resaleRequestKey || (crypto.randomUUID
      ? crypto.randomUUID()
      : `dmg-resale-${Date.now()}-${Math.random().toString(36).slice(2)}`)
    setResaleRequestKey(idempotencyKey)
    try {
      const { data, error } = await supabase.rpc('rpc_resell_damaged_stock_v2', {
        p_idempotency_key: idempotencyKey,
        p_damaged_stock_id: resellingItem.id,
        p_quantity: quantity,
        p_unit_price: unitPrice,
        p_customer_id: null,
        p_note: resaleNote.trim() || null,
      })
      if (error) throw error
      if (!data?.success) {
        setResaleError('Discounted Resale မအောင်မြင်ပါ။ ပြန်လည်စစ်ဆေးပါ။')
        return
      }
      setResellingItem(null)
      setResaleRequestKey('')
      setResaleAttempted(false)
      await fetchAll()
    } catch (error) {
      console.error('[Damaged Stock] discounted resale failed:', error)
      setResaleError('ပျက်စီးကုန်ပစ္စည်း ပြန်လည်ရောင်းချမှု မအောင်မြင်ပါ။ အခြေအနေကို ပြန်စစ်ပြီးမှ ထပ်ကြိုးစားပါ။')
    } finally {
      setReselling(false)
    }
    return
  }

  const submitSupplierReturn = async (event: FormEvent) => {
    event.preventDefault()
    if (!returningItem || returning) return
    const quantity = Number(returnQuantity)
    const remaining = Number(returningItem.qty_remaining ?? returningItem.qty ?? 0)
    if (!Number.isFinite(quantity) || quantity <= 0 || quantity > remaining || Math.round(quantity * 100) !== quantity * 100) {
      setReturnError('ပြန်ပို့မည့် အရေအတွက်သည် လက်ကျန် Quarantine အရေအတွက်ထက် မကျော်ရပါ (ဒဿမ ၂ နေရာအထိ)')
      return
    }
    setReturning(true)
    setReturnAttempted(true)
    setReturnError('')
    const idempotencyKey = returnRequestKey || (crypto.randomUUID
      ? crypto.randomUUID()
      : `dmg-return-${Date.now()}-${Math.random().toString(36).slice(2)}`)
    setReturnRequestKey(idempotencyKey)
    try {
      const { data, error } = await supabase.rpc('rpc_return_damaged_stock_to_supplier', {
        p_idempotency_key: idempotencyKey,
        p_damaged_stock_id: returningItem.id,
        p_quantity: quantity,
        p_note: returnNote.trim() || null,
      })
      if (error) throw error
      if (!data?.success) {
        setReturnError('Supplier Return မအောင်မြင်ပါ။ ပြန်လည်စစ်ဆေးပါ။')
        return
      }
      setReturningItem(null)
      setReturnRequestKey('')
      setReturnAttempted(false)
      await fetchAll()
    } catch (error) {
      console.error('[Damaged Stock] supplier return failed:', error)
      setReturnError('Supplier ထံ ပြန်ပို့ခြင်း မအောင်မြင်ပါ။ အခြေအနေကို ပြန်စစ်ပြီးမှ ထပ်ကြိုးစားပါ။')
    } finally {
      setReturning(false)
    }
    return
  }

  const openSupplierReturnCaseAction = (item: any, action: typeof returnCaseActionType) => {
    setReturnCaseAction(item)
    setReturnCaseActionType(action)
    setReturnCaseAmount('')
    setReturnCaseQuantity(action === 'accepted' ? String(Math.max(0, Number(item.quantity || 0) - Number(item.accepted_quantity || 0) - Number(item.rejected_quantity || 0))) : action === 'credit_note_confirmed' ? String(Math.max(0, Number(item.accepted_quantity || 0) - Number(item.credit_note_quantity || 0))) : action === 'rejected' ? String(Math.max(0, Number(item.quantity || 0) - Number(item.accepted_quantity || 0) - Number(item.rejected_quantity || 0))) : action === 'physical_return_received' ? String(Math.max(0, Number(item.rejected_quantity || 0) - Number(item.physical_return_received_quantity || 0))) : '')
    setReturnCaseReference('')
    setReturnCaseBankId('')
    setReturnCaseNote('')
    setReturnCaseRequestKey(crypto.randomUUID ? crypto.randomUUID() : `supplier-return-${Date.now()}-${Math.random().toString(36).slice(2)}`)
    setReturnCaseAttempted(false)
    setReturnCaseError('')
  }

  const submitSupplierReturnCaseAction = async (event: FormEvent) => {
    event.preventDefault()
    if (!returnCaseAction || returnCaseSubmitting) return
    const amount = Number(returnCaseAmount)
    const quantity = Number(returnCaseQuantity)
    const needsQuantity = ['accepted','credit_note_confirmed','rejected','physical_return_received'].includes(returnCaseActionType)
    const needsAmount = ['credit_note_confirmed','refund_recorded','offset_recorded'].includes(returnCaseActionType)
    if (needsQuantity && (!Number.isFinite(quantity) || quantity <= 0 || Math.round(quantity * 100) !== quantity * 100)) {
      setReturnCaseError('အရေအတွက်ကို 0 ထက်ကြီးပြီး ဒဿမ ၂ နေရာအထိ ထည့်ပါ။')
      return
    }
    if (needsAmount && (!Number.isFinite(amount) || amount <= 0 || Math.round(amount * 100) !== amount * 100)) {
      setReturnCaseError('ငွေပမာဏကို 0 ထက်ကြီးပြီး ဒဿမ ၂ နေရာအထိ ထည့်ပါ။')
      return
    }
    if (['credit_note_confirmed','offset_recorded','physical_return_received'].includes(returnCaseActionType) && !returnCaseReference.trim()) {
      setReturnCaseError('Credit Note / Offset Reference ထည့်ရန်လိုအပ်သည်။')
      return
    }
    if (returnCaseActionType === 'refund_recorded' && !returnCaseBankId) {
      setReturnCaseError('Refund လက်ခံသည့် Bank/Cash Account ကို ရွေးချယ်ပါ။')
      return
    }
    setReturnCaseSubmitting(true)
    setReturnCaseAttempted(true)
    setReturnCaseError('')
    const key = returnCaseRequestKey || (crypto.randomUUID
      ? crypto.randomUUID()
      : `supplier-return-${Date.now()}-${Math.random().toString(36).slice(2)}`)
    setReturnCaseRequestKey(key)
    try {
      const { data, error } = await supabase.rpc('rpc_update_damaged_supplier_return_v2', {
        p_idempotency_key: key,
        p_supplier_return_id: returnCaseAction.id,
        p_action: returnCaseActionType,
        p_quantity: needsQuantity ? quantity : null,
        p_amount: needsAmount ? amount : null,
        p_reference: returnCaseReference.trim() || null,
        p_bank_account_id: returnCaseActionType === 'refund_recorded' ? returnCaseBankId : null,
        p_note: returnCaseNote.trim() || null,
      })
      if (error) throw error
      if (!data?.success) throw new Error('Supplier Return update was not confirmed')
      setReturnCaseAction(null)
      setReturnCaseRequestKey('')
      setReturnCaseAttempted(false)
      await fetchAll()
    } catch (error) {
      console.error('[Damaged Stock] supplier return settlement failed:', error)
      setReturnCaseError('Supplier Return စာရင်းပြောင်းလဲမှု မအောင်မြင်ပါ။ လက်ကျန်အခြေအနေကို ပြန်စစ်ပြီးမှ ထပ်ကြိုးစားပါ။')
    } finally {
      setReturnCaseSubmitting(false)
    }
  }

  return (
    <AppLayout>
      <div className="erp-record-page erp-record-page--danger px-3 py-4 md:p-6 max-w-6xl mx-auto">
        <div className="erp-record-header">
          <div className="erp-record-heading">
            <span className="erp-record-heading-icon" aria-hidden="true"><PackageX className="w-5 h-5" /></span>
            <div className="min-w-0">
              <h1 className="text-xl md:text-2xl font-bold text-ink">{tAny.dmg_title}</h1>
              <p className="erp-record-subtitle">{tAny.dmg_subtitle}</p>
            </div>
          </div>
          <div className="erp-record-header-actions">
            <span className="erp-record-pill erp-record-pill--warning"><ClipboardList className="w-3.5 h-3.5" aria-hidden="true" />GRN မှ အလိုအလျောက်မှတ်တမ်းတင်သည်</span>
          </div>
        </div>

        {loadError && <div role="alert" className="erp-record-alert">{loadError}</div>}

        <details className="erp-record-notice">
          <summary>ပျက်စီးပစ္စည်းများသည် Quarantine Inventory Asset အဖြစ် ဆက်လက်ရှိနေသည်။</summary>
          <p className="mt-2">Supplier ထံ Physical Dispatch လုပ်ခြင်းသည် Transit မှတ်တမ်းသာဖြစ်ပြီး Inventory/AP/Supplier Balance ကို မပြောင်းပါ။ Supplier Acceptance နှင့် Credit Note Quantity/Amount အတည်ပြုပြီးမှသာ 1200 Inventory၊ 2100 AP၊ 5100 Damage Loss နှင့် 5200 Freight Loss ကို စာရင်းတင်သည်။ Supplier Reject ဖြစ်ပါက ပစ္စည်း အမှန်တကယ်ပြန်ရောက်ပြီး Evidence Reference မှတ်တမ်းတင်မှ Quarantine ပြန်တိုးသည်။</p>
        </details>

        <section className="erp-record-hero" aria-label="Quarantine Inventory Value">
          <div className="min-w-0">
            <p className="erp-record-hero-label"><Warehouse className="w-4 h-4" aria-hidden="true" />Quarantine Inventory Value</p>
            <p className="erp-record-hero-value">K {totalLoss.toLocaleString()}</p>
            <div className="erp-record-hero-meta">
              <span className="erp-record-pill erp-record-pill--tone">{items.length} {tAny.dmg_product}</span>
              <span className="erp-record-pill">{items.filter(item => item.status === 'pending').length} {tAny.dmg_status_pending}</span>
              <span className="erp-record-pill"><Undo2 className="w-3.5 h-3.5" aria-hidden="true" />{supplierReturns.length} Supplier Return</span>
            </div>
          </div>
          <span className="erp-record-hero-icon" aria-hidden="true"><PackageX className="w-7 h-7" /></span>
        </section>

        <section className="erp-record-section" aria-label={tAny.dmg_title}>
          <div className="erp-record-section-header">
            <div className="min-w-0">
              <h2 className="erp-record-section-title">{tAny.dmg_product}</h2>
              <p className="erp-record-section-desc">{tAny.dmg_supplier} · {tAny.dmg_qty} · {tAny.dmg_total_cost}</p>
            </div>
            <span className="erp-record-count">{items.length}</span>
          </div>

          <div className="erp-record-cards md:hidden">
            {loading ? (
              <div className="erp-record-empty" aria-busy="true"><span className="erp-record-empty-icon"><PackageX className="w-5 h-5" /></span>{t.loading}</div>
            ) : items.length === 0 ? (
              <div className="erp-record-empty"><span className="erp-record-empty-icon"><CircleCheck className="w-5 h-5" /></span>{tAny.dmg_no_records}</div>
            ) : items.map(item => {
              const remaining = Number(item.qty_remaining ?? item.qty ?? 0)
              const landedUnitCost = Number(item.landed_unit_cost ?? item.unit_cost ?? 0)
              return (
                <article key={item.id} className="erp-record-card">
                  <div className="erp-record-card-head">
                    <div className="flex items-start gap-3 min-w-0">
                      <span className="erp-record-avatar" aria-hidden="true"><PackageX className="w-5 h-5" /></span>
                      <div className="min-w-0">
                        <p className="erp-record-name">{item.product?.name} <span className="text-xs font-medium text-ink-muted">{item.product?.unit}</span></p>
                        <p className="erp-record-meta">{item.supplier?.contact_name || '-'}{item.source_grn_id ? ' · GRN ' + String(item.source_grn_id).slice(0,8) : ''}</p>
                        <p className="erp-record-date">{new Date(item.created_at).toLocaleDateString()}</p>
                      </div>
                    </div>
                    <span className={`erp-record-pill ${STATUS_COLORS[item.status] || ''}`}>{tAny['dmg_status_' + item.status] || item.status}</span>
                  </div>
                  <div className="erp-record-metrics">
                    <div className="erp-record-metric"><p className="erp-record-metric-label">{tAny.dmg_qty}</p><p className="erp-record-metric-value">{remaining.toLocaleString()} / {Number(item.qty).toLocaleString()}</p></div>
                    <div className="erp-record-metric"><p className="erp-record-metric-label">Landed {tAny.dmg_unit_cost}</p><p className="erp-record-metric-value">K {landedUnitCost.toLocaleString()}</p></div>
                    <div className="erp-record-metric"><p className="erp-record-metric-label">{tAny.dmg_total_cost}</p><p className="erp-record-metric-value erp-record-metric-value--danger">K {(remaining * landedUnitCost).toLocaleString()}</p></div>
                  </div>
                  {item.note && <p className="erp-record-meta mt-3"><StickyNote className="inline w-3.5 h-3.5 mr-1" />{item.note}</p>}
                  {item.status === 'pending' && remaining > 0 && ['quarantine','partially_disposed'].includes(item.disposition) && (
                    <div className="erp-record-card-actions">
                      {item.supplier_id && canManageDamage && canManagePurchases && (
                        <button type="button" onClick={() => openSupplierReturn(item)} className="erp-record-action erp-record-action--warning">
                          <Undo2 className="w-4 h-4" aria-hidden="true" />Supplier Return
                        </button>
                      )}
                      {canManageDamage && canManagePos && (
                        <button type="button" onClick={() => openDiscountedResale(item)} className="erp-record-action erp-record-action--primary">Discounted Resale</button>
                      )}
                    </div>
                  )}
                </article>
              )
            })}
          </div>

          <div className="erp-record-table-wrap hidden md:block">
            <table className="erp-record-table min-w-[920px]">
              <thead>
                <tr>
                  <th>{tAny.dmg_product}</th>
                  <th>{tAny.dmg_supplier}</th>
                  <th className="is-numeric">{tAny.dmg_qty}</th>
                  <th className="is-numeric">Landed {tAny.dmg_unit_cost}</th>
                  <th className="is-numeric">{tAny.dmg_total_cost}</th>
                  <th>{tAny.dmg_status}</th>
                  <th>{tAny.dmg_date}</th>
                  <th className="is-numeric">{tAny.dmg_action}</th>
                </tr>
              </thead>
              <tbody>
                {loading ? (
                  <tr><td colSpan={8}><div className="erp-record-empty" aria-busy="true">{t.loading}</div></td></tr>
                ) : items.length === 0 ? (
                  <tr><td colSpan={8}><div className="erp-record-empty"><span className="erp-record-empty-icon"><CircleCheck className="w-5 h-5" /></span>{tAny.dmg_no_records}</div></td></tr>
                ) : items.map(item => {
                  const remaining = Number(item.qty_remaining ?? item.qty ?? 0)
                  const landedUnitCost = Number(item.landed_unit_cost ?? item.unit_cost ?? 0)
                  return (
                    <tr key={item.id}>
                      <td>
                        <div className="flex items-center gap-3 min-w-0">
                          <span className="erp-record-avatar" aria-hidden="true"><PackageX className="w-5 h-5" /></span>
                          <div className="min-w-0">
                            <p className="erp-record-name">{item.product?.name} <span className="text-xs font-medium text-ink-muted">{item.product?.unit}</span></p>
                            {item.source_grn_id && <p className="erp-record-meta">GRN {String(item.source_grn_id).slice(0,8)}</p>}
                            {item.note && <p className="erp-record-meta"><StickyNote className="inline w-3.5 h-3.5 mr-1" />{item.note}</p>}
                          </div>
                        </div>
                      </td>
                      <td className="text-ink-muted">{item.supplier?.contact_name || '-'}</td>
                      <td className="is-numeric font-semibold">{remaining.toLocaleString()} / {Number(item.qty).toLocaleString()}</td>
                      <td className="is-numeric">
                        K {landedUnitCost.toLocaleString()}
                        {Number(item.unit_cost || 0) !== landedUnitCost && <span className="block text-xs text-ink-muted">{tAny.dmg_unit_cost}: K {Number(item.unit_cost).toLocaleString()}</span>}
                      </td>
                      <td className="is-numeric font-bold text-danger">K {(remaining * landedUnitCost).toLocaleString()}</td>
                      <td><span className={`erp-record-pill ${STATUS_COLORS[item.status] || ''}`}>{tAny['dmg_status_' + item.status] || item.status}</span></td>
                      <td className="whitespace-nowrap text-ink-muted">{new Date(item.created_at).toLocaleDateString()}</td>
                      <td className="is-numeric">
                        {item.status === 'pending' && remaining > 0 && ['quarantine','partially_disposed'].includes(item.disposition) ? (
                          <div className="flex flex-wrap justify-end gap-2">
                            {item.supplier_id && canManageDamage && canManagePurchases && (
                              <button type="button" onClick={() => openSupplierReturn(item)} className="erp-record-action erp-record-action--warning">
                                <Undo2 className="w-4 h-4" aria-hidden="true" />Supplier Return
                              </button>
                            )}
                            {canManageDamage && canManagePos && (
                              <button type="button" onClick={() => openDiscountedResale(item)} className="erp-record-action erp-record-action--primary">Discounted Resale</button>
                            )}
                          </div>
                        ) : <span className="text-ink-muted">—</span>}
                      </td>
                    </tr>
                  )
                })}
              </tbody>
            </table>
          </div>
        </section>

        {supplierReturns.length > 0 && (
          <section className="erp-record-section erp-record-section--info" aria-label="Supplier Return Settlement Tracking">
            <div className="erp-record-section-header erp-record-section-header--info">
              <div className="min-w-0">
                <h2 className="erp-record-section-title">Supplier Return Settlement Tracking</h2>
                <p className="erp-record-section-desc">Dispatch သည် Transit မှတ်တမ်းသာဖြစ်သည်။ Acceptance နှင့် Credit Note ကို Quantity အလိုက် အတည်ပြုပြီးမှ Accounting တင်သည်။ Rejection ဖြစ်ပါက Physical Receipt Evidence ရမှ Quarantine ပြန်တိုးသည်။ Legacy မှတ်တမ်းများကို ပြန်လည်စာရင်းမတင်နိုင်ပါ။</p>
              </div>
              <span className="erp-record-count">{supplierReturns.length}</span>
            </div>
            <div className="erp-record-cards lg:!grid lg:grid-cols-2">
              {supplierReturns.map(item => {
                const creditAmount = Number(item.credit_note_amount || 0)
                const creditNoteRefunded = Number(item.credit_note_refunded_amount || 0)
                const offsetAmount = Number(item.offset_amount || 0)
                const acceptedQuantity = Number(item.accepted_quantity || 0)
                const rejectedQuantity = Number(item.rejected_quantity || 0)
                const creditedQuantity = Number(item.credit_note_quantity || 0)
                const receivedQuantity = Number(item.physical_return_received_quantity || 0)
                const remainingAcceptedQuantity = Math.max(0, acceptedQuantity - creditedQuantity)
                const remainingUndecidedQuantity = Math.max(0, Number(item.quantity || 0) - acceptedQuantity - rejectedQuantity)
                const remainingCreditAmount = Math.max(0, creditAmount - creditNoteRefunded - offsetAmount)
                const canAccept = canManageDamage && canManagePurchases
                  && ['awaiting_supplier','accepted','credit_note_confirmed','partially_refunded','partially_offset','partially_settled','settled','rejected','rejected_return_received'].includes(item.status)
                  && remainingUndecidedQuantity > 0
                const canConfirmNote = canManageDamage && canManagePurchases
                  && ['accepted','credit_note_confirmed','partially_refunded','partially_offset','partially_settled','settled','rejected','rejected_return_received'].includes(item.status)
                  && remainingAcceptedQuantity > 0
                const canRefund = canManageDamage && canManagePurchases && item.status !== 'legacy_review' && bankAccounts.length > 0
                  && remainingCreditAmount > 0
                const canOffset = canManageDamage && canManagePurchases && item.status !== 'legacy_review' && remainingCreditAmount > 0
                const canReceivePhysicalReturn = canManageDamage && canManagePurchases && item.status !== 'legacy_review'
                  && rejectedQuantity > receivedQuantity
                return (
                  <article key={item.id} className="erp-record-card">
                    <div className="erp-record-card-head">
                      <div className="flex items-start gap-3 min-w-0">
                        <span className="erp-record-avatar" aria-hidden="true"><Undo2 className="w-5 h-5" /></span>
                        <div className="min-w-0">
                          <p className="erp-record-name">{item.supplier?.contact_name || 'Supplier'} · {Number(item.quantity).toLocaleString()} units</p>
                          <p className="erp-record-meta">Return ID: {String(item.id).slice(0,8)} · {new Date(item.created_at).toLocaleDateString()}</p>
                        </div>
                      </div>
                      <span className="erp-record-pill erp-record-pill--info">{({awaiting_supplier:'Supplier အတည်ပြုရန်',accepted:'Supplier လက်ခံပြီး',credit_note_confirmed:'Credit Note အတည်ပြုပြီး',partially_refunded:'တစ်စိတ်တစ်ပိုင်း Refund',partially_offset:'တစ်စိတ်တစ်ပိုင်း Offset',partially_settled:'တစ်စိတ်တစ်ပိုင်းရှင်းပြီး',refunded:'Refund ပြီး',offset:'Offset ပြီး',settled:'Credit Note အပြည့်အဝရှင်းပြီး',rejected:'Supplier ငြင်းပယ် — ပစ္စည်းပြန်ရောက်ရန်စောင့်ဆိုင်း',rejected_return_received:'ပစ္စည်းတစ်စိတ်တစ်ပိုင်း/အားလုံး ပြန်လက်ခံပြီး',legacy_review:'အထောက်အထား ပြန်စစ်ရန်'} as Record<string,string>)[item.status] || item.status}</span>
                    </div>
                    <div className="erp-record-metrics erp-record-metrics--4">
                      <div className="erp-record-metric"><p className="erp-record-metric-label">Dispatch Estimate</p><p className="erp-record-metric-value">K {Number(item.supplier_amount).toLocaleString()}</p></div>
                      <div className="erp-record-metric"><p className="erp-record-metric-label">Freight Estimate</p><p className="erp-record-metric-value">K {Number(item.freight_loss_amount).toLocaleString()}</p></div>
                      <div className="erp-record-metric"><p className="erp-record-metric-label">Accepted Qty</p><p className="erp-record-metric-value erp-record-metric-value--success">{acceptedQuantity.toLocaleString()}</p></div>
                      <div className="erp-record-metric"><p className="erp-record-metric-label">Rejected Qty</p><p className="erp-record-metric-value erp-record-metric-value--danger">{rejectedQuantity.toLocaleString()}</p></div>
                      <div className="erp-record-metric"><p className="erp-record-metric-label">Credit Note Qty</p><p className="erp-record-metric-value">{creditedQuantity.toLocaleString()}</p></div>
                      <div className="erp-record-metric"><p className="erp-record-metric-label">Physical Return Received</p><p className="erp-record-metric-value">{receivedQuantity.toLocaleString()} / {rejectedQuantity.toLocaleString()}</p></div>
                      <div className="erp-record-metric"><p className="erp-record-metric-label">Credit Note</p><p className="erp-record-metric-value">K {creditAmount.toLocaleString()}</p></div>
                      <div className="erp-record-metric"><p className="erp-record-metric-label">Credit Note Refunded</p><p className="erp-record-metric-value">K {creditNoteRefunded.toLocaleString()}</p></div>
                      <div className="erp-record-metric"><p className="erp-record-metric-label">Refunded</p><p className="erp-record-metric-value erp-record-metric-value--success">K {Number(item.refunded_amount||0).toLocaleString()}</p></div>
                      <div className="erp-record-metric"><p className="erp-record-metric-label">AP Offset</p><p className="erp-record-metric-value">K {Number(item.offset_amount||0).toLocaleString()}</p></div>
                    </div>
                    {item.events?.length > 0 && (
                      <div className="erp-record-items">
                        {item.events.slice().sort((a: any, b: any) => Date.parse(b.created_at) - Date.parse(a.created_at)).slice(0,3).map((event: any, index: number) => (
                          <div key={event.created_at + event.action + index} className="erp-record-item">
                            <span className="erp-record-item-name">{event.action.replace(/_/g,' ')}{Number(event.quantity || 0) > 0 ? ` · Qty ${Number(event.quantity).toLocaleString()}` : ''}</span>
                            <span className="erp-record-item-meta">K {Number(event.amount || 0).toLocaleString()} · {event.reference || '—'} · {new Date(event.created_at).toLocaleDateString()}</span>
                          </div>
                        ))}
                      </div>
                    )}
                    {canManageDamage && canManagePurchases && (
                      <div className="erp-record-card-actions">
                        {canAccept && <button type="button" onClick={() => openSupplierReturnCaseAction(item,'accepted')} className="erp-record-action">Record Accepted Qty</button>}
                        {canConfirmNote && <button type="button" onClick={() => openSupplierReturnCaseAction(item,'credit_note_confirmed')} className="erp-record-action">Confirm Credit Note</button>}
                        {canRefund && <button type="button" onClick={() => openSupplierReturnCaseAction(item,'refund_recorded')} className="erp-record-action erp-record-action--success">Record Refund</button>}
                        {canOffset && <button type="button" onClick={() => openSupplierReturnCaseAction(item,'offset_recorded')} className="erp-record-action">Record AP Offset</button>}
                        {item.status !== 'legacy_review' && remainingUndecidedQuantity > 0 && <button type="button" onClick={() => openSupplierReturnCaseAction(item,'rejected')} className="erp-record-action erp-record-action--danger">Supplier Rejected</button>}
                        {canReceivePhysicalReturn && <button type="button" onClick={() => openSupplierReturnCaseAction(item,'physical_return_received')} className="erp-record-action erp-record-action--success">Record Physical Receipt</button>}
                      </div>
                    )}
                  </article>
                )
              })}
            </div>
          </section>
        )}
      </div>

      <ERPModal open={!!resellingItem}>{resellingItem && (
        <div className="fixed inset-0 z-[100] bg-black/50 flex items-end sm:items-center justify-center sm:p-4">
          <form onSubmit={submitDiscountedResale} className="erp-mobile-form-sheet erp-record-page erp-record-page--danger w-full sm:max-w-md rounded-t-2xl sm:rounded-2xl bg-surface-1 shadow-xl p-5 space-y-4 max-h-[90vh] overflow-y-auto border border-line">
            <div>
              <h2 className="text-lg font-bold text-ink">Discounted Resale</h2>
              <p className="text-sm text-ink-muted mt-1">{resellingItem.product?.name}</p>
              <p className="text-xs text-ink-muted mt-1">လက်ကျန် Quarantine: {Number(resellingItem.qty_remaining ?? resellingItem.qty ?? 0).toLocaleString()} · ပုံမှန်ရောင်းဈေး: K {Number(resellingItem.product?.selling_price||0).toLocaleString()}</p>
            </div>
            <label className="block text-sm font-medium text-ink-secondary">
              ရောင်းချမည့် အရေအတွက်
              <input type="number" min="0.01" step="0.01" max={Number(resellingItem.qty_remaining ?? resellingItem.qty ?? 0)}
                value={resaleQuantity} disabled={resaleAttempted || reselling}
                onChange={e=>setResaleQuantity(e.target.value)}
                required className="pos-search mt-1 w-full px-3 py-2 text-sm" />
            </label>
            <label className="block text-sm font-medium text-ink-secondary">
              Discounted unit price (Company price override ဖွင့်ထားရန်လိုသည်)
              <input type="number" min="0.01" step="0.01" max={Number(resellingItem.product?.selling_price||0)}
                value={resalePrice} disabled={resaleAttempted || reselling}
                onChange={e=>setResalePrice(e.target.value)}
                required className="pos-search mt-1 w-full px-3 py-2 text-sm" />
            </label>
            <div className="erp-record-notice !mb-0">
              ရောင်းရငွေ: K {(Math.round(Number(resaleQuantity||0)*Number(resalePrice||0)*100)/100).toLocaleString()}<br/>
              Landed cost: K {(Math.round(Number(resaleQuantity||0)*Number(resellingItem.landed_unit_cost||0)*100)/100).toLocaleString()}<br/>
              ခန့်မှန်းအမြတ်/အရှုံး: K {((Math.round(Number(resaleQuantity||0)*Number(resalePrice||0)*100)/100)-(Math.round(Number(resaleQuantity||0)*Number(resellingItem.landed_unit_cost||0)*100)/100)).toLocaleString()}
            </div>
            <label className="block text-sm font-medium text-ink-secondary">
              မှတ်ချက် (မဖြစ်မနေမဟုတ်)
              <textarea value={resaleNote} disabled={resaleAttempted || reselling}
                onChange={e=>setResaleNote(e.target.value)} rows={2}
                className="pos-search mt-1 w-full px-3 py-2 text-sm" />
            </label>
            {resaleError && <p className="text-sm text-danger">{resaleError}</p>}
            <div className="flex justify-end gap-2">
              <button type="button" disabled={reselling}
                onClick={()=>{setResellingItem(null);setResaleRequestKey('');setResaleAttempted(false);void fetchAll()}}
                className="erp-record-action">ပယ်ဖျက်</button>
              <Button type="submit" disabled={reselling}>
                {reselling ? 'လုပ်ဆောင်နေသည်…' : 'Discounted Resale အတည်ပြုမည်'}
              </Button>
            </div>
          </form>
        </div>
      )}</ERPModal>

      <ERPModal open={!!returningItem}>{returningItem && (
        <div className="fixed inset-0 z-[100] bg-black/50 flex items-end sm:items-center justify-center sm:p-4">
          <form onSubmit={submitSupplierReturn} className="erp-mobile-form-sheet erp-record-page erp-record-page--danger w-full sm:max-w-md rounded-t-2xl sm:rounded-2xl bg-surface-1 shadow-xl p-5 space-y-4 max-h-[90vh] overflow-y-auto border border-line">
            <div>
              <h2 className="text-lg font-bold text-ink">Supplier Return</h2>
              <p className="text-sm text-ink-muted mt-1">{returningItem.product?.name} · {returningItem.supplier?.contact_name}</p>
              <p className="text-xs text-ink-muted mt-1">လက်ကျန် Quarantine: {Number(returningItem.qty_remaining ?? returningItem.qty ?? 0).toLocaleString()}</p>
            </div>
            <label className="block text-sm font-medium text-ink-secondary">
              ပြန်ပို့မည့် အရေအတွက်
              <input
                type="number" min="0.01" step="0.01" max={Number(returningItem.qty_remaining ?? returningItem.qty ?? 0)}
                value={returnQuantity} disabled={returnAttempted || returning} onChange={e=>setReturnQuantity(e.target.value)}
                required className="pos-search mt-1 w-full px-3 py-2 text-sm"
              />
            </label>
            <div className="erp-record-modal-summary text-sm text-warning">
              Physical Dispatch Quantity: {Number(returnQuantity||0).toLocaleString()}<br/>
              Accounting: Dispatch အချိန်တွင် Journal/AP/Supplier Balance မပြောင်းပါ။ Supplier Acceptance နှင့် အတည်ပြု Credit Note ရမှသာ Accounting ပြုလုပ်မည်။
            </div>
            <label className="block text-sm font-medium text-ink-secondary">
              မှတ်ချက် (မဖြစ်မနေမဟုတ်)
              <textarea value={returnNote} disabled={returnAttempted || returning} onChange={e=>setReturnNote(e.target.value)} rows={2}
                className="pos-search mt-1 w-full px-3 py-2 text-sm" />
            </label>
            {returnError && <p className="text-sm text-danger">{returnError}</p>}
            <div className="flex justify-end gap-2">
              <button type="button" disabled={returning} onClick={()=>{setReturningItem(null);setReturnRequestKey('');setReturnAttempted(false);void fetchAll()}}
                className="erp-record-action">ပယ်ဖျက်</button>
              <button type="submit" disabled={returning}
                className="erp-record-action erp-record-action--primary">
                {returning ? 'လုပ်ဆောင်နေသည်…' : 'Supplier ထံ ပြန်ပို့မှု မှတ်တမ်းတင်မည်'}
              </button>
            </div>
          </form>
        </div>
      )}</ERPModal>

      <ERPModal open={!!returnCaseAction}>
        {returnCaseAction && (
          <div className="fixed inset-0 z-[100] bg-black/50 flex items-end sm:items-center justify-center sm:p-4">
            <form onSubmit={submitSupplierReturnCaseAction} className="erp-mobile-form-sheet erp-record-page erp-record-page--danger w-full sm:max-w-md rounded-t-2xl sm:rounded-2xl bg-surface-1 shadow-xl p-5 space-y-4 max-h-[90vh] overflow-y-auto border border-line">
              <div>
                <h2 className="text-lg font-bold text-ink">Supplier Return — {({
                  accepted:'Supplier Acceptance',
                  credit_note_confirmed:'Credit Note Confirmation',
                  refund_recorded:'Record Supplier Refund',
                  offset_recorded:'Record AP Offset',
                  rejected:'Supplier Rejection',
                  physical_return_received:'Record Physical Return Receipt',
                } as Record<string,string>)[returnCaseActionType]}</h2>
                <p className="text-sm text-ink-muted mt-1">{returnCaseAction.supplier?.contact_name || 'Supplier'} · K {Number(returnCaseAction.supplier_amount).toLocaleString()}</p>
              </div>
              {['accepted','credit_note_confirmed','rejected','physical_return_received'].includes(returnCaseActionType) && (
                <label className="block text-sm font-medium text-ink-secondary">
                  {returnCaseActionType === 'accepted' ? 'Supplier လက်ခံသည့် အရေအတွက်' : returnCaseActionType === 'credit_note_confirmed' ? 'Credit Note အတွက် အတည်ပြုအရေအတွက်' : returnCaseActionType === 'rejected' ? 'Supplier ငြင်းပယ်သည့် အရေအတွက်' : 'ကုမ္ပဏီထံ အမှန်တကယ် ပြန်ရောက်သည့် အရေအတွက်'}
                  <input type="number" min="0.01" step="0.01"
                    max={returnCaseActionType === 'accepted' || returnCaseActionType === 'rejected'
                      ? Math.max(0,Number(returnCaseAction.quantity||0)-Number(returnCaseAction.accepted_quantity||0)-Number(returnCaseAction.rejected_quantity||0))
                      : returnCaseActionType === 'credit_note_confirmed'
                        ? Math.max(0,Number(returnCaseAction.accepted_quantity||0)-Number(returnCaseAction.credit_note_quantity||0))
                        : Math.max(0,Number(returnCaseAction.rejected_quantity||0)-Number(returnCaseAction.physical_return_received_quantity||0))}
                    value={returnCaseQuantity} disabled={returnCaseAttempted || returnCaseSubmitting}
                    onChange={e=>setReturnCaseQuantity(e.target.value)} required
                    className="pos-search mt-1 w-full px-3 py-2 text-sm" />
                </label>
              )}
              {returnCaseActionType === 'credit_note_confirmed' && (
                <div className="erp-record-notice !mb-0 space-y-1">
                  {(() => {
                    const creditedBefore = Number(returnCaseAction.credit_note_quantity || 0)
                    const requestedQuantity = Number(returnCaseQuantity || 0)
                    const supplierUnitCost = Number(returnCaseAction.supplier_unit_cost || 0)
                    const landedUnitCost = Number(returnCaseAction.landed_unit_cost || 0)
                    const roundCurrency = (value: number) => Math.round((value + Number.EPSILON) * 100) / 100
                    const supplierCostDelta = roundCurrency((creditedBefore + requestedQuantity) * supplierUnitCost) - roundCurrency(creditedBefore * supplierUnitCost)
                    const landedValueDelta = roundCurrency((creditedBefore + requestedQuantity) * landedUnitCost) - roundCurrency(creditedBefore * landedUnitCost)
                    return (
                      <>
                        <p>Supplier Cost Basis: K {supplierCostDelta.toLocaleString()}</p>
                        <p>Landed Inventory Value: K {landedValueDelta.toLocaleString()}</p>
                        <p>Freight Loss (5200): K {(landedValueDelta - supplierCostDelta).toLocaleString()}</p>
                        <p>Damage Loss (5100): K {Math.max(0,supplierCostDelta-Number(returnCaseAmount||0)).toLocaleString()}</p>
                      </>
                    )
                  })()}
                </div>
              )}
              {['credit_note_confirmed','refund_recorded','offset_recorded'].includes(returnCaseActionType) && (
                <label className="block text-sm font-medium text-ink-secondary">
                  {returnCaseActionType === 'credit_note_confirmed' ? 'Credit Note Amount' : returnCaseActionType === 'refund_recorded' ? 'Refund Amount' : 'Offset Amount'}
                  <input type="number" min="0.01" step="0.01"
                    max={returnCaseActionType === 'credit_note_confirmed'
                      ? Math.max(0,
                          Math.round(((Number(returnCaseAction.credit_note_quantity||0)+Number(returnCaseQuantity||0))*Number(returnCaseAction.supplier_unit_cost||0)+Number.EPSILON)*100)/100
                          - Math.round((Number(returnCaseAction.credit_note_quantity||0)*Number(returnCaseAction.supplier_unit_cost||0)+Number.EPSILON)*100)/100)
                      : Math.max(0,Number(returnCaseAction.credit_note_amount||0)-Number(returnCaseAction.credit_note_refunded_amount||0)-Number(returnCaseAction.offset_amount||0))}
                    value={returnCaseAmount} disabled={returnCaseAttempted || returnCaseSubmitting}
                    onChange={e=>setReturnCaseAmount(e.target.value)} required className="pos-search mt-1 w-full px-3 py-2 text-sm" />
                </label>
              )}
              {['credit_note_confirmed','refund_recorded','offset_recorded','rejected','physical_return_received'].includes(returnCaseActionType) && (
                <label className="block text-sm font-medium text-ink-secondary">
                  Reference
                  <input value={returnCaseReference} disabled={returnCaseAttempted || returnCaseSubmitting}
                    onChange={e=>setReturnCaseReference(e.target.value)} required={['credit_note_confirmed','offset_recorded','physical_return_received'].includes(returnCaseActionType)}
                    className="pos-search mt-1 w-full px-3 py-2 text-sm" placeholder="Credit Note / Bank Ref / Invoice Ref / Physical Receipt Evidence" />
                </label>
              )}
              {returnCaseActionType === 'refund_recorded' && (
                <label className="block text-sm font-medium text-ink-secondary">
                  Refund လက်ခံသည့် Bank/Cash Account
                  <ERPSelect value={returnCaseBankId} disabled={returnCaseAttempted || returnCaseSubmitting}
                    onChange={e=>setReturnCaseBankId(e.target.value)} required className="pos-search mt-1 w-full px-3 py-2 text-sm">
                    <option value="">ရွေးချယ်ပါ</option>
                    {bankAccounts.map(bank => <option key={bank.id} value={bank.id}>{bank.account_name || bank.bank_name || bank.name || bank.id}</option>)}
                  </ERPSelect>
                </label>
              )}
              <label className="block text-sm font-medium text-ink-secondary">
                မှတ်ချက်
                <textarea value={returnCaseNote} disabled={returnCaseAttempted || returnCaseSubmitting}
                  onChange={e=>setReturnCaseNote(e.target.value)} rows={2} className="pos-search mt-1 w-full px-3 py-2 text-sm" />
              </label>
              {returnCaseError && <p role="alert" className="text-sm text-danger">{returnCaseError}</p>}
              <div className="flex justify-end gap-2">
                <button type="button" disabled={returnCaseSubmitting}
                  onClick={()=>{setReturnCaseAction(null);setReturnCaseRequestKey('');setReturnCaseAttempted(false)}}
                  className="erp-record-action">ပယ်ဖျက်</button>
                <button type="submit" disabled={returnCaseSubmitting}
                  className="erp-record-action erp-record-action--primary">
                  {returnCaseSubmitting ? 'လုပ်ဆောင်နေသည်…' : 'အတည်ပြုမည်'}
                </button>
              </div>
            </form>
          </div>
        )}
      </ERPModal>

    </AppLayout>
  )
}
