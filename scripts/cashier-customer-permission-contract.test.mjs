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

test('Customer create and edit revalidate after company lookup and before writes', () => {
  const save = page.slice(page.indexOf('const handleSave = async'), page.indexOf('const toggleBlacklist'))
  assert.match(save, /const cid = await getCompanyId\(\)[\s\S]*?pageAccessRef\.current\.canActNow\(\)/)
  assert.match(save, /supabase\.from\('contacts'\)\.update\(financePayload\)/)
  assert.match(save, /supabase\.rpc\('rpc_create_contact_v1'/)
  assert.match(save, /supabase\.rpc\('rpc_create_customer_profile_v1'/)
  assert.match(save, /supabase\.rpc\('rpc_update_customer_profile_v1'/)
  assert.match(save, /arAccessRef\.current\.canActNow\(\)/)
  assert.ok((save.match(/pageAccessRef\.current\.canActNow\(\)/g) || []).length >= 4)
  assert.match(page, /createRequestKeyRef\.current = null/)
})

test('Blacklist updates revalidate after confirmation and immediately before mutation', () => {
  const section = page.slice(page.indexOf('const toggleBlacklist'), page.indexOf('const handleDelete'))
  assert.match(section, /showConfirm\([\s\S]*?async \(\) => \{[\s\S]*?pageAccessRef\.current\.canActNow\(\)/)
  assert.match(section, /if \(!pageAccessRef\.current\.canActNow\(\) \|\| !arAccessRef\.current\.canActNow\(\)\) return\s+const \{ error \} = await supabase\.from\('contacts'\)\.update\(\{ is_blacklisted:/)
})

test('Customer soft-delete revalidates after confirmation and before mutation', () => {
  const section = page.slice(page.indexOf('const handleDelete'), page.indexOf('const filtered'))
  assert.match(section, /showConfirm\([\s\S]*?async \(\) => \{[\s\S]*?pageAccessRef\.current\.canActNow\(\)/)
  assert.match(section, /if \(!pageAccessRef\.current\.canActNow\(\) \|\| !arAccessRef\.current\.canActNow\(\)\) return\s+const \{ data, error \} = await supabase\.from\('contacts'\)\.update\(\{ is_deleted: true \}\)/)
})

test('Add and edit entry points cannot open a mutation modal after permission revocation', () => {
  assert.match(page, /onClick=\{\(\) => \{ if \(!pageAccessRef\.current\.canActNow\(\)\) return;/)
  assert.match(page, /onClick=\{\(\) => \{ if \(pageAccessRef\.current\.canActNow\(\)\) setModal\(\{\.\.\.c\}\) \}\}/)
})
