import { NextResponse } from 'next/server'

// Pending-order automation is disabled. Keep the route closed independently
// of the global proxy and do not accept caller-controlled tenant or order data.
export async function POST() {
  return NextResponse.json(
    { ok: false, error: 'AI and support automation are currently disabled' },
    { status: 404, headers: { 'Cache-Control': 'no-store' } },
  )
}
