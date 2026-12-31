import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const migration = readFileSync('supabase/migrations/20261229130000_pos_credit_control_guard.sql', 'utf8')
const payment = readFileSync('src/components/pos/PaymentModal.tsx', 'utf8')
const page = readFileSync('src/app/pos/page.tsx', 'utf8')

const replayMatch = migration.match(/\bif\s+v_replay\s+IS\s+NOT\s+NULL\b/i)
const replay = replayMatch?.index ?? -1
const customerLock = migration.indexOf('FOR UPDATE')
const creditGuard = migration.indexOf('IF v_ar > 0 THEN')
const canonicalPost = migration.indexOf('public.rpc_post_pos_sale_from_draft(p_request_id')

assert.ok(replay >= 0 && customerLock > replay, 'customer lock must run after committed replay recovery')
assert.ok(creditGuard > customerLock && canonicalPost > creditGuard, 'credit validation must run after locking and before canonical posting')
assert.match(migration, /coalesce\(c\.is_blacklisted, false\)/i)
assert.match(migration, /v_customer_blacklisted\s*then[\s\S]*?POS_CREDIT_CUSTOMER_BLACKLISTED/i)
assert.match(migration, /v_customer_credit_limit\s*>\s*0[\s\S]*?v_customer_balance\s*\+\s*v_ar\s*>\s*v_customer_credit_limit/i)
assert.match(migration, /v_paid numeric\(18,2\)/)
assert.match(migration, /v_total numeric\(18,2\)/)
assert.match(migration, /POS_CREDIT_LIMIT_INVALID/)
assert.match(migration, /v_customer_credit_limit\s*=\s*'NaN'::numeric/i, 'NaN credit limits must fail closed')
assert.match(migration, /v_customer_balance\s*=\s*'NaN'::numeric/i, 'NaN customer balances must fail closed')
assert.match(migration, /v_customer_type\s*=\s*'both'[\s\S]*?POS_CREDIT_BOTH_CUSTOMER_UNSUPPORTED/i)
assert.ok(migration.indexOf("v_customer_type = 'both'") < migration.indexOf('public.rpc_post_pos_sale_from_draft(p_request_id'), 'ambiguous Both-contact credit must be rejected before canonical posting')
assert.match(migration, /REVOKE ALL ON FUNCTION public\.rpc_post_pos_sale_from_draft_v2[\s\S]*?GRANT EXECUTE ON FUNCTION public\.rpc_post_pos_sale_from_draft_v2[\s\S]*?TO authenticated/i)

assert.doesNotMatch(payment, /\.from\(['"]contacts['"]\)\s*\.select\(['"`][^'"`]*(contact_type|is_blacklisted|credit_limit|current_balance)[^'"`]*['"`]\)/,
  'POS client must not read protected customer finance or blacklist attributes')
assert.match(payment, /Credit\/blacklist\/limit enforcement is server-authoritative/)
assert.match(page, /POS_CREDIT_CUSTOMER_BLACKLISTED\|POS_CREDIT_LIMIT_EXCEEDED\|POS_CREDIT_LIMIT_INVALID\|POS_CREDIT_BOTH_CUSTOMER_UNSUPPORTED/)
assert.match(page, /POS_CREDIT_CUSTOMER_BLACKLISTED\|POS_CREDIT_LIMIT_EXCEEDED\|POS_CREDIT_LIMIT_INVALID\|POS_CREDIT_BOTH_CUSTOMER_UNSUPPORTED/)
assert.match(page, /clearPendingRequest\('erp2:pos:pending', failedKey\)/)

console.log('POS credit-control source contract passed')
