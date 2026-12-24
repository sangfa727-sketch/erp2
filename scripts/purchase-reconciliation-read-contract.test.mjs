import { readFileSync } from 'node:fs'
import assert from 'node:assert/strict'
import test from 'node:test'

const read = path => readFileSync(new URL(path, import.meta.url), 'utf8')
const migration = read('../supabase/migrations/20261225130000_purchase_reconciliation_read_rpc.sql')
const workflow = read('../.github/workflows/erp2-ci.yml')
const runtime = read('../supabase/tests/purchase_reconciliation_read_runtime.sql')

test('reconciliation read RPC is authenticated, company-scoped, permission-gated and bounded', () => {
  assert.match(migration, /security definer/i)
  assert.match(migration, /set search_path = pg_catalog, public, pg_temp/i)
  assert.match(migration, /public\.current_company_id\(\)/)
  assert.match(migration, /auth\.uid\(\)/)
  assert.match(migration, /purchase_reconciliation_prepare/)
  assert.match(migration, /purchase_reconciliation_review/)
  assert.match(migration, /p_page_size > 100/)
  assert.match(migration, /p_page::bigint/)
  assert.match(migration, /a\.company_id = v_company_id/)
  assert.match(migration, /revoke all on function[\s\S]*from public, anon, service_role/i)
  assert.match(migration, /grant execute on function[\s\S]*to authenticated/i)
  assert.match(migration, /Actor not captured/)
  assert.doesNotMatch(migration, /insert into public\.(ledger|purchases|products)/i)
  assert.doesNotMatch(migration, /update public\.(ledger|purchases|products)/i)
})

test('PostgreSQL runtime covers permissions, tenant isolation, filtering, pagination and review joins', () => {
  assert.match(runtime, /Unauthorized reconciliation read unexpectedly succeeded/)
  assert.match(runtime, /Cross-tenant annotation was returned/)
  assert.match(runtime, /Page size upper bound was not enforced/)
  assert.match(runtime, /Filtered Purchase read returned an incorrect result/)
  assert.match(runtime, /Independent reviewer attribution was not returned/)
  assert.match(runtime, /Reviewer-only permission did not allow company-scoped read/)
  assert.match(runtime, /Read RPC changed annotation history/)
  assert.match(runtime, /Read RPC changed review history/)
  assert.match(runtime, /Read RPC appended an audit event/)
  assert.match(workflow, /Purchase Reconciliation Read RPC source contract/)
  assert.match(workflow, /Purchase Reconciliation Read RPC PostgreSQL 17 runtime/)
})
