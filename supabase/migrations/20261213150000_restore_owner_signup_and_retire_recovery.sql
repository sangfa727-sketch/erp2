-- Restore the canonical Owner role for every trusted company-signup entry point.
-- Existing profiles are not rewritten by this migration.
begin;

create or replace function public.fn_signup_create_company(
  p_auth_user_id text,
  p_company_name text,
  p_full_name text
)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid;
begin
  if nullif(btrim(p_auth_user_id), '') is null
     or nullif(btrim(p_company_name), '') is null
     or nullif(btrim(p_full_name), '') is null then
    raise exception 'Signup requires Auth identity, company name, and owner name'
      using errcode = '22023';
  end if;

  insert into public.companies(name)
  values (btrim(p_company_name))
  returning id into v_company_id;

  insert into public.profiles(
    auth_user_id, company_id, full_name, role, role_id,
    permissions, admin_permission_template, login_pin, is_active, is_deleted
  )
  values (
    p_auth_user_id, v_company_id, btrim(p_full_name), 'Owner', null,
    array['all']::text[], 'custom',
    extensions.crypt('0000', extensions.gen_salt('bf')), true, false
  );

  return v_company_id;
end;
$function$;

revoke all on function public.fn_signup_create_company(text, text, text)
  from public, anon, authenticated;
grant execute on function public.fn_signup_create_company(text, text, text)
  to service_role;

-- The one-time recovery path is retired: all approved promotions are complete.
revoke all on function public.rpc_recover_company_owner(uuid, uuid, text)
  from public, anon, authenticated, service_role;
drop function public.rpc_recover_company_owner(uuid, uuid, text);

commit;
