'use client'
import { useState } from 'react'
import { createClient } from '@/lib/supabase'
import Button from '@/components/ui/Button'

export default function ResetPasswordPage() {
  const [password, setPassword] = useState('')
  const [confirmPassword, setConfirmPassword] = useState('')
  const [message, setMessage] = useState('')
  const [isError, setIsError] = useState(false)
  const [loading, setLoading] = useState(false)
  const [updated, setUpdated] = useState(false)

  const handleUpdate = async (e: React.FormEvent) => {
    e.preventDefault()
    if (loading) return
    if (password.length < 8) {
      setIsError(true)
      setMessage('Use a password with at least 8 characters.')
      return
    }
    if (password !== confirmPassword) {
      setIsError(true)
      setMessage('The passwords do not match.')
      return
    }

    setLoading(true)
    setMessage('')
    setIsError(false)
    try {
      const supabase = createClient()
      const { error } = await supabase.auth.updateUser({ password })
      if (error) {
        setIsError(true)
        setMessage(error.message)
      } else {
        setUpdated(true)
        setMessage('Password updated successfully. You can now sign in with your new password.')
      }
    } catch (error) {
      setIsError(true)
      const detail = error instanceof Error ? error.message : ''
      setMessage(/fetch|network|failed/i.test(detail)
        ? 'Could not connect to the password service. Check your connection and try again.'
        : 'Unable to update the password. Please open the reset link from your email and try again.')
    } finally {
      setLoading(false)
    }
  }

  return (
    <main className="min-h-screen flex items-center justify-center bg-surface-3 px-4">
      <section className="bg-surface-1 p-8 rounded shadow w-full max-w-sm">
        <h1 className="text-xl font-bold text-center mb-6">Set a new password</h1>
        {message && (
          <p role="status" aria-live="polite" className={`text-sm mb-4 ${isError ? 'text-danger' : 'text-success'}`}>
            {message}
          </p>
        )}
        {!updated && (
          <form onSubmit={handleUpdate}>
            <label htmlFor="new-password" className="block text-sm mb-1">New password</label>
            <input
              id="new-password"
              type="password"
              autoComplete="new-password"
              minLength={8}
              value={password}
              onChange={e => setPassword(e.target.value)}
              className="w-full border rounded p-2 mb-4"
              required
            />
            <label htmlFor="confirm-password" className="block text-sm mb-1">Confirm new password</label>
            <input
              id="confirm-password"
              type="password"
              autoComplete="new-password"
              minLength={8}
              value={confirmPassword}
              onChange={e => setConfirmPassword(e.target.value)}
              className="w-full border rounded p-2 mb-4"
              required
            />
            <Button type="submit" variant="primary" size="md" disabled={loading} className="w-full">
              {loading ? 'Updating…' : 'Update password'}
            </Button>
          </form>
        )}
        <a href="/login" className="block text-center mt-4 text-blue-600 text-sm">Back to login</a>
      </section>
    </main>
  )
}
