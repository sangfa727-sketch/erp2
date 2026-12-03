'use client'
import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase'
import { useRouter } from 'next/navigation'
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
  const router = useRouter()

  const handleLogin = async (e: React.FormEvent) => {
    e.preventDefault()
    setLoading(true); setError('')
    let timeoutId: number | undefined
    try {
      const supabase = createClient()
      const authResult = await Promise.race([
        supabase.auth.signInWithPassword({ email: email.trim(), password }),
        new Promise<never>((_, reject) => {
          timeoutId = window.setTimeout(() => reject(new Error('Authentication request timed out')), 15000)
        }),
      ])
      if (authResult.error || !authResult.data?.session) {
        setError(authResult.error?.message ? t.login_error : 'Login session မရရှိပါ။ ပြန်ကြိုးစားပါ။')
        return
      }
      // Re-establish the authenticated session on the same origin so the
      // server writes the Supabase SSR cookies before protected navigation.
      const persistResponse = await fetch('/api/auth/session', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        credentials: 'same-origin',
        cache: 'no-store',
        body: JSON.stringify({
          accessToken: authResult.data.session.access_token,
          refreshToken: authResult.data.session.refresh_token,
        }),
      })
      const persistData = await persistResponse.json().catch(() => null)
      if (!persistResponse.ok || !persistData?.success) {
        await supabase.auth.signOut()
        setError(persistData?.error || 'Secure session မတည်ဆောက်နိုင်ပါ။ ပြန်ကြိုးစားပါ။')
        return
      }

      localStorage.removeItem('pin_lock_active')
      localStorage.setItem('last_login_time', Date.now().toString())
      window.location.assign('/dashboard')
    } catch (error) {
      console.error('[AdminLogin] authentication failed:', error)
      setError('Login မအောင်မြင်ပါ။ အင်တာနက်ချိတ်ဆက်မှုကို စစ်ဆေးပြီး ပြန်ကြိုးစားပါ။')
    } finally {
      if (timeoutId !== undefined) window.clearTimeout(timeoutId)
      setLoading(false)
    }
  }

  return (
    <div style={{
      minHeight: '100vh',
      display: 'flex',
      alignItems: 'center',
      justifyContent: 'center',
      background: 'linear-gradient(135deg, #f8fafc 0%, #e2e8f0 100%)',
      fontFamily: 'Inter, system-ui, sans-serif',
    }}>
      <div style={{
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
    </div>
  )
}
