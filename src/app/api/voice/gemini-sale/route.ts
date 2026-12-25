import { NextResponse } from 'next/server'

export const runtime = 'nodejs'
export const dynamic = 'force-dynamic'

// Voice automation is disabled while ERP2 remains manual-first.
// Keep a route-level deny in addition to src/proxy.ts so a matcher regression
// cannot expose privileged catalog access or revive voice-driven POS actions.
export async function POST() {
  return NextResponse.json(
    { ok: false, error: 'Voice automation is currently disabled' },
    { status: 404, headers: { 'Cache-Control': 'no-store' } },
  )
}
