'use client'

import { useCallback, useEffect, useState } from 'react'
import { useParams } from 'next/navigation'
import AppLayout from '@/components/layout/AppLayout'
import { createClient } from '@/lib/supabase'
import { getCompanyId } from '@/lib/getCompanyId'
import { AlertTriangle, ArrowLeft, Clock3, Package, Route, Wallet } from 'lucide-react'
import Link from 'next/link'

type Detail = {
  trip: Record<string, any>
  cargo: Record<string, any>[]
  stages: Record<string, any>[]
  trip_events: Record<string, any>[]
  cost_lines: Record<string, any>[]
}

const money = (amount: unknown, currency: unknown) =>
  `${Number(amount || 0).toLocaleString(undefined, { maximumFractionDigits: 6 })} ${String(currency || '')}`

export default function ShipmentTripSourceDetailPage() {
  const params = useParams<{ tripId: string }>()
  const [detail, setDetail] = useState<Detail | null>(null)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState('')

  const load = useCallback(async () => {
    setLoading(true)
    setError('')
    try {
      const supabase = createClient()
      const companyBefore = await getCompanyId()
      if (!companyBefore) throw new Error('Active company is unavailable')
      const { data, error: rpcError } = await supabase.rpc('rpc_transport_trip_source_detail_v1', {
        p_trip_id: params.tripId,
      })
      if (rpcError) throw rpcError
      const companyAfter = await getCompanyId()
      if (companyAfter !== companyBefore) throw new Error('Active company changed while loading Trip detail')
      if (!data?.trip?.id || data.trip.id !== params.tripId) throw new Error('Trip source detail is incomplete')
      setDetail(data as Detail)
    } catch (cause) {
      setDetail(null)
      const diagnostic = cause as { code?: string; message?: string }
      setError(`Trip Source Detail ကို ရယူ၍မရပါ။ (${diagnostic.code || 'UNKNOWN'}) ${diagnostic.message || ''}`)
    } finally {
      setLoading(false)
    }
  }, [params.tripId])

  useEffect(() => { void load() }, [load])

  return (
    <AppLayout>
      <main className="mx-auto max-w-6xl space-y-5 px-3 py-4 md:p-6">
        <div className="flex items-center gap-3">
          <Link href="/shipments" className="inline-flex min-h-11 items-center gap-2 rounded-lg border border-line px-3 text-sm">
            <ArrowLeft className="h-4 w-4" /> Shipments
          </Link>
          <div>
            <h1 className="text-xl font-bold text-ink">Trip Source Detail</h1>
            <p className="text-xs text-ink-muted">Read-only · Logistics, Cost, AP and Audit Lineage</p>
          </div>
        </div>

        {error && <div role="alert" className="flex items-start gap-2 rounded-xl border border-danger-border bg-danger-bg p-3 text-sm text-danger"><AlertTriangle className="h-4 w-4 shrink-0" />{error}</div>}
        {loading ? <div className="flex items-center gap-2 py-10 text-ink-muted"><Clock3 className="h-5 w-5" /> Source records ရယူနေသည်…</div>
        : detail && (
          <>
            <section className="rounded-xl border border-line bg-surface-1 p-4">
              <div className="flex flex-wrap items-start justify-between gap-3">
                <div><p className="text-xs text-ink-muted">Trip Reference</p><h2 className="text-2xl font-bold text-ink">{detail.trip.trip_reference}</h2></div>
                <span className="rounded-full bg-surface-2 px-3 py-1 text-sm">{detail.trip.status}</span>
              </div>
              <div className="mt-3 grid grid-cols-2 gap-3 text-sm md:grid-cols-3">
                <div><p className="text-xs text-ink-muted">Created</p>{detail.trip.created_at ? new Date(detail.trip.created_at).toLocaleString() : '—'}</div>
                <div><p className="text-xs text-ink-muted">Planned Start</p>{detail.trip.planned_start_at ? new Date(detail.trip.planned_start_at).toLocaleString() : '—'}</div>
                <div><p className="text-xs text-ink-muted">Completed</p>{detail.trip.completed_at ? new Date(detail.trip.completed_at).toLocaleString() : '—'}</div>
              </div>
              {detail.trip.notes && <p className="mt-3 whitespace-pre-wrap text-sm">{detail.trip.notes}</p>}
            </section>

            <section className="space-y-3">
              <h2 className="flex items-center gap-2 text-lg font-semibold"><Package className="h-5 w-5" /> Cargo & Purchase Source ({detail.cargo.length})</h2>
              {detail.cargo.length === 0 ? <p className="rounded-xl border border-line p-4 text-sm text-ink-muted">Trip Cargo မရှိသေးပါ။</p> : detail.cargo.map(c => (
                <article key={c.id} className="rounded-xl border border-line bg-surface-1 p-4">
                  <div className="flex flex-wrap justify-between gap-2"><strong>{c.product_name || 'Product'}</strong><span className="text-sm">{c.purchase_reference || 'Purchase'} · {Number(c.planned_qty).toLocaleString()} {c.stock_unit_snapshot}</span></div>
                  <p className="mt-1 text-xs text-ink-muted">Cargo ID: {c.id} · Purchase Line: {c.purchase_line_id}</p>
                  <div className="mt-2 flex flex-wrap gap-2">{(c.stages || []).map((s: any) => <span key={s.id} className="rounded-lg bg-surface-2 px-2 py-1 text-xs">Stage {s.stage_no}: dispatched {s.dispatched_qty} / received {s.received_qty} / unloaded {s.unloaded_qty}</span>)}</div>
                </article>
              ))}
            </section>

            <section className="space-y-3">
              <h2 className="flex items-center gap-2 text-lg font-semibold"><Route className="h-5 w-5" /> Transport Stages ({detail.stages.length})</h2>
              {detail.stages.length === 0 ? <p className="rounded-xl border border-line p-4 text-sm text-ink-muted">Stage မရှိသေးပါ။</p> : detail.stages.map(s => (
                <article key={s.id} className="rounded-xl border border-line bg-surface-1 p-4">
                  <div className="flex flex-wrap justify-between gap-2"><strong>Stage {s.stage_no}: {s.origin} → {s.destination}</strong><span className="text-xs">{s.status}</span></div>
                  <p className="mt-1 text-sm text-ink-muted">{s.carrier_name_snapshot} · {s.vehicle_number || '—'} · {s.tracking_number || '—'}</p>
                  <div className="mt-2 grid grid-cols-2 gap-2 text-xs md:grid-cols-3"><span>Planned: {s.planned_departure_at ? new Date(s.planned_departure_at).toLocaleString() : '—'}</span><span>Departed: {s.actual_departure_at ? new Date(s.actual_departure_at).toLocaleString() : '—'}</span><span>Arrived: {s.actual_arrival_at ? new Date(s.actual_arrival_at).toLocaleString() : '—'}</span></div>
                </article>
              ))}
            </section>

            <section className="space-y-3">
              <h2 className="flex items-center gap-2 text-lg font-semibold"><Wallet className="h-5 w-5" /> Shipment Cost & AP ({detail.cost_lines.length})</h2>
              {detail.cost_lines.length === 0 ? <p className="rounded-xl border border-line p-4 text-sm text-ink-muted">Shipment Cost မရှိသေးပါ။</p> : detail.cost_lines.map(l => (
                <article key={l.id} className="space-y-3 rounded-xl border border-line bg-surface-1 p-4">
                  <div className="flex flex-wrap justify-between gap-2"><div><strong>{l.cost_code} · {l.description}</strong><p className="text-xs text-ink-muted">{l.payee_name || 'Payee မသတ်မှတ်ရသေး'} · {l.stage_no ? `Stage ${l.stage_no}` : 'Trip-wide'}</p></div><strong>{money(l.amount,l.currency_code)}</strong></div>
                  <div className="grid grid-cols-2 gap-2 text-xs md:grid-cols-4"><span>Approval: {l.approval_status}</span><span>Posting: {l.posting_status}</span><span>Class: {l.capitalization_class}</span><span>FX: {l.functional_amount == null ? 'Not snapshotted' : money(l.functional_amount,l.functional_currency_code)}</span></div>
                  {l.payable && <div className="rounded-lg bg-surface-2 p-3 text-sm"><strong>AP Payable</strong><p>Recognized: {money(l.payable.recognized_amount,l.payable.currency_code)} · Status: {l.payable.status} · Recognition Journal: {l.payable.recognition_ledger_valid === true ? 'Verified' : 'Review required'}</p><p className="break-all text-xs text-ink-muted">Recognition Ledger Group: {l.payable.ledger_entry_group_id || '—'}</p>{(l.payable.settlements || []).map((st: any) => <div key={st.id} className="mt-2 border-t border-line pt-2 text-xs"><p>{st.settlement_date} · {st.payment_method} · {money(st.amount,l.payable.currency_code)}</p><p className="break-all text-ink-muted">Settlement Ledger Group: {st.ledger_entry_group_id} · Journal: {st.journal_valid === true ? 'Verified' : 'Review required'}</p></div>)}</div>}
                  {l.allocations?.length > 0 && <div className="text-xs"><strong>Cost Allocations</strong>{l.allocations.map((a: any) => <p key={a.id}>{a.purchase_reference} · {a.product_name} · {money(a.allocated_amount,l.currency_code)} · {a.allocation_basis} ({a.allocation_status})</p>)}</div>}
                  {l.cost_events?.length > 0 && <details className="text-xs"><summary className="cursor-pointer">Cost Audit Events ({l.cost_events.length})</summary>{l.cost_events.map((e: any) => <p key={e.id} className="mt-1">{e.created_at} · {e.event_type} · {e.reason || '—'}</p>)}</details>}
                </article>
              ))}
            </section>

            <section className="space-y-2">
              <h2 className="text-lg font-semibold">Trip Event History ({detail.trip_events.length})</h2>
              <div className="rounded-xl border border-line bg-surface-1 p-4">{detail.trip_events.length === 0 ? <p className="text-sm text-ink-muted">Event မရှိသေးပါ။</p> : detail.trip_events.map(e => <div key={e.id} className="border-b border-line py-2 last:border-0"><p className="text-sm font-medium">{e.event_type}</p><p className="text-xs text-ink-muted">{new Date(e.created_at).toLocaleString()} · {e.reason || '—'} · Actor {e.actor_profile_id}</p></div>)}</div>
            </section>
            <p className="rounded-xl border border-warning-border bg-warning-bg p-3 text-xs text-warning">ဤစာမျက်နှာသည် စစ်ဆေးဖတ်ရှုရန်သာဖြစ်သည်။ Ledger၊ Stock၊ AP၊ Trip သို့မဟုတ် Settlement ကို ပြင်ဆင်ခြင်း မလုပ်ပါ။ Journal validity ကို source detail တစ်ခုတည်းဖြင့် အတည်မပြုပါ။</p>
          </>
        )}
      </main>
    </AppLayout>
  )
}
