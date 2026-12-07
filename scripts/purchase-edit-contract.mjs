import { readFileSync } from 'node:fs'

const page = readFileSync('src/app/purchases/page.tsx', 'utf8')
const migration = readFileSync('supabase/migrations/20261202120000_link_purchase_orders_to_partial_grn.sql', 'utf8')
const permissionMigration = readFileSync('supabase/migrations/20261207130000_allow_purchase_permission_for_inline_products.sql', 'utf8')
const checks = [
  ['edit mode captures the existing purchase id', page.includes("const purchaseId = saveMode === 'edit' ? editingPurchaseId : null") && page.includes("setEditingPurchaseId(p.id)")],
  ['edit with missing id is blocked before RPC', page.includes("saveMode === 'edit' && !purchaseId") && page.indexOf("saveMode === 'edit' && !purchaseId") < page.indexOf("supabase.rpc('rpc_save_purchase_draft_v2'")],
  ['RPC receives captured id rather than modal fallback', page.includes('p_purchase_id:purchaseId')],
  ['edit response must preserve original purchase id', page.includes("saveMode === 'edit' && data.purchase_id !== purchaseId")],
  ['add flow clears stale edit identity', page.includes('setEditingPurchaseId(null)')],
  ['rapid duplicate submits are guarded', page.includes('saveInFlightRef.current') && page.includes('saveInFlightRef.current = false')],
  ['partial prepayment remains in cash mode on edit', page.includes("setPayType(Number(p.amount_paid)>0?'cash':'credit')")],
  ['database RPC updates the locked existing purchase on edit', migration.includes('where p.id = p_purchase_id and p.company_id = v_company_id') && migration.includes('update public.purchases') && migration.includes('if p_purchase_id is null then')],
  ['new products in Purchase accept purchases permission consistently with RLS', permissionMigration.includes("fn_assert_manual_permission(array['products','purchases'])") && !permissionMigration.includes("fn_assert_manual_permission(array['products'])")],
  ['deleted suppliers are excluded from Purchase selector', page.includes(".eq('is_deleted',false).order('contact_name')")],
  ['deleted or cross-company Supplier P0001 error is actionable', page.includes("errorCode === 'P0001'") && page.includes('Supplier does not belong to the active company')],
]
const failed = checks.filter(([, ok]) => !ok)
for (const [name, ok] of checks) process.stdout.write(`${ok ? 'PASS' : 'FAIL'} ${name}\n`)
if (failed.length) process.exit(1)
