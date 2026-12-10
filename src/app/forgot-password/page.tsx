'use client'
import { useState } from 'react'
import { createClient } from '@/lib/supabase'
import { useI18n } from '@/lib/i18n'
import Button from '@/components/ui/Button'

export default function ForgotPasswordPage() {
  const { t } = useI18n()
  const [email, setEmail] = useState('')
  const [message, setMessage] = useState('')
  const [isError, setIsError] = useState(false)
  const [loading, setLoading] = useState(false)

  const handleReset = async (e: React.FormEvent) => {
    e.preventDefault()
    if (loading) return

    setLoading(true)
    setMessage('')
    setIsError(false)

    try {
      const supabase = createClient()
      const { error } = await supabase.auth.resetPasswordForEmail(email.trim(), {
        redirectTo: `${window.location.origin}/reset-password`,
      })

      if (error) {
        setIsError(true)
        setMessage(`Error: ${error.message}`)
      } else {
        setMessage(t.reset_sent || 'If an account exists for this email, a password reset link will be sent.')
      }
    } catch (error) {
      setIsError(true)
      const message = error instanceof Error ? error.message : ''
      setMessage(
        /fetch|network|failed/i.test(message)
          ? 'Could not connect to the password service. Please check your connection and try again. If this continues, the app configuration needs to be checked.'
          : 'Unable to request a password reset right now. Please try again.',
      )
    } finally {
      setLoading(false)
    }
  }

  return (
    <div className="min-h-screen flex items-center justify-center bg-surface-3 px-4">
      <div className="bg-surface-1 p-8 rounded shadow w-full max-w-sm">
        <h1 className="text-xl font-bold text-center mb-6">{t.forgot_pwd_title}</h1>
        {message && (
          <p role="status" aria-live="polite" className={`text-sm mb-4 ${isError ? 'text-danger' : 'text-success'}`}>
            {message}
          </p>
        )}
        <form onSubmit={handleReset}>
          <div className="mb-4">
            <label htmlFor="reset-email" className="block text-sm mb-1">{t.email}</label>
            <input
              id="reset-email"
              type="email"
              autoComplete="email"
              value={email}
              onChange={e => setEmail(e.target.value)}
              className="w-full border rounded p-2"
              required
            />
          </div>
          <Button type="submit" variant="primary" size="md" disabled={loading} className="w-full">
            {loading ? t.loading : t.reset_btn}
          </Button>
        </form>
        <a href="/login" className="block text-center mt-4 text-blue-600 text-sm">{t.back_to_login}</a>
      </div>
    </div>
  )
}
