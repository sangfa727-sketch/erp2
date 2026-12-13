-- Owner grants to Staff are not constrained by the Admin ceiling.
-- Admin grants remain bounded by BOTH the Admin's own grants and Owner ceiling.
begin;

create or replace function public.fn_guard_staff_within_shared_admin_ceiling()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_actor_role text;
  v_actor_company uuid;
  v_requested text[];
  v_role_permissions jsonb;
begin
  -- Trusted server-side provisioning has no end-user JWT.
  if auth.uid() is null then return new; end if;
  if lower(btrim(coalesce(new.role,''))) in ('admin','owner') then return new; end if;

  select lower(btrim(coalesce(p.role,''))), p.company_id
    into v_actor_role, v_actor_company
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and coalesce(p.is_active,true)
    and not coalesce(p.is_deleted,false)
  order by p.created_at nulls last,p.id
  limit 1;

  if v_actor_company is null or v_actor_company <> new.company_id then
    raise exception 'Staff permission changes must remain inside the active company'
      using errcode='42501';
  end if;

  -- Owner is the highest authority within this tenant and may grant any
  -- permission shipped by the system, regardless of the Admin ceiling.
  if v_actor_role = 'owner' then return new; end if;

  if v_actor_role is distinct from 'admin' then
    raise exception 'Only the company Owner or an authorized Admin may manage Staff permissions'
      using errcode='42501';
  end if;

  if new.permissions is not null then
    v_requested := new.permissions;
  elsif new.role_id is not null then
    select r.permissions into v_role_permissions
    from public.roles r
    where r.id=new.role_id
      and (r.company_id=new.company_id or r.company_id is null);
    if jsonb_typeof(v_role_permissions)='array' then
      select coalesce(array_agg(value),array[]::text[])
        into v_requested
      from jsonb_array_elements_text(v_role_permissions) item(value);
    else
      v_requested := array[]::text[];
    end if;
  else
    v_requested := array[]::text[];
  end if;

  if not public.fn_admin_permission_ceiling_allows(v_requested) then
    raise exception 'Admin may grant Staff only permissions explicitly granted to that Admin and allowed by the Owner'
      using errcode='42501';
  end if;
  return new;
end;
$function$;

create or replace function public.fn_guard_role_template_shared_ceiling()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_actor_role text;
  v_actor_company uuid;
begin
  if auth.uid() is null or new.company_id is null then return new; end if;

  select lower(btrim(coalesce(p.role,''))),p.company_id
    into v_actor_role,v_actor_company
  from public.profiles p
  where p.auth_user_id=auth.uid()::text
    and coalesce(p.is_active,true)
    and not coalesce(p.is_deleted,false)
  order by p.created_at nulls last,p.id
  limit 1;

  if v_actor_company is null or v_actor_company<>new.company_id then
    raise exception 'Role templates must remain inside the active company'
      using errcode='42501';
  end if;

  -- Owner can create templates from the full system permission catalogue.
  if v_actor_role='owner' then return new; end if;

  if v_actor_role is distinct from 'admin' then
    raise exception 'Only Owner or an authorized Admin may manage Staff role templates'
      using errcode='42501';
  end if;

  if not public.fn_admin_role_permission_ceiling_allows(new.permissions) then
    raise exception 'Admin role templates cannot exceed the Admin individual grants or Owner ceiling'
      using errcode='42501';
  end if;
  return new;
end;
$function$;


-- Effective authorization follows the role hierarchy:
-- Owner: unrestricted in the active company.
-- Admin: intersection of individual grants and the Owner's company ceiling.
-- Staff: exact grants assigned by Owner/Admin; never inherit the Admin ceiling.
create or replace function public.fn_has_manual_permission(p_required_permissions text[])
returns boolean
language plpgsql
stable
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_role text;
  v_profile_permissions text[];
  v_role_permissions jsonb;
  v_admin_ceiling text[];
begin
  if auth.uid() is null or v_company_id is null
     or p_required_permissions is null
     or cardinality(p_required_permissions) = 0 then
    return false;
  end if;

  select lower(btrim(coalesce(p.role,''))),
         p.permissions,
         r.permissions
    into v_role, v_profile_permissions, v_role_permissions
  from public.profiles p
  left join public.roles r on r.id = p.role_id
    and (r.company_id = p.company_id or r.company_id is null)
  where p.auth_user_id = auth.uid()::text
    and p.company_id = v_company_id
    and coalesce(p.is_deleted,false) = false
    and coalesce(p.is_active,true) = true
  order by p.created_at nulls last, p.id
  limit 1;

  if v_role is null then return false; end if;
  if v_role = 'owner' then return true; end if;

  if v_role = 'admin' then
    select c.admin_permission_ceiling into v_admin_ceiling
    from public.companies c where c.id = v_company_id;
    if v_admin_ceiling is null or 'all' = any(v_admin_ceiling)
       or v_profile_permissions is null
       or 'all' = any(v_profile_permissions) then
      return false;
    end if;

    return exists (
      select 1
      from unnest(v_profile_permissions) granted(permission)
      join unnest(v_admin_ceiling) ceiling(permission)
        on lower(granted.permission) = lower(ceiling.permission)
      join unnest(p_required_permissions) required(permission)
        on lower(granted.permission) = lower(required.permission)
    );
  end if;

  -- Staff access is based on the exact grants assigned to the Staff profile
  -- or its company/global role template. Owner grants are not capped by Admin.
  if v_profile_permissions is not null then
    return exists (
      select 1
      from unnest(v_profile_permissions) granted(permission)
      join unnest(p_required_permissions) required(permission)
        on lower(granted.permission) = lower(required.permission)
        or lower(granted.permission) = 'all'
    );
  end if;

  if jsonb_typeof(v_role_permissions) = 'array' then
    return exists (
      select 1
      from jsonb_array_elements_text(v_role_permissions) granted(permission)
      join unnest(p_required_permissions) required(permission)
        on lower(granted.permission) = lower(required.permission)
        or lower(granted.permission) = 'all'
    );
  end if;

  return false;
end;
$function$;

revoke all on function public.fn_has_manual_permission(text[]) from public, anon;
grant execute on function public.fn_has_manual_permission(text[]) to authenticated, service_role;


-- Resolve Admin grants only inside the authenticated active tenant. This
-- prevents a multi-company identity from borrowing another tenant's grants.
create or replace function public.fn_admin_permission_ceiling_allows(p_requested_permissions text[])
returns boolean
language plpgsql
stable
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_role text;
  v_individual_permissions text[];
  v_company_ceiling text[];
begin
  if auth.uid() is null or v_company_id is null or p_requested_permissions is null then
    return false;
  end if;
  if 'all' = any(p_requested_permissions) then return false; end if;

  select lower(btrim(coalesce(p.role,''))), p.permissions
    into v_role, v_individual_permissions
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and p.company_id = v_company_id
    and coalesce(p.is_deleted,false) = false
    and coalesce(p.is_active,true) = true
  order by p.created_at nulls last, p.id
  limit 1;

  if v_role = 'owner' then return true; end if;
  if v_role is distinct from 'admin'
     or v_individual_permissions is null
     or 'all' = any(v_individual_permissions) then
    return false;
  end if;
  if not public.fn_has_manual_permission(array['employees']::text[]) then return false; end if;

  select c.admin_permission_ceiling into v_company_ceiling
  from public.companies c where c.id = v_company_id;
  if v_company_ceiling is null or 'all' = any(v_company_ceiling) then return false; end if;

  return not exists (
    select 1
    from unnest(p_requested_permissions) requested(permission)
    where lower(btrim(requested.permission)) <> 'dashboard'
      and (
        not exists (
          select 1 from unnest(v_individual_permissions) individual(permission)
          where lower(btrim(individual.permission)) = lower(btrim(requested.permission))
        )
        or not exists (
          select 1 from unnest(v_company_ceiling) ceiling(permission)
          where lower(btrim(ceiling.permission)) = lower(btrim(requested.permission))
        )
      )
  );
end;
$function$;

revoke all on function public.fn_admin_permission_ceiling_allows(text[]) from public, anon;
grant execute on function public.fn_admin_permission_ceiling_allows(text[]) to authenticated, service_role;

commit;
