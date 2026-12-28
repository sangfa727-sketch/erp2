import fs from 'node:fs';
import assert from 'node:assert/strict';

const page = fs.readFileSync('src/app/pos/page.tsx', 'utf8');
const receipt = fs.readFileSync('src/app/pos/receipt/page.tsx', 'utf8');
const idempotencyMigration = fs.readFileSync('supabase/migrations/20261228110000_pos_idempotency_auth_owner.sql', 'utf8');
const replayRuntime = fs.readFileSync('supabase/tests/pos_idempotent_replay_runtime.sql', 'utf8');

assert.match(page, /usePagePermission\('pos'\)/, 'POS route must check the POS page permission');
assert.match(page, /if \(!pageAccess\.ready\)[\s\S]*?POS လုပ်ပိုင်ခွင့် စစ်ဆေးနေပါသည်/, 'POS route must fail closed while permission is pending');
assert.match(page, /if \(!pageAccess\.allowed\)[\s\S]*?POS အသုံးပြုရန် သက်ဆိုင်ရာ Permission မရှိပါ/, 'POS route must render denied UI without mounting POS children');

const accessGate = page.indexOf('if (!pageAccess.allowed)');
for (const child of [/<ProductGrid\s/, /<Cart\s/, /<PaymentModal\s/]) {
  const match = page.match(child);
  assert.ok(accessGate >= 0 && match && match.index > accessGate, String(child) + ' must only mount after the permission gate');
}

assert.match(page, /pageAccessRef\.current = pageAccess/, 'async callbacks must read the latest permission state');
for (const handler of ['handleAddToCart', 'handleRemoveFromCart', 'handleUpdatePrice', 'handleUpdateQuantity', 'handleCheckout', 'handleConfirmPayment']) {
  const start = page.indexOf('const ' + handler);
  assert.ok(start >= 0, handler + ' must exist');
  const body = page.slice(start, start + 700);
  assert.match(body, /pageAccessRef\.current\.ready \|\| !pageAccessRef\.current\.allowed/, handler + ' must reject late calls after permission loss');
}

assert.match(page, /setCartItems\(\[\]\)/, 'permission loss must clear cart data');
assert.match(page, /setShowPaymentModal\(false\)/, 'permission loss must close the payment modal');

assert.match(page, /auth_user_id: posAuthUserId/, 'pending POS idempotency fingerprint must be bound to the submitting Auth user');
assert.match(idempotencyMigration, /ADD COLUMN IF NOT EXISTS actor_auth_user_id uuid;/, 'POS idempotency actor column must be available');
assert.match(idempotencyMigration, /NEW\.actor_auth_user_id := auth\.uid\(\)/, 'new POS idempotency claims must capture the authenticated actor');
assert.match(idempotencyMigration, /v_actor_auth_user_id is distinct from auth\.uid\(\)/, 'POS replay must reject a different authenticated actor');
assert.match(idempotencyMigration, /Row count is intentionally not fixed: zero-value account legs are absent/, 'POS replay must preserve zero-value ledger compatibility');
assert.doesNotMatch(idempotencyMigration, /v_ledger_count < 5/, 'POS replay must not impose a fixed minimum ledger row count');
assert.match(idempotencyMigration, /staff_profile\.auth_user_id = auth\.uid\(\)::text[\s\S]*?staff_profile\.company_id = v_company/, 'receipt recovery must accept any active same-user profile in the active company');
assert.match(replayRuntime, /Receipt recovery failed for a user with multiple active profiles/, 'PostgreSQL runtime test must cover multiple active profiles for one Auth user');
assert.match(idempotencyMigration, /CREATE OR REPLACE FUNCTION public\.rpc_get_pos_receipt_v1/, 'POS must expose a dedicated receipt recovery read RPC');
assert.match(idempotencyMigration, /SELECT ik\.actor_auth_user_id INTO v_actor_auth_user_id[\s\S]*?IF v_actor_auth_user_id IS DISTINCT FROM auth\.uid\(\)/i, 'receipt recovery must load and enforce the original Auth actor');
assert.match(idempotencyMigration, /GRANT EXECUTE ON FUNCTION public\.rpc_get_pos_receipt_v1\(uuid\)[\s\S]*?TO authenticated/i, 'receipt recovery RPC must be authenticated-only');
assert.match(page, /localStorage\.setItem\(\`pos_pending_receipt:\$\{posAuthUserId\}:\$\{posCompanyId\}\`/, 'POS must persist a Staff/company-scoped receipt recovery pointer before posting');
assert.doesNotMatch(page, /localStorage\.removeItem\('pos_pending_receipt'\)/, 'successful local receipt finalization must retain the owner-scoped recovery pointer');
assert.match(receipt, /rpc_get_pos_receipt_v1/, 'receipt route must recover committed receipt data from the server');
assert.match(receipt, /recovered\?\.status === 'NOT_FOUND'[\s\S]*?posting transaction may still be uncommitted/, 'receipt recovery must retain the pointer while a POS transaction may still be committing');
assert.match(receipt, /pending\?\.authUserId === user\.id[\s\S]*?pending\?\.companyId === companyId/, 'receipt recovery must require the same Auth user and company');
assert.match(receipt, /pos_pending_receipt:\$\{user\.id\}:\$\{companyId\}/, 'receipt page must read only the current Staff/company recovery pointer');
assert.match(replayRuntime, /Different authenticated user unexpectedly replayed a POS key/, 'PostgreSQL runtime test must reject cross-user replay');
assert.match(replayRuntime, /Different authenticated user unexpectedly recovered a POS receipt/, 'PostgreSQL runtime test must reject cross-user receipt recovery');
assert.match(replayRuntime, /Auth-scoped POS receipt recovery returned invalid data/, 'PostgreSQL runtime test must validate recovered receipt fields');
assert.match(replayRuntime, /Trusted service-role POS posting regressed/, 'PostgreSQL runtime test must preserve trusted service-role POS posting');
assert.match(replayRuntime, /Trusted service-role POS retry duplicated financial or stock effects/, 'PostgreSQL runtime test must preserve trusted service-role duplicate retry behavior');
assert.match(page, /authUserId: posAuthUserId/, 'POS receipt must be bound to the authenticated checkout user');
assert.match(page, /companyId: posCompanyId/, 'POS receipt must be bound to the active company');
assert.match(receipt, /usePagePermission\('pos'\)/, 'receipt route must require POS permission');
assert.match(receipt, /if \(!pageAccess\.ready\) return[\s\S]*?localStorage\.getItem\('pos_last_receipt'\)/, 'receipt data must not be read before permission is ready');
assert.match(receipt, /if \(!pageAccess\.allowed\)[\s\S]*?Receipt ကြည့်ရန် POS Permission မရှိပါ/, 'receipt route must deny users without POS permission');
assert.match(receipt, /value\.authUserId !== user\.id/, 'receipt must reject data belonging to another Auth user');
assert.match(receipt, /value\.companyId !== companyId/, 'receipt must reject data belonging to another company');
assert.match(receipt, /if \(!user\?\.id \|\| !companyId\)[\s\S]*?setReceiptLoading\(false\)/, 'receipt must preserve local data when identity context is temporarily unavailable');
assert.match(receipt, /onAuthStateChange\(event[\s\S]*?setReceipt\(null\)/, 'receipt view must clear immediately on account changes');
assert.match(receipt, /setAuthRevision\(revision => revision \+ 1\)/, 'receipt must reload identity validation after auth changes');
assert.match(receipt, /\[pageAccess\.ready, pageAccess\.allowed, authRevision\]/, 'receipt loader must rerun after auth identity changes');
assert.match(receipt, /if \(receiptLoading\)[\s\S]*?if \(!receipt\)/, 'receipt empty state must wait for identity validation to finish');
console.log('POS page permission source contract: passed');
