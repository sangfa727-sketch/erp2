import { createClient, type SupabaseClient } from '@supabase/supabase-js'
import { NextRequest, NextResponse } from 'next/server'

let supabaseClient: SupabaseClient<any> | null = null

function getSupabase() {
  if (supabaseClient) return supabaseClient
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL
  const key = process.env.SUPABASE_SERVICE_ROLE_KEY
  if (!url || !key) throw new Error('AI configuration service is not configured')
  supabaseClient = createClient(url, key, {
    auth: { persistSession: false, autoRefreshToken: false },
  })
  return supabaseClient
}

async function requireCompanyAdmin(request: NextRequest) {
  const authorization = request.headers.get('authorization') || ''
  const match = authorization.match(/^Bearer\s+(.+)$/i)
  if (!match) return { error: NextResponse.json({ error: 'Authentication required' }, { status: 401 }) }

  const supabase = getSupabase()
  const { data: authData, error: authError } = await supabase.auth.getUser(match[1])
  if (authError || !authData.user) {
    return { error: NextResponse.json({ error: 'Invalid or expired session' }, { status: 401 }) }
  }

  const { data: profile, error: profileError } = await supabase
    .from('profiles')
    .select('id, company_id, role, is_active, is_deleted')
    .eq('auth_user_id', authData.user.id)
    .eq('is_deleted', false)
    .maybeSingle()

  if (profileError || !profile || profile.is_active !== true || !profile.company_id) {
    return { error: NextResponse.json({ error: 'Active company membership required' }, { status: 403 }) }
  }

  const role = String(profile.role || '').toLowerCase()
  if (role !== 'owner' && role !== 'admin') {
    return { error: NextResponse.json({ error: 'Administrator permission required' }, { status: 403 }) }
  }

  return { profile }
}

const CONFIG_COLUMNS = [
  'persona', 'language', 'knowledge_base', 'trigger_mode', 'business_hours',
  'is_active', 'pricing_mode', 'discount_pct_max', 'surge_pct_max',
  'pricing_note', 'telegram_bot_username',
].join(',')

export async function GET(request: NextRequest) {
  try {
    const access = await requireCompanyAdmin(request)
    if (access.error) return access.error
    const companyId = access.profile.company_id

    const [{ data: company, error: companyError }, { data: config, error }] = await Promise.all([
      getSupabase().from('companies').select('name').eq('id', companyId).maybeSingle(),
      getSupabase().from('ai_config').select(CONFIG_COLUMNS).eq('company_id', companyId).maybeSingle(),
    ])

    if (companyError || error) throw companyError || error
    if (!config) return NextResponse.json({ error: 'AI configuration not found' }, { status: 404 })

    const kb = typeof config.knowledge_base === 'string'
      ? JSON.parse(config.knowledge_base)
      : config.knowledge_base || {}
    const knowledge_text = [
      kb.shop ? `=== ဆိုင်အချက်အလက် ===\n${kb.shop}` : '',
      kb.products ? `=== ကုန်ပစ္စည်း/စျေးနှုန်း ===\n${kb.products}` : '',
      kb.policy ? `=== Policy ===\n${kb.policy}` : '',
      kb.faq ? `=== FAQ ===\n${kb.faq}` : '',
    ].filter(Boolean).join('\n\n')

    const pricing_rule = config.pricing_mode === 'fixed'
      ? 'စျေးနှုန်းသည် ERP မှ selling_price တိတိဖြစ်သည်။ negotiate မပြုလုပ်ရ။'
      : config.pricing_mode === 'discount'
      ? `ERP selling_price မှ အများဆုံး ${config.discount_pct_max}% ထိသာ လျော့ပေးနိုင်သည်။ ထိုထက်ကျော်သောတောင်းဆိုမှုတွင် "Agent ကိုဆက်သွယ်ပေးမည်" ဟုပြောရမည်။`
      : `ERP selling_price မှ အများဆုံး ${config.discount_pct_max}% ထိ လျော့၍ ${config.surge_pct_max}% ထိ တင်ရောင်းနိုင်သည်။ range ကျော်လျှင် agent ကို refer ပေးရမည်။`

    const system_prompt = `${config.persona}

${knowledge_text ? `--- သတင်းအချက်အလက် ---\n${knowledge_text}\n---` : ''}

--- စျေးနှုန်းမူဝါဒ ---
${pricing_rule}
${config.pricing_note ? `မှတ်ချက်: ${config.pricing_note}` : ''}

--- လုပ်ဆောင်ချက် ---
- Customer order ယူလိုသောအခါ product name, qty, agreed price တောင်းယူပြီး pending order တင်ပေးရမည်
- မသေချာသောအချက်တွင် agent ကို refer ပေးရမည်
- ဘာသာစကား: ${config.language}`

    return NextResponse.json({
      system_prompt,
      company_name: company?.name || '',
      config: {
        ...config,
        knowledge_base: kb,
        pricing_mode: config.pricing_mode || 'fixed',
        discount_pct_max: config.discount_pct_max || 0,
        surge_pct_max: config.surge_pct_max || 0,
        pricing_note: config.pricing_note || '',
        telegram_bot_username: config.telegram_bot_username || '',
      },
    }, { headers: { 'Cache-Control': 'private, no-store' } })
  } catch (err) {
    console.error('ai-config GET error:', err)
    return NextResponse.json({ error: 'Failed to load config' }, { status: 500 })
  }
}

export async function POST(request: NextRequest) {
  try {
    const access = await requireCompanyAdmin(request)
    if (access.error) return access.error
    const body = await request.json()
    if (!body || typeof body !== 'object' || Array.isArray(body)) {
      return NextResponse.json({ error: 'Invalid configuration payload' }, { status: 400 })
    }

    const allowed = [
      'persona', 'language', 'knowledge_base', 'trigger_mode', 'business_hours',
      'is_active', 'pricing_mode', 'discount_pct_max', 'surge_pct_max', 'pricing_note',
    ] as const
    const update: Record<string, unknown> = {}
    for (const key of allowed) {
      if (Object.prototype.hasOwnProperty.call(body, key)) update[key] = body[key]
    }
    if (Object.keys(update).length === 0) {
      return NextResponse.json({ error: 'No supported configuration fields supplied' }, { status: 400 })
    }
    if (update.persona !== undefined && typeof update.persona !== 'string') {
      return NextResponse.json({ error: 'Invalid persona' }, { status: 400 })
    }
    if (update.language !== undefined && typeof update.language !== 'string') {
      return NextResponse.json({ error: 'Invalid language' }, { status: 400 })
    }
    if (update.pricing_mode !== undefined && !['fixed', 'discount', 'flex'].includes(String(update.pricing_mode))) {
      return NextResponse.json({ error: 'Invalid pricing mode' }, { status: 400 })
    }
    for (const key of ['discount_pct_max', 'surge_pct_max'] as const) {
      if (update[key] !== undefined) {
        const value = Number(update[key])
        if (!Number.isFinite(value) || value < 0 || value > 100) {
          return NextResponse.json({ error: `Invalid ${key}` }, { status: 400 })
        }
        update[key] = value
      }
    }
    update.updated_at = new Date().toISOString()

    const { error } = await getSupabase()
      .from('ai_config')
      .update(update)
      .eq('company_id', access.profile.company_id)

    if (error) throw error
    return NextResponse.json({ ok: true }, { headers: { 'Cache-Control': 'private, no-store' } })
  } catch (err) {
    console.error('ai-config POST error:', err)
    return NextResponse.json({ error: 'Failed to save config' }, { status: 500 })
  }
}
