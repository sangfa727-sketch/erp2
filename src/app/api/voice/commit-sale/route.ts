import { NextResponse } from 'next/server'

export const runtime = 'nodejs'
export const dynamic = 'force-dynamic'

// Voice automation is disabled while ERP2 remains manual-first.
// This handler previously used service_role for POS posting; do not restore it
// without a separately reviewed authenticated, tenant-bound implementation.
export async function POST() {
  return NextResponse.json(
    { ok: false, error: 'Voice sale execution is currently disabled' },
    { status: 404, headers: { 'Cache-Control': 'no-store' } },
  )
}
