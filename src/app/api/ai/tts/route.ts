import { NextResponse } from 'next/server'

export const runtime = 'nodejs'
export const dynamic = 'force-dynamic'

// AI speech generation is disabled while ERP2 remains manual-first.
export async function POST() {
  return NextResponse.json(
    { ok: false, error: 'AI speech generation is currently disabled' },
    { status: 404, headers: { 'Cache-Control': 'no-store' } },
  )
}
