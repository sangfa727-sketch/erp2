-- Keep the shared Admin ceiling consistent when an Admin is appointed,
-- demoted, deactivated, reactivated, moved, or deleted. Preserve Staff and
-- company Role Template grants because those remain valid Owner-managed grants.
begin;

create or replace function public.fn_lock_company_admin_ceiling_row()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_actor_company uuid;
  v_lock_company uuid;
  v_lifecycle_change boolean := false;
begin
  if current_user = 'service_role' or auth.uid() is null then
    if tg_op = 'DELETE' then return old; else return new; end if;
  end if;

  select p.company_id into v_actor_company
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and coalesce(p.is_deleted,false) = false
    and coalesce(p.is_active,true) = true
  order by p.created_at nulls last,p.id
  limit 1;

  if tg_table_name = 'profiles' then
    if tg_op = 'DELETE' then
      v_lock_company := old.company_id;
      v_lifecycle_change := lower(btrim(coalesce(old.role,''))) = 'admin';
    elsif tg_op = 'UPDATE' then
      v_lock_company := old.company_id;
      v_lifecycle_change :=
        old.role is distinct from new.role
        or old.is_active is distinct from new.is_active
        or old.is_deleted is distinct from new.is_deleted
        or old.company_id is distinct from new.company_id;
    else
      v_lock_company := new.company_id;
      v_lifecycle_change := lower(btrim(coalesce(new.role,''))) = 'admin';
    end if;
  else
    v_lock_company := new.company_id;
  end if;

  if v_actor_company is not null and v_lock_company = v_actor_company then
    if v_lifecycle_change then
      perform 1 from public.companies c where c.id = v_lock_company for update;
    else
      perform 1 from public.companies c where c.id = v_lock_company for share;
    end if;
  end if;

  if tg_op = 'DELETE' then return old; else return new; end if;
end;
$function$;

drop trigger if exists a_lock_company_admin_ceiling_profiles on public.profiles;
create trigger a_lock_company_admin_ceiling_profiles
before insert or update or delete on public.profiles
for each row execute function public.fn_lock_company_admin_ceiling_row();


create or replace function public.fn_recompute_admin_permission_ceiling(
  p_company_id uuid,
  p_preserve_profile_id uuid default null,
  p_requested_permissions text[] default null
)
returns text[]
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_ceiling text[];
  v_old_ceiling text[];
begin
  if p_company_id is null then
    raise exception 'Company ID is required' using errcode='22023';
  end if;

  -- The lifecycle lock is acquired by the BEFORE profile trigger. This lock
  -- also serializes explicit Owner Admin-grant RPC calls.
  select c.admin_permission_ceiling into v_old_ceiling
  from public.companies c where c.id=p_company_id for update;
  if not found then
    raise exception 'Company not found while recomputing Admin permission ceiling'
      using errcode='23503';
  end if;

  -- Remove dormant peer grants against the previous ceiling before expanding
  -- it with Staff/Role Template grants. Otherwise a Staff-only grant could
  -- accidentally activate a peer Admin's stale individual permission.
  update public.profiles admin_profile
  set permissions=coalesce((
    select array_agg(distinct lower(btrim(granted)) order by lower(btrim(granted)))
    from unnest(coalesce(admin_profile.permissions,array[]::text[])) granted
    where exists (
      select 1 from unnest(coalesce(v_old_ceiling,array[]::text[])) old_grant
      where lower(btrim(old_grant))=lower(btrim(granted))
    )
  ),array[]::text[])
  where admin_profile.company_id=p_company_id
    and lower(btrim(coalesce(admin_profile.role,'')))='admin'
    and coalesce(admin_profile.is_active,true)
    and not coalesce(admin_profile.is_deleted,false)
    and (p_preserve_profile_id is null or admin_profile.id<>p_preserve_profile_id);

  select coalesce(array_agg(distinct permission order by permission),array[]::text[])
    into v_ceiling
  from (
    -- Only active Admin grants confer Admin access. Each Admin still receives
    -- only the intersection of their own grants and this company ceiling.
    select lower(btrim(granted.permission)) as permission
    from public.profiles admin_profile
    cross join lateral unnest(coalesce(admin_profile.permissions,array[]::text[])) granted(permission)
    where admin_profile.company_id=p_company_id
      and lower(btrim(coalesce(admin_profile.role,'')))='admin'
      and coalesce(admin_profile.is_active,true)
      and not coalesce(admin_profile.is_deleted,false)

    union

    -- A single Owner RPC may be expanding the target Admin's requested grants.
    select lower(btrim(requested.permission)) as permission
    from unnest(coalesce(p_requested_permissions,array[]::text[])) requested(permission)

    union

    -- Keep every Staff grant representable in the ceiling. Staff access itself
    -- is not intersected with the ceiling; this preserves Owner-only grants.
    select lower(btrim(granted.permission)) as permission
    from public.profiles staff_profile
    left join public.roles assigned_role
      on assigned_role.id=staff_profile.role_id
      and (assigned_role.company_id=staff_profile.company_id or assigned_role.company_id is null)
    cross join lateral (
      select case
        when staff_profile.permissions is not null then staff_profile.permissions
        when jsonb_typeof(assigned_role.permissions)='array'
          then array(select jsonb_array_elements_text(assigned_role.permissions))
        else array[]::text[]
      end as effective_permissions
    ) effective
    cross join lateral unnest(effective.effective_permissions) granted(permission)
    where staff_profile.company_id=p_company_id
      and lower(btrim(coalesce(staff_profile.role,''))) not in ('admin','owner')

    union

    -- Company role templates are included because the existing ceiling guard
    -- deliberately prevents dropping permissions still present in templates.
    select lower(btrim(granted.permission)) as permission
    from public.roles role_template
    cross join lateral jsonb_array_elements_text(
      case when jsonb_typeof(role_template.permissions)='array'
        then role_template.permissions else '[]'::jsonb end
    ) granted(permission)
    where role_template.company_id=p_company_id
  ) grants
  where permission is not null
    and permission <> ''
    and permission not in ('all','dashboard');

  update public.companies
  set admin_permission_ceiling=v_ceiling
  where id=p_company_id
    and admin_permission_ceiling is distinct from v_ceiling;

  return v_ceiling;
end;
$function$;

revoke all on function public.fn_recompute_admin_permission_ceiling(uuid,uuid,text[])
  from public, anon, authenticated, service_role;


create or replace function public.fn_recompute_admin_ceiling_after_profile_lifecycle()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
begin
  if tg_op='DELETE' then
    if lower(btrim(coalesce(old.role,'')))='admin' then
      perform public.fn_recompute_admin_permission_ceiling(old.company_id);
    end if;
    return old;
  end if;

  if tg_op='INSERT' then
    if lower(btrim(coalesce(new.role,'')))='admin'
       and coalesce(new.is_active,true)
       and not coalesce(new.is_deleted,false) then
      perform public.fn_recompute_admin_permission_ceiling(new.company_id);
    end if;
    return new;
  end if;

  if lower(btrim(coalesce(old.role,'')))='admin'
     or lower(btrim(coalesce(new.role,'')))='admin' then
    if old.company_id is distinct from new.company_id then
      perform public.fn_recompute_admin_permission_ceiling(old.company_id);
      perform public.fn_recompute_admin_permission_ceiling(new.company_id);
    else
      perform public.fn_recompute_admin_permission_ceiling(new.company_id);
    end if;
  end if;
  return new;
end;
$function$;

revoke all on function public.fn_recompute_admin_ceiling_after_profile_lifecycle()
  from public, anon, authenticated, service_role;

drop trigger if exists trg_profiles_recompute_admin_ceiling on public.profiles;
create trigger trg_profiles_recompute_admin_ceiling
after insert or update of role,is_active,is_deleted,company_id or delete
on public.profiles
for each row execute function public.fn_recompute_admin_ceiling_after_profile_lifecycle();


-- Re-define the Owner-only grant RPC so revoking an Admin permission also
-- preserves Owner-assigned Staff and Role Template grants in the shared ceiling.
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
    'support_tickets','support_orders','support_ai','support_contacts'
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
