import { readFileSync } from 'node:fs'
import assert from 'node:assert/strict'
import test from 'node:test'

const read = path => readFileSync(new URL(path, import.meta.url), 'utf8')
const migration = read('../supabase/migrations/20261225100000_purchase_reconciliation_annotation_foundation.sql')
const permissionMigration = read('../supabase/migrations/20261225110000_purchase_reconciliation_permissions.sql')
const settings = read('../src/app/settings/page.tsx')
const workflow = read('../.github/workflows/erp2-ci.yml')
const fixture = read('../supabase/tests/purchase_reconciliation_annotation_fixture.sql')
const runtime = read('../supabase/tests/purchase_reconciliation_annotation_runtime.sql')

test('reconciliation actions are explicit special permissions, not pages', () => {
  assert.match(settings, /purchase_reconciliation_prepare/)
  assert.match(settings, /purchase_reconciliation_review/)
  const pages = settings.slice(settings.indexOf('const ALL_PAGES = ['), settings.indexOf('export default function SettingsPage'))
  assert.doesNotMatch(pages, /purchase_reconciliation_(prepare|review)/)
  assert.match(settings, /SPECIAL_ACTION_PERMISSIONS\.map/)
})

test('Owner Admin ceiling allow-list accepts both reconciliation actions without default grants', () => {
  assert.match(permissionMigration, /pg_get_functiondef\('public\.rpc_owner_set_admin_permissions/)
  assert.match(permissionMigration, /purchase_reconciliation_prepare/)
  assert.match(permissionMigration, /purchase_reconciliation_review/)
  assert.match(permissionMigration, /raise exception 'Expected current Admin permission allow-list was not found'/)
})

test('annotation and review history are append-only and API tables are closed', () => {
  assert.match(migration, /create table public\.purchase_reconciliation_annotations/)
  assert.match(migration, /create table public\.purchase_reconciliation_reviews/)
  assert.match(migration, /enable row level security/)
  assert.match(migration, /revoke all on table public\.purchase_reconciliation_annotations[\s\S]*from public,anon,authenticated,service_role/)
  assert.match(migration, /before update or delete on public\.purchase_reconciliation_annotations/)
  assert.match(migration, /before update or delete on public\.purchase_reconciliation_reviews/)
  assert.match(migration, /before truncate on public\.purchase_reconciliation_annotations/)
  assert.match(migration, /before truncate on public\.purchase_reconciliation_reviews/)
  assert.match(migration, /supersedes_annotation_id/)
  assert.match(migration, /unique\(company_id,case_key,revision_no\)/)
})

test('prepare RPC validates trusted actor, tenant source rows, evidence, and idempotency', () => {
  assert.match(migration, /public\.current_company_id\(\)/)
  assert.match(migration, /auth\.uid\(\)/)
  assert.match(migration, /purchase_reconciliation_prepare/)
  assert.match(migration, /p\.auth_user_id=auth\.uid\(\)::text/)
  assert.match(migration, /preparer_auth_user_id uuid not null/)
  assert.match(migration, /reviewer_auth_user_id uuid not null/)
  assert.match(migration, /v_preparer_auth_user_id=v_reviewer_auth_user_id/)
  assert.match(migration, /l\.company_id=v_company_id and l\.ref_id=p_purchase_id/)
  assert.match(migration, /jsonb_typeof\(p_evidence\)='array'/)
  assert.match(migration, /pg_advisory_xact_lock/)
  assert.match(migration, /cardinality\(p_source_ledger_entry_ids\)>500/)
  assert.match(migration, /jsonb_array_length\(p_evidence\)>50/)
  assert.match(migration, /octet_length\(p_evidence::text\)>100000/)
  assert.match(migration, /extensions\.digest[\s\S]*sha256/)
  assert.match(migration, /Request ID reused with a different payload/)
  assert.match(migration, /purchase_reconciliation_prepared/)
})

test('review RPC enforces separate reviewer and immutable audit', () => {
  assert.match(migration, /purchase_reconciliation_review/)
  assert.match(migration, /v_preparer_id=v_reviewer_id/)
  assert.match(migration, /Preparer cannot review their own annotation/)
  assert.match(migration, /purchase_reconciliation_reviewed/)
  assert.match(migration, /accounting_net_effect_decision/)
  assert.match(migration, /source_group_linkage_decision/)
  assert.match(migration, /grant execute on function public\.rpc_review_purchase_reconciliation_v1\(\s*uuid,uuid,text,text,text\s*\)[\s\S]*to authenticated/)
  assert.match(migration, /revoke all on function public\.rpc_review_purchase_reconciliation_v1\(\s*uuid,uuid,text,text,text\s*\)[\s\S]*from public,anon,service_role/)
})

test('annotation workflow does not mutate or post accounting source records', () => {
  assert.doesNotMatch(migration, /insert into public\.ledger/i)
  assert.doesNotMatch(migration, /update public\.ledger/i)
  assert.doesNotMatch(migration, /delete from public\.ledger/i)
  assert.doesNotMatch(migration, /update public\.purchases/i)
  assert.doesNotMatch(migration, /update public\.products/i)
  assert.match(migration, /financial_posting_created',false/)
})

test('PostgreSQL 17 runtime covers audit rollback, idempotency, self-review, tenant and immutability', () => {
  assert.match(fixture, /create table public\.ledger/)
  assert.match(runtime, /audit failure/)
  assert.match(runtime, /Idempotent replay created a duplicate annotation/)
  assert.match(runtime, /Preparer self-review unexpectedly succeeded/)
  assert.match(runtime, /Cross-tenant review unexpectedly succeeded/)
  assert.match(runtime, /Annotation UPDATE unexpectedly succeeded/)
  assert.match(runtime, /Ledger source rows were changed/)
  assert.match(runtime, /Superseding annotation did not preserve append-only revision history/)
  assert.match(fixture, /rpc_owner_set_admin_permissions/)
  assert.match(runtime, /Owner Admin permission allow-list was not extended/)
  assert.match(workflow, /20261225110000_purchase_reconciliation_permissions\.sql/)
  assert.match(workflow, /Purchase Reconciliation Annotation PostgreSQL 17 runtime/)
})
