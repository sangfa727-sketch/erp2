'use client'
import { useState, useEffect } from 'react'
import { toEnglishNumber } from '@/lib/utils'
import { useI18n } from '@/lib/i18n'
import { User } from 'lucide-react'
import { createClient } from '@/lib/supabase'
import { getDb } from '@/lib/db'
import { getCompanyId } from '@/lib/getCompanyId'
import { MoneyFlowMethodPicker, MoneyFlowImpact } from '@/components/finance/MoneyFlowUX'

interface BankAccount { id: string; account_name: string; current_balance: number; account_type?: { icon: string } }
interface Contact { id: string; contact_name: string; phone?: string }

interface PaymentModalProps {
  totalAmount: number
  customerId?: string
  customerName?: string
  onClose: () => void
  lockPaymentDetails?: boolean
  onConfirm: (data: {
    totalAmount: number
    amountReceived: number
    customerId?: string
    customerName?: string
    paymentType: string
    payments: { method: string; amount: number; bankAccountId?: string }[]
    bankAccountId?: string
  }) => Promise<void>
}

type PayMode = 'cash' | 'credit' | 'split'

export default function PaymentModal({ totalAmount, customerId: initCustomerId, customerName: initCustomerName, onClose, onConfirm, lockPaymentDetails = false }: PaymentModalProps) {
  const { t } = useI18n()
  const supabase = createClient() // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS // TODO: use getDb for RLS
  const [mode, setMode] = useState<PayMode>('cash')
  const [cashAmount, setCashAmount] = useState<string>(totalAmount.toString())
  const [splitCash, setSplitCash] = useState<string>('')
  const [loading, setLoading] = useState(false)
  const [msg, setMsg] = useState('')

  // Bank account
  const [useBankTransfer, setUseBankTransfer] = useState(false)
  const [bankAccounts, setBankAccounts] = useState<BankAccount[]>([])
  const [selectedBankId, setSelectedBankId] = useState('')
  const [splitBankId, setSplitBankId] = useState('')
  const [showSplitBank, setShowSplitBank] = useState(false)

  // Customer selection (for credit)
  const [customerId, setCustomerId] = useState(initCustomerId || '')
  const [customerName, setCustomerName] = useState(initCustomerName || '')
  const [customers, setCustomers] = useState<Contact[]>([])
  const [custSearch, setCustSearch] = useState('')
  const [showCustPicker, setShowCustPicker] = useState(false)

  useEffect(() => {
    // Load only data belonging to the authenticated company.
    const loadCompanyData = async () => {
      const cid = await getCompanyId()
      if (!cid) return

      const { data: banks } = await supabase
        .from('bank_accounts')
        .select('id,account_name,current_balance,account_type:account_type_id(icon)')
        .eq('company_id', cid)
        .eq('is_active', true)
        .eq('is_deleted', false)
      setBankAccounts((banks as any) || [])

      const { data: customerRows } = await supabase
        .from('contacts')
        .select('id,contact_name,phone')
        .eq('company_id', cid)
        .in('contact_type', ['Customer', 'Both'])
        .eq('is_deleted', false)
        .order('contact_name')
      setCustomers(customerRows || [])
    }
    void loadCompanyData()
  }, [])

  const cashNum = Number(cashAmount || 0)
  const splitCashNum = Number(splitCash || 0)
  const splitCredit = Math.max(0, totalAmount - splitCashNum)
  const change = cashNum - totalAmount

  const filteredCusts = customers.filter(c =>
    c.contact_name.toLowerCase().includes(custSearch.toLowerCase()) ||
    (c.phone || '').includes(custSearch))

  const handleConfirm = async () => {
    if (loading) return
    setMsg('')
    if (mode === 'credit' && !customerId) { setMsg(t.payment_err_no_customer_credit); return }
    if (mode === 'split' && !customerId) { setMsg(t.payment_err_no_customer_split); return }
    if (mode === 'cash' && !useBankTransfer && (!Number.isFinite(cashNum) || cashNum < totalAmount)) { setMsg(t.payment_err_insufficient); return }
    if (useBankTransfer && !selectedBankId) { setMsg('Bank account ရွေးပါ'); return }
    if (mode === 'split' && (!Number.isFinite(splitCashNum) || splitCashNum <= 0)) { setMsg(t.payment_err_no_cash); return }
    if (mode === 'split' && splitCashNum >= totalAmount) { setMsg(t.payment_err_cash_too_high); return }

    setLoading(true)
    try {
      // UI preflight is advisory; the posting RPC repeats this check under a
      // customer row lock so stale browser data cannot bypass credit controls.
      const creditAmount = mode === 'credit' ? totalAmount : mode === 'split' ? splitCredit : 0
      if (creditAmount > 0) {
        const cid = await getCompanyId()
        if (!cid) {
          setMsg('Company အချက်အလက် မရရှိပါ။ ပြန်လည် Login ဝင်ပါ။')
          return
        }
        const { data, error } = await supabase
          .from('contacts')
          .select('contact_type,is_blacklisted,credit_limit,current_balance')
          .eq('id', customerId)
          .eq('company_id', cid)
          .eq('is_deleted', false)
          .maybeSingle()
        if (error || !data) {
          console.error('[POS Payment] customer credit preflight failed:', error)
          setMsg('Customer ၏ Credit အချက်အလက်ကို အတည်မပြုနိုင်ပါ။')
          return
        }
        // Both contacts share current_balance across AR and AP. Do not run a
        // client-side limit calculation against that mixed scalar; the server
        // fails closed for unpaid Both-contact sales until AR-only opening
        // balances and subledger reconciliation are supported.
        if (String(data.contact_type || '').toLowerCase() !== 'both') {
          const creditLimit = Number(data.credit_limit ?? 0)
          const currentBalance = Number(data.current_balance ?? 0)
          if (data.is_blacklisted) {
            setMsg('Blacklist Customer ကို ကြွေးဖြင့် ရောင်းချ၍မရပါ။')
            return
          }
          if (!Number.isFinite(creditLimit) || creditLimit < 0 || !Number.isFinite(currentBalance)) {
            setMsg('Customer ၏ Credit Limit အချက်အလက် မမှန်ကန်ပါ။')
            return
          }
          if (creditLimit > 0 && currentBalance + creditAmount > creditLimit) {
            setMsg('Customer ၏ Credit Limit ကို ကျော်လွန်နေပါသည်။')
            return
          }
        }
      }

      let payments: { method: string; amount: number; bankAccountId?: string }[] = []
      let amountReceived = 0
      let paymentType = mode as string

      if (mode === 'cash') {
        if (useBankTransfer) {
          payments = [{ method: 'bank', amount: totalAmount, bankAccountId: selectedBankId }]
          amountReceived = totalAmount
          paymentType = 'bank'
        } else {
          payments = [{ method: 'cash', amount: totalAmount }]
          amountReceived = totalAmount
        }
      } else if (mode === 'credit') {
        payments = [{ method: 'credit', amount: totalAmount }]
        amountReceived = 0
      } else {
        payments = [
          { method: splitBankId ? 'bank' : 'cash', amount: splitCashNum, bankAccountId: splitBankId || undefined },
          { method: 'credit', amount: splitCredit },
        ]
        amountReceived = splitCashNum
      }

      await onConfirm({ totalAmount, amountReceived, customerId, customerName, paymentType, payments, bankAccountId: selectedBankId })
    } catch (error) {
      console.error('[POS Payment] checkout callback failed:', error)
      setMsg('ငွေရှင်းမှု အခြေအနေကို အတည်မပြုနိုင်ပါ။ ထပ်မံမနှိပ်မီ အရောင်းမှတ်တမ်းကို စစ်ဆေးပါ။')
    } finally {
      setLoading(false)
    }
  }

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape' && !loading) onClose() }
    document.addEventListener('keydown', onKey)
    return () => document.removeEventListener('keydown', onKey)
  }, [loading, onClose])

  const s = (light: string, dark: string) => light // use CSS vars instead

  return (
    <div className="fixed inset-0 bg-black/60 flex items-end sm:items-center justify-center z-50 p-0 sm:p-4">
      <div className="payment-task rounded-t-3xl sm:rounded-2xl p-4 sm:p-5 w-full max-w-sm shadow-2xl max-h-[92vh] overflow-y-auto bg-surface-1 text-ink"
       >

        {/* Title */}
        <div className="flex items-center justify-between mb-4">
          <h2 className="text-lg font-bold">{t.payment_title}</h2>
          <button onClick={() => !loading && onClose()} disabled={loading || lockPaymentDetails} aria-label="Close" className="material-control min-h-11 min-w-11 rounded-xl flex items-center justify-center text-sm disabled:opacity-50 bg-canvas text-ink-secondary"
           >✕</button>
        </div>

        {/* Total */}
        <div className="pos-task-bar rounded-2xl p-4 mb-4 text-center bg-canvas border border-line"
         >
          <p className="text-xs mb-1 text-ink-secondary">{t.payment_total}</p>
          <p className="text-3xl font-bold text-[var(--color-primary)]">
            K {totalAmount.toLocaleString()}
          </p>
          {customerName && <p className="text-xs mt-1 font-medium text-success">{customerName}</p>}
        </div>

        <fieldset disabled={loading || lockPaymentDetails} className="contents">
        {/* Mode tabs */}
        <div className="grid grid-cols-3 gap-1 mb-4 p-1 rounded-xl bg-canvas"
         >
          {([['cash',t.payment_cash],['credit',t.payment_credit],['split',t.payment_split]] as Array<[PayMode, string]>).map(([m,label]) => (
            <button key={m} onClick={() => { setMode(m); setMsg(''); setUseBankTransfer(false) }} aria-pressed={mode === m}
              className={`material-control min-h-[52px] py-2 rounded-lg text-xs font-medium transition-all flex flex-col items-center gap-0.5 ${mode === m ? 'bg-surface-1 text-primary shadow-[0_1px_3px_rgba(0,0,0,0.1)]' : 'bg-transparent text-ink-secondary'}`}>
              <span>{label}</span>
            </button>
          ))}
        </div>

        {/* Cash mode */}
        {mode === 'cash' && (
          <div className="mb-4 space-y-3">
            <MoneyFlowMethodPicker
              value={useBankTransfer ? 'bank' : 'cash'}
              onChange={(value) => {
                const bank = value === 'bank'
                setUseBankTransfer(bank)
                setMsg('')
                if (!bank) setSelectedBankId('')
              }}
              title={t.money_payment_method}
              options={[
                { value: 'cash', icon: '', label: t.payment_cash },
                { value: 'bank', icon: '', label: t.exp_paid_bank },
              ]}
            />

            {/* Bank account selector */}
            {useBankTransfer && (
              <div className="space-y-2">
                {bankAccounts.length === 0 ? (
                  <p className="text-xs text-center p-3 rounded-xl bg-canvas text-ink-secondary"
                   >
                    {t.payment_no_bank_accounts}
                  </p>
                ) : bankAccounts.map(b => (
                  <button key={b.id} onClick={() => setSelectedBankId(b.id)}
                    className={`w-full flex items-center gap-3 p-3 rounded-xl transition-all border-2 ${selectedBankId === b.id ? 'bg-success-bg border-success-border' : 'bg-canvas border-line'}`}>
                    <div className="flex-1 text-left">
                      <p className="font-medium text-sm text-ink">{b.account_name}</p>
                      <p className="text-xs text-ink-secondary">K {Number(b.current_balance).toLocaleString()}</p>
                    </div>
                    {selectedBankId === b.id && <span className="text-success">✓</span>}
                  </button>
                ))}
              </div>
            )}

            {/* Cash input (only if not bank transfer) */}
            <MoneyFlowImpact
              direction="in"
              amount={totalAmount}
              routeLabel={useBankTransfer ? t.exp_paid_bank : t.payment_cash}
              accountLabel={useBankTransfer ? (bankAccounts.find(b => b.id === selectedBankId)?.account_name || t.exp_bank_select)  : t.payment_cash}
              helper={useBankTransfer
                ? t.money_bank_in_helper
                : t.money_cash_in_helper}
            />

            {!useBankTransfer && (
              <>
                <div>
                  <label className="block text-xs font-medium mb-2 text-ink-secondary">
                    {t.payment_received}
                  </label>
                  <input type="text" inputMode="numeric" value={cashAmount}
                    onChange={e => { const v = toEnglishNumber(e.target.value); if(/^[0-9]*$/.test(v)) setCashAmount(v) }}
                    className="w-full rounded-xl p-3 text-2xl font-bold text-right outline-none bg-canvas border-2 border-[var(--color-primary)] text-ink"
                    autoFocus />
                </div>
                {cashNum >= totalAmount && (
                  <div className="flex justify-between p-2.5 rounded-xl text-sm bg-success-bg border border-success-border"
                   >
                    <span className="text-ink-secondary">{t.payment_change}</span>
                    <span className="font-bold text-success">K {change.toLocaleString()}</span>
                  </div>
                )}
              </>
            )}
          </div>
        )}

        {/* Credit mode */}
        {mode === 'credit' && (
          <div className="mb-4 space-y-3">
            {/* Customer picker */}
            {!customerId ? (
              <div>
                <p className="text-xs font-medium mb-2 text-ink-secondary">Customer ရွေးပါ *</p>
                {!showCustPicker ? (
                  <button onClick={() => setShowCustPicker(true)}
                    className="material-control w-full min-h-[52px] p-3 rounded-xl text-sm font-medium flex items-center gap-2 border-2 border-dashed border-[var(--color-primary)] text-[var(--color-primary)]"
                   >
                    <User className="w-4 h-4 shrink-0" /><span>Customer ရွေးရန် နှိပ်ပါ</span>
                  </button>
                ) : (
                  <div className="rounded-xl overflow-hidden border border-line"
                   >
                    <input type="text" value={custSearch} onChange={e => setCustSearch(e.target.value)}
                      placeholder="နာမည် / ဖုန်း ရှာပါ..." autoFocus
                      className="w-full p-2.5 text-sm outline-none bg-canvas text-ink border-b border-line"
                      />
                    <div className="max-h-40 overflow-y-auto">
                      {filteredCusts.map(c => (
                        <button key={c.id} onClick={() => { setCustomerId(c.id); setCustomerName(c.contact_name); setShowCustPicker(false) }}
                          className="material-control w-full min-h-[48px] flex justify-between px-3 py-2 text-sm transition-all text-ink hover:bg-surface-2">
                          <span className="font-medium">{c.contact_name}</span>
                          {c.phone && <span className="text-ink-secondary">{c.phone}</span>}
                        </button>
                      ))}
                    </div>
                  </div>
                )}
              </div>
            ) : (
              <div className="flex items-center gap-2 p-3 rounded-xl bg-success-bg border border-success-border"
               >
                <User className="w-4 h-4 shrink-0" />
                <span className="flex-1 font-medium text-sm text-success">{customerName}</span>
                <button onClick={() => { setCustomerId(''); setCustomerName(''); setShowCustPicker(false) }}
                  className="text-xs text-danger">✕</button>
              </div>
            )}

            <div className="rounded-xl p-3 bg-warning-bg border border-warning-border"
             >
              <p className="text-sm font-semibold text-warning">{t.payment_credit_info}</p>
              <p className="text-sm mt-1 text-ink-secondary">K {totalAmount.toLocaleString()} — ကြွေးစာရင်းသွင်းမည်</p>
            </div>
          </div>
        )}

        {/* Split mode */}
        {mode === 'split' && (
          <div className="mb-4 space-y-3">
            {/* Customer for split */}
            {!customerId ? (
              <div>
                <p className="text-xs font-medium mb-2 text-ink-secondary">Customer ရွေးပါ *</p>
                {!showCustPicker ? (
                  <button onClick={() => setShowCustPicker(true)}
                    className="w-full p-3 rounded-xl text-sm font-medium flex items-center gap-2 border-2 border-dashed border-[var(--color-primary)] text-[var(--color-primary)]"
                   >
                    <User className="w-4 h-4 shrink-0" /><span>Customer ရွေးရန် နှိပ်ပါ</span>
                  </button>
                ) : (
                  <div className="rounded-xl overflow-hidden border border-line"
                   >
                    <input type="text" value={custSearch} onChange={e => setCustSearch(e.target.value)}
                      placeholder="နာမည် / ဖုန်း ရှာပါ..." autoFocus
                      className="w-full p-2.5 text-sm outline-none bg-canvas text-ink border-b border-line"
                      />
                    <div className="max-h-40 overflow-y-auto">
                      {filteredCusts.map(c => (
                        <button key={c.id} onClick={() => { setCustomerId(c.id); setCustomerName(c.contact_name); setShowCustPicker(false) }}
                          className="material-control w-full min-h-[48px] flex justify-between px-3 py-2 text-sm text-ink hover:bg-surface-2">
                          <span className="font-medium">{c.contact_name}</span>
                          {c.phone && <span className="text-ink-secondary">{c.phone}</span>}
                        </button>
                      ))}
                    </div>
                  </div>
                )}
              </div>
            ) : (
              <div className="flex items-center gap-2 p-3 rounded-xl bg-success-bg border border-success-border"
               >
                <User className="w-4 h-4 shrink-0" />
                <span className="flex-1 font-medium text-sm text-success">{customerName}</span>
                <button onClick={() => { setCustomerId(''); setCustomerName(''); setShowCustPicker(false) }}
                  className="text-xs text-danger">✕</button>
              </div>
            )}

            <div>
              <label className="block text-xs font-medium mb-2 text-ink-secondary">
                {t.payment_split_cash}
              </label>
              <input type="text" inputMode="numeric" value={splitCash}
                onChange={e => { const v = toEnglishNumber(e.target.value); if(/^[0-9]*$/.test(v)) setSplitCash(v) }}
                className="w-full rounded-xl p-3 text-2xl font-bold text-right outline-none bg-canvas border-2 border-[var(--color-primary)] text-ink"
                placeholder="0" />
            </div>
            {splitCashNum > 0 && splitCashNum < totalAmount && (
              <div className="rounded-xl p-3 space-y-1.5 bg-warning-bg border border-warning-border"
               >
                <div className="flex justify-between text-sm">
                  <span className="text-ink-secondary">{t.payment_cash}</span>
                  <span className="font-bold text-ink">K {splitCashNum.toLocaleString()}</span>
                </div>
                <div className="flex justify-between text-sm">
                  <span className="text-ink-secondary">{t.payment_split_credit}</span>
                  <span className="font-bold text-warning">K {splitCredit.toLocaleString()}</span>
                </div>
              </div>
            )}

            {/* Bank account for split - optional */}
            <div className="rounded-xl overflow-hidden border border-line"
             >
              <button
                onClick={() => setShowSplitBank(p => !p)}
                className="w-full flex items-center justify-between p-3 text-sm bg-canvas text-ink"
               >
                <div className="flex items-center gap-2">
                  <span className="text-xs font-semibold">{t.exp_paid_bank}</span>
                  <span className="font-medium">{t.payment_split_bank_hint}</span>
                </div>
                <span className="text-ink-secondary">{showSplitBank ? '▲' : '▼'}</span>
              </button>
              {showSplitBank && bankAccounts.length > 0 && (
                <div className="p-2 space-y-1 border-t border-line bg-surface-1"
                 >
                  <button
                    onClick={() => setSplitBankId('')}
                    className={`material-control w-full min-h-[48px] flex items-center gap-2 p-2 rounded-lg text-sm border text-ink ${splitBankId === '' ? 'bg-success-bg border-success-border' : 'border-transparent'}`}>
                    <span>ငွေသားဖြင့်သာ ရောနှောပေးမည်</span>
                    {splitBankId === '' && <span className="ml-auto text-success">✓</span>}
                  </button>
                  {bankAccounts.map(b => (
                    <button key={b.id} onClick={() => setSplitBankId(b.id)}
                      className={`material-control w-full min-h-[48px] flex items-center gap-2 p-2 rounded-lg text-sm border text-ink ${splitBankId === b.id ? 'bg-success-bg border-success-border' : 'border-transparent'}`}>
                      <span className="font-medium">{b.account_name}</span>
                      <span className="text-xs ml-auto text-ink-secondary">
                        K {Number(b.current_balance).toLocaleString()}
                      </span>
                      {splitBankId === b.id && <span className="text-success">✓</span>}
                    </button>
                  ))}
                </div>
              )}
            </div>
          </div>
        )}

        {msg && (
          <p className="text-xs mb-3 px-3 py-2 rounded-lg bg-danger-bg text-danger border border-danger-border"
           >
            {msg}
          </p>
        )}

        </fieldset>
        <div className="flex gap-2">
          <button onClick={() => !loading && !lockPaymentDetails && onClose()} disabled={loading || lockPaymentDetails}
            className="material-control flex-1 min-h-[52px] py-3 rounded-xl text-sm font-medium border border-line text-ink"
           >
            {t.cancel}
          </button>
          <button onClick={handleConfirm} disabled={loading}
            className="material-control flex-1 min-h-[52px] py-3 rounded-xl text-sm font-bold text-white disabled:opacity-50 bg-green-600"
           >
            {loading ? t.payment_processing : t.payment_confirm}
          </button>
        </div>
      </div>
    </div>
  )
}
