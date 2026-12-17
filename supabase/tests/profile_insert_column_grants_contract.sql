-- Column-level privilege contract for authenticated profile creation.
alter table public.profiles
  add column if not exists username text,
  add column if not exists admin_permission_template text;

-- Reproduce the legacy state: only username had a column INSERT grant.
revoke insert on table public.profiles from public, anon, authenticated;
grant insert (username) on table public.profiles to authenticated;

\i supabase/migrations/20261213201620_grant_scoped_profile_insert.sql

do $contract$
declare
  column_name text;
begin
  if has_table_privilege('authenticated','public.profiles','INSERT') then
    raise exception 'SECURITY: authenticated must not receive table-wide profiles INSERT';
  end if;

  foreach column_name in array array[
    'company_id','full_name','username','role','role_id',
    'permissions','admin_permission_template'
  ] loop
    if not has_column_privilege('authenticated','public.profiles',column_name,'INSERT') then
      raise exception 'PROFILE INSERT: authenticated missing required column grant: %',column_name;
    end if;
  end loop;

  if has_column_privilege('authenticated','public.profiles','auth_user_id','INSERT')
     or has_column_privilege('authenticated','public.profiles','login_pin','INSERT') then
    raise exception 'SECURITY: authenticated must not directly insert Auth identity or PIN hash';
  end if;
end;
$contract$;
