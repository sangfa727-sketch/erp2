'use client'
import React, { useEffect, useRef, useState } from 'react'
import { createClient } from '@/lib/supabase'
import { getDb } from '@/lib/db'
import { getCompanyId } from '@/lib/getCompanyId'
import { useI18n } from '@/lib/i18n'
import { User, ShoppingCart, Pencil } from 'lucide-react'

export type CartItem = {
  id: string; name: string; quantity: number
  selling_price: number; stock_qty: number; cost_price: number
}
interface Contact { id: string; contact_name: string; phone?: string }
interface CartProps {
  items: CartItem[]
  onRemove: (id: string) => void
  onUpdateQuantity: (id: string, quantity: number) => void
  onCheckout: (customerId?: string, customerName?: string) => void
  onUpdatePrice: (id: string, price: number) => void
  hideHeader?: boolean
}

const Cart: React.FC<CartProps> = ({ items, onRemove, onUpdateQuantity, onCheckout, onUpdatePrice, hideHeader = false }) => {
  const { t } = useI18n()
  const totalAmount = items.reduce((acc, item) => acc + item.selling_price * item.quantity, 0)
  const [customerId, setCustomerId] = useState('')
  const [customerName, setCustomerName] = useState('')
  const [showModal, setShowModal] = useState(false)
  const [customers, setCustomers] = useState<Contact[]>([])
  const [search, setSearch] = useState('')
  const [showNewForm, setShowNewForm] = useState(false)
  const [newName, setNewName] = useState('')
  const [newPhone, setNewPhone] = useState('')
  const [saving, setSaving] = useState(false)
  const createRequestKeyRef = useRef<string | null>(null)
  const [allowPriceEdit, setAllowPriceEdit] = useState(false)
  const [editingPrice, setEditingPrice] = useState<{[id: string]: string}>({})
  const supabase = createClient() // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS

  useEffect(() => {
    const fetchSettings = async () => {
      const cid = await getCompanyId()
      if (!cid) return
      const { data } = await supabase
        .from('companies')
        .select('allow_price_edit')
        .eq('id', cid)
        .maybeSingle()
      if (data?.allow_price_edit) setAllowPriceEdit(true)
    }
    fetchSettings()
  }, [])

  useEffect(() => {
    if (!showModal) return
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') setShowModal(false) }
    document.addEventListener('keydown', onKey)
    return () => document.removeEventListener('keydown', onKey)
  }, [showModal])

  const loadCustomers = async () => {
    try {
      const companyId = await getCompanyId()
      if (!companyId) {
        setCustomers([])
        alert(t.cart_err_no_company)
        return
      }
      const { data, error } = await supabase.from('contacts')
        .select('id,contact_name,phone').eq('company_id', companyId)
        .in('contact_type', ['Customer','Both']).eq('is_deleted', false).order('contact_name')
      if (error) throw error
      setCustomers(data || [])
    } catch (error) {
      console.error('[POS Cart] customer load failed:', error)
      setCustomers([])
      alert('Customer စာရင်း ရယူ၍မရပါ။')
    }
  }

  const openModal = () => {
    createRequestKeyRef.current = null
    setSearch(''); setShowNewForm(false); setNewName(''); setNewPhone('')
    loadCustomers(); setShowModal(true)
  }
  const selectCustomer = async (c: any) => {
    try {
      const companyId = await getCompanyId()
      if (!companyId) throw new Error('Missing company context')
      const { data, error } = await supabase.from('contacts')
        .select('is_blacklisted,credit_limit,current_balance')
        .eq('id', c.id).eq('company_id', companyId).single()
      if (error) throw error
      setCustomerId(c.id)
      setCustomerName(c.contact_name)
      setShowModal(false)
      if (data?.is_blacklisted) {
        alert(c.contact_name + ' သည် Blacklist ဖြစ်နေသည်။\nကြွေးဖြင့် ရောင်းချမည် မဟုတ်ပါ။')
      } else if (data && data.credit_limit > 0 && data.current_balance >= data.credit_limit) {
        alert('Credit Limit ကျော်နေသည်\n' + c.contact_name + ' ၏ ကြွေးကျန်: K ' + Number(data.current_balance).toLocaleString() + '\nLimit: K ' + Number(data.credit_limit).toLocaleString())
      }
    } catch (error) {
      console.error('[POS Cart] customer validation failed:', error)
      alert('Customer အချက်အလက်ကို အတည်မပြုနိုင်ပါ။')
    }
  }
  const clearCustomer = () => { setCustomerId(''); setCustomerName('') }
  const filtered = customers.filter(c =>
    c.contact_name.toLowerCase().includes(search.toLowerCase()) || (c.phone || '').includes(search))

  const handleAddNew = async () => {
    if (!newName.trim() || saving) return
    setSaving(true)
    try {
      const companyId = await getCompanyId()
      if (!companyId) throw new Error('Missing company context')
      const requestKey = createRequestKeyRef.current || crypto.randomUUID()
      createRequestKeyRef.current = requestKey
      const { data, error } = await supabase.rpc('rpc_create_contact_v1', {
        p_idempotency_key: requestKey,
        p_contact_name: newName.trim(),
        p_contact_type: 'Customer',
        p_phone: newPhone.trim() || null,
        p_address: null,
        p_credit_limit: 0,
        p_credit_days: 0,
        p_internal_remarks: null,
      })
      if (error) throw error
      const newC = data?.contact
      if (!data?.success || !newC?.id) throw new Error('Contact creation did not return a saved record')
      createRequestKeyRef.current = null
      if (newC) {
        setCustomers(prev => [...prev, newC])
        await selectCustomer(newC)
      }
    } catch (error) {
      console.error('[POS Cart] customer create failed:', error)
      alert('Customer အသစ် ထည့်၍မရပါ။ ပြန်ကြိုးစားပါ။')
    } finally {
      setSaving(false)
    }
  }

  return (
    <div className="erp-pos-cart flex flex-col h-full bg-surface-1 text-[color:var(--text-strong)]">

      {!hideHeader && (
        <div className="px-4 pt-3 pb-2 flex items-center justify-between border-b border-line"
         >
          <h2 className="font-bold text-base">{t.cart_title}</h2>
          {items.length > 0 && (
            <span className="text-xs px-2 py-0.5 rounded-full font-medium bg-[var(--color-primary)] text-white"
             >
              {items.length}
            </span>
          )}
        </div>
      )}

      {/* Customer bar */}
      <div className="px-3 py-2">
        <div className="flex items-center gap-2 px-3 py-2 rounded-xl text-sm bg-canvas border border-line"
         >
          {customerId ? (
            <>
              <User className="w-4 h-4 text-success" />
              <span className="flex-1 font-medium text-xs truncate text-ink">{customerName}</span>
              <button onClick={() => openModal()} className="text-xs px-2 py-0.5 rounded text-[var(--color-primary)]"
               >{t.edit}</button>
              <button onClick={clearCustomer} aria-label="Clear customer" className="min-h-11 px-2 text-xs text-danger">✕</button>
            </>
          ) : (
            <>
              <User className="w-4 h-4 text-ink-muted" />
              <span className="flex-1 text-xs text-ink-secondary">{t.cart_no_customer}</span>
              <button onClick={openModal}
                className="text-xs px-3 py-1 rounded-lg font-medium text-white bg-[var(--color-primary)] min-h-11"
               >
                {t.cart_select_add}
              </button>
            </>
          )}
        </div>
      </div>

      {/* Items */}
      <div className="flex-1 overflow-y-auto px-3 space-y-2 py-1">
        {items.length === 0 ? (
          <div className="flex flex-col items-center justify-center h-32 gap-2">
            <ShoppingCart className="w-10 h-10 text-ink-muted opacity-30" />
            <p className="text-sm text-ink-secondary">{t.cart_empty}</p>
          </div>
        ) : items.map(item => (
          <div key={item.id} className="rounded-xl p-3 bg-canvas border border-line"
           >
            {/* Product name + remove */}
            <div className="flex items-start justify-between mb-2">
              <p className="font-semibold text-sm flex-1 pr-2 leading-tight text-ink"
               >{item.name}</p>
              <button onClick={() => onRemove(item.id)} aria-label="Remove"
                className="material-control min-h-11 min-w-11 rounded-lg flex items-center justify-center text-xs flex-shrink-0 bg-danger-bg text-danger active:scale-95"
               >✕</button>
            </div>

            {/* Price + qty row */}
            <div className="flex items-center justify-between">
              {/* Price (editable or static) */}
              <div className="flex items-center gap-1">
                {allowPriceEdit ? (
                  <div className="flex items-center gap-1 px-2 py-1 rounded-lg bg-surface-1 border border-[var(--color-primary)]"
                   >
                    <span className="text-xs font-medium text-ink-secondary">K</span>
                    <input
                      type="number"
                      value={editingPrice[item.id] ?? item.selling_price}
                      onChange={e => setEditingPrice(prev => ({ ...prev, [item.id]: e.target.value }))}
                      onBlur={e => {
                        const val = parseFloat(e.target.value)
                        if (!isNaN(val) && val >= 0) onUpdatePrice(item.id, val)
                        setEditingPrice(prev => { const n = {...prev}; delete n[item.id]; return n })
                      }}
                      className="w-20 text-xs font-bold bg-transparent outline-none text-[var(--color-primary)]"

                    />
                    <Pencil className="w-3.5 h-3.5 text-[var(--color-primary)]" />
                  </div>
                ) : (
                  <span className="text-xs font-medium text-ink-secondary">
                    K {item.selling_price.toLocaleString()}
                  </span>
                )}
              </div>

              {/* Qty controls */}
              <div className="flex items-center gap-1">
                <button onClick={() => onUpdateQuantity(item.id, item.quantity - 1)} aria-label="လျှော့မည်"
                  className="material-control w-11 h-11 rounded-xl font-bold text-lg flex items-center justify-center bg-surface-1 border border-line text-ink active:scale-95"
                 >−</button>
                <span className="w-9 text-center text-base font-bold text-ink"
                 >{item.quantity}</span>
                <button onClick={() => onUpdateQuantity(item.id, item.quantity + 1)} aria-label="တိုးမည်"
                  className="material-control w-11 h-11 rounded-xl font-bold text-lg flex items-center justify-center bg-[var(--color-primary)] text-white active:scale-95"
                 >+</button>
              </div>

              {/* Subtotal */}
              <span className="text-sm font-bold min-w-[60px] text-right text-ink"
               >
                K {(item.selling_price * item.quantity).toLocaleString()}
              </span>
            </div>
          </div>
        ))}
      </div>

      {/* Checkout footer */}
      {items.length > 0 && (
        <div className="px-3 py-3 border-t border-line">
          <div className="flex justify-between items-center mb-3">
            <span className="font-bold text-sm text-ink">{t.cart_total}</span>
            <span className="text-2xl font-bold text-[var(--color-primary)]">
              K {totalAmount.toLocaleString()}
            </span>
          </div>
          <button
            onClick={() => onCheckout(customerId || undefined, customerName || undefined)}
            className="material-control w-full min-h-[52px] py-3 rounded-xl font-bold text-base text-white shadow-md transition-all active:scale-95 bg-[var(--color-primary)]"
           >
            {t.cart_checkout}
          </button>
        </div>
      )}

      {/* Customer Modal */}
      {showModal && (
        <div className="fixed inset-0 bg-black bg-opacity-50 flex items-center justify-center z-50 p-4" role="dialog" aria-modal="true" aria-label={t.cart_customer_select}>
          <div className="rounded-2xl w-full max-w-sm shadow-2xl p-5 bg-surface-1 text-ink"
           >
            <div className="flex justify-between items-center mb-4">
              <h3 className="font-bold text-base">{t.cart_customer_select}</h3>
              <button onClick={() => setShowModal(false)} aria-label="Close"
                className="min-h-11 min-w-11 rounded-full flex items-center justify-center text-sm bg-canvas text-ink-secondary hover:bg-surface-2 active:scale-95"
               >✕</button>
            </div>
            {!showNewForm ? (
              <>
                <input type="text" value={search} onChange={e => setSearch(e.target.value)}
                  placeholder={t.cart_search_placeholder}
                  className="pos-search w-full px-3 text-sm mb-3 outline-none bg-canvas border border-line text-ink"

                  autoFocus />
                <div className="max-h-52 overflow-y-auto mb-3 space-y-1">
                  {filtered.length === 0 ? (
                    <p className="text-center text-sm py-4 text-ink-secondary">{t.cart_not_found}</p>
                  ) : filtered.map(c => (
                    <button key={c.id} onClick={() => selectCustomer(c)}
                      className="material-control w-full min-h-[48px] text-left px-3 py-2.5 rounded-xl text-sm flex justify-between transition-all text-ink"

                      onMouseEnter={e => (e.currentTarget.style.backgroundColor = 'var(--color-bg, #f9fafb)')}
                      onMouseLeave={e => (e.currentTarget.style.backgroundColor = 'transparent')}>
                      <span className="font-medium">{c.contact_name}</span>
                      {c.phone && <span className="text-xs text-ink-secondary">{c.phone}</span>}
                    </button>
                  ))}
                </div>
                <button onClick={() => setShowNewForm(true)}
                  className="material-control w-full min-h-[48px] py-2.5 rounded-xl text-sm font-medium border-2 border-dashed transition-all border-[var(--color-primary)] text-[var(--color-primary)]"
                 >
                  {t.cart_add_new_customer}
                </button>
              </>
            ) : (
              <>
                <p className="text-sm font-medium mb-3 text-ink">{t.cart_new_customer}</p>
                <input value={newName} onChange={e => setNewName(e.target.value)}
                  placeholder={t.cart_name_placeholder}
                  className="pos-search w-full px-3 text-sm mb-2 outline-none bg-canvas border border-line text-ink"

                  autoFocus />
                <input value={newPhone} onChange={e => setNewPhone(e.target.value)}
                  placeholder={t.cart_phone_placeholder}
                  className="pos-search w-full px-3 text-sm mb-3 outline-none bg-canvas border border-line text-ink"
                  />
                <div className="flex gap-2">
                  <button onClick={() => setShowNewForm(false)}
                    className="material-control flex-1 min-h-[48px] py-2.5 rounded-xl text-sm border border-line text-ink"
                   >
                    {t.cart_back}
                  </button>
                  <button onClick={handleAddNew} disabled={saving || !newName.trim()}
                    className="material-control flex-1 min-h-[48px] py-2.5 rounded-xl text-sm font-medium text-white disabled:opacity-50 bg-[var(--color-primary)]"
                   >
                    {saving ? '...' : t.cart_add_btn}
                  </button>
                </div>
              </>
            )}
          </div>
        </div>
      )}
    </div>
  )
}
export default Cart
