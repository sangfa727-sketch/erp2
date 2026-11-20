import { createClient } from '@/lib/supabase'

// Company authorization is derived by PostgreSQL from auth.uid() and RLS.
// Do not set a tenant GUC from browser-controlled localStorage.
export function getSessionCompanyId(): string | null {
  if (typeof window === 'undefined') return null
  try {
    const staffSession = localStorage.getItem('staff_session')
    if (!staffSession) return null
    const session = JSON.parse(staffSession)
    return typeof session.company_id === 'string' ? session.company_id : null
  } catch {
    return null
  }
}

export async function getDb() {
  return createClient()
}
