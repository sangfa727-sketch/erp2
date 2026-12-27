'use client'

import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase'
import { getAuthProfileContext } from '@/lib/auth-profile-context'

type PagePermissionState = { ready: boolean; allowed: boolean }

/** Client-side page/data visibility guard. RLS and RPC authorization remain the security boundary. */
export function usePagePermission(permission: string): PagePermissionState {
  const [state, setState] = useState<PagePermissionState>({ ready: false, allowed: false })

  useEffect(() => {
    const supabase = createClient()
    let active = true
    let requestId = 0

    const refresh = async () => {
      const currentRequest = ++requestId
      setState({ ready: false, allowed: false })
      const context = await getAuthProfileContext(true)
      if (!active || currentRequest !== requestId) return
      const allowed = Boolean(context && (context.isOwner || context.permissions.includes('all') || context.permissions.includes(permission)))
      setState({ ready: true, allowed })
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
      window.removeEventListener('permissions-updated', onPermissionsUpdated)
      subscription.unsubscribe()
    }
  }, [permission])

  return state
}
