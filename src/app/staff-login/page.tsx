'use client'
import { useEffect, useState, useCallback, useRef } from 'react'
import { useI18n } from '@/lib/i18n'
import { Building2 } from 'lucide-react'
import Image from 'next/image'
import Button from '@/components/ui/Button'

const COMPANY_EMAIL_KEY = 'staff_company_email'
const COMPANY_NAME_KEY = 'staff_company_name'

export default function StaffLoginPage() {
  const loginInFlight = useRef(false)
  const { t } = useI18n()

  useEffect(() => {
    // P2: staff login follows the saved theme instead of forcing light mode.
    document.body.classList.add('auth-page')
    return () => {
      document.body.classList.remove('auth-page')
    }
  }, [])

  const [step, setStep] = useState<'email' | 'login'>('email')
  const [adminEmail, setAdminEmail] = useState('')
  const [companyName, setCompanyName] = useState('')
  const [companyLogo, setCompanyLogo] = useState('')
  const [emailError, setEmailError] = useState('')
  const [emailLoading, setEmailLoading] = useState(false)

  const [username, setUsername] = useState('')
  const [pin, setPin] = useState('')
  const [error, setError] = useState('')
  const [loading, setLoading] = useState(false)
  const [pageLoading, setPageLoading] = useState(true)

  // Login pages must render independently of remote Auth availability.
  // Protected routes are validated by middleware after a successful sign-in.
  useEffect(() => {
    localStorage.removeItem('staff_session')
    document.cookie = 'staff_session=; path=/; max-age=0'

    const savedEmail = localStorage.getItem(COMPANY_EMAIL_KEY)
    const savedName = localStorage.getItem(COMPANY_NAME_KEY)
    if (savedEmail) {
      setAdminEmail(savedEmail)
      if (savedName) setCompanyName(savedName)
      setStep('login')
    }
    setPageLoading(false)
  }, [])

  // Verify admin email → get company
  const handleEmailSubmit = async () => {
    if (!adminEmail.trim()) { setEmailError('Email ထည့်ပါ'); return }
    setEmailLoading(true)
    setEmailError('')
    try {
      const response = await fetch('/api/staff-login', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ action: 'lookup', adminEmail: adminEmail.trim().toLowerCase() }),
      })
      const compData = await response.json()
      if (!response.ok) {
        if (response.status === 404) {
          setEmailError('ဒီ Email သို့မဟုတ် Company Name နဲ့ Company မတွေ့ပါ')
        } else if (response.status === 429) {
          setEmailError(compData?.error || 'ကြိုးစားမှုများလွန်းသည်။ ခဏစောင့်ပြီး ပြန်ကြိုးစားပါ')
        } else {
          setEmailError(compData?.error || 'Login service မရရှိနိုင်ပါ။ ခဏစောင့်ပြီး ပြန်ကြိုးစားပါ')
        }
        return
      }
      if (!compData?.found) {
        setEmailError('ဒီ Email သို့မဟုတ် Company Name နဲ့ Company မတွေ့ပါ')
        return
      }

      setCompanyName(compData.companyName || '')
      setCompanyLogo(compData.logoUrl || '')
      localStorage.setItem(COMPANY_EMAIL_KEY, adminEmail.trim().toLowerCase())
      localStorage.setItem(COMPANY_NAME_KEY, compData.companyName || '')
      setStep('login')
    } catch {
      setEmailError('စစ်ဆေးမှု မအောင်မြင်ပါ။ ပြန်ကြိုးစားပါ')
    } finally {
      setEmailLoading(false)
    }
  }
  const handleLogin = useCallback(async () => {
    if (loginInFlight.current || !username.trim() || pin.length !== 4) return
    loginInFlight.current = true
    setLoading(true); setError('')

    const savedEmail = localStorage.getItem(COMPANY_EMAIL_KEY) || adminEmail
    try {
      const response = await fetch('/api/staff-login', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          action: 'login',
          adminEmail: savedEmail,
          username: username.trim(),
          pin,
        }),
      })
      const data = await response.json()
      if (!response.ok || !data?.success || !data?.tokenHash) {
        setError(data?.error || 'Username သို့မဟုတ် PIN မှားနေသည်')
        setPin(''); setLoading(false); return
      }

      // Exchange the one-time OTP on the server so Set-Cookie is returned
      // directly by this same-origin response before protected navigation.
      const sessionResponse = await fetch('/api/staff-login/session', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        credentials: 'same-origin',
        cache: 'no-store',
        body: JSON.stringify({ tokenHash: data.tokenHash }),
      })
      const sessionData = await sessionResponse.json().catch(() => null)
      if (!sessionResponse.ok || !sessionData?.success) {
        setError(sessionData?.error || 'Secure session ဖန်တီး၍မရပါ။ ပြန်ကြိုးစားပါ')
        setPin('')
        return
      }

      localStorage.removeItem('pin_lock_active')
      try {
        sessionStorage.removeItem('stailla_sidebar_ready')
        sessionStorage.removeItem('stailla_dashboard_ready')
        sessionStorage.setItem('stailla_workspace_boot', '1')
      } catch {}
      window.location.assign('/dashboard')
    } catch {
      setError('Login မအောင်မြင်ပါ။ ပြန်ကြိုးစားပါ')
      setPin('')
    } finally {
      loginInFlight.current = false
      setLoading(false)
    }
  }, [username, pin, adminEmail])

  useEffect(() => { if (pin.length === 4) handleLogin() }, [pin, handleLogin])

  const handlePinInput = (num: string) => { if (pin.length < 4) setPin(prev => prev + num) }
  const handleDelete = () => setPin(prev => prev.slice(0, -1))
  const handleClear = () => setPin('')
  const handleChangeCompany = () => {
    localStorage.removeItem(COMPANY_EMAIL_KEY)
    localStorage.removeItem(COMPANY_NAME_KEY)
    setStep('email'); setUsername(''); setPin(''); setError('')
  }

  if (pageLoading) return (
    <div className="auth-entry min-h-screen flex items-center justify-center bg-[image:var(--auth-gradient)]">
      <div className="w-8 h-8 border-4 border-blue-500 border-t-transparent rounded-full animate-spin"/>
    </div>
  )

  return (
    <div className="auth-entry min-h-screen flex flex-col items-center justify-center px-4 bg-[image:var(--auth-gradient)] font-[Inter,system-ui,sans-serif]">

      {/* Logo */}
      <div className="mb-8 text-center">
        {companyLogo ? (
          <Image src={companyLogo} alt="logo" width={64} height={64} unoptimized className="w-16 h-16 rounded-2xl object-contain mx-auto mb-3 shadow-md"/>
        ) : (
          <div className="w-16 h-16 bg-blue-600 rounded-2xl flex items-center justify-center mx-auto mb-3 shadow-md">
            <span className="text-white font-bold text-2xl">
              {companyName ? companyName.charAt(0).toUpperCase() : 'S'}
            </span>
          </div>
        )}
        <h1 className="text-2xl font-bold text-[var(--color-text)]">{companyName || 'Stillastock'}</h1>
        <p className="text-[var(--color-text-secondary)] text-sm mt-1">
          {step === 'email' ? 'Company Email ထည့်ပါ' : 'Staff Login'}
        </p>
      </div>

      <div className="auth-card bg-[var(--color-card)] border border-[var(--color-border)] rounded-3xl shadow-xl w-full max-w-sm overflow-hidden">

        {/* Step 1: Email */}
        {step === 'email' && (
          <div className="auth-panel p-8">
            <div className="mb-6">
              <label className="block text-sm font-semibold text-[var(--color-text)] mb-2">Company Email or Name</label>
              <input
                type="text"
                value={adminEmail}
                onChange={e => setAdminEmail(e.target.value)}
                onKeyDown={e => e.key === 'Enter' && handleEmailSubmit()}
                placeholder="company name or owner@company.com"
                className="w-full px-4 py-3 border-2 border-[var(--color-input-border)] bg-[var(--color-input-bg)] text-[var(--color-input-text)] rounded-xl text-sm focus:border-[var(--color-primary)] focus:outline-none transition-colors"
                autoFocus
              />
              {emailError && <p className="text-danger text-xs mt-2">{emailError}</p>}
              <p className="text-[var(--color-text-secondary)] text-xs mt-2">Company Email သို့မဟုတ် Company Name ကို ထည့်ပါ</p>
            </div>
            <Button variant="primary" size="lg" onClick={handleEmailSubmit} disabled={emailLoading || !adminEmail.trim()} className="w-full">
              {emailLoading ? (
                <span className="flex items-center justify-center gap-2">
                  <span className="w-4 h-4 border-2 border-white border-t-transparent rounded-full animate-spin"/>
                  စစ်ဆေးနေသည်...
                </span>
              ) : 'ဆက်လက်ဆောင်ရွက်မည် →'}
            </Button>
          </div>
        )}

        {/* Step 2: Username + PIN */}
        {step === 'login' && (
          <div className="auth-panel p-6">
            {/* Company badge */}
            <div className="flex items-center justify-between mb-5 px-3 py-2 rounded-xl border bg-[var(--color-info-bg)] border-[var(--color-info-border)]">
              <div className="flex items-center gap-2">
                <Building2 className="w-4 h-4 text-info" />
                <span className="text-[var(--color-info)] text-sm font-medium">{companyName || adminEmail}</span>
              </div>
              <button onClick={handleChangeCompany} className="text-xs text-[var(--color-text-secondary)] hover:text-[var(--color-danger)] transition-colors">
                ပြောင်း
              </button>
            </div>

            {/* Username */}
            <div className="mb-4">
              <label className="block text-xs font-semibold text-[var(--color-text-secondary)] mb-1.5">Username</label>
              <input
                type="text"
                value={username}
                onChange={e => setUsername(e.target.value)}
                placeholder="ဝန်ထမ်း နာမည် / Username"
                className="w-full px-4 py-2.5 border-2 border-[var(--color-input-border)] bg-[var(--color-input-bg)] text-[var(--color-input-text)] rounded-xl text-sm focus:border-[var(--color-primary)] focus:outline-none transition-colors"
                autoFocus
              />
            </div>

            {/* PIN Display */}
            <div className="mb-4">
              <label className="block text-xs font-semibold text-[var(--color-text-secondary)] mb-1.5">PIN</label>
              <div className="flex justify-center gap-3 py-3">
                {[0,1,2,3].map(i => (
                  <div key={i} className={`w-12 h-12 rounded-xl border-2 flex items-center justify-center transition-all ${
                    pin.length > i ? 'border-[var(--color-primary)] bg-[var(--color-info-bg)]' : 'border-[var(--color-border)] bg-[var(--surface-2)]'
                  }`}>
                    {pin.length > i && <div className="w-3 h-3 bg-[var(--color-primary)] rounded-full"/>}
                  </div>
                ))}
              </div>
            </div>

            {error && (
              <div className="mb-3 px-3 py-2 rounded-xl text-xs text-center border bg-[var(--color-danger-bg)] border-[var(--color-danger-border)] text-[var(--color-danger)]">
                {error}
              </div>
            )}

            {/* PIN Pad */}
            <div className="grid grid-cols-3 gap-2">
              {[1,2,3,4,5,6,7,8,9].map(n => (
                <button key={n} onClick={() => handlePinInput(n.toString())} disabled={loading}
                  className="h-12 rounded-xl bg-[var(--surface-2)] hover:bg-[var(--color-info-bg)] active:bg-[var(--color-info-bg)] active:scale-95
                    border border-[var(--color-border)] text-[var(--color-text)] font-semibold text-lg transition-all disabled:opacity-50">
                  {n}
                </button>
              ))}
              <button onClick={handleClear} disabled={loading}
                className="h-12 rounded-xl bg-[var(--surface-2)] hover:bg-[var(--color-danger-bg)] active:scale-95 border border-[var(--color-border)] text-[var(--color-text-secondary)] text-sm font-medium transition-all disabled:opacity-50">
                CLR
              </button>
              <button onClick={() => handlePinInput('0')} disabled={loading}
                className="h-12 rounded-xl bg-[var(--surface-2)] hover:bg-[var(--color-info-bg)] active:bg-[var(--color-info-bg)] active:scale-95
                  border border-[var(--color-border)] text-[var(--color-text)] font-semibold text-lg transition-all disabled:opacity-50">
                0
              </button>
              <button onClick={handleDelete} disabled={loading}
                className="h-12 rounded-xl bg-[var(--surface-2)] hover:bg-[var(--color-warning-bg)] active:scale-95 border border-[var(--color-border)] text-[var(--color-text-secondary)] text-xl transition-all disabled:opacity-50">
                ⌫
              </button>
            </div>

            {loading && (
              <div className="mt-4 flex items-center justify-center gap-2 text-[var(--color-primary)] text-sm">
                <span className="w-4 h-4 border-2 border-[var(--color-primary)] border-t-transparent rounded-full animate-spin"/>
                စစ်ဆေးနေသည်...
              </div>
            )}
          </div>
        )}
      </div>

      <p className="mt-6 text-[var(--color-text-secondary)] text-xs">Secure staff session</p>
      <a href="/login" onClick={(e:any)=>{e.preventDefault();window.location.replace("/login")}} className="mt-2 text-xs text-[var(--color-text-secondary)] hover:text-[var(--color-primary)] transition-colors">
        Admin Login →
      </a>
    </div>
  )
}
