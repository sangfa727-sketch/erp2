import { NextResponse } from 'next/server'

// This legacy endpoint accepted a caller-supplied company_id and used a
// service-role client to post POS transactions without authenticating the
// caller. Keep it explicitly disabled until a server-verified identity and
// tenant-bound posting flow replaces it.
export async function POST() {
  return NextResponse.json(
    {
      error: 'This endpoint is disabled. Use the authenticated POS workflow.',
      code: 'ENDPOINT_RETIRED',
    },
    {
      status: 410,
      headers: {
        'Cache-Control': 'private, no-store, max-age=0',
        Pragma: 'no-cache',
      },
    },
  )
}
