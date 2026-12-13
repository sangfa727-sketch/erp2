'use client'

import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase'

const OPERATOR_EMAIL = 'sangfa727@gmail.com'
const TARGETS = [
  'hnin08576@gmail.com',
  'jnsaiifa@gmail.com',
  'kolynn.mdy@gmail.com',
  'thureinwin051796@gmail.com',
  'khin1988@gmail.com',
]

export default function OwnerRecoveryPage() {
  const [authorized, setAuthorized] = useState(false)
  const [checking, setChecking] = useState(true)
  const [busy, setBusy] = useState<string | null>(null)
  const [results, setResults] = useState<Record<string, string>>({})
  const [error, setError] = useState('')

  useEffect(() => {
    let active = true
    const check = async () => {
      const { data: { user } } = await createClient().auth.getUser()
      if (!active) return
      setAuthorized(user?.email?.toLowerCase() === OPERATOR_EMAIL)
      setChecking(false)
    }
    void check()
    return () => { active = false }
  }, [])

  const promote = async (email: string) => {
    if (busy) return
    setBusy(email)
    setError('')
    try {
      const response = await fetch('/api/owner-recovery', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ target_email: email }),
        cache: 'no-store',
      })
      const data = await response.json()
      if (!response.ok || data.success !== true || data.role !== 'Owner') {
        throw new Error(typeof data.error === 'string' ? data.error : 'Owner promotion was not verified')
      }
      setResults(current => ({ ...current, [email]: 'Owner ပြောင်းလဲမှု အောင်မြင်' }))
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : 'လုပ်ဆောင်မှု မအောင်မြင်ပါ')
    } finally {
      setBusy(null)
    }
  }

  if (checking) return <main className="mx-auto max-w-xl p-6">အကောင့်စစ်ဆေးနေသည်…</main>
  if (!authorized) return <main className="mx-auto max-w-xl p-6"><h1 className="text-xl font-semibold">ခွင့်ပြုချက်မရှိပါ</h1><p className="mt-2 text-sm text-ink-secondary">Operator အကောင့်ဖြင့် ဝင်ရောက်ပါ။</p></main>

  return (
    <main className="mx-auto max-w-xl space-y-5 p-4 sm:p-6">
      <header>
        <h1 className="text-2xl font-semibold">Company Owner Recovery</h1>
        <p className="mt-2 text-sm text-ink-secondary">Operator အကောင့်ဖြင့် Email တစ်ခုချင်းစီကို သက်ဆိုင်ရာ Company Owner အဖြစ် သတ်မှတ်ပါ။ တစ်ကြိမ်လျှင် တစ်ခုသာ လုပ်ဆောင်မည်။</p>
      </header>
      <section className="space-y-3 rounded-xl border border-line p-4">
        {TARGETS.map(email => (
          <div key={email} className="flex flex-col gap-2 border-b border-line pb-3 last:border-0 last:pb-0 sm:flex-row sm:items-center sm:justify-between">
            <div className="min-w-0">
              <p className="break-all font-medium">{email}</p>
              <p className="text-sm text-ink-secondary">{results[email] || 'Owner အဖြစ် အတည်ပြုရန် ကျန်ရှိ'}</p>
            </div>
            <button
              type="button"
              disabled={!!busy || !!results[email]}
              onClick={() => void promote(email)}
              className="rounded-lg border px-4 py-2 text-sm font-medium disabled:cursor-not-allowed disabled:opacity-50"
            >
              {busy === email ? 'လုပ်ဆောင်နေသည်…' : results[email] ? 'ပြီးစီး' : 'Owner သတ်မှတ်ရန်'}
            </button>
          </div>
        ))}
      </section>
      {error && <p role="alert" className="rounded-lg border border-danger-border bg-danger-bg p-3 text-sm text-danger">{error}</p>}
      <p className="text-xs text-ink-secondary">အောင်မြင်ကြောင်း Function response ရရှိမှသာ ပြီးစီးဟု ပြမည်။ Database ကို သီးခြားပြန်စစ်ရန် လိုအပ်သည်။</p>
    </main>
  )
}
