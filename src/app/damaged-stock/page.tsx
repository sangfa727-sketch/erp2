'use client'
import ERPModal from '@/components/ui/ERPModal'
import Button from '@/components/ui/Button'
import { useEffect, useState, type FormEvent } from 'react'
import { createClient } from '@/lib/supabase'
import { getCompanyId } from '@/lib/getCompanyId'
import AppLayout from '@/components/layout/AppLayout'
import { useI18n } from '@/lib/i18n'
import { StickyNote } from 'lucide-react'

const STATUS_COLORS: Record<string,string> = {
  pending: 'bg-warning-bg text-warning',
  posted: 'bg-success-bg text-success',
  void: 'bg-danger-bg text-danger',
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
      <div className="px-3 py-4 md:p-6 max-w-6xl mx-auto">
        <div className="flex items-center justify-between gap-3 mb-4">
          <div>
            <h1 className="text-xl md:text-2xl font-bold text-ink">{tAny.dmg_title}</h1>
          </div>
          <span className="text-xs px-3 py-2 rounded-lg bg-warning-bg text-warning border border-warning-border">GRN မှ အလိုအလျောက်မှတ်တမ်းတင်သည်</span>
        </div>

        {loadError && <div role="alert" className="mb-4 rounded-xl border border-danger-border bg-danger-bg px-4 py-3 text-sm text-danger">{loadError}</div>}

        <div className="mb-4 rounded-xl border border-info-border bg-info-bg p-3 text-sm text-info">
          ပျက်စီးပစ္စည်းများသည် Quarantine Inventory Asset အဖြစ် ဆက်လက်ရှိနေသည်။ Supplier ထံ Physical Dispatch လုပ်ခြင်းသည် Transit မှတ်တမ်းသာဖြစ်ပြီး Inventory/AP/Supplier Balance ကို မပြောင်းပါ။ Supplier Acceptance နှင့် Credit Note Quantity/Amount အတည်ပြုပြီးမှသာ 1200 Inventory၊ 2100 AP၊ 5100 Damage Loss နှင့် 5200 Freight Loss ကို စာရင်းတင်သည်။ Supplier Reject ဖြစ်ပါက ပစ္စည်း အမှန်တကယ်ပြန်ရောက်ပြီး Evidence Reference မှတ်တမ်းတင်မှ Quarantine ပြန်တိုးသည်။
        </div>

        {/* Summary */}
        <div className="bg-danger-bg border border-danger-border rounded-xl p-4 mb-4">
          <p className="text-sm text-danger">Quarantine Inventory Value — <span className="font-bold text-lg">K {totalLoss.toLocaleString()}</span></p>
        </div>

        {/* Mobile Card View */}
        <div className="md:hidden space-y-3">
          {loading?<p className="text-center text-ink-muted py-8">{t.loading}</p>
          :items.length===0?<p className="text-center text-ink-muted py-8">{tAny.dmg_no_records}</p>
          :items.map(item=>(
            <div key={item.id} className="bg-surface-1 rounded-xl shadow-sm p-4 border-l-4 border-red-400">
              <div className="flex justify-between items-start mb-2">
                <div>
                  <p className="font-bold text-ink">{item.product?.name} <span className="text-xs text-ink-muted">{item.product?.unit}</span></p>
                  <p className="text-xs text-ink-muted">{item.supplier?.contact_name||'-'} {item.source_grn_id ? '· GRN '+String(item.source_grn_id).slice(0,8) : ''}</p>
                </div>
                <span className={`text-xs px-2 py-1 rounded-full ${STATUS_COLORS[item.status]||''}`}>{tAny['dmg_status_'+item.status]||item.status}</span>
              </div>
              <div className="flex justify-between text-sm mb-2">
                <span className="text-ink-muted">လက်ကျန်: {Number(item.qty_remaining ?? item.qty ?? 0).toLocaleString()} / {Number(item.qty).toLocaleString()} × K {Number(item.landed_unit_cost ?? item.unit_cost).toLocaleString()}</span>
                <span className="font-bold text-danger">K {(Number(item.qty_remaining ?? item.qty ?? 0) * Number(item.landed_unit_cost ?? item.unit_cost ?? 0)).toLocaleString()}</span>
              </div>
              {item.note&&<p className="text-xs text-ink-muted mb-2"><StickyNote className="inline w-3.5 h-3.5 mr-1" />{item.note}</p>}
              <div className="flex justify-between items-center gap-2">
                <span className="text-xs text-ink-muted">{new Date(item.created_at).toLocaleDateString()}</span>
                {item.status === 'pending' && Number(item.qty_remaining ?? item.qty ?? 0) > 0 && ['quarantine','partially_disposed'].includes(item.disposition) && (
                  <div className="flex flex-wrap gap-2">
                    {item.supplier_id && canManageDamage && canManagePurchases && <button onClick={() => openSupplierReturn(item)} className="px-3 py-2 rounded-lg bg-amber-600 text-white text-xs font-semibold min-h-11 active:scale-95 hover:brightness-110">Supplier Return</button>}
                    {canManageDamage && canManagePos && <Button size="sm" onClick={() => openDiscountedResale(item)}>Discounted Resale</Button>}
                  </div>
                )}
              </div>
            </div>
          ))}
        </div>

        {/* Desktop Table */}
        <div className="hidden md:block bg-surface-1 rounded-xl shadow-sm overflow-x-auto">
          <table className="w-full text-sm min-w-[600px]">
            <thead className="bg-surface-2 border-b">
              <tr>
                <th className="text-left p-3 font-semibold text-ink-muted">{tAny.dmg_product}</th>
                <th className="text-left p-3 font-semibold text-ink-muted">{tAny.dmg_supplier}</th>
                <th className="text-right p-3 font-semibold text-ink-muted">{tAny.dmg_qty}</th>
                <th className="text-right p-3 font-semibold text-ink-muted">{tAny.dmg_unit_cost}</th>
                <th className="text-right p-3 font-semibold text-ink-muted">{tAny.dmg_total_cost}</th>
                <th className="text-left p-3 font-semibold text-ink-muted">{tAny.dmg_status}</th>
                <th className="text-left p-3 font-semibold text-ink-muted">{tAny.dmg_date}</th>
                <th className="text-right p-3 font-semibold text-ink-muted">Action</th>
              </tr>
            </thead>
            <tbody>
              {loading?(<tr><td colSpan={8} className="text-center p-8 text-ink-muted">{t.loading}</td></tr>)
              :items.length===0?(<tr><td colSpan={8} className="text-center p-8 text-ink-muted">{tAny.dmg_no_records}</td></tr>)
              :items.map(item=>(
                <tr key={item.id} className="border-b hover:bg-surface-2">
                  <td className="p-3 font-medium">{item.product?.name} <span className="text-xs text-ink-muted">{item.product?.unit}</span></td>
                  <td className="p-3 text-ink-muted">{item.supplier?.contact_name||'-'}</td>
                  <td className="p-3 text-right">{Number(item.qty_remaining ?? item.qty ?? 0).toLocaleString()} / {Number(item.qty).toLocaleString()}</td>
                  <td className="p-3 text-right">K {Number(item.unit_cost).toLocaleString()}</td>
                  <td className="p-3 text-right font-bold text-danger">K {(Number(item.qty_remaining ?? item.qty ?? 0) * Number(item.landed_unit_cost ?? item.unit_cost ?? 0)).toLocaleString()}</td>
                  <td className="p-3">
                    <span className={`text-xs px-2 py-1 rounded-full ${STATUS_COLORS[item.status]||''}`}>{tAny['dmg_status_'+item.status]||item.status}</span>
                  </td>
                  <td className="p-3 text-xs text-ink-muted">{new Date(item.created_at).toLocaleDateString()}</td>
                  <td className="p-3 text-right">
                    {item.status === 'pending' && Number(item.qty_remaining ?? item.qty ?? 0) > 0 && ['quarantine','partially_disposed'].includes(item.disposition) ? (
                      <div className="flex flex-wrap justify-end gap-2">
                        {item.supplier_id && canManageDamage && canManagePurchases && <button onClick={() => openSupplierReturn(item)} className="px-3 py-2 rounded-lg bg-amber-600 text-white text-xs font-semibold min-h-11 active:scale-95 hover:brightness-110">Supplier Return</button>}
                        {canManageDamage && canManagePos && <Button size="sm" onClick={() => openDiscountedResale(item)}>Discounted Resale</Button>}
                      </div>
                    ) : <span className="text-xs text-ink-muted">—</span>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        {supplierReturns.length > 0 && (
          <section className="mt-6 rounded-xl border border-line bg-surface-1 p-4">
            <div className="mb-3">
              <h2 className="font-bold text-ink">Supplier Return Settlement Tracking</h2>
              <p className="text-xs text-ink-muted mt-1">Dispatch သည် Transit မှတ်တမ်းသာဖြစ်သည်။ Acceptance နှင့် Credit Note ကို Quantity အလိုက် အတည်ပြုပြီးမှ Accounting တင်သည်။ Rejection ဖြစ်ပါက Physical Receipt Evidence ရမှ Quarantine ပြန်တိုးသည်။ Legacy မှတ်တမ်းများကို ပြန်လည်စာရင်းမတင်နိုင်ပါ။</p>
            </div>
            <div className="grid grid-cols-1 lg:grid-cols-2 gap-3">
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
                  <article key={item.id} className="rounded-lg border border-line p-3 min-w-0">
                    <div className="flex items-start justify-between gap-2">
                      <div className="min-w-0">
                        <p className="font-semibold text-ink truncate">{item.supplier?.contact_name || 'Supplier'} · {Number(item.quantity).toLocaleString()} units</p>
                        <p className="text-xs text-ink-muted mt-1">Return ID: {String(item.id).slice(0,8)} · {new Date(item.created_at).toLocaleDateString()}</p>
                      </div>
                      <span className="shrink-0 rounded-full bg-info-bg px-2 py-1 text-xs text-info">{({awaiting_supplier:'Supplier အတည်ပြုရန်',accepted:'Supplier လက်ခံပြီး',credit_note_confirmed:'Credit Note အတည်ပြုပြီး',partially_refunded:'တစ်စိတ်တစ်ပိုင်း Refund',partially_offset:'တစ်စိတ်တစ်ပိုင်း Offset',partially_settled:'တစ်စိတ်တစ်ပိုင်းရှင်းပြီး',refunded:'Refund ပြီး',offset:'Offset ပြီး',settled:'Credit Note အပြည့်အဝရှင်းပြီး',rejected:'Supplier ငြင်းပယ် — ပစ္စည်းပြန်ရောက်ရန်စောင့်ဆိုင်း',rejected_return_received:'ပစ္စည်းတစ်စိတ်တစ်ပိုင်း/အားလုံး ပြန်လက်ခံပြီး',legacy_review:'အထောက်အထား ပြန်စစ်ရန်'} as Record<string,string>)[item.status] || item.status}</span>
                    </div>
                    <div className="grid grid-cols-2 gap-2 mt-3 text-xs">
                      <p className="text-ink-muted">Dispatch Estimate: <strong className="text-ink">K {Number(item.supplier_amount).toLocaleString()}</strong></p>
                      <p className="text-ink-muted">Freight Estimate: <strong className="text-ink">K {Number(item.freight_loss_amount).toLocaleString()}</strong></p>
                      <p className="text-ink-muted">Accepted Qty: <strong className="text-ink">{acceptedQuantity.toLocaleString()}</strong></p>
                      <p className="text-ink-muted">Rejected Qty: <strong className="text-ink">{rejectedQuantity.toLocaleString()}</strong></p>
                      <p className="text-ink-muted">Credit Note Qty: <strong className="text-ink">{creditedQuantity.toLocaleString()}</strong></p>
                      <p className="text-ink-muted">Physical Return Received: <strong className="text-ink">{receivedQuantity.toLocaleString()} / {rejectedQuantity.toLocaleString()}</strong></p>
                      <p className="text-ink-muted">Credit Note: <strong className="text-ink">K {creditAmount.toLocaleString()}</strong></p>
                      <p className="text-ink-muted">Credit Note Refunded: <strong className="text-ink">K {creditNoteRefunded.toLocaleString()}</strong></p>
                      <p className="text-ink-muted">Refunded: <strong className="text-ink">K {Number(item.refunded_amount||0).toLocaleString()}</strong></p>
                      <p className="text-ink-muted">AP Offset: <strong className="text-ink">K {Number(item.offset_amount||0).toLocaleString()}</strong></p>
                    </div>
                    {item.events?.length > 0 && (
                      <div className="mt-3 border-t border-line pt-2 space-y-1">
                        {item.events.slice().sort((a: any, b: any) => Date.parse(b.created_at) - Date.parse(a.created_at)).slice(0,3).map((event: any, index: number) => (
                          <p key={event.created_at + event.action + index} className="text-xs text-ink-muted">
                            {event.action.replace(/_/g,' ')}{Number(event.quantity || 0) > 0 ? ` · Qty ${Number(event.quantity).toLocaleString()}` : ''} · K {Number(event.amount || 0).toLocaleString()} · {event.reference || '—'} · {new Date(event.created_at).toLocaleDateString()}
                          </p>
                        ))}
                      </div>
                    )}
                    {canManageDamage && canManagePurchases && (
                      <div className="flex flex-wrap gap-2 mt-3">
                        {canAccept && <button onClick={() => openSupplierReturnCaseAction(item,'accepted')} className="px-3 py-2 rounded-lg border border-line text-xs min-h-10">Record Accepted Qty</button>}
                        {canConfirmNote && <button onClick={() => openSupplierReturnCaseAction(item,'credit_note_confirmed')} className="px-3 py-2 rounded-lg border border-line text-xs min-h-10">Confirm Credit Note</button>}
                        {canRefund && <button onClick={() => openSupplierReturnCaseAction(item,'refund_recorded')} className="px-3 py-2 rounded-lg border border-line text-xs min-h-10">Record Refund</button>}
                        {canOffset && <button onClick={() => openSupplierReturnCaseAction(item,'offset_recorded')} className="px-3 py-2 rounded-lg border border-line text-xs min-h-10">Record AP Offset</button>}
                        {item.status !== 'legacy_review' && remainingUndecidedQuantity > 0 && <button onClick={() => openSupplierReturnCaseAction(item,'rejected')} className="px-3 py-2 rounded-lg border border-danger-border text-danger text-xs min-h-10">Supplier Rejected</button>}
                        {canReceivePhysicalReturn && <button onClick={() => openSupplierReturnCaseAction(item,'physical_return_received')} className="px-3 py-2 rounded-lg border border-success-border text-success text-xs min-h-10">Record Physical Receipt</button>}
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
        <div className="fixed inset-0 z-[100] bg-black/50 flex items-center justify-center p-4">
          <form onSubmit={submitDiscountedResale} className="w-full max-w-md rounded-2xl bg-surface-1 shadow-xl p-5 space-y-4">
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
                required className="mt-1 w-full rounded-lg border border-line px-3 py-2" />
            </label>
            <label className="block text-sm font-medium text-ink-secondary">
              Discounted unit price (Company price override ဖွင့်ထားရန်လိုသည်)
              <input type="number" min="0.01" step="0.01" max={Number(resellingItem.product?.selling_price||0)}
                value={resalePrice} disabled={resaleAttempted || reselling}
                onChange={e=>setResalePrice(e.target.value)}
                required className="mt-1 w-full rounded-lg border border-line px-3 py-2" />
            </label>
            <div className="rounded-lg bg-info-bg border border-info-border p-3 text-sm text-info">
              ရောင်းရငွေ: K {(Math.round(Number(resaleQuantity||0)*Number(resalePrice||0)*100)/100).toLocaleString()}<br/>
              Landed cost: K {(Math.round(Number(resaleQuantity||0)*Number(resellingItem.landed_unit_cost||0)*100)/100).toLocaleString()}<br/>
              ခန့်မှန်းအမြတ်/အရှုံး: K {((Math.round(Number(resaleQuantity||0)*Number(resalePrice||0)*100)/100)-(Math.round(Number(resaleQuantity||0)*Number(resellingItem.landed_unit_cost||0)*100)/100)).toLocaleString()}
            </div>
            <label className="block text-sm font-medium text-ink-secondary">
              မှတ်ချက် (မဖြစ်မနေမဟုတ်)
              <textarea value={resaleNote} disabled={resaleAttempted || reselling}
                onChange={e=>setResaleNote(e.target.value)} rows={2}
                className="mt-1 w-full rounded-lg border border-line px-3 py-2" />
            </label>
            {resaleError && <p className="text-sm text-danger">{resaleError}</p>}
            <div className="flex justify-end gap-2">
              <button type="button" disabled={reselling}
                onClick={()=>{setResellingItem(null);setResaleRequestKey('');setResaleAttempted(false);void fetchAll()}}
                className="px-4 py-2 rounded-lg border border-line text-ink-secondary min-h-11 disabled:opacity-50">ပယ်ဖျက်</button>
              <Button type="submit" disabled={reselling}>
                {reselling ? 'လုပ်ဆောင်နေသည်…' : 'Discounted Resale အတည်ပြုမည်'}
              </Button>
            </div>
          </form>
        </div>
      )}</ERPModal>

      <ERPModal open={!!returningItem}>{returningItem && (
        <div className="fixed inset-0 z-[100] bg-black/50 flex items-center justify-center p-4">
          <form onSubmit={submitSupplierReturn} className="w-full max-w-md rounded-2xl bg-surface-1 shadow-xl p-5 space-y-4">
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
                required className="mt-1 w-full rounded-lg border border-line px-3 py-2"
              />
            </label>
            <div className="rounded-lg bg-warning-bg border border-warning-border p-3 text-sm text-warning">
              Physical Dispatch Quantity: {Number(returnQuantity||0).toLocaleString()}<br/>
              Accounting: Dispatch အချိန်တွင် Journal/AP/Supplier Balance မပြောင်းပါ။ Supplier Acceptance နှင့် အတည်ပြု Credit Note ရမှသာ Accounting ပြုလုပ်မည်။
            </div>
            <label className="block text-sm font-medium text-ink-secondary">
              မှတ်ချက် (မဖြစ်မနေမဟုတ်)
              <textarea value={returnNote} disabled={returnAttempted || returning} onChange={e=>setReturnNote(e.target.value)} rows={2}
                className="mt-1 w-full rounded-lg border border-line px-3 py-2" />
            </label>
            {returnError && <p className="text-sm text-danger">{returnError}</p>}
            <div className="flex justify-end gap-2">
              <button type="button" disabled={returning} onClick={()=>{setReturningItem(null);setReturnRequestKey('');setReturnAttempted(false);void fetchAll()}}
                className="px-4 py-2 rounded-lg border border-line text-ink-secondary min-h-11 disabled:opacity-50">ပယ်ဖျက်</button>
              <button type="submit" disabled={returning}
                className="px-4 py-2 rounded-lg bg-amber-600 text-white font-semibold disabled:opacity-50 min-h-11 active:scale-95 hover:brightness-110">
                {returning ? 'လုပ်ဆောင်နေသည်…' : 'Supplier ထံ ပြန်ပို့မှု မှတ်တမ်းတင်မည်'}
              </button>
            </div>
          </form>
        </div>
      )}</ERPModal>

      <ERPModal open={!!returnCaseAction}>
        {returnCaseAction && (
          <div className="fixed inset-0 z-[100] bg-black/50 flex items-center justify-center p-4">
            <form onSubmit={submitSupplierReturnCaseAction} className="w-full max-w-md rounded-2xl bg-surface-1 shadow-xl p-5 space-y-4 max-h-[90vh] overflow-y-auto">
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
                    className="mt-1 w-full rounded-lg border border-line px-3 py-2" />
                </label>
              )}
              {returnCaseActionType === 'credit_note_confirmed' && (
                <div className="rounded-lg border border-info-border bg-info-bg p-3 text-xs text-info space-y-1">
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
                    onChange={e=>setReturnCaseAmount(e.target.value)} required className="mt-1 w-full rounded-lg border border-line px-3 py-2" />
                </label>
              )}
              {['credit_note_confirmed','refund_recorded','offset_recorded','rejected','physical_return_received'].includes(returnCaseActionType) && (
                <label className="block text-sm font-medium text-ink-secondary">
                  Reference
                  <input value={returnCaseReference} disabled={returnCaseAttempted || returnCaseSubmitting}
                    onChange={e=>setReturnCaseReference(e.target.value)} required={['credit_note_confirmed','offset_recorded','physical_return_received'].includes(returnCaseActionType)}
                    className="mt-1 w-full rounded-lg border border-line px-3 py-2" placeholder="Credit Note / Bank Ref / Invoice Ref / Physical Receipt Evidence" />
                </label>
              )}
              {returnCaseActionType === 'refund_recorded' && (
                <label className="block text-sm font-medium text-ink-secondary">
                  Refund လက်ခံသည့် Bank/Cash Account
                  <select value={returnCaseBankId} disabled={returnCaseAttempted || returnCaseSubmitting}
                    onChange={e=>setReturnCaseBankId(e.target.value)} required className="mt-1 w-full rounded-lg border border-line px-3 py-2">
                    <option value="">ရွေးချယ်ပါ</option>
                    {bankAccounts.map(bank => <option key={bank.id} value={bank.id}>{bank.account_name || bank.bank_name || bank.name || bank.id}</option>)}
                  </select>
                </label>
              )}
              <label className="block text-sm font-medium text-ink-secondary">
                မှတ်ချက်
                <textarea value={returnCaseNote} disabled={returnCaseAttempted || returnCaseSubmitting}
                  onChange={e=>setReturnCaseNote(e.target.value)} rows={2} className="mt-1 w-full rounded-lg border border-line px-3 py-2" />
              </label>
              {returnCaseError && <p role="alert" className="text-sm text-danger">{returnCaseError}</p>}
              <div className="flex justify-end gap-2">
                <button type="button" disabled={returnCaseSubmitting}
                  onClick={()=>{setReturnCaseAction(null);setReturnCaseRequestKey('');setReturnCaseAttempted(false)}}
                  className="px-4 py-2 rounded-lg border border-line text-ink-secondary min-h-11">ပယ်ဖျက်</button>
                <button type="submit" disabled={returnCaseSubmitting}
                  className="px-4 py-2 rounded-lg bg-accent text-white font-semibold min-h-11 disabled:opacity-50">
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
