'use client'
import { useEffect, useState } from 'react'
import { useRouter } from 'next/navigation'
import { useI18n } from '@/lib/i18n'
import Input from '@/components/ui/Input'
import Button from '@/components/ui/Button'

export default function LoginPage() {
  const router = useRouter()
  useEffect(() => {
    // P2: auth pages follow the saved theme instead of forcing light mode,
    // so dark mode no longer shows a bright login screen.
    document.body.classList.add('auth-page')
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
    window.dispatchEvent(new Event('stailla_auth_started'))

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
        setLoading(false)
        window.dispatchEvent(new Event('stailla_auth_failed'))
        return
      }

      setPassword('')
      localStorage.removeItem('pin_lock_active')
      localStorage.setItem('last_login_time', Date.now().toString())
      sessionStorage.setItem('stailla_workspace_boot', '1')
      window.dispatchEvent(new Event('stailla_login_succeeded'))
      router.replace('/dashboard')
    } catch (error) {
      const timedOut = error instanceof Error && error.name === 'AbortError'
      setError(timedOut
        ? 'Login တုံ့ပြန်မှု ကြာမြင့်နေပါသည်။ ခဏစောင့်ပြီး ပြန်ကြိုးစားပါ။'
        : 'Login မအောင်မြင်ပါ။ အင်တာနက်ချိတ်ဆက်မှုကို စစ်ဆေးပြီး ပြန်ကြိုးစားပါ။')
      setLoading(false)
      window.dispatchEvent(new Event('stailla_auth_failed'))
    } finally {
      window.clearTimeout(timeoutId)
    }
  }

  return (
    <div className="auth-entry" style={{
      minHeight: '100vh',
      display: 'flex',
      alignItems: 'center',
      justifyContent: 'center',
      background: 'var(--auth-gradient)',
      fontFamily: 'Inter, system-ui, sans-serif',
    }}>
      <div className="auth-card" style={{
        backgroundColor: 'var(--color-card)',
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
            width:'56px', height:'56px', backgroundColor:'var(--color-primary)',
            borderRadius:'16px', display:'flex', alignItems:'center',
            justifyContent:'center', margin:'0 auto 12px',
          }}>
            <span style={{color:'#fff', fontWeight:'bold', fontSize:'24px'}}>S</span>
          </div>
          <h1 style={{fontSize:'1.5rem', fontWeight:'700', color:'var(--color-text)', margin:0}}>Stillastock</h1>
          <p style={{fontSize:'0.875rem', color:'var(--color-text-secondary)', marginTop:'4px'}}>Admin Login</p>
        </div>

        {error && (
          <div style={{
            backgroundColor:'var(--color-danger-bg)', border:'1px solid var(--color-danger-border)',
            borderRadius:'12px', padding:'12px', marginBottom:'1rem',
            color:'var(--color-danger)', fontSize:'0.875rem', textAlign:'center',
          }}>
            {error}
          </div>
        )}

        <form onSubmit={handleLogin}>
          <div className="mb-4">
            <Input
              label={t.email}
              type="email"
              value={email}
              onChange={e => setEmail(e.target.value)}
              required
              placeholder="admin@company.com"
            />
          </div>

          <div className="mb-6">
            <Input
              label={t.password}
              type="password"
              value={password}
              onChange={e => setPassword(e.target.value)}
              required
              placeholder="••••••••"
            />
          </div>

          <Button type="submit" variant="primary" size="lg" disabled={loading} className="w-full">
            {loading ? '...' : t.login_btn}
          </Button>
        </form>

        <div style={{marginTop:'1rem', textAlign:'center'}}>
          <a href="/forgot-password" style={{fontSize:'0.8rem', color:'var(--color-primary)', textDecoration:'none'}}>
            {t.forgot_password}
          </a>
        </div>

        <div style={{marginTop:'1rem', paddingTop:'1rem', borderTop:'1px solid var(--color-border)', textAlign:'center'}}>
          <a href="/staff-login" style={{
            display:'inline-block', padding:'10px 20px',
            backgroundColor:'var(--color-text)', color:'var(--color-card)',
            borderRadius:'12px', fontSize:'0.85rem',
            textDecoration:'none', fontWeight:'600',
          }}>
            👤 {t.staff_pin_login}
          </a>
        </div>
        <div style={{marginTop:'1rem', textAlign:'center'}}>
          <span style={{fontSize:'0.8rem', color:'var(--color-text-secondary)'}}>Account မရှိသေးဘူးလား? </span>
          <a href="/signup" onClick={(e:any)=>{e.preventDefault();window.location.replace("/signup")}} style={{fontSize:'0.8rem', color:'var(--color-primary)', fontWeight:'600', textDecoration:'none'}}>
            Sign Up →
          </a>
        </div>
      </div>

    </div>
  )
}
