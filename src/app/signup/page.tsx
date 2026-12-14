'use client'
import { useState } from 'react'
import { CheckCircle2 } from 'lucide-react'

function isValidSignupEmail(value: string) {
  const email = value.trim().toLowerCase()
  if (!email || email.length > 254 || /[\u0000-\u0020\u007F]/.test(email)) return false
  const parts = email.split('@')
  if (parts.length !== 2) return false
  const [local, domain] = parts
  if (
    !local ||
    local.length > 64 ||
    local.startsWith('.') ||
    local.endsWith('.') ||
    local.includes('..') ||
    !/^[a-z0-9.!#$%&'*+/=?^`{|}~_-]+$/i.test(local)
  ) return false
  if (!domain || domain.length > 253) return false
  const labels = domain.split('.')
  if (labels.length < 2 || labels.some(label =>
    !label || label.length > 63 ||
    !/^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$/i.test(label)
  )) return false
  return labels[labels.length - 1].length >= 2
}

export default function SignupPage() {
  const [companyName, setCompanyName] = useState('')
  const [email, setEmail] = useState('')
  const [ownerUsername, setOwnerUsername] = useState('')
  const [password, setPassword] = useState('')
  const [confirmPassword, setConfirmPassword] = useState('')
  const [error, setError] = useState('')
  const [loading, setLoading] = useState(false)
  const [success, setSuccess] = useState(false)

  const handleSignup = async (e: React.FormEvent) => {
    e.preventDefault()
    setError('')

    const normalizedEmail = email.trim().toLowerCase()
    const normalizedCompanyName = companyName.trim()

    if (normalizedCompanyName.length < 2 || normalizedCompanyName.length > 120) {
      setError('Company နာမည်ကို အနည်းဆုံး ၂ လုံး၊ အများဆုံး ၁၂၀ လုံး ထည့်ပါ')
      return
    }
    const normalizedOwnerUsername = ownerUsername.trim().toLowerCase()
    if (!/^[a-z0-9][a-z0-9._-]{0,49}$/.test(normalizedOwnerUsername)) {
      setError('Owner Username ကို အင်္ဂလိပ်အက္ခရာ၊ ဂဏန်း၊ dot, underscore, hyphen များဖြင့် ၁ မှ ၅၀ လုံး ထည့်ပါ')
      return
    }
    if (!isValidSignupEmail(normalizedEmail)) {
      setError('Email လိပ်စာ မမှန်ပါ။ ဥပမာ name@gmail.com သို့မဟုတ် name@company.com ပုံစံဖြင့် ပြန်စစ်ပါ')
      return
    }
    if (password.length < 6 || password.length > 128) {
      setError('Password ကို အနည်းဆုံး ၆ လုံးနှင့် အများဆုံး ၁၂၈ လုံး ထည့်ပါ')
      return
    }
    if (password !== confirmPassword) {
      setError('Password နှစ်ခု မတူပါ။ ပြန်စစ်ပါ')
      return
    }

    setLoading(true)
    try {
      const res = await fetch('/api/signup', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          email: normalizedEmail,
          password,
          companyName: normalizedCompanyName,
          ownerUsername: normalizedOwnerUsername,
        }),
      })
      const result = await res.json()
      if (!res.ok) {
        setError(result.error || 'Signup မအောင်မြင်ပါ။ အချက်အလက်များကို ပြန်စစ်ပါ')
        setLoading(false)
        return
      }
      if (result.success !== true || !result.company_id || !result.user_id) {
        setError('အကောင့်ဖွင့်ခြင်း မပြီးပြည့်စုံပါ။ ထပ်မံကြိုးစားမီ Support ကို ဆက်သွယ်ပါ')
        setLoading(false)
        return
      }
      setSuccess(true)
      setLoading(false)
      window.setTimeout(() => window.location.replace('/login'), 3000)
    } catch {
      setError('အင်တာနက်ချိတ်ဆက်မှု မအောင်မြင်ပါ။ ချိတ်ဆက်မှုကို စစ်ပြီး ပြန်ကြိုးစားပါ')
      setLoading(false)
    }
  }

  const inpCls = 'w-full px-4 py-3 rounded-xl border-2 border-[var(--color-input-border)] text-[0.9rem] text-[var(--color-input-text)] bg-[var(--color-input-bg)] outline-none box-border'

  return (
    <div className="min-h-screen flex items-center justify-center bg-[image:var(--auth-gradient)] font-[Inter,system-ui,sans-serif]">
      <div className="bg-surface-1 p-10 rounded-3xl shadow-[0_20px_60px_rgba(0,0,0,0.1)] w-full max-w-[420px] m-4">
        <div className="text-center mb-8">
          <div className="w-14 h-14 bg-[var(--color-primary)] rounded-lg flex items-center justify-center mt-0 mx-auto mb-3">
            <span className="text-white font-bold text-2xl">S</span>
          </div>
          <h1 className="text-2xl font-bold text-ink m-0">Stillastock</h1>
          <p className="text-sm text-ink-secondary mt-1">အကောင့်အသစ် ဖွင့်ပါ</p>
        </div>

        {success ? (
          <div className="bg-success-bg border border-success-border rounded-md p-5 text-center">
            <CheckCircle2 className="w-8 h-8 mx-auto mb-2 text-success" />
            <p className="text-success font-semibold text-base">အကောင့် တည်ဆောက်ပြီးပါပြီ!</p>
            <p className="text-ink-secondary text-xs mt-1">Login page သို့ ပြန်သွားနေသည်...</p>
          </div>
        ) : (
          <>
            {error && (
              <div role="alert" aria-live="polite" className="bg-danger-bg border border-danger-border rounded-[10px] p-3 mb-4 text-danger text-[13.6px]">
                {error}
              </div>
            )}
            <form onSubmit={handleSignup} noValidate>
              <div className="mb-4">
                <label htmlFor="signup-company" className="block text-xs font-semibold text-ink mb-1.5">Company နာမည် *</label>
                <input id="signup-company" type="text" value={companyName} onChange={e => setCompanyName(e.target.value)} required maxLength={120} autoComplete="organization" className={inpCls}
                  placeholder="ဥပမာ: Star Light Trading" />
              </div>
              <div className="mb-4">
                <label htmlFor="signup-email" className="block text-xs font-semibold text-ink mb-1.5">Email *</label>
                <input id="signup-email" type="email" inputMode="email" value={email} onChange={e => setEmail(e.target.value)} required maxLength={254} autoComplete="email" autoCapitalize="none" spellCheck={false} className={inpCls}
                  placeholder="ဥပမာ: name@gmail.com" aria-describedby="signup-email-help" />
                <p id="signup-email-help" className="text-[11px] text-ink-secondary mt-1">Email အဆုံးတွင် @gmail.com သို့မဟုတ် @company.com ကဲ့သို့ Domain ပါရမည်။</p>
              </div>
              <div className="mb-4">
                <label htmlFor="signup-owner-username" className="block text-xs font-semibold text-ink mb-1.5">Owner Username *</label>
                <input id="signup-owner-username" type="text" value={ownerUsername} onChange={e => setOwnerUsername(e.target.value)} required maxLength={50} autoComplete="username" autoCapitalize="none" autoCorrect="off" spellCheck={false} className={inpCls} placeholder="ဥပမာ: owner, manager01" />
                <p className="text-[11px] text-ink-secondary mt-1">Company Email ဖြင့် Company ကိုရွေးပြီး Staff PIN Login မှာ အသုံးပြုမည့် Username ဖြစ်သည်။ Initial PIN သည် 0000 ဖြစ်သည်။</p>
              </div>
              <div className="mb-4">
                <label htmlFor="signup-password" className="block text-xs font-semibold text-ink mb-1.5">Password *</label>
                <input id="signup-password" type="password" value={password} onChange={e => setPassword(e.target.value)} required minLength={6} maxLength={128} autoComplete="new-password" className={inpCls}
                  placeholder="အနည်းဆုံး ၆ လုံး" />
              </div>
              <div className="mb-6">
                <label htmlFor="signup-confirm-password" className="block text-xs font-semibold text-ink mb-1.5">Password အတည်ပြု *</label>
                <input id="signup-confirm-password" type="password" value={confirmPassword} onChange={e => setConfirmPassword(e.target.value)} required minLength={6} maxLength={128} autoComplete="new-password" className={inpCls}
                  placeholder="Password ထပ်ရိုက်ပါ" />
              </div>
              <button type="submit" disabled={loading}
                className={`w-full p-[14px] rounded-xl font-bold text-[0.95rem] text-white ${loading ? 'bg-[#93c5fd] cursor-not-allowed' : 'bg-primary cursor-pointer'}`}>
                {loading ? 'တည်ဆောက်နေသည်...' : 'အကောင့် ဖွင့်မည်'}
              </button>
            </form>
            <div className="mt-6 pt-4 border-t border-line text-center">
              <span className="text-xs text-ink-secondary">အကောင့် ရှိပြီးသားလား? </span>
              <a className="text-xs text-[var(--color-primary)] font-semibold no-underline" href="/login" onClick={e=>{e.preventDefault();window.location.replace('/login')}}>
                Login ဝင်ပါ →
              </a>
            </div>
          </>
        )}
      </div>
    </div>
  )
}
