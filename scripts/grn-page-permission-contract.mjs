import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const page = readFileSync('src/app/grn/page.tsx', 'utf8')
const migration = readFileSync('supabase/migrations/20261227070000_enforce_module_read_permissions.sql', 'utf8')

assert.match(page, /if \(!permissionsReady\) return/, 'GRN reads must wait for permission resolution')
assert.match(page, /if \(!canViewGrn\) \{[\s\S]*?fetchRequestRef\.current \+= 1[\s\S]*?setGrns\(\[\]\)[\s\S]*?setLoading\(false\)/, 'GRN state and in-flight reads must be invalidated after permission loss')
assert.match(page, /if \(!permissionsReady\) \{[\s\S]*?role="status"[\s\S]*?\}[\s\S]*?if \(!canViewGrn\) \{[\s\S]*?role="alert"[\s\S]*?GRN Permission လိုအပ်ပါသည်။/, 'GRN page must show loading and denied states before protected content')
assert.match(migration, /rpc_grn_page_v1\([\s\S]*?fn_assert_manual_permission\(array\['grn'\]\)/, 'GRN read RPC must enforce server-side GRN permission')

console.log('GRN page permission guard source contract: passed')
