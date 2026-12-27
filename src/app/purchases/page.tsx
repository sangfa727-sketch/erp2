'use client'
import ERPSelect from '@/components/ui/ERPSelect'
import { getCompanyId } from '@/lib/getCompanyId'
import { useEffect, useRef, useState } from 'react'
import { createClient } from '@/lib/supabase'
import { getDb } from '@/lib/db'
import ConfirmModal from '@/components/ui/ConfirmModal'
import ERPModal from '@/components/ui/ERPModal'
import AppLayout from '@/components/layout/AppLayout'
import { useI18n } from '@/lib/i18n'
import { Wallet } from 'lucide-react'
import Button from '@/components/ui/Button'
import { toEnglishNumber } from '@/lib/utils'

interface LineItem { product_id: string; product_name: string; qty: any; unit_price: any; isNew?: boolean; newName?: string; unit?: string }

export default function PurchasesPage() {
  const supabase = createClient() // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS
  const { t } = useI18n()
  const [purchases, setPurchases] = useState<any[]>([])
  const [totalCount, setTotalCount] = useState(0)
  const [page, setPage] = useState(1)
  const [searchInput, setSearchInput] = useState('')
  const [appliedSearch, setAppliedSearch] = useState('')
  const fetchRequestRef = useRef(0)
  const [products, setProducts] = useState<any[]>([])
  const [suppliers, setSuppliers] = useState<any[]>([])
  const [uoms, setUoms] = useState<string[]>(['ခု'])
  const [productSearch, setProductSearch] = useState('')
  const [supplierSearch, setSupplierSearch] = useState('')
  const [uomSearch, setUomSearch] = useState('')
  const [lookupLoading, setLookupLoading] = useState({ products: false, suppliers: false, uoms: false })
  const [lookupCounts, setLookupCounts] = useState({ products: 0, suppliers: 0, uoms: 0 })
  const [lookupPages, setLookupPages] = useState({ products: 1, suppliers: 1, uoms: 1 })
  const [lookupRefreshKey, setLookupRefreshKey] = useState(0)
  const [selectedProducts, setSelectedProducts] = useState<Record<string, any>>({})
  const [selectedSupplier, setSelectedSupplier] = useState<any>(null)
  const lookupRequestRef = useRef({ products: 0, suppliers: 0, uoms: 0 })
  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState('')
  const [loadedCompanyId, setLoadedCompanyId] = useState<string | null>(null)
  const [modal, setModal] = useState<any>(null)
  const [editingPurchaseId, setEditingPurchaseId] = useState<string|null>(null)
  const saveInFlightRef = useRef(false)
  const amountPaidInputRef = useRef<HTMLInputElement|null>(null)
  const [saving, setSaving] = useState(false)
  const [msg, setMsg] = useState('')
  const [classificationNotice, setClassificationNotice] = useState('')
  const [classificationPurchase, setClassificationPurchase] = useState<any>(null)
  const [classificationCurrency, setClassificationCurrency] = useState('')
  const [classificationReason, setClassificationReason] = useState('')
  const [classificationEvidence, setClassificationEvidence] = useState('')
  const [classificationSaving, setClassificationSaving] = useState(false)
  const [canClassifyCurrency, setCanClassifyCurrency] = useState(false)
  const [activeCurrencies, setActiveCurrencies] = useState<{currency_code:string;currency_name:string;minor_unit:number}[]>([])
  const classificationInFlightRef = useRef(false)
  const classificationRequestRef = useRef<{purchaseId:string;requestId:string;idempotencyKey:string}|null>(null)
  const [supplierId, setSupplierId] = useState('')
  const [purchaseCurrencyCode, setPurchaseCurrencyCode] = useState('')
  const [payType, setPayType] = useState<'cash'|'credit'>('cash')
  const [amountPaid, setAmountPaid] = useState('')
  const [amountPaidTouched, setAmountPaidTouched] = useState(false)
  const [amountPaidEditing, setAmountPaidEditing] = useState(false)
  const [lines, setLines] = useState<LineItem[]>([{product_id:'',product_name:'',qty:'',unit_price:'',unit:'ခု'}])
  const [expandedId, setExpandedId] = useState<string|null>(null)
  const [confirmState, setConfirmState] = useState<{open:boolean;msg:string;cb:()=>void}>({open:false,msg:'',cb:()=>{}})
  const showConfirm = (msg: string, cb: ()=>void) => setConfirmState({open:true,msg,cb})
  const hideConfirm = () => setConfirmState(s=>({...s,open:false}))

  const fetchAll = async (showLoading = true, requestedPage = page, requestedSearch = appliedSearch): Promise<boolean> => {
    const requestId = ++fetchRequestRef.current
    if (showLoading) setLoading(true)
    setLoadError('')
    let requestedCompanyId: string | null = null
    try {
      const cid = await getCompanyId()
      requestedCompanyId = cid || null
      if (!cid) {
        if (requestId !== fetchRequestRef.current) return false
        setUoms(['ခု'])
        setPurchases([])
        setTotalCount(0)
        setProducts([])
        setSuppliers([])
        setLoadedCompanyId(null)
        setCanClassifyCurrency(false)
        setActiveCurrencies([])
        setSelectedProducts({})
        setSelectedSupplier(null)
        setSupplierId('')
        setModal(null)
        setLines([{product_id:'',product_name:'',qty:'',unit_price:'',unit:'ခု'}])
        setLoadError('Company အချက်အလက် မရရှိပါ။ ပြန်လည် Login ဝင်ပြီး စစ်ဆေးပါ။')
        return false
      }
      if (loadedCompanyId && loadedCompanyId !== cid) {
        setCanClassifyCurrency(false)
        setProducts([])
        setSuppliers([])
        setUoms(['ခု'])
        setSelectedProducts({})
        setSelectedSupplier(null)
        setSupplierId('')
        setModal(null)
        setLines([{product_id:'',product_name:'',qty:'',unit_price:'',unit:'ခု'}])
        setLookupRefreshKey(current => current + 1)
      }
      let classificationPermissionGranted = false
      try {
        const { data: classifyPermission, error: classifyPermissionError } = await supabase.rpc('fn_has_manual_permission', {
          p_required_permissions: ['purchase_currency_classify'],
        })
        classificationPermissionGranted = !classifyPermissionError && classifyPermission === true
      } catch {
        // Permission lookup failure must fail closed for the action, not block Purchase reads.
        classificationPermissionGranted = false
      }
      if (requestId !== fetchRequestRef.current) return false
      setCanClassifyCurrency(classificationPermissionGranted)
      try {
        const { data: currencyRows, error: currencyError } = await supabase
          .from('currency_master')
          .select('currency_code,currency_name,minor_unit')
          .eq('is_active', true)
          .order('currency_code')
        if (currencyError) throw currencyError
        if (requestId !== fetchRequestRef.current) return false
        setActiveCurrencies(Array.isArray(currencyRows) ? currencyRows : [])
      } catch {
        // Currency lookup failure must not block Purchase reads; classification remains unavailable.
        if (requestId === fetchRequestRef.current) setActiveCurrencies([])
      }

      const { data: purchasePage, error: purchaseError } = await supabase.rpc('rpc_purchases_page_v1', {
        p_company_id: cid,
        p_search: requestedSearch,
        p_page: requestedPage,
        p_page_size: 50,
      })
      if (purchaseError) throw purchaseError

      const initialCompanyId = cid
      requestedCompanyId = null
      const confirmedCompanyId = await getCompanyId()
      if (confirmedCompanyId !== initialCompanyId) throw new Error('Active company changed during Purchase refresh')
      if (requestId !== fetchRequestRef.current) return false
      requestedCompanyId = initialCompanyId
      const rows = Array.isArray(purchasePage?.purchases) ? purchasePage.purchases : []
      setPurchases(rows)
      setClassificationNotice('')
      setTotalCount(Number(purchasePage?.total_count || 0))
      setLoadedCompanyId(cid)
      if (rows.length === 0 && requestedPage > 1) setPage(requestedPage - 1)
      return true
    } catch (error) {
      console.error('[Purchases] load failed:', error)
      if (requestId !== fetchRequestRef.current) return false
      if (!requestedCompanyId || requestedCompanyId !== loadedCompanyId) {
        setPurchases([])
        setTotalCount(0)
        setProducts([])
        setSuppliers([])
        setLoadedCompanyId(null)
      }
      setLoadError('ဝယ်ယူမှုအချက်အလက် ရယူ၍မရပါ။ ခဏအကြာ ပြန်ကြိုးစားပါ။')
      return false
    } finally {
      if (requestId === fetchRequestRef.current && showLoading) setLoading(false)
    }
  }
  useEffect(() => {
    const timer = window.setTimeout(() => setAppliedSearch(searchInput.trim()), 250)
    return () => window.clearTimeout(timer)
  }, [searchInput])
  useEffect(() => {
    void fetchAll(true, page, appliedSearch)
  }, [page, appliedSearch])


  const loadPurchaseLookup = async (
    kind: 'products' | 'suppliers' | 'uoms',
    search: string,
    targetPage: number,
  ) => {
    const requestId = ++lookupRequestRef.current[kind]
    setLookupLoading(current => ({ ...current, [kind]: true }))
    try {
      const cid = await getCompanyId()
      if (!cid) throw new Error('Active company is unavailable')
      const { data, error } = await supabase.rpc('rpc_purchase_lookup_v1', {
        p_company_id: cid,
        p_lookup_kind: kind,
        p_contact_type: kind === 'suppliers' ? 'Supplier' : null,
        p_search: search.trim(),
        p_page: targetPage,
        p_page_size: 50,
      })
      if (error) throw error
      const confirmedCompanyId = await getCompanyId()
      if (confirmedCompanyId !== cid || requestId !== lookupRequestRef.current[kind]) return
      const rows = Array.isArray(data?.items) ? data.items : []
      if (kind === 'products') {
        setProducts(current => targetPage === 1 ? rows : [...current, ...rows.filter((row:any) => !current.some(item=>item.id===row.id))])
        setLookupCounts(current => ({ ...current, products: Number(data?.total_count || 0) }))
      } else if (kind === 'suppliers') {
        setSuppliers(current => targetPage === 1 ? rows : [...current, ...rows.filter((row:any) => !current.some(item=>item.id===row.id))])
        setLookupCounts(current => ({ ...current, suppliers: Number(data?.total_count || 0) }))
      } else {
        const names = rows.map((row:any) => String(row.name || '')).filter(Boolean)
        setUoms(current => targetPage === 1 ? (names.length ? names : ['ခု']) : [...current, ...names.filter((name: string)=>!current.includes(name))])
        setLookupCounts(current => ({ ...current, uoms: Number(data?.total_count || 0) }))
      }
    } catch (error) {
      console.error('[Purchases] ' + kind + ' lookup failed:', error)
      if (requestId === lookupRequestRef.current[kind]) {
        if (kind === 'products') { setProducts([]); setLookupCounts(current => ({ ...current, products: 0 })) }
        else if (kind === 'suppliers') { setSuppliers([]); setLookupCounts(current => ({ ...current, suppliers: 0 })) }
        else { setUoms(['ခု']); setLookupCounts(current => ({ ...current, uoms: 0 })) }
      }
    } finally {
      if (requestId === lookupRequestRef.current[kind]) {
        setLookupLoading(current => ({ ...current, [kind]: false }))
      }
    }
  }

  useEffect(() => {
    const timer = window.setTimeout(() => { void loadPurchaseLookup('products', productSearch, lookupPages.products) }, 250)
    return () => window.clearTimeout(timer)
  }, [productSearch, lookupPages.products, lookupRefreshKey])

  useEffect(() => {
    const timer = window.setTimeout(() => { void loadPurchaseLookup('suppliers', supplierSearch, lookupPages.suppliers) }, 250)
    return () => window.clearTimeout(timer)
  }, [supplierSearch, lookupPages.suppliers, lookupRefreshKey])

  useEffect(() => {
    const timer = window.setTimeout(() => { void loadPurchaseLookup('uoms', uomSearch, lookupPages.uoms) }, 250)
    return () => window.clearTimeout(timer)
  }, [uomSearch, lookupPages.uoms, lookupRefreshKey])

  const getReceiptBreakdown = (item: any) => {
    const orderedRaw = Number(item.qty ?? 0)
    const receivedRaw = Number(item.received_qty ?? 0)
    const orderedValid = Number.isFinite(orderedRaw) && orderedRaw >= 0
    const receivedValid = Number.isFinite(receivedRaw) && receivedRaw >= 0
    const ordered = orderedValid ? orderedRaw : 0
    const received = receivedValid ? receivedRaw : 0
    const receiptLines = Array.isArray(item.receipt_lines) ? item.receipt_lines : []
    const receiptLinesValid = receiptLines.every((line:any) => {
      const receivedLine = Number(line.qty_received ?? 0)
      const good = Number(line.qty_good ?? 0)
      const damaged = Number(line.qty_damaged ?? 0)
      return Number.isFinite(receivedLine) && Number.isFinite(good) && Number.isFinite(damaged)
        && receivedLine >= 0 && good >= 0 && damaged >= 0
        && Math.abs(good + damaged - receivedLine) <= 0.0001
    })
    const sellable = receiptLines.reduce((sum:number, line:any) => sum + Number(line.qty_good ?? 0), 0)
    const damaged = receiptLines.reduce((sum:number, line:any) => sum + Number(line.qty_damaged ?? 0), 0)
    const accounted = sellable + damaged
    const verified = orderedValid && receivedValid && received <= ordered + 0.0001
      && receiptLinesValid && Number.isFinite(accounted)
      && Math.abs(accounted - received) <= 0.0001
    return {
      ordered, received, remaining: Math.max(0, ordered - received),
      sellable: verified ? sellable : null,
      damaged: verified ? damaged : null,
      verified,
      overReceived: receivedValid && orderedValid && received > ordered + 0.0001,
      invalidQuantity: !orderedValid || !receivedValid,
    }
  }

  const getPurchaseReceiptSummary = (purchase: any) => {
    const items = (purchase.items || []).map(getReceiptBreakdown)
    const ordered = items.reduce((sum:number, item:any) => sum + item.ordered, 0)
    const received = items.reduce((sum:number, item:any) => sum + item.received, 0)
    const remaining = items.reduce((sum:number, item:any) => sum + item.remaining, 0)
    const overReceived = items.some((item:any) => item.overReceived)
    const completed = items.length > 0 && items.every((item:any) => item.remaining <= 0.0001)
    const inconsistent = overReceived || items.some((item:any) => item.invalidQuantity) || (!!purchase.is_received !== completed)
    const status = inconsistent ? 'စစ်ဆေးရန်' : completed ? 'ပြီးပြည့်စုံ' : received > 0 ? 'တစ်စိတ်တစ်ပိုင်း' : 'မလက်ခံရသေး'
    return { ordered, received, remaining, completed, inconsistent, status, items }
  }

  const qtyText = (value: number) => Number(value || 0).toLocaleString()

  const itemsTotal = lines.reduce((s,l)=>s+(Number(l.qty)*Number(l.unit_price)),0)
  const paidAmt = purchaseCurrencyCode !== 'MMK' ? 0 : payType==='cash' ? (amountPaidEditing || amountPaidTouched ? Number(amountPaid||0) : itemsTotal) : 0
  const balance = itemsTotal - paidAmt

  // Commit only when the user deliberately leaves the payment field. On mobile,
  // virtual-keyboard dismissal can emit a null-relatedTarget blur without a page tap.
  const commitCashAmountEdit = () => {
    setAmountPaidEditing(false)
    if (amountPaid.trim() === '' || Number(amountPaid) === itemsTotal) {
      setAmountPaid('')
      setAmountPaidTouched(false)
    } else {
      setAmountPaidTouched(true)
    }
  }

  // A manually entered partial payment is an explicit override. If the field
  // is cleared, or still equals the previous calculated full total when line
  // items change, return to automatic mode and follow the live purchase total.
  const resetAutoPaymentIfFull = () => {
    if (amountPaidTouched && Number(amountPaid) === itemsTotal) {
      setAmountPaidTouched(false)
      setAmountPaid('')
    }
  }
  const updateLines = (nextLines: LineItem[]) => {
    resetAutoPaymentIfFull()
    setLines(nextLines)
  }
  const updateLine = (i:number,field:string,value:any) => {
    resetAutoPaymentIfFull()
    setLines(prev=>prev.map((item,idx)=>idx===i?{...item,[field]:value}:item))
  }

  const openAdd = async ()=>{
    setEditingPurchaseId(null)
    setSelectedSupplier(null)
    setSupplierId('')
    setPurchaseCurrencyCode('')
    setPayType('credit')
    setAmountPaid('');setAmountPaidTouched(false);setAmountPaidEditing(false)
    setLines([{product_id:'',product_name:'',qty:'',unit_price:'',unit:'ခု'}])
    setMsg('')
    try {
      const companyId = await getCompanyId()
      if (!companyId) throw new Error('Active company is unavailable')
      const { data, error } = await supabase
        .from('company_currency_settings')
        .select('functional_currency_code')
        .eq('company_id', companyId)
        .maybeSingle()
      if (error) throw error
      const confirmedCompanyId = await getCompanyId()
      if (confirmedCompanyId !== companyId) throw new Error('Active company changed while loading functional currency')
      const functionalCurrency = typeof data?.functional_currency_code === 'string'
        ? data.functional_currency_code.trim().toUpperCase()
        : ''
      setPurchaseCurrencyCode(functionalCurrency)
      setPayType(functionalCurrency === 'MMK' ? 'cash' : 'credit')
      if (!functionalCurrency) {
        setMsg('Company Functional Currency မသတ်မှတ်ရသေးပါ။ Purchase Currency ကို အထောက်အထားအရ ကိုယ်တိုင်ရွေးချယ်ပါ။')
      }
    } catch (error) {
      console.error('[Purchases] functional currency lookup failed:', error)
      setPurchaseCurrencyCode('')
      setMsg('Company Functional Currency ကို မဖတ်နိုင်ပါ။ မှားယွင်းသော Currency ကို အလိုအလျောက်မရွေးထားပါ။')
    }
    setModal({mode:'add'})
  }

  const openEdit = (p: any)=>{
    if (!p?.id || p.is_received || (p.items||[]).some((it:any)=>Number(it.received_qty||0)>0)) {
      setMsg('လက်ခံမှုစတင်ပြီးသော Purchase ကို ပြင်ဆင်၍မရပါ')
      return
    }
    setEditingPurchaseId(p.id)
    setPurchaseCurrencyCode(p.purchase_currency_code || '')
    setSelectedSupplier(p.supplier_id ? { id: p.supplier_id, contact_name: p.supplier?.contact_name || 'ရွေးချယ်ထားသော Supplier' } : null)
    setSupplierId(p.supplier_id||'')
    setSelectedProducts(current => ({
      ...current,
      ...(p.items || []).reduce((acc:any, item:any) => {
        if (item.product_id && item.product) acc[item.product_id] = { id: item.product_id, ...item.product }
        return acc
      }, {}),
    }))
    setPayType(Number(p.amount_paid)>0?'cash':'credit')
    setAmountPaid(String(p.amount_paid||''));setAmountPaidTouched(Number(p.amount_paid||0)>0);setAmountPaidEditing(false)
    const ls = (p.items||[]).map((it:any)=>({
      product_id: it.product_id, product_name: it.product?.name||'',
      qty: String(it.qty), unit_price: String(it.unit_price), unit: it.product?.unit||'ခု',
    }))
    setLines(ls.length>0?ls:[{product_id:'',product_name:'',qty:'',unit_price:'',unit:'ခု'}])
    setMsg('');setModal({mode:'edit',id:p.id})
  }


  const handleDelete = (id:string)=>{
    const purchase = purchases.find(p=>p.id===id)
    if(purchase?.is_received){ setMsg('လက်ခံပြီးသား Purchase ကို ဖျက်မရပါ'); return }
    showConfirm('ဝယ်ယူမှု ဖျက်မှာ သေချာလား?', async()=>{
      setSaving(true)
      setLoadError('')
      try {
        const {data,error} = await supabase.rpc('rpc_delete_purchase_draft_v2', {
          p_purchase_id:id,
        })
        if(error) throw error
        if(!data?.success) throw new Error('Purchase deletion was not confirmed')
        await fetchAll()
      } catch (error) {
        console.error('[Purchases] delete failed:', error)
        setLoadError('ဝယ်ယူမှုကို ဖျက်၍မရပါ။ အခြေအနေကို စစ်ဆေးပြီး ပြန်ကြိုးစားပါ။')
      } finally {
        setSaving(false)
      }
    })
  }

  const openClassification = (purchase:any) => {
    if (!canClassifyCurrency || !purchase?.id || purchase.purchase_currency_code) return
    if (activeCurrencies.length === 0) { setMsg('Active Currency စာရင်း မရရှိပါ။ ပြန်လည် Refresh လုပ်ပြီး စစ်ဆေးပါ။'); return }
    setClassificationPurchase(purchase); setClassificationCurrency(''); setClassificationReason(''); setClassificationEvidence(''); setMsg(''); setClassificationNotice('')
    classificationRequestRef.current = { purchaseId: purchase.id, requestId: crypto.randomUUID(), idempotencyKey: crypto.randomUUID() }
  }

  const handleClassifyCurrency = async () => {
    const purchase = classificationPurchase
    if (!purchase?.id || classificationInFlightRef.current) return
    const reason = classificationReason.trim(), evidence = classificationEvidence.trim()
    if (!classificationCurrency) { setMsg('အတည်ပြုထားသော Purchase Currency ကို ရွေးချယ်ပါ။'); return }
    if (!reason || reason.length > 500) { setMsg('အကြောင်းပြချက်ကို စာလုံး ၁ မှ ၅၀၀ အတွင်း ဖြည့်ပါ။'); return }
    if (!evidence || evidence.length > 1000) { setMsg('အထောက်အထားရင်းမြစ်ကို ၁ မှ ၁၀၀၀ စာလုံးအတွင်း ဖြည့်ပါ။'); return }
    const request = classificationRequestRef.current
    if (!request || request.purchaseId !== purchase.id) { setMsg('Request identity မရှိပါ။ Modal ကို ပြန်ဖွင့်ပါ။'); return }
    classificationInFlightRef.current = true; setClassificationSaving(true); setMsg('')
    try {
      const { data, error } = await supabase.rpc('rpc_classify_legacy_purchase_currency_v1', {
        p_purchase_id: purchase.id, p_currency_code: classificationCurrency, p_reason: reason,
        p_source_evidence: evidence, p_request_id: request.requestId, p_idempotency_key: request.idempotencyKey,
      })
      if (error) throw error
      if (!data?.success || data.purchase_id !== purchase.id || data.purchase_currency_code !== classificationCurrency) throw new Error('Purchase currency classification was not confirmed')
      setPurchases(current => current.map(item => item.id === purchase.id ? { ...item, purchase_currency_code: classificationCurrency } : item))
      classificationRequestRef.current = null; setClassificationPurchase(null); setClassificationReason(''); setClassificationEvidence(''); setClassificationCurrency(''); setMsg('')
      const refreshed = await fetchAll(false, page, appliedSearch)
      if (!refreshed) {
        console.error('[Purchases] classification succeeded but list refresh failed')
        setClassificationNotice('Currency ကို အတည်ပြုပြီး သတ်မှတ်ပြီးပါပြီ။ စာရင်းအသစ်ပြန်ဖတ်ရန် မအောင်မြင်ပါ။ Refresh ပြန်လုပ်ပါ။')
      }
    } catch (error) {
      const dbError = error as { code?: string; message?: string }
      console.error('[Purchases] currency classification failed:', { code: dbError?.code || 'UNKNOWN', message: dbError?.message || 'Unknown error' })
      if (dbError?.code === '42501') setMsg('Currency Classification လုပ်ပိုင်ခွင့် မရှိပါ။ Owner/Admin Permission ကို စစ်ဆေးပါ။')
      else if (dbError?.code === '55000') setMsg('ဤ Purchase တွင် လက်ခံမှု၊ ကြိုတင်ငွေ သို့မဟုတ် Accounting မှတ်တမ်း ရှိနိုင်သည်။ Reconciliation စစ်ဆေးမှု လိုအပ်ပါသည်။')
      else setMsg('Currency Classification မအောင်မြင်ပါ။ ဖြည့်ထားသော အချက်အလက်များကို မပျောက်စေဘဲ ပြန်ကြိုးစားနိုင်ပါသည်။')
    } finally { classificationInFlightRef.current = false; setClassificationSaving(false) }
  }
  const handleSave = async()=>{
    // Capture the operation identity before any asynchronous work. An edit must
    // never fall through to the RPC's INSERT path with a null purchase id.
    const saveMode = modal?.mode
    const purchaseId = saveMode === 'edit' ? editingPurchaseId : null
    if (saveMode !== 'add' && saveMode !== 'edit') {
      setMsg('ဝယ်ယူမှုအမျိုးအစား မမှန်ကန်ပါ။ ပြန်ဖွင့်ပြီး ကြိုးစားပါ။')
      return
    }
    if (saveMode === 'edit' && !purchaseId) {
      setMsg('ပြင်ဆင်မည့် မူရင်းဝယ်ယူမှု ID မရှိပါ။ စာရင်းအသစ် မဖန်တီးဘဲ ပြန်ဖွင့်ပါ။')
      return
    }
    if (saveInFlightRef.current) return
    if(!purchaseCurrencyCode){setMsg('ဤ Purchase ၏ Currency ကို အတည်ပြုပြီး ရွေးချယ်ပါ။ Legacy Currency ကို အလိုအလျောက် မသတ်မှတ်ပါ။');return}
    if(lines.length === 0){setMsg(t.pur_product_select);return}
    if(lines.some(l=>!l.product_id&&!(l.isNew&&l.newName?.trim()))){setMsg(t.pur_product_select);return}
    if(lines.some(l=>!l.qty||!Number.isFinite(Number(l.qty))||Number(l.qty)<=0)){setMsg(t.pur_err_qty);return}
    if(lines.some(l=>!Number.isFinite(Number(l.unit_price))||Number(l.unit_price)<0)){setMsg('ဈေးနှုန်း မှန်ကန်စွာ ထည့်ပါ');return}
    if (!Number.isFinite(itemsTotal) || itemsTotal <= 0) { setMsg('ဝယ်ယူမှု စုစုပေါင်းတန်ဖိုး မှန်ကန်မှုမရှိပါ'); return }
    if (payType === 'cash' && (!Number.isFinite(paidAmt) || paidAmt < 0 || paidAmt > itemsTotal)) {
      setMsg('ပေးချေငွေသည် ဝယ်ယူမှု စုစုပေါင်းထက် မပိုရပါ')
      return
    }

    saveInFlightRef.current = true
    setSaving(true);setMsg('')
    try {
      const purchaseItems = lines.map(l=>({
        ...(l.isNew && l.newName?.trim()
          ? {new_name:l.newName.trim(),unit:l.unit||'ခု'}
          : {product_id:l.product_id}),
        qty:Number(l.qty),
        unit_price:Number(l.unit_price),
      }))

      const {data,error} = await supabase.rpc('rpc_save_purchase_draft_currency_v1', {
        p_purchase_id:purchaseId,
        p_supplier_id:supplierId||null,
        p_items:purchaseItems,
        p_amount_paid:paidAmt,
        p_currency_code:purchaseCurrencyCode,
      })
      if(error) throw error
      if(!data?.success || !data?.purchase_id) throw new Error('Purchase save was not confirmed')
      if (saveMode === 'edit' && data.purchase_id !== purchaseId) {
        throw new Error('Purchase edit returned a different purchase id; refusing to report success')
      }

      setModal(null)
      setMsg('')
      if (saveMode === 'add') {
        setSearchInput('')
        setAppliedSearch('')
        setPage(1)
        void fetchAll(false, 1, '')
        setLookupRefreshKey(current => current + 1)
      } else {
        void fetchAll(false, page, appliedSearch)
        setLookupRefreshKey(current => current + 1)
      }
    } catch (error) {
      const dbError = error as { code?: string; message?: string; details?: string; hint?: string }
      console.error('[Purchases] save failed:', {
        code: dbError?.code || 'UNKNOWN',
        message: dbError?.message || 'Unknown Supabase error',
        details: dbError?.details,
        hint: dbError?.hint,
      })
      const errorCode = dbError?.code || 'UNKNOWN'
      if (errorCode === '42501') {
        setMsg('သိမ်းဆည်းရန် လုပ်ပိုင်ခွင့် မရှိပါ။ Purchase / Product Permission ကို စစ်ဆေးပါ။')
      } else if (errorCode === '23505') {
        setMsg('စာရင်းနံပါတ် ထပ်နေပါသည်။ ပြန်လည်ကြိုးစားပါ။ (23505)')
      } else if (errorCode === '23503') {
        setMsg('ရွေးချယ်ထားသော Supplier သို့မဟုတ် Product အချက်အလက် မမှန်ကန်ပါ။ (23503)')
      } else if (errorCode === '55000' && /functional currency must be configured/i.test(dbError?.message || '')) {
        setMsg('Foreign Currency Purchase မသိမ်းမီ Company Owner က Settings → Currency Settings တွင် Functional Currency ကို တစ်ကြိမ်သတ်မှတ်ပေးရပါမည်။ မူရင်း Purchase Currency ကို မခန့်မှန်းပါနှင့်။')
      } else if (errorCode === '55000' && /immutable after receipt, payment, shipment cost, or ledger activity/i.test(dbError?.message || '')) {
        setMsg('ဤ Purchase တွင် GRN၊ ငွေပေးချေမှု၊ Shipment Cost သို့မဟုတ် Ledger မှတ်တမ်းရှိနေသောကြောင့် Currency ကို ပြောင်းလဲ၍မရပါ။ မူရင်းစာရင်းကို မပြောင်းဘဲ Finance/Admin ဖြင့် စစ်ဆေးပါ။')
      } else if (errorCode === '55000' && /foreign-currency Purchase prepayment is disabled/i.test(dbError?.message || '')) {
        setMsg('Foreign Currency Purchase အတွက် လက်ရှိ Cash/Bank Subledger တွင် ကြိုတင်ငွေပေးချေမှု မထောက်ပံ့သေးပါ။ Credit အဖြစ်သာ ဆက်လက်လုပ်ဆောင်ပါ။')
      } else if (errorCode === '55000') {
        setMsg('ဤ Purchase လုပ်ဆောင်မှုကို Accounting ကာကွယ်မှုကြောင့် ပိတ်ထားပါသည်။ မူရင်း Currency နှင့် စာရင်းချိတ်ဆက်မှုများကို စစ်ဆေးပါ။')
      } else if (errorCode === 'P0001' && /Supplier does not belong to the active company/i.test(dbError?.message || '')) {
        setMsg('ရွေးချယ်ထားသော Supplier ကို ဖျက်ထားခြင်း သို့မဟုတ် လက်ရှိ Company နှင့် မသက်ဆိုင်ခြင်းကြောင့် ဝယ်ယူမှု သိမ်း၍မရပါ။ Supplier စာရင်းကို စစ်ဆေးပါ။')
      } else {
        setMsg('ဝယ်ယူမှု သိမ်းဆည်း၍မရပါ။ အမှားကုဒ်: ' + errorCode)
      }
    } finally {
      saveInFlightRef.current = false
      setSaving(false)
    }
  }

  return (
    <AppLayout>
      <div className="px-3 py-4 md:p-6 max-w-6xl mx-auto">
        <header className="mb-4"><div className="flex items-center justify-between gap-3"><div><h1 className="text-xl md:text-2xl font-bold tracking-tight text-ink">ဝယ်ယူမှု</h1></div><button onClick={openAdd} className="material-control min-h-[48px] px-4 rounded-xl text-sm font-semibold bg-[var(--color-primary)] text-white">{t.pur_add_btn}</button></div></header>

        {loadError && <div role="alert" className="mb-4 rounded-xl border border-danger-border bg-danger-bg px-4 py-3 text-sm text-danger">{loadError}</div>}
        {classificationNotice && <div role="status" className="mb-4 rounded-xl border border-warning-border bg-warning-bg px-4 py-3 text-sm text-warning">{classificationNotice}</div>}

        <div className="mb-4 flex flex-col sm:flex-row gap-2">
          <input
            aria-label="Purchase Search"
            type="search"
            value={searchInput}
            onChange={e=>{setSearchInput(e.target.value);setPage(1)}}
            placeholder="PO နံပါတ် သို့မဟုတ် Supplier အမည်ဖြင့် ရှာရန်"
            className="material-control min-h-[46px] w-full sm:max-w-md rounded-xl border border-line bg-surface-1 px-3 text-sm"
            maxLength={100}
          />
          <span className="self-center text-xs text-ink-muted">{totalCount.toLocaleString()} ခု</span>
        </div>

        {/* Mobile Card View */}
        <div className="md:hidden space-y-3">
          {loading ? <p className="text-center text-ink-muted py-8">{t.loading}</p>
          : purchases.length===0 ? <p className="text-center text-ink-muted py-8">{t.pur_no_data}</p>
          : purchases.map(p=>{
            const bal = Number(p.grand_total)-Number(p.amount_paid)
            const expanded = expandedId === p.id
            const summary = getPurchaseReceiptSummary(p)
            const hasReceipt = summary.received > 0
            return (
              <div key={p.id} className="rounded-xl overflow-hidden border border-line bg-surface-1">
                <div className="p-4" onClick={()=>setExpandedId(expanded?null:p.id)}>
                  <div className="flex justify-between items-start gap-3">
                    <div>
                      <p className="font-bold text-ink">{p.supplier?.contact_name||'Supplier မရှိ'}</p>
                      <p className="text-xs text-ink-muted">{new Date(p.created_at).toLocaleDateString()}</p>
                      <p className="text-xs text-ink-muted mt-1">PO: {p.po_no || '—'} · Currency: {p.purchase_currency_code || 'Unclassified (Legacy)'}</p>
                    </div>
                    <div className="text-right">
                      <p className="font-bold text-ink">{p.purchase_currency_code || '—'} {Number(p.grand_total).toLocaleString()}</p>
                      {bal > 0 && <p className="text-xs text-danger">ကြွေး {p.purchase_currency_code || '—'} {bal.toLocaleString()}</p>}
                    </div>
                  </div>
                  <div className="flex flex-wrap justify-between items-center gap-2 mt-3">
                    <span className={`text-xs font-semibold ${summary.inconsistent ? 'text-danger' : summary.completed ? 'text-success' : hasReceipt ? 'text-amber-600' : 'text-ink-muted'}`}>
                      {summary.inconsistent ? '⚠ စစ်ဆေးရန်' : summary.completed ? '✓ လက်ခံပြည့်စုံ' : hasReceipt ? 'တစ်စိတ်တစ်ပိုင်း လက်ခံပြီး' : 'မလက်ခံရသေး'}
                    </span>
                    <span className="text-xs text-ink-muted">{(p.items||[]).length} မျိုး {expanded?'▲':'▼'}</span>
                    <div className="flex gap-2">
                      {!p.is_received && !p.purchase_currency_code && <span className="text-xs text-warning">Legacy Currency မသတ်မှတ်ရသေး</span>}
                      {canClassifyCurrency && activeCurrencies.length > 0 && !p.is_received && !(p.items||[]).some((it:any)=>Number(it.received_qty||0)>0) && Number(p.amount_paid||0)===0 && Number(p.prepaid_amount||0)===0 && !p.purchase_currency_code && <button onClick={e=>{e.stopPropagation();openClassification(p)}} className="px-3 py-1 border border-warning-border bg-warning-bg text-warning rounded text-xs min-h-11">Currency သတ်မှတ်</button>}
                      {!p.is_received && p.purchase_currency_code && p.purchase_currency_code!=='MMK' && <span className="text-xs text-warning">Foreign Currency GRN ပိတ်ထားသည်</span>}
                      {!p.is_received && p.purchase_currency_code==='MMK' && <a href="/grn" onClick={e=>e.stopPropagation()} className="material-control inline-flex items-center justify-center min-h-11 px-3 py-1 bg-green-600 text-white rounded-lg text-xs font-medium transition-transform active:scale-95">GRN ဖြင့်လက်ခံ</a>}
                      {!p.is_received && !hasReceipt && <button onClick={e=>{e.stopPropagation();openEdit(p)}} className="px-3 py-1 bg-yellow-500 text-white rounded text-xs min-h-11 active:scale-95 hover:brightness-110">ပြင်</button>}
                      {!p.is_received && !hasReceipt && <button onClick={e=>{e.stopPropagation();handleDelete(p.id)}} className="px-3 py-1 bg-red-500 text-white rounded text-xs min-h-11 active:scale-95 hover:brightness-110">ဖျက်</button>}
                    </div>
                  </div>
                  <div className="grid grid-cols-3 gap-2 mt-3 text-xs">
                    <div className="rounded-lg bg-surface-2 p-2"><div className="text-ink-muted">မှာယူ</div><strong>{qtyText(summary.ordered)}</strong></div>
                    <div className="rounded-lg bg-surface-2 p-2"><div className="text-ink-muted">လက်ခံ</div><strong>{qtyText(summary.received)}</strong></div>
                    <div className="rounded-lg bg-surface-2 p-2"><div className="text-ink-muted">Supplier ထံမှ ကျန်</div><strong className={summary.remaining>0?'text-amber-600':'text-success'}>{qtyText(summary.remaining)}</strong></div>
                  </div>
                </div>
                {expanded && (
                  <div className="border-t px-4 py-3 bg-surface-2 space-y-3">
                    {(p.items||[]).map((it:any,i:number)=>{
                      const detail = getReceiptBreakdown(it)
                      return (
                        <div key={it.id || i} className="rounded-lg border border-line bg-surface-1 p-3">
                          <div className="flex justify-between gap-2 text-sm">
                            <strong className="text-ink">{it.product?.name||'?'}</strong>
                            <span className="text-xs text-ink-muted">{p.purchase_currency_code || '—'} {Number(it.unit_price).toLocaleString()} / {it.product?.unit||'ခု'}</span>
                          </div>
                          <div className="grid grid-cols-2 sm:grid-cols-3 gap-2 mt-2 text-xs">
                            <div><span className="text-ink-muted">မှာယူ</span><div className="font-semibold">{qtyText(detail.ordered)}</div></div>
                            <div><span className="text-ink-muted">လက်ခံ</span><div className="font-semibold">{qtyText(detail.received)}</div></div>
                            <div><span className="text-ink-muted">Supplier ထံမှ ကျန်</span><div className="font-semibold text-amber-600">{qtyText(detail.remaining)}</div></div>
                            <div><span className="text-ink-muted">GRN ရောင်းချနိုင်</span><div className="font-semibold text-success">{detail.verified ? qtyText(detail.sellable as number) : 'အသေးစိတ် မအတည်ပြုရသေး'}</div></div>
                            <div><span className="text-ink-muted">ပျက်စီး / Quarantine</span><div className="font-semibold text-danger">{detail.verified ? qtyText(detail.damaged as number) : 'အသေးစိတ် မအတည်ပြုရသေး'}</div></div>
                          </div>
                          {!detail.verified && detail.received > 0 && <p className="mt-2 text-xs text-danger">ဤလက်ခံမှတ်တမ်း၏ Good/Damaged ခွဲခြားမှုကို GRN မှတ်တမ်းနှင့် ပြန်လည်တိုက်ဆိုင်စစ်ဆေးရန် လိုအပ်သည်။</p>}
                          {detail.overReceived && <p className="mt-2 text-xs text-danger">လက်ခံ Qty သည် မှာယူ Qty ထက် ကျော်လွန်နေသည်။</p>}
                        </div>
                      )
                    })}
                    <div className="flex justify-between text-xs font-bold">
                      <span>{t.pur_col_paid}</span><span className="text-success">{p.purchase_currency_code || '—'} {Number(p.amount_paid).toLocaleString()}</span>
                    </div>
                  </div>
                )}
              </div>
            )
          })}
        </div>

        {/* Desktop Table */}
        <div className="hidden md:block bg-surface-1 rounded-xl shadow-sm overflow-x-auto">
          <table className="w-full text-sm min-w-[600px]">
            <thead className="bg-surface-2 border-b">
              <tr>
                <th className="text-left p-3 font-semibold text-ink-muted">{t.col_date}</th>
                <th className="text-left p-3 font-semibold text-ink-muted">{t.pur_col_supplier}</th>
                <th className="text-left p-3 font-semibold text-ink-muted">{t.pur_col_items}</th>
                <th className="text-right p-3 font-semibold text-ink-muted">{t.col_total}</th>
                <th className="text-right p-3 font-semibold text-ink-muted">{t.pur_col_paid}</th>
                <th className="text-right p-3 font-semibold text-ink-muted">{t.col_balance}</th>
                <th className="text-center p-3 font-semibold text-ink-muted">{t.col_action}</th>
              </tr>
            </thead>
            <tbody>
              {loading?(<tr><td colSpan={7} className="text-center p-8 text-ink-muted">{t.loading}</td></tr>)
              :purchases.length===0?(<tr><td colSpan={7} className="text-center p-8 text-ink-muted">{t.pur_no_data}</td></tr>)
              :purchases.map(p=>{
                const bal=Number(p.grand_total)-Number(p.amount_paid)
                const summary=getPurchaseReceiptSummary(p)
                return(
                  <tr key={p.id} className="border-b hover:bg-surface-2 align-top">
                    <td className="p-3 text-xs text-ink-muted">{new Date(p.created_at).toLocaleDateString()}</td>
                    <td className="p-3">
                      <div className="font-medium">{p.supplier?.contact_name||'-'}</div>
                      <div className="text-xs text-ink-muted mt-1">{p.po_no || 'PO —'}</div>
                      <div className={`text-xs font-semibold mt-1 ${summary.inconsistent ? 'text-danger' : summary.completed ? 'text-success' : summary.received>0 ? 'text-amber-600' : 'text-ink-muted'}`}>
                        {summary.inconsistent ? '⚠ စစ်ဆေးရန်' : summary.completed ? '✓ လက်ခံပြည့်စုံ' : summary.received>0 ? 'တစ်စိတ်တစ်ပိုင်း' : 'မလက်ခံရသေး'}
                      </div>
                    </td>
                    <td className="p-3 text-xs text-ink-muted min-w-[380px]">
                      <div className="grid grid-cols-3 gap-x-3 gap-y-1 mb-2 font-semibold border-b border-line pb-1">
                        <span>မှာယူ {qtyText(summary.ordered)}</span>
                        <span>လက်ခံ {qtyText(summary.received)}</span>
                        <span className="text-amber-600">Supplier ထံမှ ကျန် {qtyText(summary.remaining)}</span>
                      </div>
                      {(p.items||[]).map((it:any,i:number)=>{
                        const detail=getReceiptBreakdown(it)
                        return (
                          <div key={it.id || i} className="py-2 border-b last:border-0 border-line">
                            <div className="font-medium text-ink">{it.product?.name||'?'} · {p.purchase_currency_code || '—'} {Number(it.unit_price).toLocaleString()} / {it.product?.unit||'ခု'}</div>
                            <div className="grid grid-cols-5 gap-2 mt-1">
                              <span>မှာယူ {qtyText(detail.ordered)}</span>
                              <span>လက်ခံ {qtyText(detail.received)}</span>
                              <span>Supplier ထံမှ ကျန် {qtyText(detail.remaining)}</span>
                              <span className="text-success">GRN ရောင်းချ {detail.verified ? qtyText(detail.sellable as number) : 'စစ်ဆေးရန်'}</span>
                              <span className="text-danger">ပျက်စီး {detail.verified ? qtyText(detail.damaged as number) : 'စစ်ဆေးရန်'}</span>
                            </div>
                          </div>
                        )
                      })}
                    </td>
                    <td className="p-3 text-right font-bold whitespace-nowrap">{p.purchase_currency_code || '—'} {Number(p.grand_total).toLocaleString()}</td>
                    <td className="p-3 text-right text-success whitespace-nowrap">{p.purchase_currency_code || '—'} {Number(p.amount_paid).toLocaleString()}</td>
                    <td className="p-3 text-right font-bold text-danger whitespace-nowrap">{p.purchase_currency_code || '—'} {bal.toLocaleString()}</td>
                    <td className="p-3 text-center">
                      <div className="flex gap-1 justify-center">
                        {!p.is_received && !(p.items||[]).some((it:any)=>Number(it.received_qty||0)>0) && <button onClick={()=>openEdit(p)} className="px-2 py-1 bg-yellow-500 text-white rounded text-xs min-h-11 active:scale-95 hover:brightness-110">ပြင်</button>}
                        {!p.is_received && !(p.items||[]).some((it:any)=>Number(it.received_qty||0)>0) && <button onClick={()=>handleDelete(p.id)} className="px-2 py-1 bg-red-500 text-white rounded text-xs min-h-11 active:scale-95 hover:brightness-110">ဖျက်</button>}
                        {!p.is_received && !p.purchase_currency_code && <span className="text-xs text-warning">Legacy Currency မသတ်မှတ်ရသေး</span>}
                      {canClassifyCurrency && activeCurrencies.length > 0 && !p.is_received && !(p.items||[]).some((it:any)=>Number(it.received_qty||0)>0) && Number(p.amount_paid||0)===0 && Number(p.prepaid_amount||0)===0 && !p.purchase_currency_code && <button onClick={e=>{e.stopPropagation();openClassification(p)}} className="px-3 py-1 border border-warning-border bg-warning-bg text-warning rounded text-xs min-h-11">Currency သတ်မှတ်</button>}
                        {!p.is_received && p.purchase_currency_code && p.purchase_currency_code!=='MMK' && <span className="text-xs text-warning">Foreign GRN ပိတ်ထားသည်</span>}
                        {!p.is_received && p.purchase_currency_code==='MMK' && <a href="/grn" className="material-control inline-flex items-center justify-center min-h-8 px-3 py-1 bg-green-600 text-white rounded-lg text-xs font-medium transition-transform active:scale-95">GRN လက်ခံ</a>}
                      </div>
                    </td>
                  </tr>
                )
              })}
            </tbody>
          </table>
        </div>
        <div className="mt-4 flex items-center justify-between gap-3">
          <button type="button" onClick={()=>setPage(current=>Math.max(1,current-1))}
            disabled={loading || page<=1} aria-label="Previous page"
            className="material-control min-h-[44px] rounded-lg border border-line px-4 text-sm disabled:opacity-40">ယခင်စာမျက်နှာ</button>
          <span className="text-xs text-ink-muted">စာမျက်နှာ {page} / {Math.max(1,Math.ceil(totalCount/50))}</span>
          <button type="button" onClick={()=>setPage(current=>Math.min(Math.max(1,Math.ceil(totalCount/50)),current+1))}
            disabled={loading || page>=Math.max(1,Math.ceil(totalCount/50))} aria-label="Next page"
            className="material-control min-h-[44px] rounded-lg border border-line px-4 text-sm disabled:opacity-40">နောက်စာမျက်နှာ</button>
        </div>
      </div>

      {/* Add/Edit Modal */}
      <ERPModal open={!!modal}>
      {modal && (
        <div className="fixed inset-0 bg-black bg-opacity-50 flex items-end md:items-center justify-center z-50" onPointerDownCapture={e=>{if(e.target!==amountPaidInputRef.current)commitCashAmountEdit()}}>
          <div className="payment-task erp-mobile-form-sheet rounded-t-2xl md:rounded-xl p-4 md:p-5 w-full md:max-w-2xl shadow-xl max-h-[95vh] overflow-y-auto">
            <h2 className="text-lg font-bold mb-4">{modal.mode==='add'?t.pur_modal_add:t.pur_modal_edit}</h2>

            {/* Purchase transaction currency */}
            <div className="mb-3">
              <label className="block text-xs font-medium text-ink-secondary mb-1">ဝယ်ယူသည့် ငွေကြေး (Purchase Currency)</label>
              <ERPSelect value={purchaseCurrencyCode} onChange={e=>{
                const next=e.target.value
                setPurchaseCurrencyCode(next)
                if(next!=='MMK'){
                  setPayType('credit');setAmountPaid('');setAmountPaidTouched(false);setAmountPaidEditing(false)
                }
              }} className="material-control min-h-[48px] w-full p-2.5 rounded-xl text-sm">
                <option value="">Currency မသတ်မှတ်ရသေး</option>
                {modal?.mode === 'edit' && purchaseCurrencyCode && !activeCurrencies.some(currency => currency.currency_code === purchaseCurrencyCode) && (
                  <option value={purchaseCurrencyCode} disabled>{purchaseCurrencyCode} — Inactive (existing Purchase)</option>
                )}
                {activeCurrencies.map(currency => <option key={currency.currency_code} value={currency.currency_code}>{currency.currency_code} — {currency.currency_name}</option>)}
              </ERPSelect>
              {purchaseCurrencyCode && purchaseCurrencyCode!=='MMK' && <div className="mt-2 rounded-lg border border-warning-border bg-warning-bg p-3 text-xs text-warning"><p>Foreign Currency Purchase ကို သိမ်းရန် Company Owner က Settings → Currency Settings တွင် Functional Currency ကို တစ်ကြိမ်သတ်မှတ်ထားရပါမည်။ မသတ်မှတ်ရသေးပါက Foreign Currency ကို မရွေးချယ်ပါနှင့်။</p><p className="mt-1">Functional Currency သတ်မှတ်ပြီးသော်လည်း GRN Posting၊ Settlement နှင့် Shipment Cost များကို Currency-aware Accounting workflow မပြီးမချင်း ပိတ်ထားမည်။ Foreign Currency ဖြင့် ကြိုတင်ငွေမပေးနိုင်ပါ။</p><a href="/settings" className="mt-2 inline-flex min-h-10 items-center underline font-semibold">Currency Settings သို့သွားရန်</a></div>}
              {!purchaseCurrencyCode && <p className="mt-2 text-xs text-danger">Legacy Currency မသိရှိပါ။ အတည်ပြုပြီးမှ ရွေးချယ်ပါ။</p>}
            </div>

            {/* Supplier */}
            <div className="mb-3">
              <label className="block text-xs font-medium text-ink-secondary mb-1">{t.pur_col_supplier}</label>
              <input type="search" value={supplierSearch} onChange={e=>{setSupplierSearch(e.target.value);setLookupPages(current=>({...current,suppliers:1}))}}
                placeholder="Supplier အမည် / ဖုန်း ရှာရန်" aria-label="Search suppliers"
                className="w-full p-2 border rounded-lg text-sm mb-2" />
              <ERPSelect value={supplierId} onChange={e=>{
                const id=e.target.value
                setSupplierId(id)
                setSelectedSupplier(id ? suppliers.find(s=>s.id===id) || selectedSupplier : null)
              }} className="material-control min-h-[48px] w-full p-2.5 rounded-xl text-sm">
                <option value="">{t.pur_no_supplier}</option>
                {selectedSupplier && !suppliers.some(s=>s.id===selectedSupplier.id) && <option value={selectedSupplier.id}>{selectedSupplier.contact_name}</option>}
                {suppliers.map(s=><option key={s.id} value={s.id}>{s.contact_name}</option>)}
              </ERPSelect>
              <p className="text-xs text-ink-muted mt-1">{lookupLoading.suppliers ? 'ရှာဖွေနေသည်…' : suppliers.length + ' / ' + lookupCounts.suppliers + ' ခု ပြထားသည်။'}</p>
              {suppliers.length < lookupCounts.suppliers && <button type="button" onClick={()=>setLookupPages(current=>({...current,suppliers:current.suppliers+1}))} disabled={lookupLoading.suppliers} className="text-xs underline mt-1 disabled:opacity-40">Supplier ထပ်ဖော်ပြရန်</button>}
            </div>

            {/* Lines */}
            <div className="mb-3">
              <label className="block text-xs font-medium text-ink-secondary mb-2">{t.pur_items_label}</label>
              <input type="search" value={productSearch} onChange={e=>{setProductSearch(e.target.value);setLookupPages(current=>({...current,products:1}))}}
                placeholder="ကုန်ပစ္စည်းအမည် ရှာရန်" aria-label="Search purchase products"
                className="w-full p-2 border rounded-lg text-sm mb-2" />
              <p className="text-xs text-ink-muted mb-2">{lookupLoading.products ? 'ရှာဖွေနေသည်…' : products.length + ' / ' + lookupCounts.products + ' ခု ပြထားသည်။'}</p>
              {products.length < lookupCounts.products && <button type="button" onClick={()=>setLookupPages(current=>({...current,products:current.products+1}))} disabled={lookupLoading.products} className="text-xs underline mb-2 disabled:opacity-40">ကုန်ပစ္စည်း ထပ်ဖော်ပြရန်</button>}
              <div className="mb-2">
                <label className="block text-xs text-ink-muted mb-1">ယူနစ် ရှာရန်</label>
                <input type="search" value={uomSearch} onChange={e=>{setUomSearch(e.target.value);setLookupPages(current=>({...current,uoms:1}))}}
                  placeholder="ယူနစ် ရှာရန်" aria-label="Search units"
                  className="w-full p-2 border rounded-lg text-sm" />
                <p className="text-xs text-ink-muted">{lookupLoading.uoms ? 'ရှာဖွေနေသည်…' : uoms.length + ' / ' + lookupCounts.uoms + ' ခု'}</p>
                {uoms.length < lookupCounts.uoms && <button type="button" onClick={()=>setLookupPages(current=>({...current,uoms:current.uoms+1}))} disabled={lookupLoading.uoms} className="text-xs underline disabled:opacity-40">ယူနစ် ထပ်ဖော်ပြရန်</button>}
              </div>
              <div className="space-y-2">
                {lines.map((l,i)=>(
                  <div key={i} className="border rounded-lg p-3 bg-surface-2">
                    <div className="flex gap-2 mb-2">
                      <ERPSelect value={l.isNew?'__new__':l.product_id}
                        onChange={e=>{
                          if(e.target.value==='__new__'){
                            updateLine(i,'isNew',true);updateLine(i,'product_id','__new__')
                          } else {
                            const prod=products.find(p=>p.id===e.target.value) || selectedProducts[e.target.value]
                            if (prod) setSelectedProducts(current=>({...current,[prod.id]:prod}))
                            updateLine(i,'isNew',false)
                            updateLine(i,'product_id',e.target.value)
                            updateLine(i,'product_name',prod?.name||'')
                            updateLine(i,'unit_price',String(prod?.base_cost||''))
                            updateLine(i,'unit',prod?.unit||'ခု')
                          }
                        }}
                        className="flex-1 p-2 border rounded text-sm">
                        <option value="">{t.pur_product_select}</option>
                        {l.product_id && l.product_id !== '__new__' && selectedProducts[l.product_id] && !products.some(p=>p.id===l.product_id) && <option value={l.product_id}>{selectedProducts[l.product_id].name}</option>}
                        {products.map(p=><option key={p.id} value={p.id}>{p.name}</option>)}
                        <option value="__new__">{t.pur_new_product}</option>
                      </ERPSelect>
                      {lines.length>1&&(
                        <button onClick={()=>updateLines(lines.filter((_,idx)=>idx!==i))}
                          className="px-2 py-1 bg-red-500 text-white rounded text-xs min-h-11 min-w-11 active:scale-95 hover:brightness-110">✕</button>
                      )}
                    </div>
                    {l.isNew&&(
                      <input type="text" placeholder={t.pur_new_product_placeholder} value={l.newName||''}
                        onChange={e=>updateLine(i,'newName',e.target.value)}
                        className="w-full p-2 border rounded text-sm mb-2" />
                    )}
                    <div className="grid grid-cols-3 gap-2">
                      <div>
                        <label className="text-xs text-ink-muted">{t.pur_qty_label}</label>
                        <input type="text" value={l.qty}
                          onChange={e=>{const v=toEnglishNumber(e.target.value);if(/^\d*\.?\d*$/.test(v))updateLine(i,'qty',v)}}
                          className="pos-search min-h-[48px] w-full p-2 rounded-xl text-sm" placeholder={t.pur_qty_ph} />
                      </div>
                      <div>
                        <label className="text-xs text-ink-muted">{t.pur_unit_label}</label>
                        <ERPSelect value={l.unit||'ခု'} onChange={e=>updateLine(i,'unit',e.target.value)}
                          className="w-full p-2 border rounded text-sm">
                          {!uoms.includes(l.unit||'ခု') && <option value={l.unit||'ခု'}>{l.unit||'ခု'}</option>}
                          {uoms.map(u=><option key={u} value={u}>{u}</option>)}
                        </ERPSelect>
                      </div>
                      <div>
                        <label className="text-xs text-ink-muted">{t.pur_cost_label}</label>
                        <input type="text" value={l.unit_price}
                          onChange={e=>{const v=toEnglishNumber(e.target.value);if(/^\d*\.?\d*$/.test(v))updateLine(i,'unit_price',v)}}
                          className="w-full p-2 border rounded text-sm" placeholder={t.pur_cost_ph} />
                      </div>
                    </div>
                    <p className="text-xs text-right text-ink-muted mt-1">
                      ပေါင်း: {purchaseCurrencyCode || '—'} {(Number(l.qty||0)*Number(l.unit_price||0)).toLocaleString()}
                    </p>
                  </div>
                ))}
              </div>
              <button onClick={()=>updateLines([...lines,{product_id:'',product_name:'',qty:'',unit_price:'',unit:'ခု'}])}
                className="material-control mt-2 w-full min-h-[48px] border-2 border-dashed rounded-xl text-sm hover:bg-surface-2 active:scale-95">
                ကုန်ပစ္စည်း ထပ်ထည့်
              </button>
            </div>

            {/* Payment */}
            <div className="border rounded-lg p-3 bg-info-bg mb-3">
              <p className="font-bold text-sm mb-2"><Wallet className="inline w-4 h-4 mr-1" />{t.pur_payment_section} — {t.pur_total_label}: {purchaseCurrencyCode || '—'} {itemsTotal.toLocaleString()}</p>
              <div className="flex gap-2 mb-2">
                <button onClick={()=>setPayType('cash')} disabled={purchaseCurrencyCode!=='MMK'} aria-pressed={payType==='cash'}
                  className={`flex-1 py-2 min-h-11 rounded-lg text-sm font-medium ${payType==='cash'?'bg-green-500 text-white':'bg-surface-1 border'} disabled:opacity-40`}>
                  {t.pur_cash}
                </button>
                <button onClick={()=>setPayType('credit')} aria-pressed={payType==='credit'}
                  className={`flex-1 py-2 min-h-11 rounded-lg text-sm font-medium ${payType==='credit'?'bg-orange-500 text-white':'bg-surface-1 border'}`}>
                  {t.pur_credit}
                </button>
              </div>
              {payType==='cash'&&(
                <div>
                  <label className="text-xs text-ink-muted">ပေးချေသောငွေ ({purchaseCurrencyCode})</label>
                  <input ref={amountPaidInputRef} data-purchase-amount="true" type="text" inputMode="decimal" value={amountPaidEditing || amountPaidTouched ? amountPaid : (itemsTotal > 0 ? String(itemsTotal) : '')}
                    onFocus={()=>{setAmountPaidEditing(true);if(!amountPaidTouched)setAmountPaid(String(itemsTotal||''))}}
                    onChange={e=>{const v=toEnglishNumber(e.target.value);if(/^\d*\.?\d*$/.test(v))setAmountPaid(v)}}
                    onBlur={e=>{if(e.relatedTarget)commitCashAmountEdit()}}
                    className="w-full p-2 border rounded-lg text-sm mt-1" placeholder={t.pur_amount_ph} />
                  <div className="mt-2 grid grid-cols-2 gap-2 text-xs">
                    <p className="text-success">လက်ငင်းပေးချေမည့်ငွေ: <strong>{purchaseCurrencyCode} {paidAmt.toLocaleString()}</strong></p>
                    <p className="text-warning">{t.pur_balance_label}: <strong>{purchaseCurrencyCode} {balance.toLocaleString()}</strong></p>
                  </div>
                  {balance < 0 && <p role="alert" className="text-xs text-danger mt-1">ပေးချေငွေသည် စုစုပေါင်းထက် မပိုရပါ။</p>}
                </div>
              )}
              {payType==='credit'&&(
                <p className="text-xs text-warning">အကုန်လုံး ကြွေးအဖြစ် မှတ်မည် — {purchaseCurrencyCode} {itemsTotal.toLocaleString()}</p>
              )}
            </div>

            {msg&&<p className={'text-sm mb-3 '+(msg.includes('✓')?'text-success':'text-danger')}>{msg}</p>}
            <div className="flex gap-2">
              <button onClick={()=>!saving && setModal(null)} disabled={saving} className="material-control flex-1 min-h-[52px] rounded-xl text-sm disabled:opacity-50">{t.btn_cancel}</button>
              <Button variant="primary" size="lg" onClick={handleSave} disabled={saving} className="flex-1">
                {saving?t.settings_saving:'✓ ' + t.btn_save}
              </Button>
            </div>
          </div>
        </div>
      )}
      </ERPModal>
      <ERPModal open={!!classificationPurchase}>
        {classificationPurchase && (
          <div className="fixed inset-0 z-[60] flex items-end md:items-center justify-center bg-black/50">
            <div className="w-full max-w-lg rounded-t-2xl md:rounded-xl bg-surface-1 p-5 shadow-xl max-h-[90vh] overflow-y-auto">
              <h2 className="text-lg font-bold mb-2">Legacy Purchase Currency အတည်ပြုခြင်း</h2>
              <p className="text-sm text-ink-secondary mb-3">PO: {classificationPurchase.po_no || classificationPurchase.id}</p>
              <div className="rounded-lg border border-warning-border bg-warning-bg p-3 text-xs text-warning mb-4">ဤလုပ်ဆောင်ချက်သည် Currency အမျိုးအစားကိုသာ သတ်မှတ်သည်။ ငွေပမာဏ၊ Unit Price၊ Stock သို့မဟုတ် Ledger ကို Convert မလုပ်ပါ။ Receipt၊ Prepayment၊ GRN၊ AP၊ Shipment Cost သို့မဟုတ် Ledger Activity ရှိသော Purchase များကို ပုံမှန် Classification မလုပ်နိုင်ပါ။</div>
              <label className="block text-xs font-medium mb-1">အတည်ပြုထားသော Source Currency</label>
              <ERPSelect value={classificationCurrency} onChange={e=>setClassificationCurrency(e.target.value)} className="w-full min-h-11 border rounded-lg p-2 mb-3">
                <option value="">Currency ရွေးချယ်ပါ</option>{activeCurrencies.map(currency => <option key={currency.currency_code} value={currency.currency_code}>{currency.currency_code} — {currency.currency_name}</option>)}
              </ERPSelect>
              <label className="block text-xs font-medium mb-1">အကြောင်းပြချက် (၁–၅၀၀)</label>
              <textarea value={classificationReason} onChange={e=>setClassificationReason(e.target.value)} maxLength={500} rows={3} className="w-full border rounded-lg p-2 text-sm mb-3" placeholder="Invoice / PO အထောက်အထားအပေါ် အခြေခံ၍..."/>
              <label className="block text-xs font-medium mb-1">အထောက်အထားရင်းမြစ် (၁–၁၀၀၀)</label>
              <textarea value={classificationEvidence} onChange={e=>setClassificationEvidence(e.target.value)} maxLength={1000} rows={3} className="w-full border rounded-lg p-2 text-sm mb-3" placeholder="Invoice No, document reference, verified source..."/>
              {msg && <p role="alert" className="text-sm text-danger mb-3">{msg}</p>}
              <div className="flex gap-2">
                <button disabled={classificationSaving} onClick={()=>{setClassificationPurchase(null);classificationRequestRef.current=null;setMsg('')}} className="flex-1 min-h-11 border rounded-lg disabled:opacity-50">မလုပ်တော့ပါ</button>
                <button disabled={classificationSaving} onClick={handleClassifyCurrency} className="flex-1 min-h-11 rounded-lg bg-[var(--color-primary)] text-white disabled:opacity-50">{classificationSaving?'လုပ်ဆောင်နေသည်…':'အတည်ပြုပြီး သတ်မှတ်မည်'}</button>
              </div>
            </div>
          </div>
        )}
      </ERPModal>
      <ConfirmModal open={confirmState.open} message={confirmState.msg}
        onConfirm={()=>{hideConfirm();confirmState.cb()}} onCancel={hideConfirm} />
    </AppLayout>
  )
}
