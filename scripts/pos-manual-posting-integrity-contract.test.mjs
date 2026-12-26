import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const migration = readFileSync('supabase/migrations/20261227020000_pos_manual_posting_integrity_guard.sql', 'utf8')
const fixture = readFileSync('supabase/tests/pos_manual_posting_integrity_fixture.sql', 'utf8')
const runtime = readFileSync('supabase/tests/pos_manual_posting_integrity_runtime.sql', 'utf8')

test('posting integrity is source-scoped and legacy-safe', () => {
  assert.match(migration, /ADD COLUMN IF NOT EXISTS posting_source text/i)
  assert.match(migration, /posting_source IS NULL OR posting_source IN \('pos_sale','manual_ar'\)/i)
  assert.match(migration, /New posted transactions require posting_source/i)
  assert.doesNotMatch(migration, /UPDATE public\.transactions\s+SET\s+posting_source/i)
  assert.match(migration, /posting_source IS NULL THEN\s+RETURN; -- Preserve legacy rows/i)
})

test('all transaction-creation RPCs are patched fail-closed and idempotently', () => {
  for (const signature of [
    'public.rpc_post_pos_sale_from_draft(uuid,text,jsonb)',
    'public.rpc_record_sale(uuid,uuid,uuid,jsonb,text,numeric)',
    'public.rpc_create_manual_ar(text,uuid,numeric,date,text)',
  ]) assert.ok(migration.includes(signature), `missing writer: ${signature}`)
  assert.match(migration, /v_old_count=1 AND v_new_count=0/)
  assert.match(migration, /v_old_count=0 AND v_new_count=1/)
  assert.match(migration, /Posting writer patch is ambiguous or already drifted/)
})

test('commit-time validation covers transaction, item and ledger mutations', () => {
  for (const trigger of [
    'trg_validate_posted_transaction',
    'trg_validate_posted_transaction_items',
    'trg_validate_posted_transaction_ledger',
  ]) {
    assert.ok(migration.includes(trigger), `missing deferred trigger: ${trigger}`)
  }
  assert.equal((migration.match(/DEFERRABLE INITIALLY DEFERRED/g) || []).length, 3)
  assert.match(migration, /FOR UPDATE/)
  assert.match(migration, /cross-tenant or unlinked original ledger rows/)
})

test('POS and Manual AR semantics remain distinct', () => {
  assert.match(migration, /v_tx\.posting_source = 'pos_sale'/)
  assert.match(migration, /v_tx\.posting_source = 'manual_ar'/)
  assert.match(migration, /v_item_count = 0 OR v_ledger_count <> 2/)
  assert.match(migration, /v_cogs_debit <> v_item_cogs/)
  const validator = migration.slice(migration.indexOf('CREATE OR REPLACE FUNCTION public.fn_assert_posted_transaction_integrity'), migration.indexOf('CREATE OR REPLACE FUNCTION public.fn_guard_posting_source'))
  assert.doesNotMatch(validator, /amount_received/)
})

test('runtime fixture covers legacy, AR payments, reversal, bypass and deferred rollback', () => {
  for (const evidence of [
    'Pre-existing legacy posted row',
    'rpc_post_pos_sale_from_draft',
    'rpc_record_sale',
    'rpc_create_manual_ar',
  ]) assert.ok(fixture.includes(evidence), `fixture missing: ${evidence}`)
  for (const evidence of [
    'Posted NULL-source bypass',
    'Deferred missing-item integrity guard',
    'Manual AR journal',
    'AR payment',
    'POS reversal',
    'Cross-tenant ledger row',
    'posting_source mutation',\n    'Posted financial header mutation',\n    'Cross-company POS product reference',\n    'service_role direct posted NULL-source insert',\n    'Finalized POS item mutation',\n    'Finalized POS item append',\n    'Finalized original ledger append',
  ]) assert.ok(runtime.includes(evidence), `runtime missing: ${evidence}`)
})
