// Simple in-memory cache with TTL
const store: Record<string, { data: any; ts: number }> = {}
const TTL = 30000 // 30 seconds

export function getCache(key: string) {
  const entry = store[key]
  if (!entry) return null
  if (Date.now() - entry.ts > TTL) { delete store[key]; return null }
  return entry.data
}

export function setCache(key: string, data: any) {
  store[key] = { data, ts: Date.now() }
}

export function clearCache(key?: string) {
  if (key) delete store[key]
  else Object.keys(store).forEach(k => delete store[k])
}

// Hook for cached supabase fetch
import { useState, useEffect } from 'react'
import { createClient } from './supabase'

export function useCachedFetch<T>(
  cacheKey: string,
  fetcher: (supabase: ReturnType<typeof createClient>) => Promise<T>,
  deps: any[] = []
) {
  const cached = getCache(cacheKey)
  const [data, setData] = useState<T | null>(cached)
  const [loading, setLoading] = useState(!cached)
  const [error, setError] = useState<Error | null>(null)
  const supabase = createClient()

  useEffect(() => {
    let cancelled = false
    const cached = getCache(cacheKey)
    if (cached) {
      setData(cached)
      setLoading(false)
      setError(null)
      // Background refresh — a stale-cache refresh must never surface an
      // error or blank the dashboard; keep the cached data on failure.
      fetcher(supabase).then(fresh => {
        if (!cancelled) { setData(fresh); setCache(cacheKey, fresh) }
      }).catch(err => {
        if (!cancelled) console.error('[useCachedFetch] background refresh failed:', err)
      })
      // A cached request is still in flight: cancel its state writes when the
      // tenant/range changes or the component unmounts.
      return () => { cancelled = true }
    }
    setLoading(true)
    setError(null)
    fetcher(supabase).then(fresh => {
      if (!cancelled) { setData(fresh); setCache(cacheKey, fresh); setLoading(false) }
    }).catch(err => {
      if (!cancelled) { setError(err instanceof Error ? err : new Error(String(err))); setLoading(false) }
    })
    return () => { cancelled = true }
  }, deps)

  const refresh = async () => {
    clearCache(cacheKey)
    setLoading(true)
    setError(null)
    try {
      const fresh = await fetcher(supabase)
      setData(fresh)
      setCache(cacheKey, fresh)
    } catch (err) {
      setError(err instanceof Error ? err : new Error(String(err)))
    } finally {
      setLoading(false)
    }
  }

  return { data, loading, refresh, error }
}
