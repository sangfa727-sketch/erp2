'use client'
import { useState, useCallback, useEffect, useRef } from 'react'
import { usePagePermission } from '@/lib/use-page-permission'
import AppLayout from '@/components/layout/AppLayout'
import ERPModal from '@/components/ui/ERPModal'
import { ShoppingCart, CheckCircle2, XCircle, Info } from 'lucide-react'
import ProductGrid from '@/components/pos/ProductGrid'
import Cart, { CartItem } from '@/components/pos/Cart'
import dynamic from 'next/dynamic'
const PaymentModal = dynamic(() => import('@/components/pos/PaymentModal'), { ssr: false })
import { createClient } from '@/lib/supabase'
import { getDb } from '@/lib/db'
import { getPendingRequestKey, getPendingRequestCreatedAt, markPendingRequestAttempted, clearPendingRequest } from '@/lib/idempotency'

export default function POSPage() {
  const pageAccess = usePagePermission('pos')
  const pageAccessRef = useRef(pageAccess)
  pageAccessRef.current = pageAccess
  const [cartItems, setCartItems] = useState<CartItem[]>([])
  const [showPaymentModal, setShowPaymentModal] = useState(false)
  const [selectedCustomerId, setSelectedCustomerId] = useState<string|undefined>()
  const [notification, setNotification] = useState<{msg:string;type:'success'|'error'|'info'} | null>(null)
  const showToast = (msg: string, type: 'success'|'error'|'info' = 'info') => {
    setNotification({msg, type})
    setTimeout(() => setNotification(null), 3000)
  }
  const [selectedCustomerName, setSelectedCustomerName] = useState<string|undefined>()
  const [showMobileCart, setShowMobileCart] = useState(false)
  const [posPendingAttempted, setPosPendingAttempted] = useState(false)

  useEffect(() => {
    if (pageAccess.ready && pageAccess.allowed) return
    setCartItems([])
    setSelectedCustomerId(undefined)
    setSelectedCustomerName(undefined)
    setShowPaymentModal(false)
    setShowMobileCart(false)
    setPosPendingAttempted(false)
    setNotification(null)
  }, [pageAccess.ready, pageAccess.allowed])

  const handleAddToCart = (product: any) => {
    if (!pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
    setCartItems(prev => {
      const existing = prev.find(i => i.id === product.id)
      if (existing) {
        return prev.map(i => i.id === product.id ? { ...i, quantity: i.quantity + 1 } : i)
      }
      return [...prev, { ...product, quantity: 1 }]
    })
  }

  const handleRemoveFromCart = (id: string) => {
    if (!pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
    setCartItems(prev => prev.filter(i => i.id !== id))
  }

  const handleUpdatePrice = (id: string, price: number) => {
    if (!pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
    setCartItems(prev => prev.map(i => i.id === id ? { ...i, selling_price: price } : i))
  }

  const handleUpdateQuantity = (id: string, qty: number) => {
    if (!pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
    if (qty <= 0) { handleRemoveFromCart(id); return }
    setCartItems(prev => prev.map(i => i.id === id ? { ...i, quantity: qty } : i))
  }

  const handleCheckout = (customerId?: string, customerName?: string) => {
    if (!pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
    if (cartItems.length === 0) { showToast('Cart ထဲတွင် ကုန်ပစ္စည်း မရှိပါ', 'error'); return }
    setSelectedCustomerId(customerId)
    setSelectedCustomerName(customerName)
    setShowPaymentModal(true)
    setShowMobileCart(false)
  }

  const handleConfirmPayment = useCallback(async (paymentData: {
    paymentType: string; amountReceived: number; payments?: { method: string; amount: number; bankAccountId?: string }[]
    customerId?: string; customerName?: string; bankAccountId?: string
  }) => {
    if (!pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
    // PaymentModal ကနေ customer ရွေးထားရင် override လုပ်မယ်
    if (paymentData.customerId) {
      setSelectedCustomerId(paymentData.customerId)
      setSelectedCustomerName(paymentData.customerName)
    }
    const finalCustomerId = paymentData.customerId || selectedCustomerId
    // Credit sale မှာ customer မဖြစ်မနေ လိုတယ်
    if (paymentData.paymentType === 'credit' && !finalCustomerId) {
      showToast('အကြွေးရောင်းရန် Customer ရွေးပါ', 'error')
      return
    }
    const supabase = createClient() // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS
    const itemsToSend = cartItems.map(item => ({
      product_id: item.id, qty: item.quantity, unit_price: item.selling_price
    }))
    const grandTotal = itemsToSend.reduce((s, i) => s + i.qty * i.unit_price, 0)
    const bankPayment = (paymentData.payments || []).find((p: any) => p.method === 'bank')
    const normalizedPaymentType = paymentData.paymentType === 'split' ? 'split' : (bankPayment ? 'bank' : (paymentData.paymentType === 'credit' ? 'credit' : 'cash'))
    const amountPaid = paymentData.paymentType === 'credit' ? 0 : paymentData.amountReceived
    const draft = {
      occurred_at: new Date().toISOString(),
      parties: {
        customer_id: finalCustomerId || '',
        staff_profile_id: '',
      },
      references: { external_ref: '' },
      totals: {
        grand_total: grandTotal,
        amount_paid: amountPaid,
      },
      payment: {
        payment_type: normalizedPaymentType,
        bank_account_id: bankPayment?.bankAccountId || '',
      },
      lines: itemsToSend.map(i => ({
        product_id: i.product_id, qty: i.qty, unit_price: i.unit_price
      })),
    }
    // The RPC derives company context from the authenticated Supabase user.
    const { getCompanyId } = await import('@/lib/getCompanyId')
    const posCompanyId = await getCompanyId()
    if (!pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
    if (!posCompanyId) {
      showToast('Company အချက်အလက် မရရှိပါ။ ပြန်လည် Login ဝင်ပါ။', 'error')
      return
    }
    const { data: { user: posAuthUser } } = await supabase.auth.getUser()
    if (!pageAccessRef.current.ready || !pageAccessRef.current.allowed) return
    if (!posAuthUser?.id) {
      showToast('Login session မရှိပါ။ ပြန်လည် Login ဝင်ပါ။', 'error')
      return
    }
    const posAuthUserId = posAuthUser.id

    const idempotencyPayload = {
      // Keep ambiguous pending requests bound to the Auth identity that submitted them.
      // A different user in the same company must never inherit/replay this request key.
      auth_user_id: posAuthUserId,
      company_id: posCompanyId,
      items: itemsToSend,
      customer_id: finalCustomerId || null,
      payment_type: normalizedPaymentType,
      amount_paid: amountPaid,
      payments: paymentData.payments || [],
      bank_account_id: bankPayment?.bankAccountId || null,
    }
    let requestId: string
    let postedTransactionId: string | null = null
    try {
      requestId = await getPendingRequestKey('erp2:pos:pending', idempotencyPayload, undefined, { blockDifferentAttempted: true })
      const requestCreatedAt = getPendingRequestCreatedAt('erp2:pos:pending', requestId)
      if (!requestCreatedAt) throw new Error('POS request timestamp could not be recovered')
      draft.occurred_at = new Date(requestCreatedAt).toISOString()
      localStorage.setItem(`pos_pending_receipt:${posAuthUserId}:${posCompanyId}`, JSON.stringify({
        authUserId: posAuthUserId,
        companyId: posCompanyId,
        requestId,
        createdAt: requestCreatedAt,
      }))
      markPendingRequestAttempted('erp2:pos:pending', requestId)
      setPosPendingAttempted(true)
      const { data: rpcResult, error } = await supabase.rpc('rpc_post_pos_sale_from_draft_v2', {
        p_request_id: requestId, p_idempotency_key: requestId + '-pos', p_draft: draft
      })
      const [{ data: { user: confirmedAuthUser } }, confirmedCompanyId] = await Promise.all([
        supabase.auth.getUser(),
        getCompanyId(),
      ])
      if (!pageAccessRef.current.ready || !pageAccessRef.current.allowed || confirmedAuthUser?.id !== posAuthUserId || confirmedCompanyId !== posCompanyId) return
      if (error) throw error
      if (rpcResult?.status !== 'POSTED' || !rpcResult?.transaction_id) {
        throw new Error('POS posting was not confirmed by the database')
      }
      postedTransactionId = rpcResult.transaction_id
    } catch (error) {
      console.error('[POS] checkout result not confirmed:', error)
      const message = error instanceof Error ? error.message : ''
      if (/earlier request is unresolved/i.test(message)) {
        showToast('ယခင် POS ငွေရှင်းမှု အခြေအနေ မသေချာသေးပါ။ တူညီသော ကုန်ပစ္စည်း၊ Customer နှင့် Payment ပုံစံဖြင့်သာ ပြန်ကြိုးစားပါ။ အခြား Checkout အသစ် မစတင်ပါနှင့်။', 'error')
      } else if (/stock out|stock|product not found|price override|invalid sale line|customer not found|POS_CREDIT_CUSTOMER_BLACKLISTED|POS_CREDIT_LIMIT_EXCEEDED|POS_CREDIT_LIMIT_INVALID|POS_CREDIT_BOTH_CUSTOMER_UNSUPPORTED/i.test(message)) {
        // Deterministic validation failures did not post a sale; allow a corrected draft.
        try {
          const failedKey = await getPendingRequestKey('erp2:pos:pending', idempotencyPayload)
          clearPendingRequest('erp2:pos:pending', failedKey)
          setPosPendingAttempted(false)
        } catch {}
        if (/POS_CREDIT_BOTH_CUSTOMER_UNSUPPORTED/i.test(message)) {
          showToast('Both အမျိုးအစား Customer အတွက် AR/AP လက်ကျန်ကို သီးခြားအတည်မပြုနိုင်သေးပါ။ Customer အမျိုးအစားသီးသန့်ဖြစ်သော account ကို အသုံးပြုပါ။', 'error')
        } else if (/POS_CREDIT_CUSTOMER_BLACKLISTED/i.test(message)) {
          showToast('Blacklist Customer ကို ကြွေးဖြင့် ရောင်းချ၍မရပါ။', 'error')
        } else if (/POS_CREDIT_LIMIT_INVALID/i.test(message)) {
          showToast('Customer ၏ Credit Limit သတ်မှတ်ချက် မမှန်ကန်ပါ။ Admin ထံ စစ်ဆေးခိုင်းပါ။', 'error')
        } else if (/POS_CREDIT_LIMIT_EXCEEDED/i.test(message)) {
          showToast('Customer ၏ Credit Limit ကို ကျော်လွန်နေပါသည်။', 'error')
        } else {
          showToast(message.toLowerCase().includes('stock') ? 'ကုန်ပစ္စည်း မလုံလောက်ပါ' : 'အရောင်းအချက်အလက်ကို ပြန်စစ်ပါ', 'error')
        }
      } else {
        showToast('ငွေရှင်းမှု အခြေအနေ မသေချာပါ။ အရောင်းမှတ်တမ်းကို စစ်ဆေးပြီး တူညီသော အရောင်းကိုသာ ပြန်ကြိုးစားပါ။', 'error')
      }
      return
    }
    try {
      const { data: companyInfo } = await supabase.from('companies')
        .select('name,address,phone').eq('id', posCompanyId).maybeSingle()
      const [{ data: { user: receiptAuthUser } }, receiptCompanyId] = await Promise.all([
        supabase.auth.getUser(),
        getCompanyId(),
      ])
      if (!pageAccessRef.current.ready || !pageAccessRef.current.allowed || receiptAuthUser?.id !== posAuthUserId || receiptCompanyId !== posCompanyId) return
      localStorage.setItem('pos_last_receipt', JSON.stringify({
        transactionId: postedTransactionId || requestId,
        companyId: posCompanyId,
        authUserId: posAuthUserId,
        items: cartItems.map(i => ({ name: i.name, quantity: i.quantity, unit_price: i.selling_price, subtotal: i.selling_price * i.quantity })),
        totalAmount: cartItems.reduce((s,i) => s + i.selling_price * i.quantity, 0),
        amountPaid: amountPaid,
        customerName: paymentData.customerName || selectedCustomerName || '',
        paymentType: normalizedPaymentType === 'split' && bankPayment ? 'split-bank' : paymentData.paymentType,
        companyName: companyInfo?.name || 'Shop',
        companyAddress: companyInfo?.address || '',
        companyPhone: companyInfo?.phone || '',
        createdAt: new Date().toISOString(),
        createdAtMs: Date.now(),
      }))
      clearPendingRequest('erp2:pos:pending', requestId)
      setPosPendingAttempted(false)
      setCartItems([])
      setShowPaymentModal(false)
      showToast('ငွေရှင်းပြီးပါပြီ ✓', 'success')
      window.open('/pos/receipt', '_blank')
    } catch (error) {
      console.error('[POS] sale posted but receipt finalization failed:', error)
      showToast('အရောင်းစာရင်း တင်ပြီးပါပြီ။ Receipt ပြင်ဆင်မှု မပြီးသေးပါ။ ထပ်မံမငွေရှင်းဘဲ ပြန်ကြိုးစားပါ။', 'error')
    }
  }, [cartItems, selectedCustomerId, selectedCustomerName])

  const totalAmount = cartItems.reduce((acc, item) => acc + item.selling_price * item.quantity, 0)
  const cartCount = cartItems.reduce((acc, item) => acc + item.quantity, 0)

  if (!pageAccess.ready) {
    return <AppLayout><div role="status" className="p-6 text-sm text-ink-muted">POS လုပ်ပိုင်ခွင့် စစ်ဆေးနေပါသည်…</div></AppLayout>
  }
  if (!pageAccess.allowed) {
    return <AppLayout><div role="alert" className="p-6 text-sm text-danger">POS အသုံးပြုရန် သက်ဆိုင်ရာ Permission မရှိပါ။</div></AppLayout>
  }

  return (
    <AppLayout>
      <div className="flex flex-col lg:flex-row min-h-screen">

        {/* Desktop layout */}
        <div className="hidden lg:block w-2/3 p-4 overflow-y-auto">
          <ProductGrid onAddToCart={handleAddToCart} />
        </div>
        <div className="hidden lg:block w-1/3 p-4 border-l border-line">
          <Cart
            items={cartItems}
            onRemove={handleRemoveFromCart}
            onCheckout={handleCheckout}
            onUpdateQuantity={handleUpdateQuantity}
            onUpdatePrice={handleUpdatePrice}
          />
        </div>

        {/* Mobile layout */}
        <div className="lg:hidden flex flex-col w-full pos-mobile-shell">
          {/* Mobile header with cart icon */}
          <div className="pos-mobile-bar flex items-center justify-between px-4 py-3 sticky top-0 z-30 border-b"
            style={{backgroundColor:'var(--color-card)', borderColor:'var(--color-border)', zIndex: 20}}>
            <h1 className="font-bold text-lg text-[var(--color-text)]"><ShoppingCart className="inline w-5 h-5 mr-1.5 align-[-2px]" />POS</h1>
            <button onClick={() => setShowMobileCart(true)}
              className="material-control relative p-2 rounded-xl bg-surface-2 min-h-11 min-w-11 hover:bg-surface-3 active:scale-95"
             >
              <ShoppingCart className="w-8 h-8 text-ink-muted" />
              {cartCount > 0 && (
                <span className="absolute -top-1 -right-1 w-5 h-5 bg-red-500 text-white text-xs font-bold rounded-full flex items-center justify-center">
                  {cartCount > 9 ? '9+' : cartCount}
                </span>
              )}
            </button>
          </div>

          {/* Total bar */}
          {cartCount > 0 && (
            <div className="px-4 py-2 flex items-center justify-between bg-surface-3 border-b border-line"
             >
              <span className="text-sm font-medium text-ink-muted">{cartCount} items</span>
              <span className="font-bold text-[color:var(--text-strong)]">K {totalAmount.toLocaleString()}</span>
            </div>
          )}

          {/* Product grid */}
          <div className="flex-1 p-3 overflow-y-auto">
            <ProductGrid onAddToCart={handleAddToCart} />
          </div>

          {/* Bottom checkout button */}
          {cartCount > 0 && (
            <div className="p-4 border-t sticky bottom-0 bg-surface-1 border-line z-20"
             >
              <button onClick={() => setShowMobileCart(true)}
                className="material-control w-full py-4 min-h-[52px] bg-[var(--color-primary)] text-white font-bold rounded-2xl text-base flex items-center justify-between px-5 shadow-lg">
                <span><ShoppingCart className="inline w-4 h-4 mr-1" />Cart ကြည့်မည်</span>
                <span className="bg-[#ffffff] text-[var(--color-primary)] px-3 py-1 rounded-xl text-sm font-bold">
                  K {totalAmount.toLocaleString()}
                </span>
              </button>
            </div>
          )}
        </div>

        {/* Mobile Cart Drawer */}
        {showMobileCart && (
        <ERPModal open={showMobileCart} onClose={() => setShowMobileCart(false)} ariaLabel="Cart">
          <div className="lg:hidden fixed inset-0 z-50 flex flex-col justify-end">
            <div className="absolute inset-0 bg-black/50" onClick={() => setShowMobileCart(false)}/>
            <div className="relative rounded-t-3xl shadow-2xl max-h-[85vh] flex flex-col bg-surface-1"
             >
              {/* Drawer handle */}
              <div className="flex justify-center pt-3 pb-1">
                <div className="w-10 h-1 rounded-full bg-surface-3"/>
              </div>
              <div className="flex items-center justify-between px-5 py-2 border-b border-line"
               >
                <h2 className="font-bold text-lg text-[var(--color-text)]"><ShoppingCart className="inline w-5 h-5 mr-1.5 align-[-2px]" />Cart</h2>
                <button onClick={() => setShowMobileCart(false)}
                  className="min-h-11 min-w-11 rounded-full flex items-center justify-center text-ink-muted hover:bg-surface-2 hover:text-ink bg-canvas active:scale-95" aria-label="Close"
                 >✕</button>
              </div>
              <div className="flex-1 overflow-y-auto">
                <Cart
                  items={cartItems}
                  onRemove={handleRemoveFromCart}
                  onCheckout={handleCheckout}
                  onUpdateQuantity={handleUpdateQuantity}
                  onUpdatePrice={handleUpdatePrice}
                  hideHeader
                />
              </div>
            </div>
          </div>
        </ERPModal>
        )}

        {showPaymentModal && (
          <PaymentModal
            totalAmount={totalAmount}
            customerId={selectedCustomerId}
            customerName={selectedCustomerName}
            lockPaymentDetails={posPendingAttempted}
            onConfirm={handleConfirmPayment}
            onClose={() => {
              if (posPendingAttempted) {
                showToast('ယခင်ငွေရှင်းမှု အခြေအနေ မသေချာသေးပါ။ တူညီသော ငွေရှင်းမှုကိုသာ ပြန်အတည်ပြုပါ။', 'error')
                return
              }
              setShowPaymentModal(false)
            }}
          />
        )}
      </div>
      {/* Inline notification */}
      {notification && (
        <div style={{
          position: 'fixed', top: '16px', left: '50%', transform: 'translateX(-50%)',
          zIndex: 9999, padding: '10px 20px', borderRadius: '12px',
          fontSize: '14px', fontWeight: 500,
          background: notification.type === 'success' ? '#16a34a' : notification.type === 'error' ? '#dc2626' : '#2563eb',
          color: '#fff', boxShadow: '0 4px 16px rgba(0,0,0,0.2)',
          display: 'flex', alignItems: 'center', gap: '8px',
          animation: 'slideDown 0.2s ease',
        }}>
          {notification.type === 'success' ? <CheckCircle2 className="w-5 h-5 text-success" /> : notification.type === 'error' ? <XCircle className="w-5 h-5 text-danger" /> : <Info className="w-5 h-5 text-info" />}
          {notification.msg}
        </div>
      )}
      <style>{`@keyframes slideDown{from{opacity:0;transform:translateX(-50%) translateY(-10px)}to{opacity:1;transform:translateX(-50%) translateY(0)}}`}</style>
    </AppLayout>
  )
}
