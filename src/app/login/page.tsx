'use client'
import { useEffect, useState } from 'react'
import { useI18n } from '@/lib/i18n'

export default function LoginPage() {
  useEffect(() => {
    document.documentElement.setAttribute('data-theme', 'light')
    document.documentElement.style.colorScheme = 'light'
    document.body.classList.add('auth-page')
    document.body.style.backgroundColor = '#f8fafc'
    document.body.style.color = '#0f172a'
    return () => {
      document.body.classList.remove('auth-page')
    }
  }, [])

  useEffect(() => {
    // Do not redirect from the login screen based only on browser-side Auth state.
    // The server middleware validates the cookie-backed session. A stale local
    // session can otherwise bounce /login -> /dashboard -> /staff-login.
    localStorage.removeItem('staff_session')
    document.cookie = 'staff_session=; path=/; max-age=0'
  }, [])
  const { t } = useI18n()
  const [email, setEmail] = useState('')
  const [password, setPassword] = useState('')
  const [error, setError] = useState('')
  const [loading, setLoading] = useState(false)

  const handleLogin = async (e: React.FormEvent) => {
    e.preventDefault()
    setLoading(true)
    setError('')

    const controller = new AbortController()
    const timeoutId = window.setTimeout(() => controller.abort(), 20000)
    try {
      // Credentials are exchanged only on the server; the browser never stores
      // a parallel refresh token that can race the SSR cookie rotation.
      const response = await fetch('/api/auth/session', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        credentials: 'same-origin',
        cache: 'no-store',
        signal: controller.signal,
        body: JSON.stringify({
          email: email.trim(),
          password,
        }),
      })
      const data = await response.json().catch(() => null)
      if (!response.ok || data?.success !== true) {
        setError(data?.error || 'Login မအောင်မြင်ပါ။ Email နှင့် Password ကို ပြန်စစ်ပါ။')
        return
      }

      setPassword('')
      localStorage.removeItem('pin_lock_active')
      localStorage.setItem('last_login_time', Date.now().toString())
      sessionStorage.setItem('stailla_workspace_boot', '1')
      window.location.assign('/dashboard')
    } catch (error) {
      const timedOut = error instanceof Error && error.name === 'AbortError'
      setError(timedOut
        ? 'Login တုံ့ပြန်မှု ကြာမြင့်နေပါသည်။ ခဏစောင့်ပြီး ပြန်ကြိုးစားပါ။'
        : 'Login မအောင်မြင်ပါ။ အင်တာနက်ချိတ်ဆက်မှုကို စစ်ဆေးပြီး ပြန်ကြိုးစားပါ။')
    } finally {
      window.clearTimeout(timeoutId)
      setLoading(false)
    }
  }

  return (
    <div className="auth-entry" style={{
      minHeight: '100vh',
      display: 'flex',
      alignItems: 'center',
      justifyContent: 'center',
      background: 'linear-gradient(135deg, #f8fafc 0%, #e2e8f0 100%)',
      fontFamily: 'Inter, system-ui, sans-serif',
    }}>
      <div className="auth-card" style={{
        backgroundColor: '#ffffff',
        padding: '2.5rem',
        borderRadius: '1.5rem',
        boxShadow: '0 20px 60px rgba(0,0,0,0.1)',
        width: '100%',
        maxWidth: '400px',
        margin: '1rem',
      }}>
        {/* Logo */}
        <div style={{textAlign:'center', marginBottom:'2rem'}}>
          <div style={{
            width:'56px', height:'56px', backgroundColor:'#2563eb',
            borderRadius:'16px', display:'flex', alignItems:'center',
            justifyContent:'center', margin:'0 auto 12px',
          }}>
            <span style={{color:'#fff', fontWeight:'bold', fontSize:'24px'}}>S</span>
          </div>
          <h1 style={{fontSize:'1.5rem', fontWeight:'700', color:'#0f172a', margin:0}}>Stillastock</h1>
          <p style={{fontSize:'0.875rem', color:'#64748b', marginTop:'4px'}}>Admin Login</p>
        </div>

        {error && (
          <div style={{
            backgroundColor:'#fef2f2', border:'1px solid #fecaca',
            borderRadius:'12px', padding:'12px', marginBottom:'1rem',
            color:'#dc2626', fontSize:'0.875rem', textAlign:'center',
          }}>
            {error}
          </div>
        )}

        <form onSubmit={handleLogin}>
          <div style={{marginBottom:'1rem'}}>
            <label style={{display:'block', fontSize:'0.8rem', fontWeight:'600', color:'#374151', marginBottom:'6px'}}>
              {t.email}
            </label>
            <input
              type="email"
              value={email}
              onChange={e => setEmail(e.target.value)}
              required
              style={{
                width:'100%', padding:'12px 16px', borderRadius:'12px',
                border:'2px solid #e2e8f0', fontSize:'0.9rem',
                color:'#0f172a', backgroundColor:'#f8fafc',
                outline:'none', boxSizing:'border-box',
              }}
              onFocus={e => { e.target.style.borderColor='#2563eb'; e.target.style.backgroundColor='#ffffff'; e.target.style.color='#0f172a' }}
              onBlur={e => { e.target.style.borderColor='#e2e8f0'; e.target.style.backgroundColor='#f8fafc'; e.target.style.color='#0f172a' }}
              placeholder="admin@company.com"
            />
          </div>

          <div style={{marginBottom:'1.5rem'}}>
            <label style={{display:'block', fontSize:'0.8rem', fontWeight:'600', color:'#374151', marginBottom:'6px'}}>
              {t.password}
            </label>
            <input
              type="password"
              value={password}
              onChange={e => setPassword(e.target.value)}
              required
              style={{
                width:'100%', padding:'12px 16px', borderRadius:'12px',
                border:'2px solid #e2e8f0', fontSize:'0.9rem',
                color:'#0f172a', backgroundColor:'#f8fafc',
                outline:'none', boxSizing:'border-box',
              }}
              onFocus={e => { e.target.style.borderColor='#2563eb'; e.target.style.backgroundColor='#ffffff'; e.target.style.color='#0f172a' }}
              onBlur={e => { e.target.style.borderColor='#e2e8f0'; e.target.style.backgroundColor='#f8fafc'; e.target.style.color='#0f172a' }}
              placeholder="••••••••"
            />
          </div>

          <button
            type="submit"
            disabled={loading}
            style={{
              width:'100%', padding:'14px', borderRadius:'12px',
              backgroundColor: loading ? '#93c5fd' : '#2563eb',
              color:'#ffffff', fontWeight:'700', fontSize:'0.95rem',
              border:'none', cursor: loading ? 'not-allowed' : 'pointer',
              transition:'all 0.15s',
            }}>
            {loading ? '...' : t.login_btn}
          </button>
        </form>

        <div style={{marginTop:'1rem', textAlign:'center'}}>
          <a href="/forgot-password" style={{fontSize:'0.8rem', color:'#2563eb', textDecoration:'none'}}>
            {t.forgot_password}
          </a>
        </div>

        <div style={{marginTop:'1rem', paddingTop:'1rem', borderTop:'1px solid #e2e8f0', textAlign:'center'}}>
          <a href="/staff-login" style={{
            display:'inline-block', padding:'10px 20px',
            backgroundColor:'#0f172a', color:'#ffffff',
            borderRadius:'12px', fontSize:'0.85rem',
            textDecoration:'none', fontWeight:'600',
          }}>
            👤 {t.staff_pin_login}
          </a>
        </div>
        <div style={{marginTop:'1rem', textAlign:'center'}}>
          <span style={{fontSize:'0.8rem', color:'#64748b'}}>Account မရှိသေးဘူးလား? </span>
          <a href="/signup" onClick={(e:any)=>{e.preventDefault();window.location.replace("/signup")}} style={{fontSize:'0.8rem', color:'#2563eb', fontWeight:'600', textDecoration:'none'}}>
            Sign Up →
          </a>
        </div>
      </div>
      {loading && (
        <div className="fixed inset-0 z-[500] flex items-center justify-center overflow-hidden px-6" role="status" aria-live="polite" aria-label="Signing in" style={{ background: 'radial-gradient(circle at 50% 32%, #1e40af 0%, #111827 52%, #080d18 100%)' }}>
          <div className="absolute inset-0 opacity-20" style={{ backgroundImage: 'linear-gradient(rgba(148,163,184,.16) 1px, transparent 1px), linear-gradient(90deg, rgba(148,163,184,.16) 1px, transparent 1px)', backgroundSize: '36px 36px' }} />
          <div className="relative w-full max-w-sm rounded-[28px] border px-8 py-9 text-center shadow-2xl" style={{ background: 'rgba(15,23,42,.82)', borderColor: 'rgba(148,163,184,.22)', backdropFilter: 'blur(18px)', WebkitBackdropFilter: 'blur(18px)' }}>
            <div className="mx-auto mb-5 flex h-16 w-16 items-center justify-center rounded-2xl text-2xl font-black text-white" style={{ background: 'linear-gradient(135deg,#2563eb,#7c3aed)', boxShadow: '0 12px 36px rgba(59,130,246,.35)' }}>S</div>
            <p className="text-xs font-semibold uppercase tracking-[.28em] text-blue-300">STAILLA ACCOUNTING CONTROL</p>
            <h2 className="mt-3 text-xl font-semibold text-white">လုံခြုံစွာ ဝင်ရောက်နေသည်</h2>
            <p className="mt-2 text-sm text-slate-400">အကောင့်အချက်အလက်ကို စစ်ဆေးနေပါသည်။</p>
            <div className="mx-auto mt-7 h-1.5 w-full overflow-hidden rounded-full bg-slate-700/80"><div className="h-full w-2/5 rounded-full" style={{ background: 'linear-gradient(90deg,#60a5fa,#a78bfa)', animation: 'stailla-login-progress 1.25s ease-in-out infinite alternate' }} /></div>
            <div className="mt-4 flex items-center justify-center gap-2 text-xs text-slate-400"><span className="h-2 w-2 animate-pulse rounded-full bg-emerald-400" /> Authenticating securely</div>
          </div>
          <style jsx>{`@keyframes stailla-login-progress { from { transform: translateX(-35%); } to { transform: translateX(190%); } } @media (prefers-reduced-motion: reduce) { .animate-pulse { animation: none !important; } }`}</style>
        </div>
      )}
    </div>
  )
}
