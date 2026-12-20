'use client'

import { useEffect, useState } from 'react'
import { useParams, useRouter } from 'next/navigation'
import AppLayout from '@/components/layout/AppLayout'
import { useI18n } from '@/lib/i18n'
import { createClient } from '@/lib/supabase'
import { getCompanyId } from '@/lib/getCompanyId'
import { ArrowLeft, ShieldCheck, TriangleAlert, ReceiptText, History, RotateCcw } from 'lucide-react'

type Detail = {
  transaction?: Record<string, any>
  integrity?: Record<string, any>
  source_ledger?: Record<string, any>[]
  payments?: Record<string, any>[]
  returns?: Record<string, any>[]
  customer_reconciliation?: Record<string, any> | null
}

const money = (value: unknown) => Number(value || 0).toLocaleString()

export default function ARTransactionSourceDetailPage() {
  const { t } = useI18n()
  const tr = t.ar_source_detail
  const params = useParams<{ transactionId: string }>()
  const router = useRouter()
  const supabase = createClient()
  const [detail, setDetail] = useState<Detail | null>(null)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState('')

  useEffect(() => {
    let active = true
    const load = async () => {
      setLoading(true)
      setError('')
      try {
        const companyBefore = await getCompanyId()
        if (!companyBefore || !params.transactionId) throw new Error('AR source detail unavailable')
        const { data, error: rpcError } = await supabase.rpc('rpc_ar_transaction_source_detail_v1', {
          p_transaction_id: params.transactionId,
        })
        if (rpcError) throw rpcError
        const companyAfter = await getCompanyId()
        if (companyAfter !== companyBefore) throw new Error('Active company changed while loading source detail')
        if (active) setDetail(data as Detail)
      } catch {
        if (active) {
          setDetail(null)
          setError(tr.error)
        }
      } finally {
        if (active) setLoading(false)
      }
    }
    load()
    return () => { active = false }
  }, [params.transactionId])

  const tx = detail?.transaction || {}
  const integrity = detail?.integrity || {}
  const status = String(integrity.status || 'unknown')
  const statusLabel = status === 'verified' ? tr.verified : `${tr.review}: ${status.replace(/_/g, ' ')}`

  return (
    <AppLayout>
      <main className="erp-record-page px-3 py-4 md:p-6 max-w-5xl mx-auto">
        <div className="flex items-center justify-between gap-3 mb-5">
          <div className="min-w-0">
            <h1 className="text-xl md:text-2xl font-bold text-ink">{tr.title}</h1>
            <p className="text-sm text-ink-muted">{tr.subtitle}</p>
          </div>
          <button type="button" onClick={() => router.push('/finance/ar')} className="erp-record-action shrink-0">
            <ArrowLeft className="w-4 h-4" /> {tr.back}
          </button>
        </div>
        {loading ? <div className="erp-record-empty" aria-busy="true">{tr.loading}</div> : error ? (
          <div role="alert" className="erp-record-alert">{error}</div>
        ) : detail ? (
          <>
            <section className="erp-record-section mb-4">
              <div className="erp-record-section-header">
                <div><h2 className="erp-record-section-title">{String(tx.trans_no || tr.sale_transaction)}</h2><p className="erp-record-section-desc">{tx.customer_name || tr.unknown_customer} · {tx.created_at ? new Date(tx.created_at).toLocaleString() : ''}</p></div>
                <span className={status === 'verified' ? 'erp-record-pill erp-record-pill--success' : 'erp-record-pill erp-record-pill--danger'}>
                  {status === 'verified' ? <ShieldCheck className="w-3.5 h-3.5" /> : <TriangleAlert className="w-3.5 h-3.5" />}{statusLabel}
                </span>
              </div>
              <div className="erp-record-metrics">
                <div className="erp-record-metric"><p className="erp-record-metric-label">{tr.sale_total}</p><p className="erp-record-metric-value">K {money(tx.total_amount)}</p></div>
                <div className="erp-record-metric"><p className="erp-record-metric-label">{tr.received_at_sale}</p><p className="erp-record-metric-value">K {money(tx.amount_received)}</p></div>
                <div className="erp-record-metric"><p className="erp-record-metric-label">{tr.calculated_outstanding}</p><p className="erp-record-metric-value">K {money(integrity.verified_outstanding)}</p></div>
                <div className="erp-record-metric"><p className="erp-record-metric-label">{tr.customer_balance}</p><p className="erp-record-metric-value">{tx.customer_current_balance == null ? '—' : `K ${money(tx.customer_current_balance)}`}</p></div>
                <div className="erp-record-metric"><p className="erp-record-metric-label">{tr.unallocated_payments}</p><p className="erp-record-metric-value">{tx.customer_id ? `K ${money(integrity.unallocated_customer_payment)}` : '—'}</p></div>
                <div className="erp-record-metric"><p className="erp-record-metric-label">{tr.balance_variance}</p><p className="erp-record-metric-value">{detail.customer_reconciliation?.balance_variance == null ? '—' : `K ${money(detail.customer_reconciliation.balance_variance)}`}</p></div>
              </div>
            </section>
            <section className="erp-record-section mb-4">
              <div className="erp-record-section-header"><h2 className="erp-record-section-title"><ReceiptText className="inline w-4 h-4 mr-2" />{tr.sale_ledger}</h2><span className="erp-record-count">{detail.source_ledger?.length || 0}</span></div>
              <LedgerRows rows={detail.source_ledger || []} tr={tr} />
            </section>
            <section className="erp-record-section mb-4">
              <div className="erp-record-section-header"><h2 className="erp-record-section-title"><History className="inline w-4 h-4 mr-2" />{tr.payments}</h2><span className="erp-record-count">{detail.payments?.length || 0}</span></div>
              {(detail.payments || []).length === 0 ? <p className="erp-record-empty">{tr.no_payments}</p> : (detail.payments || []).map((payment: any) => (
                <article key={payment.id} className="erp-record-card mb-3">
                  <div className="erp-record-card-head"><div><p className="erp-record-name">{payment.payment_method || tr.payment} · {payment.payment_date || ''}</p><p className="erp-record-meta">{payment.notes || payment.id}</p></div><strong>K {money(payment.amount)}</strong></div>
                  <p className="text-xs text-ink-muted mt-2">{tr.ledger_ar_total}: K {money(payment.ledger_ar_total)}</p>
                  <LedgerRows rows={payment.ledger || []} tr={tr} />
                </article>
              ))}
            </section>
            <section className="erp-record-section mb-4">
              <div className="erp-record-section-header"><h2 className="erp-record-section-title"><RotateCcw className="inline w-4 h-4 mr-2" />{tr.returns}</h2><span className="erp-record-count">{detail.returns?.length || 0}</span></div>
              {(detail.returns || []).length === 0 ? <p className="erp-record-empty">{tr.no_returns}</p> : (detail.returns || []).map((item: any) => (
                <article key={item.id} className="erp-record-card mb-3">
                  <div className="erp-record-card-head"><div><p className="erp-record-name">{item.refund_method} return {item.is_voided ? tr.voided : ''}</p><p className="erp-record-meta">{item.created_at ? new Date(item.created_at).toLocaleString() : item.id}</p></div><strong>K {money(item.total_amount)}</strong></div>
                  <p className="text-xs text-ink-muted mt-2">{tr.ledger_ar_total}: K {money(item.ledger_ar_total)}</p>
                  <LedgerRows rows={item.ledger || []} tr={tr} />
                </article>
              ))}
            </section>
            <p className="text-xs text-ink-muted">{tr.read_only_note}</p>
          </>
        ) : null}
      </main>
    </AppLayout>
  )
}

function LedgerRows({ rows, tr }: { rows: Record<string, any>[]; tr: Record<string, string> }) {
  if (!rows.length) return <p className="text-xs text-ink-muted mt-2">{tr.no_ledger}</p>
  return <div className="overflow-x-auto mt-2"><table className="erp-record-table min-w-[560px]"><thead><tr><th>{tr.account}</th><th>{tr.description}</th><th className="is-numeric">{tr.debit}</th><th className="is-numeric">{tr.credit}</th><th>{tr.journal_group}</th></tr></thead><tbody>{rows.map((line: any) => <tr key={line.id}><td>{line.account_code}</td><td>{line.description || '-'}</td><td className="is-numeric">K {money(line.debit)}</td><td className="is-numeric">K {money(line.credit)}</td><td className="text-xs">{line.entry_group_id || '-'}</td></tr>)}</tbody></table></div>
}
