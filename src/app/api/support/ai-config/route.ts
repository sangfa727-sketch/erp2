import { NextResponse } from 'next/server'

// AI/support automation is disabled. Keep this handler independently closed
// so a proxy or routing regression cannot expose service-role configuration.
function retired() {
  return NextResponse.json(
    { ok: false, error: 'AI and support automation are currently disabled' },
    { status: 404, headers: { 'Cache-Control': 'no-store' } },
  )
}

export async function GET() {
  return retired()
}

export async function POST() {
  return retired()
}
