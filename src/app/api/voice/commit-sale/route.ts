// ============================================================================
// /api/voice/commit-sale - Execute a confirmed voice sale
// ============================================================================

import { NextRequest, NextResponse } from 'next/server'
import { createClient } from '@supabase/supabase-js'

export const runtime = 'nodejs'

function getServiceClient() {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL
  const key = process.env.SUPABASE_SERVICE_ROLE_KEY
  if (!url || !key) throw new Error('Sale service is not configured')
  return createClient(url, key, {
    auth: { persistSession: false, autoRefreshToken: false },
  })
}

export async function POST(req: NextRequest) {
  try {
    const authHeader = req.headers.get('authorization') || ''
    const token = authHeader.startsWith('Bearer ') ? authHeader.slice(7) : ''
    if (!token) {
      return NextResponse.json({ error: 'Authentication required' }, { status: 401 })
    }

    const url = process.env.NEXT_PUBLIC_SUPABASE_URL
    const anonKey = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY
    if (!url || !anonKey) {
      return NextResponse.json({ error: 'Authentication service is not configured' }, { status: 503 })
    }

    const authClient = createClient(url, anonKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    })
    const { data: { user }, error: authError } = await authClient.auth.getUser(token)
    if (authError || !user) {
      return NextResponse.json({ error: 'Invalid authentication' }, { status: 401 })
    }

    const body = await req.json()
    const { company_id, staff_id, product_id, qty, customer_id, payment_type } = body
    const quantity = Number(qty)

    if (!company_id || !product_id || !Number.isFinite(quantity) || quantity <= 0 ||
        !Number.isInteger(quantity) || quantity > 100000 ||
        !['cash', 'credit'].includes(payment_type)) {
      return NextResponse.json({ error: 'Invalid sale details' }, { status: 400 })
    }

    const sb = getServiceClient()
    const { data: profile, error: profileError } = await sb
      .from('profiles')
      .select('id, company_id')
      .eq('auth_user_id', user.id)
      .eq('is_deleted', false)
      .maybeSingle()

    if (profileError || !profile) {
      return NextResponse.json({ error: 'Authorized staff profile not found' }, { status: 403 })
    }
    if (profile.company_id !== company_id || (staff_id && profile.id !== staff_id)) {
      return NextResponse.json({ error: 'Not authorized for this company or staff identity' }, { status: 403 })
    }

    const { data: product, error: productError } = await sb
      .from('products')
      .select('id, name, unit, sale_price, company_id, current_stock, is_active')
      .eq('id', product_id)
      .eq('company_id', profile.company_id)
      .eq('is_active', true)
      .eq('is_deleted', false)
      .maybeSingle()

    if (productError || !product) {
      return NextResponse.json({ error: 'Product not found for this company' }, { status: 400 })
    }
    if (Number(product.current_stock) < quantity) {
      return NextResponse.json({ error: 'Insufficient stock', code: 'STOCK_OUT' }, { status: 400 })
    }

    if (customer_id) {
      const { data: customer, error: customerError } = await sb
        .from('contacts')
        .select('id')
        .eq('id', customer_id)
        .eq('company_id', profile.company_id)
        .in('contact_type', ['customer', 'both'])
        .eq('is_deleted', false)
        .maybeSingle()
      if (customerError || !customer) {
        return NextResponse.json({ error: 'Customer not found for this company' }, { status: 400 })
      }
    }

    // Do not trust client-supplied price; use the tenant's catalog value.
    const unitPrice = Number(product.sale_price)
    if (!Number.isFinite(unitPrice) || unitPrice <= 0) {
      return NextResponse.json({ error: 'Product price is invalid' }, { status: 400 })
    }
    const total = quantity * unitPrice
    const received = payment_type === 'cash' ? total : 0

    const { data, error } = await sb.rpc('rpc_record_sale', {
      p_company_id: profile.company_id,
      p_customer_id: customer_id || null,
      p_staff_id: profile.id,
      p_items: [{ product_id: product.id, qty: quantity, unit_price: unitPrice }],
      p_payment_type: payment_type,
      p_amount_received: received,
    })

    if (error) {
      console.error('[commit-sale] rpc error:', error.message)
      return NextResponse.json({ error: 'Failed to record sale' }, { status: 500 })
    }

    const { data: customer } = customer_id
      ? await sb.from('contacts').select('contact_name').eq('id', customer_id).eq('company_id', profile.company_id).eq('is_deleted', false).maybeSingle()
      : { data: null }
    const { data: company } = await sb
      .from('companies')
      .select('name')
      .eq('id', profile.company_id)
      .maybeSingle()

    const receipt = {
      transactionId: data.transaction_id,
      transNo: data.trans_no,
      companyName: company?.name || '',
      items: [{ name: product.name || 'ပစ္စည်း', quantity, unit: product.unit || '', unit_price: unitPrice, subtotal: total }],
      totalAmount: total,
      amountPaid: received,
      changeDue: data.change_due || 0,
      paymentType: payment_type,
      customerName: customer?.contact_name || '',
      createdAt: new Date().toISOString(),
      createdAtMs: Date.now(),
    }

    return NextResponse.json({ success: true, receipt, rpc_result: data })
  } catch (err) {
    console.error('[commit-sale] request failed:', err instanceof Error ? err.message : 'unknown')
    return NextResponse.json({ error: 'Unable to record sale' }, { status: 500 })
  }
}
