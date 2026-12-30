import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const migration = readFileSync('supabase/migrations/20261231150000_contacts_finance_column_access_guard.sql','utf8')
const runtime = readFileSync('supabase/tests/contacts_finance_column_access_runtime.sql','utf8')
const suppliers = readFileSync('src/app/suppliers/page.tsx','utf8')

test('contacts finance columns are not directly selectable by authenticated clients',()=>{
  assert.match(migration,/REVOKE SELECT \\([\\s\\S]*is_blacklisted[\\s\\S]*credit_limit[\\s\\S]*current_balance[\\s\\S]*\\) ON TABLE public\\.contacts FROM authenticated/i)
  assert.match(migration,/REVOKE SELECT \([\s\S]*current_balance[\s\S]*credit_limit[\s\S]*is_blacklisted[\s\S]*\) ON TABLE public\.contacts FROM authenticated/i)
  assert.match(migration,/GRANT SELECT \(id,company_id,contact_name,contact_type,phone,address,internal_remarks,[\s\S]*is_deleted\) ON TABLE public\.contacts TO authenticated/i)
})
test('contacts finance RPC requires AR for Customers and AP for Suppliers',()=>{
  assert.match(migration,/SECURITY DEFINER/i)
  assert.match(migration,/WHEN 'Customer' THEN public\.fn_has_manual_permission\(ARRAY\['ar'\]/i)
  assert.match(migration,/WHEN 'Supplier' THEN public\.fn_has_manual_permission\(ARRAY\['ap'\]/i)
  assert.match(migration,/p_company_id IS DISTINCT FROM public\.get_my_company_id\(\)/i)
  assert.match(runtime,/Customer-only user read contacts\.current_balance directly/)
  assert.match(runtime,/Supplier-only user read contacts\.current_balance directly/)
  assert.match(runtime,/AR-authorized Customer read model/)
  assert.match(runtime,/AP-authorized Supplier read model/)
})
test('Supplier page only exposes payable UI when AP permission is active',()=>{
  assert.match(suppliers,/usePagePermission\('ap'\)/)
  assert.match(suppliers,/apAccess\.allowed/)
})
