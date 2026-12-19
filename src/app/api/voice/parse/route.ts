import { NextResponse } from 'next/server'

export const runtime = 'nodejs'
export const dynamic = 'force-dynamic'

/**
 * Retired legacy endpoint.
 *
 * The previous implementation accepted a caller-supplied company_id and
 * queried tenant product data with the Supabase service-role key without
 * authenticating the caller. Repository-wide search found no active caller.
 * Voice POS uses the authenticated /api/voice/gemini-sale flow instead.
 */
export async function POST() {
  return NextResponse.json(
    { error: 'This legacy endpoint has been retired', code: 'ENDPOINT_RETIRED' },
    {
      status: 410,
      headers: {
        'Cache-Control': 'private, no-store, max-age=0',
        Pragma: 'no-cache',
      },
    }
  )
}
