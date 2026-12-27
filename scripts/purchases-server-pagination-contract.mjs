import fs from 'node:fs';
import assert from 'node:assert/strict';
const page=fs.readFileSync('src/app/purchases/page.tsx','utf8');
const migration=fs.readFileSync('supabase/migrations/20261222160000_purchases_server_pagination.sql','utf8');
const runtime=fs.readFileSync('supabase/tests/purchases_server_pagination_runtime.sql','utf8');
assert.match(page,/rpc\('rpc_purchases_page_v1'/);
assert.match(page,/p_page_size: 50/);
assert.match(page,/fetchRequestRef\.current/);
assert.match(page,/Purchase Search/);
assert.match(page,/Previous page/);
assert.match(page,/Next page/);
assert.doesNotMatch(page,/from\('purchases'\)\.select\('\*'/);
assert.match(migration,/security invoker/i);
assert.match(migration,/p_company_id is distinct from public\.get_my_company_id\(\)/i);
assert.match(migration,/receipt_lines/);
assert.match(migration,/revoke all on function public\.rpc_purchases_page_v1[\s\S]*?from public, anon/i);
assert.match(runtime,/Purchase item product detail missing/);
assert.match(runtime,/GRN damaged receipt detail missing/);
assert.match(runtime,/Cross tenant company accepted/);
console.log('Purchases server pagination source contract: passed');

const lookupPage = page;
const lookupMigration = fs.readFileSync('supabase/migrations/20261222170000_purchase_bounded_lookups.sql','utf8');
const lookupRuntime = fs.readFileSync('supabase/tests/purchase_bounded_lookups_runtime.sql','utf8');
assert.match(lookupPage,/rpc\('rpc_purchase_lookup_v1'/);
assert.match(lookupPage,/p_page_size: 50/);
assert.match(lookupPage,/productSearch/);
assert.match(lookupPage,/supplierSearch/);
assert.match(lookupPage,/uomSearch/);
assert.match(lookupPage,/selectedProducts/);
assert.match(lookupPage,/selectedSupplier/);
assert.match(lookupPage,/p_contact_type: kind === 'suppliers' \? 'Supplier' : null/);
assert.doesNotMatch(lookupPage,/from\('products'\)\.select\('id,name,selling_price,base_cost,stock_qty,unit'\)/);
assert.doesNotMatch(lookupPage,/from\('contacts'\)\.select\('id,contact_name,current_balance'\)/);
assert.match(lookupMigration,/security invoker/i);
assert.match(lookupMigration,/p_company_id is distinct from public\.get_my_company_id\(\)/i);
assert.match(lookupMigration,/p_page_size > 100/i);
assert.match(lookupMigration,/revoke all on function public\.rpc_purchase_lookup_v1[\s\S]*?from public, anon/i);
assert.match(lookupRuntime,/Product name search\/count mismatch/);
assert.match(lookupRuntime,/Supplier phone search mismatch/);
assert.match(lookupRuntime,/UOM bounded page\/count mismatch/);
assert.match(lookupRuntime,/Cross-tenant lookup accepted/);
console.log('Purchase bounded lookup source/runtime contract: passed');

const permissionMigration = fs.readFileSync('supabase/migrations/20261225150000_enforce_purchase_grn_read_permissions.sql','utf8');
const permissionRuntime = fs.readFileSync('supabase/tests/purchase_grn_read_permissions_runtime.sql','utf8');
const moduleReadMigration = fs.readFileSync('supabase/migrations/20261227070000_enforce_module_read_permissions.sql','utf8');
for (const [rpc, permission] of [
 ['rpc_purchases_page_v1', "array['purchases']"],
 ['rpc_purchase_lookup_v1', "array['purchases']"],
 ['rpc_grn_page_v1', "array['grn']"],
 ['rpc_grn_pending_purchases_v1', "array['grn']"],
 ['rpc_grn_pending_purchases_v1', "array['purchases']"],
 ['rpc_grn_purchase_detail_v1', "array['grn']"],
 ['rpc_grn_purchase_detail_v1', "array['purchases']"]
]) {
 const start = permissionMigration.indexOf('function public.' + rpc);
 const end = permissionMigration.indexOf('$function$;', start);
 assert.ok(start >= 0 && end > start, `Permission migration missing ${rpc}`);
 assert.ok(permissionMigration.slice(start,end).includes('fn_assert_manual_permission(' + permission + ')'), `Missing ${permission} guard for ${rpc}`);
}
for (const [rpc, signature] of [
 ['rpc_purchases_page_v1','uuid,text,integer,integer'],
 ['rpc_purchase_lookup_v1','uuid,text,text,text,integer,integer'],
 ['rpc_grn_page_v1','uuid,text,integer,integer'],
 ['rpc_grn_pending_purchases_v1','uuid,text,integer,integer'],
 ['rpc_grn_purchase_detail_v1','uuid,uuid'],
 ['rpc_shipment_purchase_lookup_v1','uuid,integer']
]) {
 assert.ok(permissionMigration.includes(`revoke all on function public.${rpc}(${signature}) from public, anon;`), `Missing PUBLIC/anon EXECUTE revoke for ${rpc}`);
 assert.ok(permissionMigration.includes(`grant execute on function public.${rpc}(${signature}) to authenticated;`), `Missing authenticated EXECUTE grant for ${rpc}`);
}
assert.match(permissionMigration,/security invoker/ig);
assert.doesNotMatch(permissionMigration, /\b(?:p|p0)\.purchase_currency_code\b/);
assert.match(permissionMigration,/to_jsonb\(p0\)->>'purchase_currency_code' = 'MMK'/);
assert.match(permissionMigration,/to_jsonb\(p\)->>'purchase_currency_code' = 'MMK'/);
assert.match(permissionMigration,/'purchase_currency_code', to_jsonb\(p\)->>'purchase_currency_code'/);
const lookupReplacement = permissionMigration.slice(permissionMigration.indexOf('function public.rpc_purchase_lookup_v1'));
assert.doesNotMatch(lookupReplacement,/current_balance/);
assert.match(lookupRuntime,/Supplier balance must not be exposed/);
for (const assertion of ['Purchase page accepted missing permission','GRN page accepted missing permission','Pending Purchase accepted without GRN permission','Purchase detail accepted without Purchase permission','Purchase and GRN read permission runtime: passed']) assert.ok(permissionRuntime.includes(assertion), `Missing permission runtime case: ${assertion}`);

const shipmentPage = fs.readFileSync('src/app/shipments/page.tsx','utf8');
assert.match(permissionMigration,/function public\.rpc_shipment_purchase_lookup_v1[\s\S]*?fn_assert_manual_permission\(array\['purchases'\]\)/i);
assert.match(permissionMigration,/revoke all on function public\.rpc_shipment_purchase_lookup_v1\(uuid,integer\)[\s\S]*?from public, anon/i);
assert.match(shipmentPage,/rpc\('rpc_shipment_purchase_lookup_v1'/);
assert.doesNotMatch(shipmentPage,/from\('purchases'\)\.select\('id,po_no'\)/);
assert.match(shipmentPage,/purchaseLookupUnavailable/);
assert.ok(permissionRuntime.includes('Shipment Purchase lookup accepted missing permission'));
assert.ok(permissionRuntime.includes('Shipment Purchase lookup authorized result mismatch'));
assert.match(moduleReadMigration,/rpc_grn_page_v1\\([\\s\\S]*?security definer/i);
assert.match(moduleReadMigration,/rpc_grn_page_v1\\([\\s\\S]*?fn_assert_manual_permission\\(array\\['grn'\\]\\)/i);
assert.match(moduleReadMigration,/rpc_shipment_purchase_lookup_v1\\([\\s\\S]*?fn_has_manual_permission\\(array\\['purchases','shipments'\\]/i);
assert.match(moduleReadMigration,/rpc_shipment_transaction_lookup_v1\\([\\s\\S]*?fn_assert_manual_permission\\(array\\['shipments'\\]\\)/i);
assert.match(moduleReadMigration,/set search_path = pg_catalog, public, pg_temp/i);
assert.match(shipmentPage,/rpc\\('rpc_shipment_transaction_lookup_v1'/);
assert.doesNotMatch(shipmentPage,/from\\('transactions'\\)/);

console.log('Purchase/GRN read permission contract: passed');
