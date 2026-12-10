'use client'
import { useState } from 'react'
import { createClient } from '@/lib/supabase'

export default function SignupPage() {
  const [companyName, setCompanyName] = useState('')
  const [email, setEmail] = useState('')
  const [password, setPassword] = useState('')
  const [confirmPassword, setConfirmPassword] = useState('')
  const [error, setError] = useState('')
  const [loading, setLoading] = useState(false)
  const [success, setSuccess] = useState(false)

  const handleSignup = async (e: React.FormEvent) => {
    e.preventDefault()
    setError('')
    if (password !== confirmPassword) { setError('Password မတူပါ'); return }
    if (password.length < 6) { setError('Password အနည်းဆုံး ၆ လုံး ထည့်ပါ'); return }
    if (!companyName.trim()) { setError('Company နာမည် ထည့်ပါ'); return }
    setLoading(true)

    try {
      const res = await fetch('/api/signup', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          email: email.trim().toLowerCase(),
          password,
          companyName: companyName.trim(),
        }),
      })
      const result = await res.json()
      if (!res.ok) {
        setError(result.error || 'Signup failed')
        setLoading(false)
        return
      }
      setSuccess(true)
      setLoading(false)
      setTimeout(() => window.location.replace('/login'), 3000)
    } catch (err: any) {
      setError('Network error: ' + (err.message || 'unknown'))
      setLoading(false)
    }
  }

  const inp: React.CSSProperties = {
    width: '100%', padding: '12px 16px', borderRadius: '12px',
    border: '2px solid var(--color-input-border)', fontSize: '0.9rem',
    color: 'var(--color-input-text)', backgroundColor: 'var(--color-input-bg)',
    outline: 'none', boxSizing: 'border-box',
  }

  return (
    <div style={{minHeight:'100vh',display:'flex',alignItems:'center',justifyContent:'center',background:'var(--auth-gradient)',fontFamily:'Inter, system-ui, sans-serif'}}>
      <div style={{backgroundColor:'var(--color-card)',padding:'2.5rem',borderRadius:'1.5rem',boxShadow:'0 20px 60px rgba(0,0,0,0.1)',width:'100%',maxWidth:'420px',margin:'1rem'}}>
        <div className="text-center mb-8">
          <div className="w-14 h-14 bg-[var(--color-primary)] rounded-lg flex items-center justify-center mt-0 mx-auto mb-3">
            <span className="text-white font-bold text-2xl">S</span>
          </div>
          <h1 className="text-2xl font-bold text-ink m-0">Stillastock</h1>
          <p className="text-sm text-ink-secondary mt-1">အကောင့်အသစ် ဖွင့်ပါ</p>
        </div>

        {success ? (
          <div className="bg-success-bg border border-success-border rounded-md p-5 text-center">
            <div className="text-[32px] mb-2">✅</div>
            <p className="text-success font-semibold text-[15.2px]">အကောင့် တည်ဆောက်ပြီးပါပြီ!</p>
            <p className="text-ink-secondary text-[12.8px] mt-1">Login page သို့ ပြန်သွားနေသည်...</p>
          </div>
        ) : (
          <>
            {error && (
              <div className="bg-danger-bg border border-danger-border rounded-[10px] p-3 mb-4 text-danger text-[13.6px]">
                {error}
              </div>
            )}
            <form onSubmit={handleSignup}>
              <div className="mb-4">
                <label className="block text-[12.8px] font-semibold text-ink mb-1.5">Company နာမည် *</label>
                <input type="text" value={companyName} onChange={e => setCompanyName(e.target.value)} required style={inp}
                  placeholder="ဥပမာ: Star Light Trading" />
              </div>
              <div className="mb-4">
                <label className="block text-[12.8px] font-semibold text-ink mb-1.5">Email *</label>
                <input type="email" value={email} onChange={e => setEmail(e.target.value)} required style={inp}
                  placeholder="admin@company.com" />
              </div>
              <div className="mb-4">
                <label className="block text-[12.8px] font-semibold text-ink mb-1.5">Password *</label>
                <input type="password" value={password} onChange={e => setPassword(e.target.value)} required style={inp}
                  placeholder="အနည်းဆုံး ၆ လုံး" />
              </div>
              <div className="mb-6">
                <label className="block text-[12.8px] font-semibold text-ink mb-1.5">Password အတည်ပြု *</label>
                <input type="password" value={confirmPassword} onChange={e => setConfirmPassword(e.target.value)} required style={inp}
                  placeholder="Password ထပ်ရိုက်ပါ" />
              </div>
              <button type="submit" disabled={loading}
                style={{width:'100%',padding:'14px',borderRadius:'12px',backgroundColor:loading?'#93c5fd':'var(--color-primary)',color:'#ffffff',fontWeight:'700',fontSize:'0.95rem',border:'none',cursor:loading?'not-allowed':'pointer'}}>
                {loading ? 'တည်ဆောက်နေသည်...' : '🚀 အကောင့် ဖွင့်မည်'}
              </button>
            </form>
            <div className="mt-6 pt-4 border-t border-line text-center">
              <span className="text-[12.8px] text-ink-secondary">အကောင့် ရှိပြီးသားလား? </span>
              <a className="text-[12.8px] text-[var(--color-primary)] font-semibold no-underline" href="/login" onClick={e=>{e.preventDefault();window.location.replace('/login')}}
               >
                Login ဝင်ပါ →
              </a>
            </div>
          </>
        )}
      </div>
    </div>
  )
}
