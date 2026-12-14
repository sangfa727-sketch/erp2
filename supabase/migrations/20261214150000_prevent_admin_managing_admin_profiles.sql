-- Admins may manage Staff only. Owner/Admin targets are protected at both
-- the row-policy and trigger/RPC layers, including PIN initialization.
begin;

create or replace function public.fn_guard_admin_target_management()
returns trigger
language plpgsql
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_actor_role text;
begin
  if auth.uid() is null then
    if tg_op = 'DELETE' then return old; else return new; end if;
  end if;

  select lower(btrim(coalesce(p.role,'')))
    into v_actor_role
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and p.company_id = old.company_id
    and coalesce(p.is_active,true)
    and not coalesce(p.is_deleted,false)
  order by p.created_at nulls last,p.id
  limit 1;

  if v_actor_role = 'admin'
     and lower(btrim(coalesce(old.role,''))) in ('admin','owner')
     and (tg_op = 'DELETE' or old.auth_user_id is distinct from auth.uid()::text) then
    raise exception 'Admins cannot manage Owner or Admin profiles'
      using errcode = '42501';
  end if;

  if tg_op = 'DELETE' then return old; else return new; end if;
end;
$function$;

revoke all on function public.fn_guard_admin_target_management()
  from public, anon, authenticated, service_role;

drop trigger if exists trg_profiles_admin_target_management on public.profiles;
create trigger trg_profiles_admin_target_management
before update or delete on public.profiles
for each row execute function public.fn_guard_admin_target_management();

-- Defense in depth: an Admin may delete Staff only, never another Admin or Owner.
drop policy if exists profiles_delete on public.profiles;
create policy profiles_delete on public.profiles
for delete to authenticated
using (
  company_id = public.get_my_company_id()
  and (
    lower(btrim(coalesce(public.current_user_role(),''))) = 'owner'
    or (
      lower(btrim(coalesce(public.current_user_role(),''))) = 'admin'
      and public.fn_has_manual_permission(array['employees']::text[])
      and lower(btrim(coalesce(role,''))) not in ('admin','owner')
    )
  )
);

-- A SECURITY DEFINER PIN RPC still carries the caller's auth.uid(). Reject
-- every Admin -> Admin PIN operation, even when the target PIN is NULL.
create or replace function public.set_staff_pin(p_profile_id uuid, p_pin text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_role text;
  v_target_role text;
  v_target_auth_user_id text;
  v_target_pin text;
  v_updated_rows integer;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  if p_pin is null or p_pin !~ '^[0-9]{4}$' then
    raise exception 'PIN must contain exactly four digits' using errcode = '22023';
  end if;
  if v_company_id is null then
    raise exception 'Active company profile not found' using errcode = '42501';
  end if;

  select lower(btrim(coalesce(p.role,''))) into v_role
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and p.company_id = v_company_id
    and coalesce(p.is_deleted,false) = false
    and coalesce(p.is_active,true) = true
  order by p.created_at nulls last, p.id
  limit 1;

  if coalesce(v_role,'') not in ('admin','owner') then
    raise exception 'Only an active company Admin or Owner can change Staff PINs' using errcode = '42501';
  end if;
  if v_role = 'admin' and not public.fn_has_manual_permission(array['employees']::text[]) then
    raise exception 'Admin requires employees permission to change Staff PINs' using errcode = '42501';
  end if;

  select lower(btrim(coalesce(p.role,''))), p.auth_user_id, p.login_pin into v_target_role, v_target_auth_user_id, v_target_pin
  from public.profiles p
  where p.id = p_profile_id
    and p.company_id = v_company_id
    and coalesce(p.is_deleted,false) = false
    and coalesce(p.is_active,true) = true
  for update;

  if not found then
    raise exception 'Staff profile not found in your company' using errcode = '42501';
  end if;
  if v_target_role in ('admin','owner') and v_role <> 'owner'
     and (v_target_role = 'owner' or v_target_auth_user_id is distinct from auth.uid()::text or v_target_pin is not null) then
    raise exception 'Only the company Owner may change an Admin or Owner PIN' using errcode = '42501';
  end if;

  update public.profiles
  set login_pin = extensions.crypt(p_pin, extensions.gen_salt('bf'))
  where id = p_profile_id and company_id = v_company_id;
  get diagnostics v_updated_rows = row_count;
  if v_updated_rows <> 1 then
    raise exception 'Staff PIN update did not affect exactly one profile' using errcode = '55000';
  end if;

  return jsonb_build_object('success',true,'profile_id',p_profile_id);
end;
$function$;

revoke all on function public.set_staff_pin(uuid,text) from public, anon;
grant execute on function public.set_staff_pin(uuid,text) to authenticated, service_role;

commit;
