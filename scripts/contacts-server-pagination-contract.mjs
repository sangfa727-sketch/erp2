import fs from 'node:fs';
import assert from 'node:assert/strict';

const supplier = fs.readFileSync('src/app/suppliers/page.tsx', 'utf8');
const customer = fs.readFileSync('src/app/customers/page.tsx', 'utf8');
const migration = fs.readFileSync('supabase/migrations/20261222130000_contacts_server_pagination.sql', 'utf8');
const runtime = fs.readFileSync('supabase/tests/contacts_server_pagination_runtime.sql', 'utf8');

for (const [name, page] of [['supplier', supplier], ['customer', customer]]) {
  assert.match(page, /rpc\('rpc_contacts_page_v1'/, name + ' must use the server read RPC');
  assert.match(page, /p_page_size: 50/, name + ' must request bounded pages');
  if (name === 'supplier') {
    assert.match(page, /requestGuard\.begin\(\)/, name + ' must register guarded reads');
    assert.match(page, /requestGuard\.isCurrent\(requestId\)/, name + ' must reject stale responses');
    assert.match(page, /requestGuard\.invalidate\(\)/, name + ' must invalidate reads on permission loss');
  } else {
    assert.match(page, /requestGuard\.begin\(\)/, name + ' must register guarded reads');
    assert.match(page, /requestGuard\.isCurrent\(requestId\)/, name + ' must reject stale responses');
    assert.match(page, /requestGuard\.invalidate\(\)/, name + ' must invalidate stale reads');
  }
  assert.match(page, /activeCompanyId !== cid/, name + ' must revalidate active company');
  assert.match(page, /နောက်ထပ် 50 ခု ကြည့်ရန်/, name + ' must expose incremental loading');
  assert.doesNotMatch(page, /from\('contacts'\)\.select\('\*'\)/, name + ' must not load all contacts');
  assert.doesNotMatch(page, /contacts\.filter\(/, name + ' must not filter the full directory client-side');
}
assert.match(customer, /p_blacklist_only: blacklistOnly/);
assert.match(migration, /security invoker/i);
assert.match(migration, /p_company_id is distinct from public\.get_my_company_id\(\)/i);
assert.match(migration, /p_page_size > 100/);
assert.match(migration, /p_contact_type not in \('Supplier', 'Customer'\)/);
assert.match(migration, /revoke all on function public\.rpc_contacts_page_v1[\s\S]*?from public, anon/i);
assert.match(migration, /total_balance/);
assert.match(migration, /total_with_debt/);
assert.match(runtime, /Cross-tenant company scope was accepted/);
assert.match(runtime, /Supplier second page boundary failed/);
assert.match(runtime, /Supplier blacklist filter expected 12 records/);
assert.match(runtime, /Customer pagination or summary failed/);
console.log('Supplier/customer server pagination source contract: passed');
