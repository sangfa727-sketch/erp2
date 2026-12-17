import { readFileSync } from 'node:fs'

const historicalPath = 'supabase/migrations/20261203024154_link_purchase_orders_to_partial_grn.sql'
const forwardPath = 'supabase/migrations/20261216162928_replace_grn_rpc_generated_cost_fix.sql'
const historical = readFileSync(historicalPath, 'utf8')
const forward = readFileSync(forwardPath, 'utf8')

function extractFunction(source, pattern) {
  const start = source.search(pattern)
  if (start < 0) return ''
  const end = source.indexOf('$function$;', start)
  return end < 0 ? '' : source.slice(start, end + '$function$;'.length)
}

const canonical = extractFunction(historical, /create function public\.rpc_create_grn_v2\(/i)
const replacement = extractFunction(forward, /create or replace function public\.rpc_create_grn_v2\(/i)
const generatedCostColumn = 'unit_cost, total_cost,\n        note,'
const generatedCostValue = 'v_cost, round(v_damaged_qty * v_landed_unit_cost, 2),'
const normalizedCanonical = canonical
  .replace(/^create function public\.rpc_create_grn_v2\(/i, 'create or replace function public.rpc_create_grn_v2(')
  .replace(generatedCostColumn, 'unit_cost,\n        note,')
  .replace(generatedCostValue, 'v_cost,')
const checks = [
  ['historical migration records the original generated total_cost assignment exactly once',
    canonical.split(generatedCostColumn).length === 2 &&
    canonical.split(generatedCostValue).length === 2],
  ['forward migration replaces the deployed rpc_create_grn_v2 without dropping its signature',
    replacement.length > 0 && !/drop\s+function\s+public\.rpc_create_grn_v2/i.test(forward)],
  ['forward RPC matches the historical function after removing only the generated total_cost column and value',
    replacement === normalizedCanonical],
  ['replacement retains SECURITY DEFINER and a restricted search_path',
    /security definer/i.test(replacement) && /set search_path = pg_catalog, extensions, public, pg_temp/i.test(replacement)],
  ['damaged_stock INSERT omits the GENERATED ALWAYS total_cost column',
    !/insert\s+into\s+public\.damaged_stock\s*\([^)]*\btotal_cost\b/is.test(replacement) &&
    /landed_unit_cost, qty_remaining/i.test(replacement)],
  ['forward migration reloads PostgREST schema after replacement',
    /notify\s+pgrst\s*,\s*'reload schema'/i.test(forward)],
]
const failed = checks.filter(([, ok]) => !ok)
for (const [name, ok] of checks) process.stdout.write((ok ? 'PASS' : 'FAIL') + ' ' + name + '\n')
if (failed.length) process.exit(1)
