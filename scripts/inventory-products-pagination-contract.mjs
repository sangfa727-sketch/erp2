import fs from 'node:fs';
import assert from 'node:assert/strict';

const page = fs.readFileSync('src/app/inventory/page.tsx', 'utf8');
const migration = fs.readFileSync('supabase/migrations/20261222110000_inventory_products_server_pagination.sql', 'utf8');
const runtime = fs.readFileSync('supabase/tests/inventory_products_pagination_runtime.sql', 'utf8');

assert.match(page, /rpc\('rpc_inventory_products_page'/, 'Inventory products must load through the bounded server read model');
assert.match(page, /p_page_size: pageSize/, 'UI must pass its bounded page size to the server');
assert.match(page, /const pageSize = 50/, 'Inventory page size must remain bounded at 50');
assert.match(page, /setTimeout\(\(\) => \{ void fetchProducts\(page, search\) \}, 250\)/, 'Search requests must be debounced');
assert.match(page, /requestSequence\.current/, 'Stale inventory requests must not overwrite newer results');
assert.match(page, /lowStockCount > 0/, 'Global low-stock alert must use the server aggregate');
assert.match(page, /lowStockPreview\.map/, 'Low-stock alert must render a bounded preview');
assert.match(page, /setPage\(p => Math\.min\(totalPages, p \+ 1\)\)/, 'Next-page navigation must be bounded');
assert.doesNotMatch(page, /from\('products'\)/, 'Inventory UI must not fetch the unbounded products table directly');
assert.doesNotMatch(page, /products\.filter\(/, 'Inventory search and low-stock filtering must not scan the client product collection');

assert.match(migration, /security invoker/i, 'Read RPC must preserve caller RLS context');
assert.match(migration, /p_company_id is distinct from public\.get_my_company_id\(\)/, 'Read RPC must enforce the active company scope');
assert.match(migration, /p_page_size > 100/, 'Read RPC must cap page size');
assert.match(migration, /limit 10/, 'Low-stock preview must be bounded');
assert.match(migration, /'low_stock_count'[\s\S]*?count\(\*\)/, 'Low-stock count must be computed globally on the server');
assert.match(migration, /products_company_name_order_active_idx/, 'Stable company/name ordering index must be installed');
assert.match(migration, /position\\(v_search in lower\\(p\\.sku\\)\\)/, 'SKU substring filtering must be performed in the server read model');
assert.match(migration, /revoke all on function public\.rpc_inventory_products_page[\s\S]*?from public, anon/, 'RPC must not be executable by anonymous/public callers');
assert.match(runtime, /Cross-tenant company scope was accepted/, 'Runtime suite must test cross-tenant access rejection');
assert.match(runtime, /Case-insensitive SKU substring search failed/, 'Runtime suite must test case-insensitive SKU search');
assert.match(runtime, /Expected company-wide low stock count 2/, 'Runtime suite must verify global low-stock counts');

console.log('Inventory server pagination source contract: passed');
