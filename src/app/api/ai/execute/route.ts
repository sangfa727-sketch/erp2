import { NextResponse } from 'next/server'

// Defense in depth: src/proxy.ts also blocks /api/ai while AI workflows remain
// disabled. Keep this handler closed so a proxy/configuration regression cannot
// expose the legacy service-role RPC executor.
//
// Re-enabling AI requires a separately reviewed implementation with verified
// Supabase identity, server-derived company/actor context, per-action RBAC,
// tenant-scoped data validation, and database-side authorization. Do not restore
// the legacy service-role executor or simply remove this guard.
export async function POST() {
  return NextResponse.json(
    { ok: false, error: 'AI execution is currently disabled' },
    { status: 404, headers: { 'Cache-Control': 'no-store' } },
  )
}
