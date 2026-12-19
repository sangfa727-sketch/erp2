'use client'

import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase'
import { getCompanyId } from '@/lib/getCompanyId'
import { AlertTriangle, CheckCircle2, Clock3, Route, Truck } from 'lucide-react'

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

const money = (value: number, currency: string) =>
  `${Number(value || 0).toLocaleString(undefined, { maximumFractionDigits: 6 })} ${currency}`

export default function ShipmentCostAPSection() {
  const supabase = createClient()
  const [rows, setRows] = useState<ShipmentCostPayable[]>([])
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState('')

  const load = async () => {
    setLoading(true)
    setError('')
    let requestedCompanyId: string | null = null
    try {
      const companyId = await getCompanyId()
      requestedCompanyId = companyId || null
      if (!companyId) {
        setRows([])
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
      const verifiedCompanyId = await getCompanyId()
      if (verifiedCompanyId !== companyId) throw new Error('Active company changed during Shipment Cost AP refresh')
      requestedCompanyId = companyId
      setRows(result)
    } catch (cause) {
      const diagnostic = cause as { code?: unknown }
      const code = typeof diagnostic?.code === 'string' ? diagnostic.code : 'UNKNOWN'
      if (!requestedCompanyId) setRows([])
      setError(`Shipment Cost AP စာရင်း ရယူ၍မရပါ။ (Error Code: ${code})`)
    } finally {
      setLoading(false)
    }
  }

  useEffect(() => { void load() }, [])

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
                    <span className={verified ? (paid ? 'erp-record-pill' : 'erp-record-pill') : 'erp-record-pill text-danger'}>
                      {verified ? (paid ? 'Paid' : row.paid_to_date > 0 ? 'Partially paid' : 'Unpaid') : 'Integrity review'}
                    </span>
                  </div>

                  <div className="grid grid-cols-2 md:grid-cols-3 gap-3 text-sm">
                    <div><p className="text-xs text-ink-muted">Recognized</p><strong>{money(row.recognized_amount,row.currency_code)}</strong></div>
                    <div><p className="text-xs text-ink-muted">Paid to date</p><strong>{money(row.paid_to_date,row.currency_code)}</strong></div>
                    <div><p className="text-xs text-ink-muted">Outstanding</p><strong className={row.outstanding_amount > 0 ? 'text-danger' : 'text-success'}>{money(row.outstanding_amount,row.currency_code)}</strong></div>
                  </div>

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
                </article>
              )
            })}
          </div>
        </>
      )}
    </section>
  )
}
