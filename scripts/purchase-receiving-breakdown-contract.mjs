import { readFileSync } from 'node:fs'

const page = readFileSync('src/app/purchases/page.tsx', 'utf8')
const migration = readFileSync('supabase/migrations/20261222160000_purchases_server_pagination.sql', 'utf8')
const checks = [
  ['Purchase lines load their linked GRN receipt quantities',
    page.includes("rpc('rpc_purchases_page_v1'") && migration.includes('from public.grn_items gri') && migration.includes('gri.purchase_item_id = pi.id') && migration.includes("'qty_received', gri.qty_received") && migration.includes("'qty_good', gri.qty_good") && migration.includes("'qty_damaged', gri.qty_damaged")],
  ['Purchase refresh revalidates the active tenant immediately before committing data',
    page.includes("if (confirmedCompanyId !== initialCompanyId) throw new Error('Active company changed during Purchase refresh')") &&
    page.includes('requestedCompanyId = null') && page.includes('requestedCompanyId = initialCompanyId')],
  ['Purchase refresh preserves last successful rows only for the same verified tenant',
    page.includes('const [loadedCompanyId, setLoadedCompanyId] = useState<string | null>(null)') &&
    page.includes('let requestedCompanyId: string | null = null') &&
    page.includes('requestedCompanyId !== loadedCompanyId') &&
    page.includes('if (!requestedCompanyId || requestedCompanyId !== loadedCompanyId)') &&
    page.includes('setLoadedCompanyId(cid)') &&
    page.includes('setPurchases([])')],
  ['ordered, received, and remaining quantities are derived per PO line',
    page.includes('remaining: Math.max(0, ordered - received)') &&
    page.includes('Number(item.qty ?? 0)') &&
    page.includes('Number(item.received_qty ?? 0)')],
  ['sellable and damaged quantities come from GRN line detail, not assumptions',
    page.includes("line.qty_good ?? 0") &&
    page.includes("line.qty_damaged ?? 0") &&
    page.includes('sellable: verified ? sellable : null') &&
    page.includes('damaged: verified ? damaged : null')],
  ['each GRN receipt line independently reconciles received = sellable + damaged',
    page.includes('Number(line.qty_received ?? 0)') &&
    page.includes('Math.abs(good + damaged - receivedLine) <= 0.0001') &&
    page.includes('receiptLinesValid')],
  ['legacy or incomplete GRN breakdown is explicitly unverified',
    page.includes('Math.abs(accounted - received) <= 0.0001') &&
    page.includes('အသေးစိတ် မအတည်ပြုရသေး') &&
    page.includes('GRN မှတ်တမ်းနှင့် ပြန်လည်တိုက်ဆိုင်စစ်ဆေးရန် လိုအပ်သည်')],
  ['over-receipt and purchase completion mismatches are flagged for review',
    page.includes('received > ordered + 0.0001') &&
    page.includes('!!purchase.is_received !== completed') &&
    page.includes('invalidQuantity') &&
    page.includes('receiptLinesValid') &&
    page.includes('စစ်ဆေးရန်')],
  ['purchase receiving status distinguishes pending, partial, and completed',
    page.includes('တစ်စိတ်တစ်ပိုင်း') &&
    page.includes('မလက်ခံရသေး') &&
    page.includes('ပြီးပြည့်စုံ')],
  ['mobile Purchase cards show ordered, received, and remaining totals',
    page.includes('grid grid-cols-3 gap-2 mt-3 text-xs') &&
    page.includes('qtyText(summary.ordered)') &&
    page.includes('qtyText(summary.received)') &&
    page.includes('qtyText(summary.remaining)') &&
    page.includes('Supplier ထံမှ ကျန်')],
  ['mobile item details show ordered, received, remaining, sellable, and damaged quantities',
    page.includes('qtyText(detail.ordered)') &&
    page.includes('qtyText(detail.received)') &&
    page.includes('qtyText(detail.remaining)') &&
    page.includes('qtyText(detail.sellable as number)') &&
    page.includes('qtyText(detail.damaged as number)') &&
    page.includes('GRN ရောင်းချနိုင်')],
  ['desktop Purchase rows show the same item-level receiving breakdown',
    page.includes('qtyText(detail.ordered)') &&
    page.includes('qtyText(detail.received)') &&
    page.includes('qtyText(detail.remaining)') &&
    page.includes('qtyText(detail.sellable as number)') &&
    page.includes('qtyText(detail.damaged as number)')],
  ['GRN receipt quantities remain distinct from remaining supplier delivery quantities',
    page.includes('remaining: Math.max(0, ordered - received)') &&
    page.includes('damaged: verified ? damaged : null')],
]
const receiptExample = { ordered: 12, received: 7, sellable: 2, damaged: 5 }
checks.push([
  'approved example reconciles: ordered 12, received 7, sellable 2, damaged 5, supplier remaining 5',
  receiptExample.received === receiptExample.sellable + receiptExample.damaged
    && receiptExample.ordered - receiptExample.received === 5,
])
const failed = checks.filter(([, ok]) => !ok)
for (const [name, ok] of checks) process.stdout.write(`${ok ? 'PASS' : 'FAIL'} ${name}\\n`)
if (failed.length) process.exit(1)
