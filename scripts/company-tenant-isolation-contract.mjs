import fs from 'node:fs';
import assert from 'node:assert/strict';

const migration = fs.readFileSync(
  'supabase/migrations/20261201210832_enforce_manual_auth_and_tenant_isolation.sql',
  'utf8',
);

function policy(name) {
  const escaped = name.replace(/[.*+?^${}()|[\\]\\\\]/g, '\\\\$&');
  const match = migration.match(new RegExp('create\\\\s+policy\\\\s+' + escaped + '[\\\\s\\\\S]*?;', 'i'));
  assert.ok(match, `Missing production policy: ${name}`);
  return match[0].toLowerCase();
}

const currentCompany = migration.match(
  /create or replace function public\\.current_company_id\\(\\)[\\s\\S]*?\\$function\\$;/i,
)?.[0]?.toLowerCase();
assert.ok(currentCompany, 'Missing current_company_id() implementation');
assert.match(currentCompany, /auth\\.uid\\(\\)/, 'Tenant identity must derive from auth.uid()');
assert.match(currentCompany, /auth_user_id\\s*=\\s*auth\\.uid\\(\\)::text/, 'Profile must bind to authenticated identity');
assert.match(currentCompany, /is_active/, 'Inactive profiles must be excluded');
assert.match(currentCompany, /is_deleted/, 'Deleted profiles must be excluded');

const setterRevoke = migration.match(
  /revoke all on function public\\.set_staff_company\\(uuid\\) from public, anon, authenticated;/i,
)?.[0] ?? '';
const setterGrant = migration.match(
  /grant execute on function public\\.set_staff_company\\(uuid\\) to service_role;/i,
)?.[0] ?? '';
assert.ok(setterRevoke, 'Browser roles must not execute tenant setter');
assert.ok(setterGrant, 'Tenant setter must be service-role only');

const postingRevoke = migration.match(
  /revoke\\s+all\\s+on\\s+table\\s+public\\.transactions\\s*,\\s*public\\.transaction_items\\s*,\\s*public\\.ledger\\s*,[\\s\\S]*?from\\s+public\\s*,\\s*anon\\s*,\\s*authenticated\\s*;/i,
)?.[0] ?? '';
const postingReadGrant = migration.match(
  /grant\\s+select\\s+on\\s+table\\s+public\\.transactions\\s*,\\s*public\\.transaction_items\\s*,\\s*public\\.ledger\\s*,[\\s\\S]*?to\\s+authenticated\\s*;/i,
)?.[0] ?? '';
assert.ok(postingRevoke, 'Posting tables must revoke direct client writes');
assert.ok(postingReadGrant, 'Posting tables must grant authenticated read-only access');

for (const name of [
  'products_select',
  'contacts_select',
  'transactions_select',
  'ledger_select',
  'company_chart_of_accounts_select',
]) {
  assert.match(policy(name), /get_my_company_id\\(\\)/, `${name} must enforce tenant scope`);
}

const transactionItems = policy('transaction_items_select');
assert.match(transactionItems, /public\\.transactions/, 'Transaction item policy must resolve its parent transaction');
assert.match(transactionItems, /get_my_company_id\\(\\)/, 'Transaction item policy must enforce parent tenant');

for (const name of [
  'products_insert',
  'products_update',
  'contacts_insert',
  'contacts_update',
  'company_chart_of_accounts_insert',
  'company_chart_of_accounts_update',
]) {
  assert.match(policy(name), /get_my_company_id\\(\\)/, `${name} must enforce tenant scope on writes`);
  assert.match(policy(name), /with check/, `${name} must validate resulting row tenant`);
}

console.log('Company tenant-isolation source contract: production policy assertions passed');
