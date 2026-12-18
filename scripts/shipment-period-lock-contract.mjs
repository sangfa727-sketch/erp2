import { readFileSync } from 'node:fs'

const migration = readFileSync('supabase/migrations/20261218210000_shipment_accounting_period_guard.sql', 'utf8')
const runtime = readFileSync('supabase/tests/shipment_period_lock_runtime.sql', 'utf8')

const checks = [
  ['migration preflights helpers and existing Shipment RPC before CREATE OR REPLACE', migration.includes("to_regprocedure('public.fn_company_accounting_date(uuid,timestamptz)'") && migration.includes("to_regprocedure('public.fn_assert_accounting_period_open_date(uuid,date)'") && migration.includes("to_regprocedure('public.rpc_save_shipment_v2(uuid,text,text,uuid,date,text,text,text,text,text,text,text,numeric,numeric,numeric,text,text)'")],
  ['only first transition into Delivered is guarded', migration.includes("NEW.status = 'delivered'") && migration.includes("OLD.status IS DISTINCT FROM 'delivered'")],
  ['effective accounting date uses the shipment business date', migration.includes('NEW.shipment_date') && migration.includes('fn_company_accounting_date(NEW.company_id, NULL)')],
  ['shipment RPC defaults omitted dates to company-local accounting date', migration.includes('v_effective_date := coalesce(p_shipment_date, public.fn_company_accounting_date(v_company_id, NULL))') && migration.includes('shipment_date=v_effective_date') && migration.includes('v_effective_date,') && !migration.includes('coalesce(p_shipment_date,current_date)')],
  ['trigger checks company period before Delivered mutation commits', migration.includes('fn_assert_accounting_period_open_date(') && migration.includes('BEFORE INSERT OR UPDATE OF status ON public.shipments')],
  ['trigger function has hardened search_path and no API execute grants', migration.includes('SECURITY DEFINER') && migration.includes('SET search_path = pg_catalog, public, pg_temp') && migration.includes('FROM PUBLIC, anon, authenticated, service_role')],
  ['runtime covers pending/in-transit allowance and locked delivery rejection', runtime.includes("SET status='in_transit'") && runtime.includes("SET status='delivered'") && runtime.includes("EXCEPTION WHEN SQLSTATE '55000'")],
  ['runtime covers delivered insert and tenant-specific period rows', runtime.includes("'20000000-0000-4000-8000-000000000002'") && runtime.includes("'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'")],
  ['runtime covers unlock, allowed delivery, and idempotent delivered update', runtime.includes('is_locked=false') && runtime.includes('Delivery did not succeed after period unlock')],
]
for (const [name, ok] of checks) process.stdout.write(`${ok ? 'PASS' : 'FAIL'} ${name}\n`)
if (checks.some(([, ok]) => !ok)) process.exit(1)
