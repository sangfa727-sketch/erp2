'use client'
import dynamic from 'next/dynamic'
import { useEffect, useState } from 'react'
import { usePathname } from 'next/navigation'
import { createClient } from '@/lib/supabase'

// P1: the 1,800-line ChatBubble (voice + AI) is code-split — it only loads
// after the gate confirms a session on a non-public route, instead of being
// bundled into every page through the root layout.
const ChatBubble = dynamic(() => import('./ChatBubble'), { ssr: false })

const PUBLIC_ROUTES = ['/login', '/signup', '/forgot-password', '/staff-login', '/landing', '/']

export default function ChatBubbleGate() {
  const pathname = usePathname() || ''
  const [hasSession, setHasSession] = useState<boolean | null>(null)

  useEffect(() => {
    const supabase = createClient()
    supabase.auth.getSession().then(({ data: { session } }) => {
      setHasSession(!!session)
    })
    const { data: { subscription } } = supabase.auth.onAuthStateChange((_event, session) => {
      setHasSession(!!session)
    })
    return () => subscription.unsubscribe()
  }, [])

  const isPublic = PUBLIC_ROUTES.some(r => pathname === r || pathname.startsWith(r + '/'))
  if (isPublic) return null
  if (hasSession !== true) return null

  return <ChatBubble />
}
