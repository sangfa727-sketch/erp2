'use client'

import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import AppLayout from '@/components/layout/AppLayout'
import { createClient } from '@/lib/supabase'
import { useI18n } from '@/lib/i18n'
import { Search, ShieldCheck, ChevronLeft, ChevronRight, RefreshCw, Archive, Clock3, UserRound, FileText } from 'lucide-react'

type AuditEvent = {
  event_id: string
  user_id: string | null
  actor_name: string | null
  actor_role: string | null
  actor_auth_user_id: string | null
  actor_attribution_status: 'recorded' | 'not_recorded'
  request_id: string | null
  event_name: string
  payload_json: Record<string, unknown>
  created_at: string
  is_archived: boolean
  archived_at: string | null
  archive_reason: string | null
}
type AuditResult = { archived_count: number; total_count: number; limit: number; offset: number; company_timezone: string; events: AuditEvent[] }

const PAGE_SIZE = 50
export default function AuditTrailPage() {
  const { t } = useI18n()
  const tr = t as any
  const supabase = useMemo(() => createClient(), [])
  const initialLoadRef = useRef(false)
  const [events, setEvents] = useState<AuditEvent[]>([])
  const [total, setTotal] = useState(0)
  const [archivedTotal, setArchivedTotal] = useState(0)
  const [companyTimezone, setCompanyTimezone] = useState('Asia/Yangon')
  const [search, setSearch] = useState('')
  const [eventName, setEventName] = useState('')
  const [fromDate, setFromDate] = useState('')
  const [toDate, setToDate] = useState('')
  const [offset, setOffset] = useState(0)
  const [selected, setSelected] = useState<AuditEvent | null>(null)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState('')

  const load = useCallback(async (nextOffset = offset) => {
    setLoading(true)
    setError('')
    try {
      const from = fromDate || null
      const to = toDate || null
      const { data, error: rpcError } = await supabase.rpc('rpc_list_audit_trail', {
        p_event_name: eventName.trim() || null,
        p_search: search.trim() || null,
        p_from: from,
        p_to: to,
        p_limit: PAGE_SIZE,
        p_offset: nextOffset,
      })
      if (rpcError) throw rpcError
      const result = data as AuditResult
      setEvents(Array.isArray(result?.events) ? result.events : [])
      setTotal(Number(result?.total_count || 0))
      setArchivedTotal(Number(result?.archived_count || 0))
      setCompanyTimezone(typeof result?.company_timezone === 'string' ? result.company_timezone : 'Asia/Yangon')
      setOffset(nextOffset)
      setSelected(null)
    } catch (cause: any) {
      console.error('[Audit Trail] load failed:', cause)
      setEvents([])
      setTotal(0)
      setArchivedTotal(0)
      setError(cause?.code === '42501'
        ? (tr.audit_permission_denied || 'You do not have permission to view the audit trail.')
        : (tr.audit_load_failed || 'Unable to load audit history. Please try again.'))
    } finally {
      setLoading(false)
    }
  }, [supabase, offset, fromDate, toDate, eventName, search, tr.audit_permission_denied, tr.audit_load_failed])

  useEffect(() => {
    if (initialLoadRef.current) return
    initialLoadRef.current = true
    void load(0)
  }, [load]) // subsequent filter edits do not fetch until Apply is pressed

  const applyFilters = () => { void load(0) }
  const page = Math.floor(offset / PAGE_SIZE) + 1
  const pages = Math.max(1, Math.ceil(total / PAGE_SIZE))
  const formatDate = (value: string) => new Intl.DateTimeFormat(undefined, { dateStyle: 'medium', timeStyle: 'medium', timeZone: companyTimezone }).format(new Date(value))

  return (
    <AppLayout>
      <div className="mx-auto w-full max-w-7xl space-y-5 p-4 md:p-6">
        <div className="flex flex-wrap items-start justify-between gap-3">
          <div>
            <div className="flex items-center gap-2 text-xl font-semibold text-slate-900 dark:text-white">
              <ShieldCheck className="h-6 w-6 text-blue-600" />
              {tr.audit_trail || 'Audit Trail'}
            </div>
            <p className="mt-1 text-sm text-slate-500">{tr.audit_trail_subtitle || 'Read-only history of actions recorded for this company.'}</p>
          </div>
          <button type="button" onClick={() => void load(offset)} disabled={loading} className="inline-flex items-center gap-2 rounded-lg border px-3 py-2 text-sm disabled:opacity-50">
            <RefreshCw size={15} className={loading ? 'animate-spin' : ''} /> {tr.refresh || 'Refresh'}
          </button>
        </div>

        <div className="grid grid-cols-2 gap-3 md:grid-cols-4">
          <div className="rounded-xl border bg-white p-3 dark:border-slate-700 dark:bg-slate-900"><div className="text-xs text-slate-500">{tr.audit_records || 'Audit records'}</div><div className="mt-1 text-2xl font-semibold tabular-nums">{total.toLocaleString()}</div></div>
          <div className="rounded-xl border bg-white p-3 dark:border-slate-700 dark:bg-slate-900"><div className="text-xs text-slate-500">{tr.audit_archived_count || 'Archived records'}</div><div className="mt-1 text-2xl font-semibold tabular-nums">{archivedTotal.toLocaleString()}</div></div>
        </div>

        <section className="rounded-xl border bg-white p-4 shadow-sm dark:border-slate-700 dark:bg-slate-900">
          <div className="grid grid-cols-1 gap-3 md:grid-cols-4">
            <label className="text-sm text-slate-600 dark:text-slate-300 md:col-span-2">
              {tr.search || 'Search'}
              <div className="mt-1 flex items-center gap-2 rounded-lg border px-3 dark:border-slate-700">
                <Search size={16} className="text-slate-400" />
                <input value={search} onChange={e => setSearch(e.target.value)} maxLength={120} placeholder={tr.audit_search_hint || 'Event, actor, reference or details'} className="w-full bg-transparent py-2 outline-none" />
              </div>
            </label>
            <label className="text-sm text-slate-600 dark:text-slate-300">
              {tr.audit_event_type || 'Event type'}
              <input value={eventName} onChange={e => setEventName(e.target.value)} maxLength={120} placeholder="POS_SALE_POSTED" className="mt-1 w-full rounded-lg border bg-transparent px-3 py-2 dark:border-slate-700" />
            </label>
            <div className="grid grid-cols-2 gap-2">
              <label className="text-sm text-slate-600 dark:text-slate-300">{tr.from || 'From'}
                <input type="date" value={fromDate} max={toDate || undefined} onChange={e => setFromDate(e.target.value)} className="mt-1 w-full rounded-lg border bg-transparent px-2 py-2 dark:border-slate-700" />
              </label>
              <label className="text-sm text-slate-600 dark:text-slate-300">{tr.to || 'To'}
                <input type="date" value={toDate} min={fromDate || undefined} onChange={e => setToDate(e.target.value)} className="mt-1 w-full rounded-lg border bg-transparent px-2 py-2 dark:border-slate-700" />
              </label>
            </div>
          </div>
          <div className="mt-3 flex justify-end">
            <button type="button" onClick={applyFilters} disabled={loading} className="rounded-lg bg-blue-600 px-4 py-2 text-sm font-medium text-white disabled:opacity-50">{tr.apply_filters || 'Apply filters'}</button>
          </div>
        </section>

        {error && <div role="alert" className="rounded-lg border border-red-300 bg-red-50 p-3 text-sm text-red-800">{error}</div>}

        <section className="overflow-hidden rounded-xl border bg-white shadow-sm dark:border-slate-700 dark:bg-slate-900">
          <div className="flex items-center justify-between border-b px-4 py-3 dark:border-slate-700">
            <span className="text-sm font-medium">{tr.audit_records || 'Audit records'} ({total.toLocaleString()})</span>
            <span className="text-xs text-slate-500">{tr.audit_read_only || 'Read only'}</span>
          </div>
          {loading ? <div className="p-8 text-center text-sm text-slate-500">{tr.loading || 'Loading…'}</div>
            : events.length === 0 ? <div className="p-10 text-center text-sm text-slate-500">{tr.audit_empty || 'No audit records match these filters.'}</div>
            : <div className="divide-y dark:divide-slate-800">
              {events.map(event => (
                <button key={event.event_id} type="button" onClick={() => setSelected(selected?.event_id === event.event_id ? null : event)} className="block w-full px-4 py-4 text-left transition hover:bg-slate-50 dark:hover:bg-slate-800/60">
                  <div className="flex flex-wrap items-center justify-between gap-2">
                    <span className="font-semibold text-slate-900 dark:text-white">{event.event_name}</span>
                    <span className="flex items-center gap-1 text-xs text-slate-500"><Clock3 size={13} />{formatDate(event.created_at)}</span>
                  </div>
                  <div className="mt-1 flex flex-wrap items-center gap-x-4 gap-y-1 text-xs text-slate-500">
                    <span className="flex items-center gap-1"><UserRound size={13} />{event.actor_name || event.actor_auth_user_id || event.user_id || (tr.audit_actor_unavailable || 'Actor not captured')}{event.actor_role ? ` · ${event.actor_role}` : ''}</span>
                    {event.request_id && <span>Request: {event.request_id}</span>}
                    {event.is_archived && <span className="inline-flex items-center gap-1 text-amber-700"><Archive size={13} />{tr.audit_archived || 'Archived'}</span>}
                  </div>
                </button>
              ))}
            </div>}
          <div className="flex items-center justify-between border-t px-4 py-3 dark:border-slate-700">
            <span className="text-xs text-slate-500">{tr.page || 'Page'} {page} / {pages}</span>
            <div className="flex gap-2">
              <button type="button" onClick={() => void load(Math.max(0, offset - PAGE_SIZE))} disabled={loading || offset === 0} className="rounded-lg border p-2 disabled:opacity-40 dark:border-slate-700" aria-label="Previous page"><ChevronLeft size={16} /></button>
              <button type="button" onClick={() => void load(offset + PAGE_SIZE)} disabled={loading || offset + PAGE_SIZE >= total} className="rounded-lg border p-2 disabled:opacity-40 dark:border-slate-700" aria-label="Next page"><ChevronRight size={16} /></button>
            </div>
          </div>
        </section>

        {selected && (
          <section className="rounded-xl border bg-white p-4 shadow-sm dark:border-slate-700 dark:bg-slate-900">
            <div className="flex items-center gap-2 font-semibold"><FileText size={17} />{tr.audit_event_detail || 'Event details'}</div>
            <dl className="mt-3 grid grid-cols-1 gap-3 text-sm md:grid-cols-2">
              <div><dt className="text-xs text-slate-500">{tr.audit_who || 'Who'}</dt><dd className="mt-1 break-all">{selected.actor_name || selected.actor_auth_user_id || selected.user_id || (tr.audit_actor_unavailable || 'Actor not captured')}{selected.actor_role ? ` · ${selected.actor_role}` : ''}</dd></div>
              <div><dt className="text-xs text-slate-500">{tr.audit_timezone || 'Company timezone'}</dt><dd className="mt-1">{companyTimezone}</dd></div>
              <div><dt className="text-xs text-slate-500">{tr.audit_actor_id || 'Actor Auth ID'}</dt><dd className="mt-1 break-all">{selected.actor_auth_user_id || selected.user_id || '—'}</dd></div>
              <div><dt className="text-xs text-slate-500">{tr.audit_actor_status || 'Actor attribution'}</dt><dd className="mt-1">{selected.actor_attribution_status === 'recorded' ? (tr.audit_actor_recorded || 'Recorded') : (tr.audit_actor_unavailable || 'Actor not captured')}</dd></div>
              <div><dt className="text-xs text-slate-500">{tr.audit_when || 'When'}</dt><dd className="mt-1">{formatDate(selected.created_at)}</dd></div>
              <div><dt className="text-xs text-slate-500">{tr.audit_what || 'What'}</dt><dd className="mt-1 break-all">{selected.event_name}</dd></div>
              <div><dt className="text-xs text-slate-500">{tr.audit_request || 'Request ID'}</dt><dd className="mt-1 break-all">{selected.request_id || '—'}</dd></div>
              {selected.is_archived && <div><dt className="text-xs text-slate-500">{tr.audit_archive_reason || 'Archive reason'}</dt><dd className="mt-1">{selected.archive_reason || '—'}</dd></div>}
              {selected.is_archived && <div><dt className="text-xs text-slate-500">{tr.audit_archived_at || 'Archived at'}</dt><dd className="mt-1">{selected.archived_at ? formatDate(selected.archived_at) : '—'}</dd></div>}
            </dl>
            <div className="mt-4">
              <div className="mb-2 text-xs font-semibold uppercase tracking-wide text-slate-500">{tr.audit_references || 'Related references'}</div>
              <div className="grid grid-cols-1 gap-2 text-xs md:grid-cols-2">
                {(['source_table','record_id','transaction_id','purchase_id','grn_id','purchase_item_id','product_id','ledger_entry_group_id','entry_group_id','reason','amount_before','amount_after'] as const).filter(key => selected.payload_json?.[key] !== undefined && selected.payload_json?.[key] !== null).map(key => (
                  <div key={key} className="rounded-lg border p-2 dark:border-slate-700"><span className="text-slate-500">{key.replaceAll('_',' ')}</span><div className="mt-1 break-all font-medium">{String(selected.payload_json[key])}</div></div>
                ))}
              </div>
            </div>
            <div className="mt-4 rounded-lg border p-3 dark:border-slate-700">
              <div className="text-xs font-semibold uppercase tracking-wide text-slate-500">{tr.audit_reason || 'Reason'}</div>
              <div className="mt-1 text-sm">{String(selected.payload_json?.reason ?? selected.payload_json?.change_reason ?? selected.payload_json?.archive_reason ?? (tr.audit_reason_missing || 'No reason was recorded for this event.'))}</div>
            </div>
            <div className="mt-4">
              <div className="mb-2 text-xs font-semibold uppercase tracking-wide text-slate-500">{tr.audit_why || 'Why / recorded evidence'}</div>
              <pre className="max-h-96 overflow-auto rounded-lg bg-slate-950 p-3 text-xs text-slate-100">{JSON.stringify(selected.payload_json || {}, null, 2)}</pre>
            </div>
          </section>
        )}
      </div>
    </AppLayout>
  )
}
