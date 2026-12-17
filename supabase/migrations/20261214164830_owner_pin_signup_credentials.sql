-- Provision Owner credentials with the mandatory initial PIN-change gate in the same transaction.
-- This migration remains safe when deployed separately from the follow-up gate migration.
begin;

alter table public.profiles
  add column if not exists pin_change_required boolean not null default false;

create or replace function public.fn_signup_create_company(
  p_auth_user_id text,
  p_company_name text,
  p_full_name text,
  p_owner_username text
)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid;
  v_owner_username text := lower(btrim(coalesce(p_owner_username, '')));
begin
  if nullif(btrim(p_auth_user_id), '') is null
     or nullif(btrim(p_company_name), '') is null
     or nullif(btrim(p_full_name), '') is null
     or v_owner_username !~ '^[a-z0-9][a-z0-9._-]{0,49}$' then
    raise exception 'Signup requires valid Auth identity, company name, owner name, and owner username'
      using errcode = '22023';
  end if;

  insert into public.companies(name)
  values (btrim(p_company_name))
  returning id into v_company_id;

  insert into public.profiles(
    auth_user_id, company_id, full_name, username, role, role_id,
    permissions, admin_permission_template, login_pin, is_active, is_deleted,
    pin_change_required
  )
  values (
    p_auth_user_id, v_company_id, btrim(p_full_name), v_owner_username,
    'Owner', null, array['all']::text[], 'custom',
    extensions.crypt('0000', extensions.gen_salt('bf')), true, false, true
  );

  return v_company_id;
end;
$function$;

revoke all on function public.fn_signup_create_company(text, text, text, text)
  from public, anon, authenticated;
grant execute on function public.fn_signup_create_company(text, text, text, text)
  to service_role;

commit;
