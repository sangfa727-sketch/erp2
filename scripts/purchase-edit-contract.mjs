import { readFileSync } from 'node:fs'

const page = readFileSync('src/app/purchases/page.tsx', 'utf8')
const migration = readFileSync('supabase/migrations/20261203024154_link_purchase_orders_to_partial_grn.sql', 'utf8')
const permissionMigration = readFileSync('supabase/migrations/20261208144531_allow_purchase_permission_for_inline_products.sql', 'utf8')
const contactsRlsMigration = readFileSync('supabase/migrations/20261208144537_hide_soft_deleted_contacts_from_authenticated_reads.sql', 'utf8')
const contactsRlsTest = readFileSync('supabase/tests/contacts_soft_delete_rls_contract.sql', 'utf8')
const suppliersPage = readFileSync('src/app/suppliers/page.tsx', 'utf8')
const customersPage = readFileSync('src/app/customers/page.tsx', 'utf8')
const salesReturnPage = readFileSync('src/app/sales-return/page.tsx', 'utf8')
const arPage = readFileSync('src/app/finance/ar/page.tsx', 'utf8')
const aiExecute = readFileSync('src/app/api/ai/execute/route.ts', 'utf8')
const voiceCommitSale = readFileSync('src/app/api/voice/commit-sale/route.ts', 'utf8')
const voiceGeminiSale = readFileSync('src/app/api/voice/gemini-sale/route.ts', 'utf8')
const supportMessage = readFileSync('src/app/api/support/message/route.ts', 'utf8')
const appShell = readFileSync('src/components/layout/AppShell.tsx', 'utf8')
const workspaceLayout = readFileSync('src/components/layout/AppLayout.tsx', 'utf8')
const erpModal = readFileSync('src/components/ui/ERPModal.tsx', 'utf8')
const modalCss = readFileSync('src/app/globals.css', 'utf8')
const confirmModal = readFileSync('src/components/ui/ConfirmModal.tsx', 'utf8')
const crudModalPaths = ['src/app/purchases/page.tsx','src/app/damaged-stock/page.tsx','src/app/suppliers/page.tsx','src/app/customers/page.tsx','src/app/employees/page.tsx','src/app/shipments/page.tsx','src/app/inventory/page.tsx','src/app/grn/page.tsx','src/app/expenses/page.tsx','src/app/finance/ar/page.tsx','src/app/finance/ap/page.tsx','src/app/sales-return/page.tsx','src/app/finance/bank-accounts/page.tsx','src/app/admin/products/page.tsx','src/app/settings/page.tsx']
const crudModalSources = crudModalPaths.map(path => readFileSync(path, 'utf8'))

const checks = [
  ['edit mode captures the existing purchase id', page.includes("const purchaseId = saveMode === 'edit' ? editingPurchaseId : null") && page.includes("setEditingPurchaseId(p.id)")],
  ['edit with missing id is blocked before RPC', page.includes("saveMode === 'edit' && !purchaseId") && page.indexOf("saveMode === 'edit' && !purchaseId") < page.indexOf("supabase.rpc('rpc_save_purchase_draft_currency_v1'")],
  ['RPC receives captured id rather than modal fallback', page.includes('p_purchase_id:purchaseId')],
  ['edit response must preserve original purchase id', page.includes("saveMode === 'edit' && data.purchase_id !== purchaseId")],
  ['add flow clears stale edit identity', page.includes('setEditingPurchaseId(null)')],
  ['rapid duplicate submits are guarded', page.includes('saveInFlightRef.current') && page.includes('saveInFlightRef.current = false')],
  ['partial prepayment remains in cash mode on edit', page.includes("setPayType(Number(p.amount_paid)>0?'cash':'credit')")],
  ['database RPC updates the locked existing purchase on edit', migration.includes('where p.id = p_purchase_id and p.company_id = v_company_id') && migration.includes('update public.purchases') && migration.includes('if p_purchase_id is null then')],
  ['new products in Purchase accept purchases permission consistently with RLS', permissionMigration.includes("fn_assert_manual_permission(array['products','purchases'])") && !permissionMigration.includes("fn_assert_manual_permission(array['products'])")],
  ['Purchase supplier selector uses bounded tenant-scoped lookup and filters deleted contacts', page.includes("rpc('rpc_purchase_lookup_v1'") && page.includes("p_lookup_kind: kind") && page.includes("p_contact_type: kind === 'suppliers' ? 'Supplier' : null") && readFileSync('supabase/migrations/20261222170000_purchase_bounded_lookups.sql', 'utf8').includes("not coalesce(c.is_deleted, false)")],
  ['deleted or cross-company Supplier P0001 error is actionable', page.includes("errorCode === 'P0001'") && page.includes('Supplier does not belong to the active company')],
  ['Supplier master list uses bounded server RPC and excludes deleted contacts', suppliersPage.includes("rpc('rpc_contacts_page_v1'") && suppliersPage.includes("p_contact_type: 'Supplier'") && suppliersPage.includes('p_page_size: 50') && readFileSync('supabase/migrations/20261222130000_contacts_server_pagination.sql', 'utf8').includes("not coalesce(c.is_deleted, false)")],
  ['Supplier page gates direct-route rendering and data loading by effective suppliers permission', suppliersPage.includes("usePagePermission('suppliers')") && suppliersPage.includes('if (!pageAccess.ready) return') && suppliersPage.includes('if (!pageAccess.allowed) return') && suppliersPage.includes('if (!pageAccessRef.current.ready || !pageAccessRef.current.allowed)')],
  ['Supplier page invalidates pending reads and clears supplier data when permission is revoked', suppliersPage.includes('requestGuard.invalidate()') && suppliersPage.includes('setContacts([])') && suppliersPage.includes("setConfirmState(state => ({...state, open:false}))") && suppliersPage.includes('requestGuard.isCurrent(requestId)') && suppliersPage.includes('pageAccessRef.current.allowed')],
  ['Supplier save revalidates permission after company lookup and before mutation', suppliersPage.includes('const saveRequestId = ++saveRequestRef.current') && suppliersPage.includes('saveRequestId !== saveRequestRef.current || !pageAccessRef.current.ready || !pageAccessRef.current.allowed') && suppliersPage.includes('if (saveRequestId === saveRequestRef.current) setSaving(false)')],
  ['Supplier permission loss invalidates in-flight saves', suppliersPage.includes('saveRequestRef.current += 1') && suppliersPage.includes('setSaving(false)')],
  ['Customer page gates direct-route rendering and data loading by effective customers permission', customersPage.includes("usePagePermission('customers')") && customersPage.includes('if (!pageAccess.ready) return') && customersPage.includes('if (!pageAccess.allowed) return') && customersPage.includes('if (!pageAccessRef.current.canActNow()) return')],
  ['Customer permission loss invalidates reads and saves and clears sensitive page state', customersPage.includes('requestGuard.invalidate()') && customersPage.includes('saveRequestRef.current += 1') && customersPage.includes('setContacts([])') && customersPage.includes('setModal(null)') && customersPage.includes('setConfirmState(state => ({...state, open:false}))')],
  ['Customer save revalidates permission after company lookup and before mutation', customersPage.includes('const saveRequestId = ++saveRequestRef.current') && customersPage.includes('saveRequestId !== saveRequestRef.current') && customersPage.includes('if (!pageAccessRef.current.canActNow()) { createRequestKeyRef.current = null; return }') && customersPage.includes('if (saveRequestId === saveRequestRef.current) setSaving(false)')],
  ['Customer blacklist and delete confirmations recheck permission before writes', customersPage.includes('const toggleBlacklist') && customersPage.includes('const handleDelete') && (customersPage.match(/pageAccessRef\.current\.canActNow\(\)/g) || []).length >= 8],
  ['Supplier delete uses permission-guarded tenant RPC and removes the confirmed row from UI state', suppliersPage.includes("rpc('rpc_delete_supplier_v1'") && suppliersPage.includes('if (!data?.success) throw new Error') && suppliersPage.includes('setContacts(previous => previous.filter(contact => contact.id !== id))') && suppliersPage.includes('apAccessRef.current.canActNow()')],
  ['Customer master list bypasses stale cache and uses bounded server RPC with deleted-contact exclusion', !customersPage.includes('getCache') && !customersPage.includes('setCache') && customersPage.includes("rpc('rpc_contacts_page_v1'") && customersPage.includes("p_contact_type: 'Customer'") && customersPage.includes('p_page_size: 50') && readFileSync('supabase/migrations/20261222130000_contacts_server_pagination.sql', 'utf8').includes("not coalesce(c.is_deleted, false)")],
  ['Customer delete uses permission-guarded tenant RPC and removes the confirmed row from UI state', customersPage.includes("rpc('rpc_delete_customer_v1'") && customersPage.includes('if (!data?.success) throw new Error') && customersPage.includes('setContacts(previous => previous.filter(contact => contact.id !== id))') && customersPage.includes('arAccessRef.current.canActNow()')],
  ['Sales Return customer picker excludes deleted contacts through bounded tenant-scoped lookup', salesReturnPage.includes("rpc('rpc_sales_return_lookup_v1'") && readFileSync('supabase/migrations/20261222200000_sales_return_bounded_selectors.sql', 'utf8').includes("not coalesce(c.is_deleted, false)")],
  ['AR customer picker excludes deleted contacts', arPage.includes(".eq('company_id',cid).eq('is_deleted',false).order('contact_name')")],
  ['disabled AI execution endpoint rejects requests before contact lookup or RPC execution', aiExecute.includes('status: 404') && aiExecute.includes("'Cache-Control': 'no-store'") && !aiExecute.includes('.rpc(') && !aiExecute.includes('req.json()')],
  ['Voice sale execution route is retired with non-cacheable 404', voiceCommitSale.includes('export async function POST()') && voiceCommitSale.includes('status: 404') && voiceCommitSale.includes("'Cache-Control': 'no-store'")],
  ['Voice catalog route is retired with non-cacheable 404', voiceGeminiSale.includes('export async function POST()') && voiceGeminiSale.includes('status: 404') && voiceGeminiSale.includes("'Cache-Control': 'no-store'")],
  ['retired support sender endpoint fails closed without database access', supportMessage.includes("status: 404") && supportMessage.includes("'Cache-Control': 'no-store'") && !/SUPABASE_SERVICE_ROLE_KEY|createClient\(|\.from\(|\.rpc\(|req\.json\(/.test(supportMessage)],
  ['contacts SELECT RLS replaces overlapping permissive policies and preserves tenant boundary', contactsRlsMigration.includes('from pg_policies') && contactsRlsMigration.includes("cmd = 'SELECT'") && ['contacts','products','bank_accounts'].every(table => contactsRlsMigration.includes(`create policy ${table}_select`) && contactsRlsMigration.includes('company_id = public.get_my_company_id()') && contactsRlsMigration.includes('not coalesce(is_deleted, false)'))],
  ['contacts RLS contract tests isolated tenant and deletion predicates', contactsRlsTest.includes("['contacts','products','bank_accounts']") && contactsRlsTest.includes('f0f0f0f0-f0f0-40f0-80f0-f0f0f0f0f0f0') && contactsRlsTest.includes('where company_id = %L') && contactsRlsTest.includes('is_deleted')],
  ['mobile Purchase child actions stop card expansion without making the record card a material-control', page.includes('<div key={p.id} className="rounded-xl overflow-hidden border border-line bg-surface-1">') && page.includes('<div className="p-4" onClick={()=>setExpandedId(expanded?null:p.id)}>') && !page.includes('<div key={p.id} className="material-control') && page.includes('onClick={e=>{e.stopPropagation();openEdit(p)}}') && page.includes('onClick={e=>{e.stopPropagation();handleDelete(p.id)}}')],
  ['desktop GRN action owns its own press feedback', page.includes('href="/grn" className="material-control inline-flex items-center justify-center min-h-8')],
  ['global workspace shell remains mounted around route children', appShell.includes('<PersistentShellContext.Provider value>') && appShell.includes('<WorkspaceShell>{children}</WorkspaceShell>')],
  ['workspace topbar is a non-scrolling sibling of page content', workspaceLayout.includes('className="erp-topbar flex items-center justify-between px-4 py-2 border-b flex-shrink-0 bg-surface-1 border-line min-h-12 relative z-40"') && workspaceLayout.indexOf('{/* Topbar */}') < workspaceLayout.indexOf('{/* Page content */}') && workspaceLayout.includes('className="erp-page-content relative flex-1 overflow-auto bg-canvas"')],
]
checks.push(
  ['cash payment defaults to the full live purchase total outside active field editing', page.includes("(amountPaidEditing || amountPaidTouched ? Number(amountPaid||0) : itemsTotal)") && page.includes("value={amountPaidEditing || amountPaidTouched ? amountPaid : (itemsTotal > 0 ? String(itemsTotal) : '')}")],
  ['mobile virtual-keyboard blur with null relatedTarget does not prematurely restore auto amount', page.includes('onBlur={e=>{if(e.relatedTarget)commitCashAmountEdit()}}') && page.includes('onPointerDownCapture={e=>{if(e.target!==amountPaidInputRef.current)commitCashAmountEdit()}}')],
  ['cash amount stays editable while blank and commits only on deliberate outside interaction', page.includes('const commitCashAmountEdit = () =>') && page.includes('setAmountPaidEditing(false)') && page.includes('setAmountPaidTouched(false)') && page.includes('setAmountPaidTouched(true)') && page.includes('ref={amountPaidInputRef}')],
  ['cash payment manual override is committed on blur rather than each keystroke', page.includes('onChange={e=>{const v=toEnglishNumber(e.target.value);if(/^\\d*\\.?\\d*$/.test(v))setAmountPaid(v)}}') && page.includes('setAmountPaidTouched(true)')],
  ['line item quantity, price, add and remove changes restore auto mode when payment still equals the previous full total', page.includes('const updateLines = (nextLines: LineItem[])') && page.includes('Number(amountPaid) === itemsTotal') && page.includes('setLines(prev=>prev.map(') && page.includes('updateLines(lines.filter(') && page.includes('updateLines([...lines,')],
  ['partial payment override is preserved while line totals change', page.includes('if (amountPaidTouched && Number(amountPaid) === itemsTotal)') && page.includes('setLines(nextLines)')],
  ['cash payment cannot exceed the calculated purchase total', page.includes('paidAmt > itemsTotal')],
  ['cash and remaining credit are displayed separately', page.includes('လက်ငင်းပေးချေမည့်ငွေ:') && page.includes('t.pur_balance_label')],
  ['purchase save closes immediately and refreshes in the background', page.includes('setModal(null)') && /void fetchAll\(false(?:,[^)]*)?\)/.test(page) && !page.includes('setTimeout(resolve, 500)')],
  ['shared modal host portals outside transformed page content', erpModal.includes('createPortal(') && erpModal.includes('document.body') && erpModal.includes('retainedChildren') && erpModal.includes('setRetainedChildren')],
  ['shared modal host retains content for a bounded exit transition', erpModal.includes("setPhase('closing')") && erpModal.includes('exitDuration = 150') && erpModal.includes('setMounted(false)')],
  ['shared modal host locks and restores background scroll', erpModal.includes("document.body.style.overflow = 'hidden'") && erpModal.includes('previousOverflow')],
  ['modal entrance and exit transitions respect reduced-motion settings', modalCss.includes('.erp-modal-portal.is-opening,') && modalCss.includes('.erp-modal-portal.is-closing {') && modalCss.includes('z-index: 150;') && modalCss.includes('prefers-reduced-motion: reduce') && modalCss.includes('transition: none;') && erpModal.includes("window.matchMedia('(prefers-reduced-motion: reduce)')")],
  ['confirmation dialogs use the shared portal host', /<ERPModal\s+open=\{open\}/.test(confirmModal) && confirmModal.includes('onClose={onCancel}')],
  ['all operational Add/Edit forms use the shared portal host', crudModalSources.every(source => source.includes("import ERPModal from '@/components/ui/ERPModal'") && (source.split('<ERPModal open=').length - 1) === (source.split('</ERPModal>').length - 1))],
  ['CRUD save handlers no longer wait on artificial 500-700ms timers', crudModalSources.every(source => !['setTimeout(resolve, 500)','setTimeout(resolve, 600)','setTimeout(resolve, 700)'].some(delay => source.includes(delay)))],
)
const failed = checks.filter(([, ok]) => !ok)
for (const [name, ok] of checks) process.stdout.write(`${ok ? 'PASS' : 'FAIL'} ${name}\n`)
if (failed.length) process.exit(1)
