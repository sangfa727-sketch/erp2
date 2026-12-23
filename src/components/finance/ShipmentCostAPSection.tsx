'use client'

import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase'
import { getCompanyId } from '@/lib/getCompanyId'
import { getPendingRequestKey, markPendingRequestAttempted, clearPendingRequest } from '@/lib/idempotency'
import { AlertTriangle, CheckCircle2, Clock3, Route, Truck, Wallet, X } from 'lucide-react'

interface ShipmentCostSettlement {
  settlement_id: string
  settlement_date: string
  amount: number
  payment_method: 'cash' | 'bank'
  ledger_entry_group_id: string
  journal_valid: boolean
}

interface ShipmentCostPayable {
  payable_id: string
  cost_line_id: string
  trip_id: string
  trip_reference: string
  stage_id: string | null
  stage_no: number | null
  origin: string | null
  destination: string | null
  carrier_name: string | null
  cost_code: string
  description: string
  payee_contact_id: string
  payee_name: string
  currency_code: string
  recognized_amount: number
  functional_amount: string
  functional_currency_code: string
  fx_rate: number
  fx_rate_id: string | null
  fx_conversion_snapshot_id: string
  paid_to_date: number
  outstanding_amount: number
  recognition_date: string
  recognition_ledger_group_id: string
  settlement_count: number
  settlements: ShipmentCostSettlement[]
  supplier_current_balance: number
  source_status: 'verified' | 'recognition_integrity_review' | 'payment_integrity_review'
  payment_enabled: boolean
}

interface BankAccount {
  id: string
  account_name: string
  current_balance: number
}

const money = (value: number, currency: string) =>
  `${Number(value || 0).toLocaleString(undefined, { maximumFractionDigits: 6 })} ${currency}`

const moneyExact = (value: string, currency: string) => {
  const [wholeRaw, fractionRaw = ''] = String(value || '0').split('.')
  const negative = wholeRaw.startsWith('-')
  const whole = wholeRaw.replace('-', '') || '0'
  const grouped = new Intl.NumberFormat().format(BigInt(whole))
  const decimal = new Intl.NumberFormat().formatToParts(1.1).find(part => part.type === 'decimal')?.value || '.'
  const fraction = fractionRaw.replace(/0+$/, '')
  return `${negative ? '-' : ''}${grouped}${fraction ? decimal + fraction : ''} ${currency}`
}

const getLocalDateInput = () => {
  const now = new Date()
  return new Date(now.getTime() - now.getTimezoneOffset() * 60000).toISOString().slice(0, 10)
}

export default function ShipmentCostAPSection() {
  const supabase = createClient()
  const [rows, setRows] = useState<ShipmentCostPayable[]>([])
  const [bankAccounts, setBankAccounts] = useState<BankAccount[]>([])
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState('')
  const [selected, setSelected] = useState<ShipmentCostPayable | null>(null)
  const [amount, setAmount] = useState('')
  const [paymentMethod, setPaymentMethod] = useState<'cash' | 'bank'>('bank')
  const [bankAccountId, setBankAccountId] = useState('')
  const [settlementDate, setSettlementDate] = useState(getLocalDateInput())
  const [saving, setSaving] = useState(false)
  const [requestLocked, setRequestLocked] = useState(false)
  const [actionError, setActionError] = useState('')
  const [actionMessage, setActionMessage] = useState('')

  const load = async () => {
    setLoading(true)
    setError('')
    try {
      const companyId = await getCompanyId()
      if (!companyId) {
        setRows([])
        setBankAccounts([])
        return
      }
      const result: ShipmentCostPayable[] = []
      const pageSize = 1000
      for (let offset = 0; ; ) {
        const { data, error: rpcError } = await supabase.rpc('rpc_ap_shipment_cost_payables_v1', {
          p_limit: pageSize,
          p_offset: offset,
        })
        if (rpcError) throw rpcError
        const batch = (((data as any)?.payables || []) as ShipmentCostPayable[])
        result.push(...batch)
        if (!(data as any)?.has_more || batch.length === 0) break
        offset += batch.length
        if (offset > 100000) throw new Error('Shipment Cost AP pagination safety limit reached')
      }
      const { data: banks, error: bankError } = await supabase
        .from('bank_accounts')
        .select('id,account_name,current_balance')
        .eq('company_id', companyId)
        .eq('is_active', true)
        .eq('is_deleted', false)
        .order('account_name', { ascending: true })
      if (bankError) throw bankError
      const verifiedCompanyId = await getCompanyId()
      if (verifiedCompanyId !== companyId) throw new Error('Active company changed during Shipment Cost AP refresh')
      setRows(result)
      setBankAccounts((banks || []) as BankAccount[])
    } catch (cause) {
      const diagnostic = cause as { code?: unknown }
      const code = typeof diagnostic?.code === 'string' ? diagnostic.code : 'UNKNOWN'
      setRows([])
      setBankAccounts([])
      setError(`Shipment Cost AP စာရင်း ရယူ၍မရပါ။ (Error Code: ${code})`)
    } finally {
      setLoading(false)
    }
  }

  useEffect(() => { void load() }, [])

  const openSettlement = (row: ShipmentCostPayable) => {
    setSelected(row)
    setAmount(String(Math.min(Number(row.outstanding_amount), Number(row.supplier_current_balance))))
    setPaymentMethod('bank')
    setBankAccountId('')
    setSettlementDate(getLocalDateInput())
    setActionError('')
    setActionMessage('')
    setRequestLocked(false)
  }

  const closeSettlement = () => {
    if (saving || requestLocked) return
    setSelected(null)
    setActionError('')
  }

  const selectedBank = bankAccounts.find(account => account.id === bankAccountId)
  const maxAmount = selected
    ? Math.min(
        Number(selected.outstanding_amount),
        Number(selected.supplier_current_balance),
        paymentMethod === 'bank' ? Number(selectedBank?.current_balance || 0) : Number.POSITIVE_INFINITY,
      )
    : 0

  const handleSettle = async () => {
    if (!selected || saving) return
    const numericAmount = Number(amount)
    if (!Number.isFinite(numericAmount) || numericAmount <= 0 || numericAmount > maxAmount) {
      setActionError('ပေးချေမည့်ပမာဏသည် ကျန်ရှိငွေ၊ Supplier လက်ကျန်နှင့် ရွေးထားသော Bank လက်ကျန်တို့အတွင်း ဖြစ်ရပါမည်။')
      return
    }
    if (!settlementDate) {
      setActionError('ပေးချေသည့်နေ့စွဲကို ရွေးချယ်ပါ။')
      return
    }
    if (paymentMethod === 'bank' && !bankAccountId) {
      setActionError('Bank Account ကို ရွေးချယ်ပါ။')
      return
    }

    setSaving(true)
    setActionError('')
    setActionMessage('')
    const payload = {
      p_payable_id: selected.payable_id,
      p_amount: numericAmount,
      p_payment_method: paymentMethod,
      p_bank_account_id: paymentMethod === 'bank' ? bankAccountId : null,
      p_settlement_date: settlementDate,
    }
    const storageKey = `erp2:shipment-cost-ap:settlement:${selected.payable_id}`
    try {
      const idempotencyKey = await getPendingRequestKey(storageKey, payload)
      markPendingRequestAttempted(storageKey, idempotencyKey)
      setRequestLocked(true)
      const { data, error: rpcError } = await supabase.rpc('rpc_settle_shipment_cost_payable_v1', {
        ...payload,
        p_idempotency_key: idempotencyKey,
      })
      if (rpcError) {
        // A definitive PostgREST error means the transaction was rejected; a retry may be edited.
        clearPendingRequest(storageKey, idempotencyKey)
        setRequestLocked(false)
        throw rpcError
      }
      const response = data as { success?: boolean; outstanding_amount?: number; settlement_status?: string }
      if (!response?.success) throw new Error('Settlement response was not confirmed')
      clearPendingRequest(storageKey, idempotencyKey)
      setActionMessage('ပေးချေမှုကို မှတ်တမ်းတင်ပြီးပါပြီ။')
      setSelected(null)
      setRequestLocked(false)
      await load()
    } catch (cause) {
      const diagnostic = cause as { code?: unknown; message?: unknown }
      const code = typeof diagnostic?.code === 'string' ? diagnostic.code : 'UNKNOWN'
      const message = typeof diagnostic?.message === 'string' ? diagnostic.message : ''
      setActionError(`ပေးချေမှု မအောင်မြင်ပါ။ စာရင်းကို ပြန်စစ်ပြီး ထပ်ကြိုးစားပါ။ (${code}) ${message}`)
    } finally {
      setSaving(false)
    }
  }

  const reviewCount = rows.filter(row => row.source_status !== 'verified').length
  const outstandingRows = rows.filter(row => row.outstanding_amount > 0.000001)

  return (
    <section className="erp-record-section" aria-label="Shipment Cost AP">
      <div className="erp-record-section-header">
        <div className="min-w-0">
          <h2 className="erp-record-section-title">ပို့ဆောင်ရေးကုန်ကျစရိတ် ပေးရန်ရှိစာရင်း</h2>
          <p className="erp-record-section-desc">Shipment Cost Payables · Purchase AP စာရင်းနှင့် သီးခြား</p>
        </div>
        <span className="erp-record-count">{rows.length}</span>
      </div>

      {error && <p role="alert" className="text-sm text-danger px-3 py-2">{error}</p>}
      {actionMessage && <p role="status" className="text-sm text-success px-3 py-2">{actionMessage}</p>}
      {loading ? (
        <div className="erp-record-empty"><Clock3 className="w-5 h-5" /> စာရင်းရယူနေသည်…</div>
      ) : rows.length === 0 ? (
        <div className="erp-record-empty"><Truck className="w-5 h-5" /> ပို့ဆောင်ရေး Credit Payable မရှိသေးပါ။</div>
      ) : (
        <>
          <div className="flex flex-wrap gap-3 px-3 py-2 text-sm">
            <span>Outstanding: <strong>{outstandingRows.length}</strong></span>
            <span className={reviewCount ? 'text-danger' : 'text-success'}>
              Review: <strong>{reviewCount}</strong>
            </span>
          </div>
          <div className="space-y-2 p-2">
            {rows.map(row => {
              const verified = row.source_status === 'verified'
              const paid = row.outstanding_amount <= 0.000001 && verified
              return (
                <article key={row.payable_id} className="rounded-xl border border-line p-3 space-y-3">
                  <div className="flex flex-wrap items-start justify-between gap-2">
                    <div className="min-w-0">
                      <div className="flex items-center gap-2 font-semibold text-ink">
                        <Route className="w-4 h-4 shrink-0" />
                        <span>{row.trip_reference || 'Trip'}{row.stage_no ? ` · Stage ${row.stage_no}` : ''}</span>
                      </div>
                      <p className="text-sm text-ink-muted mt-1">
                        {row.origin && row.destination ? `${row.origin} → ${row.destination}` : 'Trip-wide cost'}
                        {row.carrier_name ? ` · ${row.carrier_name}` : ''}
                      </p>
                      <p className="text-sm text-ink mt-1">{row.payee_name} · {row.cost_code}</p>
                      <p className="text-xs text-ink-muted">{row.description}</p>
                    </div>
                    <span className={verified ? 'erp-record-pill' : 'erp-record-pill text-danger'}>
                      {verified ? (paid ? 'Paid' : row.paid_to_date > 0 ? 'Partially paid' : 'Unpaid') : 'Integrity review'}
                    </span>
                  </div>

                  <div className="grid grid-cols-2 md:grid-cols-3 gap-3 text-sm">
                    <div><p className="text-xs text-ink-muted">Recognized</p><strong>{money(row.recognized_amount,row.currency_code)}</strong></div>
                    <div><p className="text-xs text-ink-muted">Paid to date</p><strong>{money(row.paid_to_date,row.currency_code)}</strong></div>
                    <div><p className="text-xs text-ink-muted">Outstanding</p><strong className={row.outstanding_amount > 0 ? 'text-danger' : 'text-success'}>{money(row.outstanding_amount,row.currency_code)}</strong></div>
                    <div><p className="text-xs text-ink-muted">Functional Carrying Value</p><strong>{moneyExact(row.functional_amount,row.functional_currency_code)}</strong></div>
                  </div>

                  {(row.currency_code !== 'MMK' || row.functional_currency_code !== 'MMK') && (
                    <p className="flex items-start gap-2 text-xs text-amber-700">
                      <AlertTriangle className="w-4 h-4 shrink-0" />
                      Non-MMK payable ကို မှတ်တမ်းတင်ထားပြီးဖြစ်သည်။ Supplier နှင့် Cash/Bank currency-aware subledger မပြီးမချင်း Settlement ကို ပိတ်ထားသည်။
                    </p>
                  )}
                  {!verified && (
                    <p className="flex items-start gap-2 text-xs text-danger">
                      <AlertTriangle className="w-4 h-4 shrink-0" />
                      Journal သို့မဟုတ် Source မကိုက်ညီမှုရှိနိုင်သဖြင့် ဤစာရင်းကို ပေးချေမှုအတွက် မသုံးပါနှင့်။
                    </p>
                  )}
                  {verified && (
                    <p className="flex items-center gap-2 text-xs text-ink-muted">
                      <CheckCircle2 className="w-4 h-4 text-success" />
                      Recognition Journal: {row.recognition_ledger_group_id}
                    </p>
                  )}
                  {row.settlements.length > 0 && (
                    <details className="text-xs">
                      <summary className="cursor-pointer text-ink-secondary">Settlement history ({row.settlements.length})</summary>
                      <div className="mt-2 space-y-2">
                        {row.settlements.map(settlement => (
                          <div key={settlement.settlement_id} className="flex flex-wrap justify-between gap-2 border-t border-line pt-2">
                            <span>{settlement.settlement_date} · {settlement.payment_method.toUpperCase()}</span>
                            <strong>{money(settlement.amount,row.currency_code)}</strong>
                            <span className={settlement.journal_valid ? 'text-success' : 'text-danger'}>
                              {settlement.journal_valid ? 'Journal verified' : 'Journal review'}
                            </span>
                          </div>
                        ))}
                      </div>
                    </details>
                  )}
                  {row.payment_enabled && row.outstanding_amount > 0.000001 && (
                    <div className="flex justify-end">
                      <button type="button" onClick={() => openSettlement(row)}
                        className="inline-flex min-h-11 items-center gap-2 rounded-lg bg-primary px-4 py-2 text-sm font-semibold text-white hover:brightness-110 disabled:opacity-50">
                        <Wallet className="w-4 h-4" /> ပေးချေမည်
                      </button>
                    </div>
                  )}
                </article>
              )
            })}
          </div>
        </>
      )}

      {selected && (
        <div className="fixed inset-0 z-[70] flex items-end justify-center bg-black/50 p-0 md:items-center md:p-4"
          role="presentation" onMouseDown={event => { if (event.target === event.currentTarget) closeSettlement() }}>
          <div role="dialog" aria-modal="true" aria-labelledby="shipment-cost-settlement-title"
            className="w-full max-w-lg space-y-4 rounded-t-2xl bg-surface-1 p-5 shadow-xl md:rounded-2xl">
            <div className="flex items-center justify-between gap-3">
              <div>
                <h3 id="shipment-cost-settlement-title" className="text-lg font-bold text-ink">Shipment Cost ပေးချေမှု</h3>
                <p className="text-xs text-ink-muted">{selected.trip_reference} · {selected.payee_name}</p>
              </div>
              <button type="button" onClick={closeSettlement} disabled={saving || requestLocked}
                className="min-h-11 min-w-11 rounded-lg text-ink-muted hover:bg-surface-2" aria-label="Close settlement dialog">
                <X className="mx-auto h-5 w-5" />
              </button>
            </div>

            <div className="grid grid-cols-2 gap-3 rounded-xl bg-surface-2 p-3 text-sm">
              <div><p className="text-xs text-ink-muted">Outstanding</p><strong>{money(selected.outstanding_amount,selected.currency_code)}</strong></div>
              <div><p className="text-xs text-ink-muted">Supplier Balance</p><strong>{money(selected.supplier_current_balance,selected.currency_code)}</strong></div>
            </div>

            <div>
              <label htmlFor="shipment-cost-settlement-amount" className="mb-1 block text-sm font-medium text-ink">ပေးချေမည့်ပမာဏ</label>
              <input id="shipment-cost-settlement-amount" type="number" min="0.000001" max={maxAmount}
                step="any" inputMode="decimal" value={amount} onChange={event => setAmount(event.target.value)} disabled={requestLocked}
                className="w-full rounded-lg border border-line bg-surface-1 p-3 text-base text-ink" />
              <p className="mt-1 text-xs text-ink-muted">အများဆုံး: {money(maxAmount,selected.currency_code)}</p>
            </div>

            <div>
              <label htmlFor="shipment-cost-payment-method" className="mb-1 block text-sm font-medium text-ink">ပေးချေမှုနည်းလမ်း</label>
              <select id="shipment-cost-payment-method" value={paymentMethod}
                onChange={event => { setPaymentMethod(event.target.value as 'cash' | 'bank'); setBankAccountId('') }} disabled={requestLocked}
                className="w-full rounded-lg border border-line bg-surface-1 p-3 text-sm text-ink">
                <option value="bank">Bank (MMK)</option>
              </select>
            </div>

            <p className="text-xs text-amber-700">Cash Drawer နှင့် custody shift စနစ် မပြီးသေးသောကြောင့် Cash settlement ကို ယာယီပိတ်ထားသည်။ လက်ရှိတွင် MMK Bank settlement သာ အသုံးပြုနိုင်သည်။</p>
            {paymentMethod === 'bank' && (
              <div>
                <label htmlFor="shipment-cost-bank-account" className="mb-1 block text-sm font-medium text-ink">Bank Account</label>
                <select id="shipment-cost-bank-account" value={bankAccountId} onChange={event => setBankAccountId(event.target.value)} disabled={requestLocked}
                  className="w-full rounded-lg border border-line bg-surface-1 p-3 text-sm text-ink">
                  <option value="">Bank Account ရွေးချယ်ပါ</option>
                  {bankAccounts.map(account => (
                    <option key={account.id} value={account.id}>
                      {account.account_name} · {money(Number(account.current_balance),selected.currency_code)}
                    </option>
                  ))}
                </select>
                {bankAccounts.length === 0 && <p className="mt-1 text-xs text-danger">အသုံးပြုနိုင်သော Bank Account မရှိပါ။</p>}
              </div>
            )}

            <div>
              <label htmlFor="shipment-cost-settlement-date" className="mb-1 block text-sm font-medium text-ink">ပေးချေသည့်နေ့စွဲ</label>
              <input id="shipment-cost-settlement-date" type="date" value={settlementDate}
                onChange={event => setSettlementDate(event.target.value)} disabled={requestLocked}
                className="w-full rounded-lg border border-line bg-surface-1 p-3 text-sm text-ink" />
            </div>

            {actionError && <p role="alert" className="rounded-lg bg-danger-bg p-3 text-sm text-danger">{actionError}</p>}
            <div className="flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
              <button type="button" onClick={closeSettlement} disabled={saving || requestLocked}
                className="min-h-11 rounded-lg border border-line px-4 py-2 text-sm text-ink disabled:opacity-50">မလုပ်တော့ပါ</button>
              <button type="button" onClick={() => void handleSettle()}
                disabled={saving || !selected.payment_enabled || maxAmount <= 0 || (paymentMethod === 'bank' && (!bankAccountId || !selectedBank))}
                className="min-h-11 rounded-lg bg-primary px-4 py-2 text-sm font-semibold text-white disabled:opacity-50">
                {saving ? 'သိမ်းဆည်းနေသည်…' : requestLocked ? 'တူညီသော ပေးချေမှုကို ပြန်စမ်းမည်' : 'ပေးချေမှု အတည်ပြုမည်'}
              </button>
            </div>
          </div>
        </div>
      )}
    </section>
  )
}
