'use client'
import { useState } from 'react'
import { createClient } from '@/lib/supabase'

export function useSupabase() {
  const [supabase] = useState(() => createClient())
  return supabase
}
