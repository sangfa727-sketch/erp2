-- Permit explicit assignment of the Purchase currency classification action.
-- No user receives this permission by default. Existing Owner/Admin/Staff/Role
-- ceiling checks remain authoritative.
begin;

create or replace function public.rpc_owner_set_admin_permissions(
  p_profile_id uuid,
  p_permissions text[]
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_actor_role text;
  v_old_ceiling text[];
  v_requested text[];
  v_new_ceiling text[];
  v_target_effective text[];
  v_allowed text[] := array[
    'pos','products','inventory','customers','suppliers','purchases','grn',
    'shipments','expenses','reports','sales_return','damaged_stock','ar','ap',
    'bank_accounts','money_flow','employees','settings','support_chat',
    'support_tickets','support_orders','support_ai','support_contacts',
    'purchase_currency_classify'
  ]::text[];
  v_target_company uuid;
  v_target_role text;
begin
  if auth.uid() is null or v_company_id is null then
    raise exception 'Authenticated active company context required' using errcode='42501';
  end if;

  select lower(btrim(coalesce(p.role,''))) into v_actor_role
  from public.profiles p
  where p.auth_user_id=auth.uid()::text
    and p.company_id=v_company_id
    and coalesce(p.is_active,true)
    and not coalesce(p.is_deleted,false)
  order by p.created_at nulls last,p.id
  limit 1;

  if v_actor_role is distinct from 'owner' then
    raise exception 'Only the company Owner may assign Admin permissions' using errcode='42501';
  end if;

  select c.admin_permission_ceiling into v_old_ceiling
  from public.companies c where c.id=v_company_id for update;
  if v_old_ceiling is null then
    raise exception 'Admin permission ceiling is not initialized' using errcode='55000';
  end if;

  select p.company_id,lower(btrim(coalesce(p.role,'')))
    into v_target_company,v_target_role
  from public.profiles p
  where p.id=p_profile_id
    and coalesce(p.is_active,true)
    and not coalesce(p.is_deleted,false)
  for update;

  if not found or v_target_company is distinct from v_company_id
     or v_target_role is distinct from 'admin' then
    raise exception 'Target must be an active Admin in the current company' using errcode='42501';
  end if;

  select coalesce(array_agg(distinct lower(btrim(permission)) order by lower(btrim(permission))),array[]::text[])
    into v_requested
  from unnest(coalesce(p_permissions,array[]::text[])) permission
  where lower(btrim(permission)) <> 'dashboard';

  if exists (
    select 1 from unnest(v_requested) permission
    where permission='all' or not (permission=any(v_allowed))
  ) then
    raise exception 'One or more Admin permissions are not valid system modules' using errcode='22023';
  end if;

  -- Normalize peer Admin grants against the old ceiling before expanding it.
  update public.profiles p
  set permissions=coalesce((
    select array_agg(distinct granted order by granted)
    from unnest(coalesce(p.permissions,array[]::text[])) granted
    where granted=any(v_old_ceiling) and granted=any(v_allowed)
  ),array[]::text[])
  where p.company_id=v_company_id
    and lower(btrim(coalesce(p.role,'')))='admin'
    and coalesce(p.is_active,true)
    and not coalesce(p.is_deleted,false)
    and p.id<>p_profile_id;

  -- Reduce the target to its currently effective grants before expanding the
  -- ceiling. The helper preserves this target separately while normalizing peers.
  select coalesce(array_agg(distinct permission order by permission),array[]::text[])
    into v_target_effective
  from unnest(v_requested) permission
  where exists (
    select 1 from unnest(v_old_ceiling) old_grant
    where lower(btrim(old_grant))=lower(btrim(permission))
  );

  update public.profiles
  set permissions=v_target_effective
  where id=p_profile_id and company_id=v_company_id;

  v_new_ceiling := public.fn_recompute_admin_permission_ceiling(
    v_company_id,p_profile_id,v_requested
  );

  -- Apply newly requested permissions only after the expanded ceiling exists.
  update public.profiles
  set permissions=v_requested
  where id=p_profile_id and company_id=v_company_id;

  return jsonb_build_object(
    'success',true,
    'profile_id',p_profile_id,
    'permissions',to_jsonb(v_requested),
    'admin_permission_ceiling',to_jsonb(v_new_ceiling)
  );
end;
$function$;

revoke all on function public.rpc_owner_set_admin_permissions(uuid,text[]) from public, anon;
grant execute on function public.rpc_owner_set_admin_permissions(uuid,text[]) to authenticated;


commit;
