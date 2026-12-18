import { readFileSync } from 'node:fs'

const migration = readFileSync('supabase/migrations/20261218200000_company_accounting_timezone.sql', 'utf8')
const settings = readFileSync('src/app/settings/page.tsx', 'utf8')
const fixture = readFileSync('supabase/tests/grn_forward_migration_execution_contract.sql', 'utf8')
const create = migration.split('create or replace function public.rpc_create_grn_v2(')[1]?.split('create or replace function public.rpc_delete_grn_v2(')[0] ?? ''
const remove = migration.split('create or replace function public.rpc_delete_grn_v2(')[1]?.split('$function$;')[0] ?? ''
const dateHelper = migration.split('CREATE OR REPLACE FUNCTION public.fn_company_accounting_date(')[1]?.split('$function$;')[0] ?? ''
const ownerRpc = migration.split('CREATE OR REPLACE FUNCTION public.rpc_owner_set_company_timezone(')[1]?.split('$function$;')[0] ?? ''
const checks = [
  ['company timezone defaults to Asia/Yangon and is not nullable', /ADD COLUMN IF NOT EXISTS accounting_timezone text NOT NULL DEFAULT 'Asia\/Yangon'/i.test(migration)],
  ['timezone values are checked against PostgreSQL IANA timezone catalog', ownerRpc.includes('FROM pg_timezone_names z WHERE z.name=v_new_timezone')],
  ['company accounting date uses the selected timezone and explicit instant', dateHelper.includes('v_effective_instant AT TIME ZONE v_timezone') && dateHelper.includes('coalesce(p_instant, clock_timestamp())') && dateHelper.includes('FOR SHARE')],
  ['company timezone update is Owner-only and tenant scoped', ownerRpc.includes("lower(btrim(coalesce(p.role,'')))='owner'") && ownerRpc.includes('p.company_id=v_company_id') && ownerRpc.includes('FOR UPDATE')],
  ['timezone changes write before/after audit evidence atomically', ownerRpc.includes("'before',v_old_timezone") && ownerRpc.includes("'after',v_new_timezone") && ownerRpc.includes('INSERT INTO public.audit_events')],
  ['timezone changes cannot move current accounting date into or out of a locked period', ownerRpc.includes('v_old_date BETWEEN l.period_start AND l.period_end') && ownerRpc.includes('v_new_date BETWEEN l.period_start AND l.period_end') && ownerRpc.includes('FOR UPDATE')],
  ['timezone column cannot be directly updated by API roles', migration.includes('REVOKE INSERT, UPDATE ON TABLE public.companies FROM PUBLIC, anon, authenticated, service_role') && migration.includes('GRANT INSERT (') && migration.includes('TO anon, authenticated, service_role') && migration.includes('GRANT UPDATE (') && migration.includes('admin_permission_ceiling') && migration.includes('TO authenticated, service_role')],
  ['internal accounting-date helper is not executable by API roles', migration.includes('REVOKE ALL ON FUNCTION public.fn_company_accounting_date(uuid,timestamptz)') && migration.includes('FROM PUBLIC, anon, authenticated, service_role')],
  ['GRN create uses company accounting date instead of database current_date', create.includes('v_company_date := public.fn_company_accounting_date(v_company_id)') && !/current_date/i.test(create) && create.includes('coalesce(p_received_date, v_company_date)') && create.includes('select g.received_date')],
  ['GRN deletion reversal date uses company accounting date', remove.includes('fn_assert_accounting_period_open_date(v_company_id, public.fn_company_accounting_date(v_company_id))') && !/current_date/i.test(remove)],
  ['Settings exposes timezone editing only to Owner through RPC', settings.includes("supabase.rpc('rpc_owner_set_company_timezone'") && settings.includes('disabled={!actorIsOwner || timezoneSaving}') && settings.includes('{actorIsOwner && (')],
  ['PostgreSQL fixture covers UTC-midnight boundaries for two company timezones', fixture.includes("TIMESTAMPTZ '2026-12-18 18:30:00+00'") && fixture.includes("DATE '2026-12-19'") && fixture.includes("'America/Los_Angeles'")],
]
const failed = checks.filter(([, ok]) => !ok)
for (const [name, ok] of checks) console.log((ok ? 'PASS' : 'FAIL') + ' ' + name)
if (failed.length) process.exit(1)
