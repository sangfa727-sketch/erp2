-- Trigger functions are invoked by PostgreSQL triggers, not by PostgREST RPC.
-- Remove inherited/default EXECUTE privileges so they cannot be called as public APIs.
-- Trigger execution remains intact; PostgreSQL does not re-check caller EXECUTE
-- privileges when firing an already-created trigger.

begin;

revoke all on function public.fn_guard_role_template_shared_ceiling()
  from public, anon, authenticated, service_role;

revoke all on function public.fn_guard_staff_within_shared_admin_ceiling()
  from public, anon, authenticated, service_role;

revoke all on function public.fn_lock_company_admin_ceiling_row()
  from public, anon, authenticated, service_role;

commit;
