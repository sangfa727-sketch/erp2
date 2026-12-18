import { readFileSync } from 'node:fs'

const migration = readFileSync(
  'supabase/migrations/20261218193000_grn_accounting_period_enforcement.sql',
  'utf8',
)
const create = migration.match(/create or replace function public\\.rpc_create_grn_v2\\([\\s\\S]*?\\$function\\$;/i)?.[0] ?? ''
const remove = migration.match(/create or replace function public\\.rpc_delete_grn_v2\\([\\s\\S]*?\\$function\\$;/i)?.[0] ?? ''
const helper = migration.match(/create or replace function public\\.fn_assert_accounting_period_open_date\\([\\s\\S]*?\\$function\\$;/i)?.[0] ?? ''
const checks = [
  ['GRN date helper compares DATE directly without session-timezone casts',
    helper.includes('p_effective_date BETWEEN l.period_start AND l.period_end') &&
    !/p_effective_date\\s*::\\s*timestamptz/i.test(helper)],
  ['GRN date helper serializes against lock/unlock with a shared company-row lock',
    /companies c where c\\.id = p_company_id for share/i.test(helper)],
  ['new GRN receipts check the requested received_date after idempotent replay',
    /fn_assert_accounting_period_open_date\\(\\s*v_company_id, coalesce\\(p_received_date, current_date\\)\\s*\\)/i.test(create) &&
    create.indexOf('idempotent_replay') < create.indexOf('fn_assert_accounting_period_open_date')],
  ['GRN deletion checks the current reversal date before source mutation',
    /fn_assert_accounting_period_open_date\\(v_company_id, current_date\\)/i.test(remove) &&
    remove.indexOf('fn_assert_accounting_period_open_date') < remove.indexOf('delete from public.grn')],
  ['internal helper is not executable by API roles',
    /revoke all on function public\\.fn_assert_accounting_period_open_date\\(uuid,date\\)\\s+from public, anon, authenticated, service_role/i.test(migration)],
  ['GRN SECURITY DEFINER and restricted search_path are preserved',
    /security definer/i.test(create) && /set search_path = pg_catalog, extensions, public, pg_temp/i.test(create) &&
    /security definer/i.test(remove) && /set search_path = pg_catalog, extensions, public, pg_temp/i.test(remove)],
]
const failed = checks.filter(([, ok]) => !ok)
for (const [name, ok] of checks) process.stdout.write((ok ? 'PASS' : 'FAIL') + ' ' + name + '\\n')
if (failed.length) process.exit(1)
