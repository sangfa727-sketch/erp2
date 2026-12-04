import { getAuthProfileContext, invalidateAuthProfileContext } from '@/lib/auth-profile-context'

// Resolve tenant context from the same verified Auth/profile lookup shared by
// Sidebar and Dashboard. Never trust a browser-supplied company ID.
export async function getCompanyId(): Promise<string> {
  if (typeof window === 'undefined') return ''
  const context = await getAuthProfileContext()
  return context?.companyId || ''
}

export function clearCompanyIdCache() {
  invalidateAuthProfileContext()
}
