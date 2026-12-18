import { readFileSync } from 'node:fs'

const migration = readFileSync(
  'supabase/migrations/20261218193000_grn_accounting_period_enforcement.sql',
  'utf8',
)
const create = migration.split('create or replace function public.rpc_create_grn_v2(')[1]?.split('$function$;')[0] ?? ''
const remove = migration.split('create or replace function public.rpc_delete_grn_v2(')[1]?.split('$function$;')[0] ?? ''
const helper = migration.split('CREATE OR REPLACE FUNCTION public.fn_assert_accounting_period_open_date(')[1]?.split('$function
const checks = [
  ['GRN date helper compares DATE directly without session-timezone casts',
    helper.includes('p_effective_date BETWEEN l.period_start AND l.period_end') &&
    !helper.includes('p_effective_date::timestamptz')],
  ['GRN date helper serializes against lock/unlock with a shared company-row lock',
    helper.toLowerCase().includes('from public.companies c where c.id = p_company_id for share')],
  ['new GRN receipts check requested received_date after idempotent replay',
    create.includes('fn_assert_accounting_period_open_date(') &&
    create.indexOf('idempotent_replay') < create.indexOf('fn_assert_accounting_period_open_date')],
  ['GRN deletion checks current reversal date before source mutation',
    remove.includes('fn_assert_accounting_period_open_date(v_company_id, current_date)') &&
    remove.indexOf('fn_assert_accounting_period_open_date') < remove.indexOf('delete from public.grn')],
  ['internal helper is not executable by API roles',
    migration.includes('REVOKE ALL ON FUNCTION public.fn_assert_accounting_period_open_date(uuid,date)') &&
    migration.includes('FROM PUBLIC, anon, authenticated, service_role')],
  ['GRN SECURITY DEFINER and restricted search_path are preserved',
    create.toLowerCase().includes('security definer') &&
    create.includes('set search_path = pg_catalog, extensions, public, pg_temp') &&
    remove.toLowerCase().includes('security definer') &&
    remove.includes('set search_path = pg_catalog, extensions, public, pg_temp')],
]
const failed = checks.filter(([, ok]) => !ok)
for (const [name, ok] of checks) console.log((ok ? 'PASS' : 'FAIL') + ' ' + name)
if (failed.length) process.exit(1)
)[1]?.split('$function
const checks = [
  ['GRN date helper compares DATE directly without session-timezone casts',
    helper.includes('p_effective_date BETWEEN l.period_start AND l.period_end') &&
    !helper.includes('p_effective_date::timestamptz')],
  ['GRN date helper serializes against lock/unlock with a shared company-row lock',
    helper.toLowerCase().includes('from public.companies c where c.id = p_company_id for share')],
  ['new GRN receipts check requested received_date after idempotent replay',
    create.includes('fn_assert_accounting_period_open_date(') &&
    create.indexOf('idempotent_replay') < create.indexOf('fn_assert_accounting_period_open_date')],
  ['GRN deletion checks current reversal date before source mutation',
    remove.includes('fn_assert_accounting_period_open_date(v_company_id, current_date)') &&
    remove.indexOf('fn_assert_accounting_period_open_date') < remove.indexOf('delete from public.grn')],
  ['internal helper is not executable by API roles',
    migration.includes('REVOKE ALL ON FUNCTION public.fn_assert_accounting_period_open_date(uuid,date)') &&
    migration.includes('FROM PUBLIC, anon, authenticated, service_role')],
  ['GRN SECURITY DEFINER and restricted search_path are preserved',
    create.toLowerCase().includes('security definer') &&
    create.includes('set search_path = pg_catalog, extensions, public, pg_temp') &&
    remove.toLowerCase().includes('security definer') &&
    remove.includes('set search_path = pg_catalog, extensions, public, pg_temp')],
]
const failed = checks.filter(([, ok]) => !ok)
for (const [name, ok] of checks) console.log((ok ? 'PASS' : 'FAIL') + ' ' + name)
if (failed.length) process.exit(1)
)[0] ?? ''
const checks = [
  ['GRN date helper compares DATE directly without session-timezone casts',
    helper.includes('p_effective_date BETWEEN l.period_start AND l.period_end') &&
    !helper.includes('p_effective_date::timestamptz')],
  ['GRN date helper serializes against lock/unlock with a shared company-row lock',
    helper.toLowerCase().includes('from public.companies c where c.id = p_company_id for share')],
  ['new GRN receipts check requested received_date after idempotent replay',
    create.includes('fn_assert_accounting_period_open_date(') &&
    create.indexOf('idempotent_replay') < create.indexOf('fn_assert_accounting_period_open_date')],
  ['GRN deletion checks current reversal date before source mutation',
    remove.includes('fn_assert_accounting_period_open_date(v_company_id, current_date)') &&
    remove.indexOf('fn_assert_accounting_period_open_date') < remove.indexOf('delete from public.grn')],
  ['internal helper is not executable by API roles',
    migration.includes('REVOKE ALL ON FUNCTION public.fn_assert_accounting_period_open_date(uuid,date)') &&
    migration.includes('FROM PUBLIC, anon, authenticated, service_role')],
  ['GRN SECURITY DEFINER and restricted search_path are preserved',
    create.toLowerCase().includes('security definer') &&
    create.includes('set search_path = pg_catalog, extensions, public, pg_temp') &&
    remove.toLowerCase().includes('security definer') &&
    remove.includes('set search_path = pg_catalog, extensions, public, pg_temp')],
]
const failed = checks.filter(([, ok]) => !ok)
for (const [name, ok] of checks) console.log((ok ? 'PASS' : 'FAIL') + ' ' + name)
if (failed.length) process.exit(1)
