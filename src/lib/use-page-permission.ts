'use client'

import { useCallback, useEffect, useRef, useState } from 'react'
import { createClient } from '@/lib/supabase'
import { getAuthProfileContext } from '@/lib/auth-profile-context'

type PagePermissionState = { ready: boolean; allowed: boolean; permissions: string[] }
type PagePermissionResult = PagePermissionState & { canActNow: () => boolean }

/** Client-side page/data visibility guard. RLS and RPC authorization remain the security boundary. */
export function usePagePermission(permission: string): PagePermissionResult {
  const [state, setState] = useState<PagePermissionState>({ ready: false, allowed: false, permissions: [] })
  const accessRef = useRef(false)
  const canActNow = useCallback(() => accessRef.current, [])

  useEffect(() => {
    const supabase = createClient()
    let active = true
    let requestId = 0

    const refresh = async () => {
      const currentRequest = ++requestId
      accessRef.current = false
      setState({ ready: false, allowed: false, permissions: [] })
      const context = await getAuthProfileContext(true)
      if (!active || currentRequest !== requestId) return
      const allowed = Boolean(context && (context.isOwner || context.permissions.includes('all') || context.permissions.includes(permission)))
      accessRef.current = allowed
      setState({ ready: true, allowed, permissions: context?.permissions || [] })
    }

    const onPermissionsUpdated = () => { void refresh() }
    void refresh()
    window.addEventListener('permissions-updated', onPermissionsUpdated)
    const { data: { subscription } } = supabase.auth.onAuthStateChange((event) => {
      if (event === 'SIGNED_IN' || event === 'SIGNED_OUT' || event === 'USER_UPDATED' || event === 'PASSWORD_RECOVERY') {
        window.setTimeout(() => { if (active) void refresh() }, 0)
      }
    })

    return () => {
      active = false
      requestId += 1
      accessRef.current = false
      window.removeEventListener('permissions-updated', onPermissionsUpdated)
      subscription.unsubscribe()
    }
  }, [permission])

  return { ...state, canActNow }
}


/** Invalidates in-flight page reads when access or component lifetime changes. */
export function usePageRequestGuard() {
  const sequence = useRef(0)
  const begin = useCallback(() => ++sequence.current, [])
  const isCurrent = useCallback((requestId: number) => sequence.current === requestId, [])
  const invalidate = useCallback(() => { sequence.current += 1 }, [])
  useEffect(() => () => invalidate(), [invalidate])
  return { begin, isCurrent, invalidate }
}
