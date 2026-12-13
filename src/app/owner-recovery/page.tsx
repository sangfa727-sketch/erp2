'use client'

import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase'

const TARGETS = [
  'hnin08576@gmail.com',
  'jnsaiifa@gmail.com',
  'kolynn.mdy@gmail.com',
  'thureinwin051796@gmail.com',
  'khin1988@gmail.com',
]

export default function OwnerRecoveryPage() {
  const [email, setEmail] = useState('')
  const [checking, setChecking] = useState(true)
  const [busy, setBusy] = useState(false)
  const [complete, setComplete] = useState(false)
  const [error, setError] = useState('')

  useEffect(() => {
    let active = true
    const check = async () => {
      const { data: { user } } = await createClient().auth.getUser()
      if (!active) return
      setEmail(user?.email?.toLowerCase() || '')
      setChecking(false)
    }
    void check()
    return () => { active = false }
  }, [])

  const promote = async () => {
    if (busy || !TARGETS.includes(email)) return
    setBusy(true)
    setError('')
    try {
      const response = await fetch('/api/owner-recovery', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ target_email: email }),
        cache: 'no-store',
      })
      const data = await response.json()
      if (!response.ok || data.success !== true || data.role !== 'Owner' || data.email !== email) {
        throw new Error(typeof data.error === 'string' ? data.error : 'Owner promotion was not verified')
      }
      setComplete(true)
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : 'လုပ်ဆောင်မှု မအောင်မြင်ပါ')
    } finally {
      setBusy(false)
    }
  }

  if (checking) return <main className="mx-auto max-w-xl p-6">အကောင့်စစ်ဆေးနေသည်…</main>
  if (!email) return <main className="mx-auto max-w-xl p-6"><h1 className="text-xl font-semibold">Login လုပ်ရန်လိုအပ်သည်</h1><p className="mt-2 text-sm text-gray-500">မိမိ Company အကောင့်ဖြင့် ဝင်ရောက်ပြီး ပြန်လည်ကြိုးစားပါ။</p></main>
  if (!TARGETS.includes(email)) return <main className="mx-auto max-w-xl p-6"><h1 className="text-xl font-semibold">ဤအကောင့်အတွက် Recovery မလိုအပ်ပါ</h1><p className="mt-2 text-sm text-gray-500">ဤလုပ်ငန်းစဉ်သည် သတ်မှတ်ထားသော Company အကောင့် ၅ ခုအတွက်သာ ဖြစ်သည်။</p></main>

  return (
    <main className="mx-auto max-w-xl space-y-5 p-4 sm:p-6">
      <header>
        <h1 className="text-2xl font-semibold">မိမိ Company Owner သတ်မှတ်ခြင်း</h1>
        <p className="mt-2 text-sm text-gray-500">လက်ရှိဝင်ထားသောအကောင့်: {email}</p>
        <p className="mt-2 text-sm text-gray-500">ဤအကောင့်သည် မိမိနှင့်ချိတ်ဆက်ထားသော Company တစ်ခုတည်းကိုသာ Owner အဖြစ် ပြောင်းလဲနိုင်သည်။ အခြား Company များကို ဝင်ရောက်ပြောင်းလဲခွင့်မရှိပါ။</p>
      </header>
      <section className="space-y-3 rounded-xl border p-4">
        <p className="break-all font-medium">{email}</p>
        <p className="text-sm text-gray-500">{complete ? 'Owner ပြောင်းလဲမှု အောင်မြင်ပါသည်။ Database ကို ထပ်မံအတည်ပြုနေပါသည်။' : 'မိမိ Company အတွက် Owner အဖြစ် အတည်ပြုရန်'}</p>
        <button
          type="button"
          disabled={busy || complete}
          onClick={() => void promote()}
          className="w-full rounded-lg border px-4 py-3 text-sm font-medium disabled:cursor-not-allowed disabled:opacity-50"
        >
          {busy ? 'လုပ်ဆောင်နေသည်…' : complete ? 'ပြီးစီး' : 'မိမိ Company ကို Owner သတ်မှတ်ရန်'}
        </button>
      </section>
      {error && <p role="alert" className="rounded-lg border border-red-300 p-3 text-sm text-red-700">{error}</p>}
      <p className="text-xs text-gray-500">အကောင့်အတည်ပြုခြင်း၊ Company ID နှင့် Auth User ID ကို Database ဘက်တွင် ထပ်မံစစ်ဆေးပြီးမှသာ ပြောင်းလဲမည်။</p>
    </main>
  )
}
