-- Allow authenticated users to insert only the non-secret profile fields
-- required by the tenant-scoped Staff/Admin form. RLS and role-guard triggers
-- remain authoritative for who may create each role and in which company.
begin;

revoke insert on table public.profiles from public, anon, authenticated;
revoke insert (auth_user_id, login_pin) on table public.profiles
  from public, anon, authenticated;

grant insert (
  company_id,
  full_name,
  username,
  role,
  role_id,
  permissions,
  admin_permission_template
) on table public.profiles to authenticated;

commit;
