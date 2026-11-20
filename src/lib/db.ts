import { createClient } from '@/lib/supabase'

// Tenant authorization is resolved by PostgreSQL from auth.uid() and RLS.
export async function getDb() {
  return createClient()
}
