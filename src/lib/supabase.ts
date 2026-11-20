import { createBrowserClient } from '@supabase/ssr'

// Shared auth options — explicit auto-refresh + session persistence to
// prevent JWT expired errors after tab idle / laptop sleep / long sessions.
const AUTH_OPTIONS = {
  auth: {
    autoRefreshToken: true,
    persistSession: true,
    detectSessionInUrl: true,
  },
}

export function createClient() {
  return createBrowserClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!,
    AUTH_OPTIONS,
  )
}

// Staff and admin sessions both use Supabase Auth. PostgreSQL derives tenant
// scope from auth.uid(); localStorage values are never sent as authorization context.
export async function createStaffClient() {
  return createClient()
}

export async function createAutoClient() {
  return createClient()
}
