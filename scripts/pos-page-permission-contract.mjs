import fs from 'node:fs';
import assert from 'node:assert/strict';

const page = fs.readFileSync('src/app/pos/page.tsx', 'utf8');

assert.match(page, /usePagePermission\('pos'\)/, 'POS route must check the POS page permission');
assert.match(page, /if \(!pageAccess\.ready\)[\s\S]*?POS လုပ်ပိုင်ခွင့် စစ်ဆေးနေပါသည်/, 'POS route must fail closed while permission is pending');
assert.match(page, /if \(!pageAccess\.allowed\)[\s\S]*?POS အသုံးပြုရန် သက်ဆိုင်ရာ Permission မရှိပါ/, 'POS route must render denied UI without mounting POS children');

const accessGate = page.indexOf('if (!pageAccess.allowed)');
for (const child of [/\\<ProductGrid\\s/, /\\<Cart\\s/, /\\<PaymentModal\\s/]) {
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
console.log('POS page permission source contract: passed');
