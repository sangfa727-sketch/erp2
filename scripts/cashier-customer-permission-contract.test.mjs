import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const page = readFileSync('src/app/customers/page.tsx', 'utf8')

test('Customer page uses the synchronous permission capability', () => {
  assert.match(page, /const pageAccess = usePagePermission\('customers'\)/)
  assert.match(page, /pageAccessRef\.current\.canActNow\(\)/)
})

test('Customer reads remain guarded and stale reads are invalidated', () => {
  assert.match(page, /if \(!pageAccessRef\.current\.canActNow\(\)\) return\s+const requestId = requestGuard\.begin\(\)/)
  assert.match(page, /requestGuard\.invalidate\(\)/)
  assert.match(page, /activeCompanyId !== cid/)
})

test('Customer create and edit revalidate and use permission-scoped RPCs', () => {
  const save = page.slice(page.indexOf('const handleSave = async'), page.indexOf('const toggleBlacklist'))
  assert.match(save, /const cid = await getCompanyId\(\)[\s\S]*?pageAccessRef\.current\.canActNow\(\)/)
  assert.doesNotMatch(save, /supabase\.from\('contacts'\)\.update/)
  assert.match(save, /supabase\.rpc\('rpc_create_contact_v1'/)
  assert.match(save, /supabase\.rpc\('rpc_create_customer_profile_v1'/)
  assert.match(save, /supabase\.rpc\('rpc_update_customer_profile_v1'/)
  assert.match(save, /supabase\.rpc\('rpc_update_customer_v1'/)
  assert.match(save, /arAccessRef\.current\.canActNow\(\)/)
  assert.ok((save.match(/pageAccessRef\.current\.canActNow\(\)/g) || []).length >= 4)
  assert.match(page, /createRequestKeyRef\.current = null/)
})

test('Blacklist updates revalidate and use the guarded finance RPC', () => {
  const section = page.slice(page.indexOf('const toggleBlacklist'), page.indexOf('const handleDelete'))
  assert.match(section, /showConfirm\([\s\S]*?async \(\) => \{[\s\S]*?pageAccessRef\.current\.canActNow\(\)/)
  assert.match(section, /supabase\.rpc\('rpc_update_customer_v1'/)
  assert.doesNotMatch(section, /supabase\.from\('contacts'\)\.update/)
})

test('Customer soft-delete revalidates and uses the guarded delete RPC', () => {
  const section = page.slice(page.indexOf('const handleDelete'), page.indexOf('const filtered'))
  assert.match(section, /showConfirm\([\s\S]*?async \(\) => \{[\s\S]*?pageAccessRef\.current\.canActNow\(\)/)
  assert.match(section, /supabase\.rpc\('rpc_delete_customer_v1'/)
  assert.doesNotMatch(section, /supabase\.from\('contacts'\)\.(update|delete)/)
})

test('Add and edit entry points cannot open a mutation modal after permission revocation', () => {
  assert.match(page, /onClick=\{\(\) => \{ if \(!pageAccessRef\.current\.canActNow\(\)\) return;/)
  assert.match(page, /onClick=\{\(\) => \{ if \(pageAccessRef\.current\.canActNow\(\)\) setModal\(\{\.\.\.c\}\) \}\}/)
})
