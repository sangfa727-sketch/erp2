import { readFileSync } from 'node:fs'

const page = readFileSync('src/app/grn/page.tsx', 'utf8')
const checks = [
  ['GRN validates physical quantity as sellable plus damaged quantity',
    page.includes("Number(l.qty_good || 0) + Number(l.qty_damaged || 0) - Number(l.qty_received)")],
  ['GRN RPC sends the PO, supplier, and item-level purchase-line identity',
    page.includes("supabase.rpc('rpc_create_grn_v2'") &&
    page.includes('p_purchase_id: purchaseId || null') &&
    page.includes('purchase_item_id: l.purchase_item_id || null')],
  ['GRN backend errors retain a visible error code for diagnosis',
    page.includes('Error Code: ${errorCode}') &&
    page.includes("typeof error.code === 'string'")],
  ['GRN permission, RPC schema, business-rule, and duplicate errors have safe guidance',
    page.includes("errorCode === '42501'") &&
    page.includes("errorCode === 'PGRST202'") &&
    page.includes("errorCode === '22023'") &&
    page.includes("errorCode === '23505'")],
  ['GRN detailed backend diagnostics are logged for developer troubleshooting',
    page.includes("console.error('[GRN] save RPC rejected:'") &&
    page.includes('details: error.details') &&
    page.includes('hint: error.hint')],
  ['GRN refresh revalidates the active tenant immediately before committing data',
    page.includes("if (confirmedCompanyId !== initialCompanyId) throw new Error('Active company changed during GRN refresh')") &&
    page.includes('requestedCompanyId = null') && page.includes('requestedCompanyId = initialCompanyId')],
  ['GRN refresh preserves last successful rows only for the same verified tenant',
    page.includes('const [loadedCompanyId, setLoadedCompanyId] = useState<string | null>(null)') &&
    page.includes('let requestedCompanyId: string | null = null') &&
    page.includes('requestedCompanyId !== loadedCompanyId') &&
    page.includes('setLoadedCompanyId(cid)') &&
    page.includes('// If tenant identity is unavailable or changed, clear stale rows to avoid cross-tenant display.')],
  ['GRN does not expose raw backend messages directly in the user-facing alert',
    !page.includes("setMsg(error.message)")],
]
const failed = checks.filter(([, ok]) => !ok)
for (const [name, ok] of checks) process.stdout.write(`${ok ? 'PASS' : 'FAIL'} ${name}\\n`)
if (failed.length) process.exit(1)
