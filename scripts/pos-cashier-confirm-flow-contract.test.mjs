import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import test from 'node:test'

const [paymentModal, posPage] = await Promise.all([
  readFile(new URL('../src/components/pos/PaymentModal.tsx', import.meta.url), 'utf8'),
  readFile(new URL('../src/app/pos/page.tsx', import.meta.url), 'utf8'),
])

function section(source, start, end) {
  const from = source.indexOf(start)
  assert.notEqual(from, -1, `Missing source anchor: ${start}`)
  const to = source.indexOf(end, from + start.length)
  assert.notEqual(to, -1, `Missing source boundary: ${end}`)
  return source.slice(from, to)
}

const confirmModal = section(paymentModal, 'const handleConfirm = async () => {', '\n  useEffect(() => {')
const confirmPage = section(posPage, 'const handleConfirmPayment = useCallback(async (paymentData:', '\n  const totalAmount =')

test('PaymentModal blocks invalid customer, cash, bank and split inputs before callback', () => {
  for (const contract of [
    /mode === 'credit' && !customerId/,
    /mode === 'split' && !customerId/,
    /!Number\.isFinite\(cashNum\) \|\| cashNum < totalAmount/,
    /useBankTransfer && !selectedBankId/,
    /!Number\.isFinite\(splitCashNum\) \|\| splitCashNum <= 0/,
    /splitCashNum >= totalAmount/,
  ]) assert.match(confirmModal, contract)
  assert.ok(confirmModal.indexOf('await onConfirm(') > confirmModal.indexOf('splitCashNum >= totalAmount'))
})

test('PaymentModal maps cash, bank, credit and split payment components explicitly', () => {
  assert.match(confirmModal, /payments = \[\{ method: 'bank', amount: totalAmount, bankAccountId: selectedBankId \}\]/)
  assert.match(confirmModal, /payments = \[\{ method: 'cash', amount: totalAmount \}\]/)
  assert.match(confirmModal, /payments = \[\{ method: 'credit', amount: totalAmount \}\]/)
  assert.match(confirmModal, /method: splitBankId \? 'bank' : 'cash', amount: splitCashNum, bankAccountId: splitBankId \|\| undefined/)
  assert.match(confirmModal, /method: 'credit', amount: splitCredit/)
})

test('POS draft preserves payment classification, bank account and received amount', () => {
  assert.match(confirmPage, /paymentData\.paymentType === 'split' \? 'split'/)
  assert.match(confirmPage, /bankPayment\?\.bankAccountId \|\| ''/)
  assert.match(confirmPage, /const amountPaid = paymentData\.paymentType === 'credit' \? 0 : paymentData\.amountReceived/)
  assert.match(confirmPage, /payments: paymentData\.payments \|\| \[\]/)
})

test('POS request is identity/company bound and marked attempted before RPC invocation', () => {
  for (const field of ['auth_user_id: posAuthUserId', 'company_id: posCompanyId', 'items: itemsToSend', 'customer_id: finalCustomerId || null', 'payment_type: normalizedPaymentType', 'amount_paid: amountPaid', 'payments: paymentData.payments || []']) {
    assert.ok(confirmPage.includes(field), `Missing idempotency field: ${field}`)
  }
  const attempted = confirmPage.indexOf("markPendingRequestAttempted('erp2:pos:pending', requestId)")
  const rpc = confirmPage.indexOf("supabase.rpc('rpc_post_pos_sale_from_draft_v2'")
  assert.ok(attempted >= 0 && rpc > attempted, 'Request must be marked attempted before posting RPC')
})

test('POS posting response is identity revalidated and must return POSTED with transaction id', () => {
  const rpc = confirmPage.indexOf("supabase.rpc('rpc_post_pos_sale_from_draft_v2'")
  const identityCheck = confirmPage.indexOf('confirmedAuthUser?.id !== posAuthUserId || confirmedCompanyId !== posCompanyId', rpc)
  const postedCheck = confirmPage.indexOf("rpcResult?.status !== 'POSTED' || !rpcResult?.transaction_id", rpc)
  assert.ok(identityCheck > rpc)
  assert.ok(postedCheck > identityCheck)
})

test('Deterministic failures clear retry state; ambiguous failures retain the pending attempt', () => {
  assert.match(confirmPage, /clearPendingRequest\('erp2:pos:pending', failedKey\)/)
  assert.match(confirmPage, /earlier request is unresolved/i)
  assert.match(confirmPage, /ငွေရှင်းမှု အခြေအနေ မသေချာပါ။ အရောင်းမှတ်တမ်းကို စစ်ဆေးပြီး တူညီသော အရောင်းကိုသာ ပြန်ကြိုးစားပါ။/)
})

test('Receipt finalization and pending-key clearing happen only after confirmed posting', () => {
  const posted = confirmPage.indexOf("rpcResult?.status !== 'POSTED' || !rpcResult?.transaction_id")
  const receipt = confirmPage.indexOf("localStorage.setItem('pos_last_receipt'", posted)
  const clear = confirmPage.indexOf("clearPendingRequest('erp2:pos:pending', requestId)", posted)
  assert.ok(receipt > posted)
  assert.ok(clear > posted)
  assert.match(confirmPage, /sale posted but receipt finalization failed/)
})
