import { NextResponse } from 'next/server'

// Inbound support automation is disabled. Do not trust caller-supplied
// company/chat identifiers or expose a service-role write path if the proxy
// guard is bypassed by a future routing/configuration change.
export async function POST() {
  return NextResponse.json(
    { ok: false, error: 'AI and support automation are currently disabled' },
    { status: 404, headers: { 'Cache-Control': 'no-store' } },
  )
}
