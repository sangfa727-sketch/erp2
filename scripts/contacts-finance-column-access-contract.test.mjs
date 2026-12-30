import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const migration = readFileSync('supabase/migrations/20261231150000_contacts_finance_column_access_guard.sql','utf8')
const runtime = readFileSync('supabase/tests/contacts_finance_column_access_runtime.sql','utf8')
const suppliers = readFileSync('src/app/suppliers/page.tsx','utf8')

test('contacts finance columns are not directly selectable by authenticated clients',()=>{
  assert.ok(migration.includes('REVOKE SELECT ON TABLE public.contacts FROM authenticated'))
  assert.ok(migration.includes('REVOKE UPDATE (is_blacklisted,blacklist_reason,credit_limit,credit_days)'))
  assert.ok(migration.includes('rpc_update_customer_v1'))
  assert.ok(migration.includes('rpc_update_supplier_v1'))
  assert.ok(migration.includes('CREATE OR REPLACE FUNCTION public.rpc_create_contact_v1'))
  assert.ok(migration.includes("PERFORM public.fn_assert_manual_permission(ARRAY['customers']::text[])"))
  assert.ok(migration.includes("PERFORM public.fn_assert_manual_permission(ARRAY['suppliers']::text[])"))
  assert.ok(migration.includes("PERFORM public.fn_assert_manual_permission(ARRAY['ar']::text[])"))
  assert.ok(migration.includes("PERFORM public.fn_assert_manual_permission(ARRAY['ap']::text[])"))
  assert.ok(migration.includes('REVOKE SELECT (id,company_id,contact_name,contact_type,phone,address,is_blacklisted,'))
  assert.ok(migration.includes('blacklist_reason,credit_limit,credit_days,current_balance,internal_remarks,'))
  assert.ok(migration.includes('GRANT SELECT (id,company_id,contact_name,contact_type,phone,address,internal_remarks,'))
  assert.ok(migration.includes('created_at,is_deleted) ON TABLE public.contacts TO authenticated'))
})
test('contacts finance RPC requires AR for Customers and AP for Suppliers',()=>{
  assert.ok(migration.includes('SECURITY DEFINER'))
  assert.ok(migration.includes("WHEN 'Customer' THEN public.fn_has_manual_permission(ARRAY['ar']::text[])"))
  assert.ok(migration.includes("WHEN 'Supplier' THEN public.fn_has_manual_permission(ARRAY['ap']::text[])"))
  assert.ok(migration.includes('p_company_id IS DISTINCT FROM public.get_my_company_id()'))
  assert.ok(runtime.includes('Customer-only user read contacts.current_balance directly'))
  assert.ok(runtime.includes('Supplier-only user read contacts.current_balance directly'))
  assert.ok(runtime.includes('AR-authorized Customer read model'))
  assert.ok(runtime.includes('AP-authorized Supplier read model'))
  assert.ok(runtime.includes('Customer-only user created a Customer with AR finance fields'))
  assert.ok(runtime.includes('Supplier-only user created a Supplier with AP finance fields'))
})
test('Supplier page only exposes payable UI when AP permission is active',()=>{
  assert.ok(suppliers.includes("usePagePermission('ap')"))
  assert.ok(suppliers.includes('apAccess.allowed'))
  assert.ok(suppliers.includes("rpc_update_supplier_v1"))
  const customers = readFileSync('src/app/customers/page.tsx','utf8')
  assert.ok(customers.includes("rpc_update_customer_v1"))
})
