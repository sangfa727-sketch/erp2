import { readFileSync } from 'node:fs'

const page = readFileSync('src/app/damaged-stock/page.tsx', 'utf8')
const migration = readFileSync('supabase/migrations/20261216120000_damaged_supplier_return_accounting_policy_v2.sql', 'utf8').toLowerCase()

const dispatchStart = migration.indexOf('create or replace function public.rpc_return_damaged_stock_to_supplier(')
const dispatchEnd = migration.indexOf('$function$;', dispatchStart)
const dispatch = dispatchStart >= 0 && dispatchEnd > dispatchStart
  ? migration.slice(dispatchStart, dispatchEnd)
  : ''

const settlementStart = migration.indexOf('create or replace function public.rpc_update_damaged_supplier_return_v2(')
const settlementEnd = migration.indexOf('$function$;', settlementStart)
const settlement = settlementStart >= 0 && settlementEnd > settlementStart
  ? migration.slice(settlementStart, settlementEnd)
  : ''

const checks = [
  ['UI calls the quantity-aware v2 settlement RPC and never the legacy v1 RPC',
    page.includes("supabase.rpc('rpc_update_damaged_supplier_return_v2'") &&
    !page.includes("supabase.rpc('rpc_update_damaged_supplier_return_v1'")],
  ['UI sends quantity, amount, reference, and bank-account arguments explicitly',
    page.includes('p_quantity: needsQuantity ? quantity : null') &&
    page.includes('p_amount: needsAmount ? amount : null') &&
    page.includes('p_reference: returnCaseReference.trim() || null') &&
    page.includes("p_bank_account_id: returnCaseActionType === 'refund_recorded' ? returnCaseBankId : null")],
  ['UI supports quantity-specific acceptance, rejection, Credit Note, and physical receipt',
    page.includes("'accepted','credit_note_confirmed','rejected','physical_return_received'") &&
    page.includes('remainingUndecidedQuantity') &&
    page.includes('rejectedQuantity > receivedQuantity')],
  ['physical receipt requires a supporting reference in the UI',
    page.includes("['credit_note_confirmed','offset_recorded','physical_return_received'].includes(returnCaseActionType)")],
  ['legacy_review cases are read-only in refund, offset, and rejection actions',
    page.includes("item.status !== 'legacy_review'") &&
    page.includes("item.status !== 'legacy_review' && remainingUndecidedQuantity > 0")],
  ['Damaged Stock refresh revalidates tenant identity before committing the complete snapshot',
    page.includes("if (confirmedCompanyId !== initialCompanyId) throw new Error('Active company changed during Damaged Stock refresh')") &&
    page.includes('requestedCompanyId = null') && page.includes('requestedCompanyId = initialCompanyId') &&
    page.indexOf("if (confirmedCompanyId !== initialCompanyId)") < page.indexOf('setItems(damageResult.data || [])') &&
    page.indexOf("if (confirmedCompanyId !== initialCompanyId)") < page.indexOf('setSupplierReturns(returnResult.data || [])') &&
    page.indexOf("if (confirmedCompanyId !== initialCompanyId)") < page.indexOf('setBankAccounts(bankAccountsSnapshot)') &&
    page.includes('let bankAccountsSnapshot: any[] = []')],
  ['Damaged Stock refresh preserves same-tenant read snapshots but fails closed on management permissions',
    page.includes('const [loadedCompanyId, setLoadedCompanyId] = useState<string | null>(null)') &&
    page.includes('let requestedCompanyId: string | null = null') &&
    page.includes('requestedCompanyId !== loadedCompanyId') &&
    page.includes('setCanManageDamage(false)') &&
    page.includes('// Preserve same-tenant read snapshots, but fail closed on every management action.')],
  ['Credit Note UI previews the approved 5100 and 5200 cost allocation',
    page.includes('Damage Loss (5100)') && page.includes('Freight Loss (5200)')],
  ['dispatch RPC contains no ledger insert or supplier balance update',
    dispatch.length > 0 &&
    !dispatch.includes('insert into public.ledger') &&
    !dispatch.includes('update public.contacts')],
  ['dispatch records a null ledger group and declares accounting_posted false',
    /freight_loss_amount,\s*ledger_entry_group_id/.test(dispatch) &&
    dispatch.includes('v_freight_loss,null,trim(p_idempotency_key)') &&
    dispatch.includes("'accounting_posted',false")],
  ['partial Credit Note costs use cumulative rounded deltas to prevent cent drift',
    settlement.includes('v_case.credit_note_quantity+v_quantity') &&
    settlement.includes('round(v_case.credit_note_quantity*v_case.supplier_unit_cost,2)') &&
    settlement.includes('round(v_case.credit_note_quantity*v_case.landed_unit_cost,2)')],
  ['Credit Note UI preview and maximum amount use the same cumulative rounded delta as the backend',
    page.includes('const creditedBefore = Number(returnCaseAction.credit_note_quantity || 0)') &&
    page.includes('const supplierCostDelta = roundCurrency((creditedBefore + requestedQuantity) * supplierUnitCost)') &&
    page.includes('const landedValueDelta = roundCurrency((creditedBefore + requestedQuantity) * landedUnitCost)') &&
    page.includes('Number(returnCaseAction.credit_note_quantity||0)+Number(returnCaseQuantity||0)')],
  ['settlement posts the approved 2100/5100/5200/1200 journal',
    settlement.includes("'2100'") && settlement.includes("'5100'") &&
    settlement.includes("'5200'") && settlement.includes("'1200'")],
  ['settlement caps refunds and offsets against remaining confirmed Credit Note entitlement',
    settlement.includes('credit_note_amount-v_case.credit_note_refunded_amount-v_case.offset_amount')],
  ['old settlement RPC is revoked from browser roles',
    migration.includes('revoke all on function public.rpc_update_damaged_supplier_return_v1') &&
    migration.includes('from public,anon,authenticated')],
  ['physical receipt quantity is bounded by rejected quantity and evidence is mandatory',
    migration.includes('physical_return_received_quantity <= rejected_quantity') &&
    settlement.includes('physical receipt evidence reference is required')],
]

const failed = checks.filter(([, ok]) => !ok)
for (const [name, ok] of checks) process.stdout.write(`${ok ? 'PASS' : 'FAIL'} ${name}\n`)
if (failed.length) process.exit(1)
