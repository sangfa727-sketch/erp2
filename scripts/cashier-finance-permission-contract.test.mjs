import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const hook = readFileSync('src/lib/use-page-permission.ts', 'utf8')
const expenses = readFileSync('src/app/expenses/page.tsx', 'utf8')
const salesReturn = readFileSync('src/app/sales-return/page.tsx', 'utf8')

test('permission refresh revokes synchronous action capability before async profile resolution', () => {
  assert.match(hook, /const accessRef = useRef\(false\)/)
  assert.match(hook, /accessRef\.current = false\s+setState\(\{ ready: false, allowed: false/)
  assert.match(hook, /accessRef\.current = allowed\s+setState\(\{ ready: true, allowed/)
  assert.match(hook, /const canActNow = useCallback\(\(\) => accessRef\.current/)
  assert.match(hook, /accessRef\.current = false/)
  assert.match(hook, /return \{ \.\.\.state, canActNow \}/)
})

test('Expense create and edit revalidate permission after asynchronous preparation and before mutation', () => {
  assert.match(expenses, /const handleSave = async \(\) => \{\s+if \(!pageAccess\.canActNow\(\)\)/)
  assert.match(expenses, /const companyId = await getCompanyId\(\)\s+if \(!pageAccess\.canActNow\(\)\)/)
  assert.match(expenses, /await getPendingRequestKey\([\s\S]*?if \(!pageAccess\.canActNow\(\)\)/)
  assert.match(expenses, /if \(!pageAccess\.canActNow\(\)\) throw new Error\('Expense permission changed before edit'\)/)
  assert.match(expenses, /if \(!pageAccess\.canActNow\(\)\) return\s+closeModal\(\)/)
})

test('Expense delete revalidates after confirmation and company lookup before issuing delete', () => {
  assert.match(expenses, /const handleDelete = \(id: string\) => \{\s+if \(!pageAccess\.canActNow\(\)\)/)
  assert.match(expenses, /const companyId = await getCompanyId\(\)\s+if \(!pageAccess\.canActNow\(\)\) throw new Error\('Expense permission changed before delete'\)[\s\S]*?from\('expenses'\)\.delete\(\)/)
})

test('Sales Return revalidates after idempotency preparation and before posting', () => {
  assert.match(salesReturn, /const save = async \(\) => \{\s+if \(!pageAccess\.ready \|\| !pageAccess\.allowed \|\| !modal \|\| saving\) return\s+if \(!pageAccess\.canActNow\(\)\) return/)
  assert.match(salesReturn, /await getPendingRequestKey\(storageKey, requestPayload\)\s+if \(!pageAccess\.canActNow\(\)\)/)
  assert.match(salesReturn, /if \(!pageAccess\.canActNow\(\)\) \{\s+discardUnsubmittedRequest\(storageKey, idempotencyKey\)/)
  assert.match(salesReturn, /rpc_record_sales_return_v2/)
})

console.log('Cashier finance permission revalidation source contract: passed')
