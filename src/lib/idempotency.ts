type PendingRequest = {
  key: string
  fingerprint: string
  attempted: boolean
  createdAt: number
}

type PendingRequestStore = {
  version: 1
  requests: PendingRequest[]
}

const memoryStore = new Map<string, PendingRequestStore>()
const MAX_PENDING_REQUESTS = 20

function stableSerialize(value: unknown): string {
  if (value === null || typeof value !== 'object') return JSON.stringify(value) ?? 'null'
  if (Array.isArray(value)) return '[' + value.map(stableSerialize).join(',') + ']'
  const record = value as Record<string, unknown>
  const keys = Object.keys(record).filter(key => record[key] !== undefined).sort()
  return '{' + keys.map(key =>
    JSON.stringify(key) + ':' + stableSerialize(record[key])
  ).join(',') + '}'
}

async function fingerprintPayload(payload: unknown): Promise<string> {
  if (!globalThis.crypto?.subtle) {
    throw new Error('Secure request fingerprinting is unavailable. Use a modern HTTPS browser.')
  }
  const bytes = new TextEncoder().encode(stableSerialize(payload))
  const digest = await globalThis.crypto.subtle.digest('SHA-256', bytes)
  return Array.from(new Uint8Array(digest), byte => byte.toString(16).padStart(2, '0')).join('')
}

function readStore(storageKey: string): PendingRequestStore {
  try {
    const raw = sessionStorage.getItem(storageKey)
    if (raw) {
      const parsed = JSON.parse(raw)
      if (parsed?.version === 1 && Array.isArray(parsed.requests)) {
        const store = parsed as PendingRequestStore
        memoryStore.set(storageKey, store)
        return store
      }
    }
  } catch {
    // Fall back to the in-memory copy if session storage is unavailable.
  }
  return memoryStore.get(storageKey) || { version: 1, requests: [] }
}

function writeStore(storageKey: string, store: PendingRequestStore) {
  memoryStore.set(storageKey, store)
  try { sessionStorage.setItem(storageKey, JSON.stringify(store)) } catch {
    // The in-memory copy still protects retries during the current page lifetime.
  }
}

/**
 * Returns the same key only for the same canonical request payload.
 * Different drafts receive different keys; attempted requests remain available
 * for a safe retry after an ambiguous network failure or page reload.
 */
export async function getPendingRequestKey(
  storageKey: string,
  payload: unknown,
  makeKey: () => string = () => crypto.randomUUID(),
  options: { blockDifferentAttempted?: boolean } = {},
): Promise<string> {
  const fingerprint = await fingerprintPayload(payload)
  const store = readStore(storageKey)
  if (options.blockDifferentAttempted && store.requests.some(
    request => request.attempted && request.fingerprint !== fingerprint
  )) {
    throw new Error('An earlier request is unresolved; retry the exact same request before creating another.')
  }

  const existing = store.requests.find(request => request.fingerprint === fingerprint)
  if (existing) return existing.key

  const request: PendingRequest = {
    key: makeKey(),
    fingerprint,
    attempted: false,
    createdAt: Date.now(),
  }
  const requests = [...store.requests, request]
  while (requests.length > MAX_PENDING_REQUESTS) {
    const removable = requests.findIndex(item => !item.attempted)
    if (removable < 0) break
    requests.splice(removable, 1)
  }
  writeStore(storageKey, { version: 1, requests })
  return request.key
}

export function getPendingRequestCreatedAt(storageKey: string, key: string): number | null {
  const request = readStore(storageKey).requests.find(item => item.key === key)
  return request?.createdAt ?? null
}

export function markPendingRequestAttempted(storageKey: string, key: string) {
  const store = readStore(storageKey)
  const request = store.requests.find(item => item.key === key)
  if (!request) return
  request.attempted = true
  writeStore(storageKey, store)
}

export function clearPendingRequest(storageKey: string, key: string) {
  const store = readStore(storageKey)
  writeStore(storageKey, {
    version: 1,
    requests: store.requests.filter(item => item.key !== key),
  })
}

/** Cancel may discard a draft only if no network request was ever attempted. */
export function discardUnsubmittedRequest(storageKey: string, key: string | null) {
  if (!key) return
  const store = readStore(storageKey)
  const request = store.requests.find(item => item.key === key)
  if (!request || request.attempted) return
  clearPendingRequest(storageKey, key)
}
