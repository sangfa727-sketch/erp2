'use client'

import { useEffect, useState } from 'react'
import { useRouter } from 'next/navigation'
import { createClient } from '@/lib/supabase'

export default function ChangeInitialPinPage() {
  const router = useRouter()
  const [profileId, setProfileId] = useState('')
  const [pin, setPin] = useState('')
  const [confirmation, setConfirmation] = useState('')
  const [error, setError] = useState('')
  const [loading, setLoading] = useState(true)
  const [saving, setSaving] = useState(false)

  useEffect(() => {
    let active = true
    const load = async () => {
      const supabase = createClient()
      const { data: { user }, error: authError } = await supabase.auth.getUser()
      if (!active) return
      if (authError || !user) {
        router.replace('/login')
        return
      }
      const { data: required, error: gateError } = await supabase.rpc('fn_is_initial_owner_pin_change_required')
      if (!active) return
      if (gateError) {
        setError('လုံခြုံရေးစစ်ဆေးမှု မအောင်မြင်ပါ။ ပြန်လည်ကြိုးစားပါ။')
        setLoading(false)
        return
      }
      if (required !== true) {
        router.replace('/dashboard')
        return
      }
      const { data: profile, error: profileError } = await supabase
        .from('profiles')
        .select('id, role')
        .eq('auth_user_id', user.id)
        .eq('is_active', true)
        .eq('is_deleted', false)
        .order('created_at', { ascending: true })
        .order('id', { ascending: true })
        .limit(1)
        .maybeSingle()
      if (!active) return
      if (profileError || !profile?.id || String(profile.role || '').toLowerCase() !== 'owner') {
        setError('Owner Profile ကို အတည်ပြု၍မရပါ။ Support ကို ဆက်သွယ်ပါ။')
        setLoading(false)
        return
      }
      setProfileId(profile.id)
      setLoading(false)
    }
    void load()
    return () => { active = false }
  }, [router])

  const submit = async (event: React.FormEvent) => {
    event.preventDefault()
    setError('')
    if (!/^\\d{4}$/.test(pin)) {
      setError('PIN ကို ဂဏန်း ၄ လုံးတိတိ ထည့်ပါ။')
      return
    }
    if (pin === '0000') {
      setError('ယာယီ PIN 0000 ကို ပြန်လည်အသုံးမပြုနိုင်ပါ။')
      return
    }
    if (pin !== confirmation) {
      setError('PIN နှစ်ခု မတူညီပါ။')
      return
    }
    if (!profileId || saving) return

    setSaving(true)
    try {
      const supabase = createClient()
      const { data, error: rpcError } = await supabase.rpc('set_staff_pin', {
        p_profile_id: profileId,
        p_pin: pin,
      })
      if (rpcError || data?.success !== true || data?.pin_change_required !== false) {
        setError(rpcError?.message || 'PIN ပြောင်းလဲမှု မအောင်မြင်ပါ။ ပြန်ကြိုးစားပါ။')
        return
      }
      window.dispatchEvent(new Event('permissions-updated'))
      router.replace('/dashboard')
      router.refresh()
    } catch {
      setError('PIN ပြောင်းလဲမှု မအောင်မြင်ပါ။ ပြန်ကြိုးစားပါ။')
    } finally {
      setSaving(false)
    }
  }

  if (loading) {
    return <main className="min-h-screen flex items-center justify-center bg-[var(--color-bg)]"><p className="text-sm text-[var(--color-text-secondary)]">လုံခြုံရေးအခြေအနေ စစ်ဆေးနေသည်...</p></main>
  }

  return (
    <main className="min-h-screen flex items-center justify-center px-4 py-8 bg-[var(--color-bg)]">
      <section className="w-full max-w-md rounded-2xl border border-[var(--color-border)] bg-[var(--color-card)] p-6 shadow-xl">
        <div className="mb-6">
          <p className="text-xs font-semibold tracking-wide text-[var(--color-primary)]">STA ILLA ACCOUNT SECURITY</p>
          <h1 className="mt-2 text-2xl font-bold text-[var(--color-text)]">ပထမဆုံး PIN ပြောင်းရန်</h1>
          <p className="mt-2 text-sm leading-6 text-[var(--color-text-secondary)]">ယာယီ PIN ဖြင့် Login ဝင်ထားသောကြောင့် ကုမ္ပဏီ Workspace ကို ဆက်မသုံးမီ ကိုယ်ပိုင် PIN အသစ် သတ်မှတ်ပါ။</p>
        </div>
        <form onSubmit={submit} className="space-y-4">
          <div>
            <label htmlFor="new-pin" className="mb-1.5 block text-sm font-medium text-[var(--color-text)]">PIN အသစ် (ဂဏန်း ၄ လုံး)</label>
            <input id="new-pin" type="password" inputMode="numeric" autoComplete="new-password" maxLength={4} pattern="[0-9]{4}" value={pin} onChange={event => setPin(event.target.value.replace(/\\D/g, '').slice(0, 4))} className="w-full rounded-xl border border-[var(--color-input-border)] bg-[var(--color-input-bg)] px-4 py-3 text-center text-xl tracking-[0.5em] text-[var(--color-input-text)] outline-none focus:border-[var(--color-primary)]" required />
          </div>
          <div>
            <label htmlFor="confirm-pin" className="mb-1.5 block text-sm font-medium text-[var(--color-text)]">PIN အသစ် ထပ်မံအတည်ပြုပါ</label>
            <input id="confirm-pin" type="password" inputMode="numeric" autoComplete="new-password" maxLength={4} pattern="[0-9]{4}" value={confirmation} onChange={event => setConfirmation(event.target.value.replace(/\\D/g, '').slice(0, 4))} className="w-full rounded-xl border border-[var(--color-input-border)] bg-[var(--color-input-bg)] px-4 py-3 text-center text-xl tracking-[0.5em] text-[var(--color-input-text)] outline-none focus:border-[var(--color-primary)]" required />
          </div>
          {error && <p role="alert" className="rounded-lg bg-red-500/10 px-3 py-2 text-sm text-red-600">{error}</p>}
          <button type="submit" disabled={saving || !profileId || pin.length !== 4 || confirmation.length !== 4} className="w-full rounded-xl bg-[var(--color-primary)] px-4 py-3 font-semibold text-white disabled:cursor-not-allowed disabled:opacity-50">
            {saving ? 'သိမ်းဆည်းနေသည်...' : 'PIN အသစ် သိမ်းဆည်းမည်'}
          </button>
        </form>
      </section>
    </main>
  )
}
