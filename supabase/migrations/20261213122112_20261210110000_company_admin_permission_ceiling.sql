-- Company-wide Admin Permission Ceiling.
-- One immutable-by-Admin ceiling per tenant; all Admins share it.
-- Missing or malformed ceiling data fails closed; Staff/Role grants remain subsets.
begin;

alter table public.companies
  add column if not exists admin_permission_ceiling text[] not null default array[]::text[];

-- Preserve the least-privilege intersection of the currently active Admin grants.
-- This avoids widening access when legacy Admin profiles differ.
-- Migration runners use a privileged database role without an end-user JWT.
-- Preserve the app-level critical-settings guard while allowing trusted schema
-- migrations to backfill the new permission column.
create or replace function public.fn_guard_company_critical_settings()
returns trigger
language plpgsql
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_role text := lower(btrim(coalesce(public.current_user_role(),'')));
begin
  if current_user in ('service_role','postgres','supabase_admin') then return new; end if;
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  if v_role = 'owner' then return new; end if;
  if v_role <> 'admin' or not public.fn_has_manual_permission(array['settings']::text[]) then
    raise exception 'Only an Owner or an Admin with settings permission can update company settings' using errcode = '42501';
  end if;
  if new.allow_price_edit is distinct from old.allow_price_edit
     or new.allow_negative_stock is distinct from old.allow_negative_stock
     or new.is_active is distinct from old.is_active then
    raise exception 'Critical company controls can only be changed by the Owner' using errcode = '42501';
  end if;
  return new;
end;
$function$;

-- Seed the initial ceiling without taking away any existing explicit Staff
-- or assigned Role Template module grants. Existing Admin grants contribute only
-- their intersection across all active Admins; NULL/wildcard Admin grants do not
-- widen the ceiling. This also handles companies that have no Admin account yet.
update public.companies c
set admin_permission_ceiling = coalesce((
  select array_agg(distinct seed.permission order by seed.permission)
  from (
    select lower(btrim(granted.permission)) as permission
    from public.profiles first_admin
    cross join lateral unnest(coalesce(first_admin.permissions,array[]::text[])) granted(permission)
    where first_admin.company_id = c.id
      and lower(btrim(coalesce(first_admin.role,''))) = 'admin'
      and coalesce(first_admin.is_active,true) = true
      and coalesce(first_admin.is_deleted,false) = false
      and lower(btrim(granted.permission)) not in ('all','dashboard')
      and not exists (
        select 1
        from public.profiles other_admin
        where other_admin.company_id = c.id
          and lower(btrim(coalesce(other_admin.role,''))) = 'admin'
          and coalesce(other_admin.is_active,true) = true
          and coalesce(other_admin.is_deleted,false) = false
          and (
            other_admin.permissions is null
            or not exists (
              select 1
              from unnest(other_admin.permissions) other_grant(permission)
              where lower(btrim(other_grant.permission)) = lower(btrim(granted.permission))
            )
          )
      )

    union

    -- Preserve currently assigned non-Owner/non-Admin Staff grants.
    select lower(btrim(granted.permission)) as permission
    from public.profiles staff
    left join public.roles assigned_role
      on assigned_role.id = staff.role_id
      and (assigned_role.company_id = staff.company_id or assigned_role.company_id is null)
    cross join lateral (
      select case
        when staff.permissions is not null then staff.permissions
        when jsonb_typeof(assigned_role.permissions) = 'array'
          then array(select jsonb_array_elements_text(assigned_role.permissions))
        else array[]::text[]
      end as effective_permissions
    ) effective
    cross join lateral unnest(effective.effective_permissions) granted(permission)
    where staff.company_id = c.id
      and lower(btrim(coalesce(staff.role,''))) not in ('admin','owner')
      and coalesce(staff.is_active,true) = true
      and coalesce(staff.is_deleted,false) = false
      and lower(btrim(granted.permission)) not in ('all','dashboard')

    union

    -- Keep company-owned Role Templates assignable without silently stripping
    -- their existing module grants. Global templates are covered when assigned
    -- to an active Staff profile above.
    select lower(btrim(granted.permission)) as permission
    from public.roles role_template
    cross join lateral jsonb_array_elements_text(
      case when jsonb_typeof(role_template.permissions) = 'array'
        then role_template.permissions else '[]'::jsonb end
    ) granted(permission)
    where role_template.company_id = c.id
      and lower(btrim(granted.permission)) not in ('all','dashboard')
  ) seed
), array[]::text[]);

-- Stop treating individual Admin profile.permission arrays as the authority.
drop trigger if exists trg_profiles_owner_admin_ceiling on public.profiles;
drop function if exists public.fn_guard_owner_admin_permission_ceiling();

create or replace function public.fn_has_manual_permission(p_required_permissions text[])
returns boolean
language plpgsql
stable
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_role text;
  v_company_id uuid;
  v_profile_permissions text[];
  v_role_permissions jsonb;
  v_admin_ceiling text[];
begin
  if auth.uid() is null or p_required_permissions is null
     or cardinality(p_required_permissions) = 0 then
    return false;
  end if;

  select p.company_id, lower(btrim(coalesce(p.role,''))),
         p.permissions, r.permissions
    into v_company_id, v_role, v_profile_permissions, v_role_permissions
  from public.profiles p
  left join public.roles r on r.id = p.role_id
    and (r.company_id = p.company_id or r.company_id is null)
  where p.auth_user_id = auth.uid()::text
    and coalesce(p.is_deleted,false) = false
    and coalesce(p.is_active,true) = true
  order by p.created_at nulls last, p.id
  limit 1;

  if v_company_id is null then return false; end if;
  if v_role = 'owner' then return true; end if;

  select c.admin_permission_ceiling into v_admin_ceiling
  from public.companies c where c.id = v_company_id;

  if v_role = 'admin' then
    if v_admin_ceiling is null or 'all' = any(v_admin_ceiling) then return false; end if;
    return exists (
      select 1
      from unnest(v_admin_ceiling) granted(permission)
      join unnest(p_required_permissions) required(permission)
        on lower(granted.permission) = lower(required.permission)
    );
  end if;

  -- Staff grants are also bounded by the company ceiling. This applies
  -- immediately to legacy profile grants and role templates, not only future writes.
  if v_admin_ceiling is null or 'all' = any(v_admin_ceiling) then return false; end if;

  if v_profile_permissions is not null then
    return exists (
      select 1
      from unnest(v_profile_permissions) granted(permission)
      join unnest(v_admin_ceiling) ceiling(permission)
        on lower(granted.permission) = lower(ceiling.permission)
      join unnest(p_required_permissions) required(permission)
        on lower(granted.permission) = lower(required.permission)
    );
  end if;

  if jsonb_typeof(v_role_permissions) = 'array' then
    return exists (
      select 1
      from jsonb_array_elements_text(v_role_permissions) granted(permission)
      join unnest(v_admin_ceiling) ceiling(permission)
        on lower(granted.permission) = lower(ceiling.permission)
      join unnest(p_required_permissions) required(permission)
        on lower(granted.permission) = lower(required.permission)
    );
  end if;

  return false;
end;
$function$;

create or replace function public.fn_admin_permission_ceiling_allows(p_requested_permissions text[])
returns boolean
language plpgsql
stable
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_role text;
  v_company_id uuid;
  v_ceiling text[];
begin
  if auth.uid() is null or p_requested_permissions is null then return false; end if;

  select p.company_id, lower(btrim(coalesce(p.role,'')))
    into v_company_id, v_role
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and coalesce(p.is_deleted,false) = false
    and coalesce(p.is_active,true) = true
  order by p.created_at nulls last, p.id
  limit 1;

  if v_role = 'owner' then return true; end if;
  if v_role is distinct from 'admin' or v_company_id is null then return false; end if;
  if not public.fn_has_manual_permission(array['employees']::text[]) then return false; end if;
  if 'all' = any(p_requested_permissions) then return false; end if;

  select c.admin_permission_ceiling into v_ceiling
  from public.companies c where c.id = v_company_id;
  if v_ceiling is null then return false; end if;

  return not exists (
    select 1
    from unnest(p_requested_permissions) requested(permission)
    where lower(requested.permission) <> 'dashboard'
      and not exists (
        select 1 from unnest(v_ceiling) granted(permission)
        where lower(granted.permission) = lower(requested.permission)
      )
  );
end;
$function$;

create or replace function public.fn_admin_role_permission_ceiling_allows(p_permissions jsonb)
returns boolean
language plpgsql
stable
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_requested text[];
begin
  if p_permissions is null or jsonb_typeof(p_permissions) <> 'array' then
    return false;
  end if;
  select coalesce(array_agg(value), array[]::text[])
    into v_requested
  from jsonb_array_elements_text(p_permissions) as item(value);
  return public.fn_admin_permission_ceiling_allows(v_requested);
end;
$function$;

revoke all on function public.fn_has_manual_permission(text[]) from public, anon;
grant execute on function public.fn_has_manual_permission(text[]) to authenticated, service_role;
revoke all on function public.fn_admin_permission_ceiling_allows(text[]) from public, anon;
grant execute on function public.fn_admin_permission_ceiling_allows(text[]) to authenticated, service_role;
revoke all on function public.fn_admin_role_permission_ceiling_allows(jsonb) from public, anon;
grant execute on function public.fn_admin_role_permission_ceiling_allows(jsonb) to authenticated, service_role;

-- The ceiling is tenant-owned configuration: only the active Owner can change it.
create or replace function public.fn_guard_company_admin_permission_ceiling()
returns trigger
language plpgsql
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_actor_role text;
  v_company_id uuid;
  v_has_out_of_ceiling_grants boolean;
begin
  if current_user in ('service_role','postgres','supabase_admin') then return new; end if;
  if new.admin_permission_ceiling is not distinct from old.admin_permission_ceiling then
    return new;
  end if;
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;

  select lower(btrim(coalesce(p.role,''))) into v_actor_role
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and coalesce(p.is_deleted,false) = false
    and coalesce(p.is_active,true) = true
  order by p.created_at nulls last, p.id
  limit 1;

  if v_actor_role is distinct from 'owner' then
    raise exception 'Only the company Owner can change the shared Admin permission ceiling' using errcode = '42501';
  end if;
  if new.admin_permission_ceiling is null
     or 'all' = any(new.admin_permission_ceiling)
     or exists (
       select 1 from unnest(new.admin_permission_ceiling) AS item(permission)
       where permission is null or btrim(permission) = ''
     ) then
    raise exception 'Admin permission ceiling must be an explicit module list' using errcode = '22023';
  end if;

  v_company_id := new.id;
  select exists (
    select 1
    from public.profiles staff
    left join public.roles assigned_role on assigned_role.id = staff.role_id
      and (assigned_role.company_id = staff.company_id or assigned_role.company_id is null)
    cross join lateral (
      select case
        when staff.permissions is not null then staff.permissions
        when jsonb_typeof(assigned_role.permissions) = 'array'
          then array(select jsonb_array_elements_text(assigned_role.permissions))
        else array[]::text[]
      end as effective_permissions
    ) effective
    where staff.company_id = v_company_id
      and lower(btrim(coalesce(staff.role,''))) not in ('admin','owner')
      and exists (
        select 1 from unnest(effective.effective_permissions) granted(permission)
        where lower(granted.permission) = 'all'
          or (lower(granted.permission) <> 'dashboard' and not exists (
            select 1 from unnest(new.admin_permission_ceiling) allowed(permission)
            where lower(allowed.permission) = lower(granted.permission)
          ))
      )
  ) into v_has_out_of_ceiling_grants;

  if v_has_out_of_ceiling_grants then
    raise exception 'Align Staff permissions with the shared Admin ceiling before lowering it' using errcode = '42501';
  end if;

  if exists (
    select 1
    from public.roles r
    where r.company_id = v_company_id
      and exists (
        select 1
        from jsonb_array_elements_text(case when jsonb_typeof(r.permissions) = 'array' then r.permissions else '[]'::jsonb end) granted(permission)
        where lower(granted.permission) = 'all'
          or (lower(granted.permission) <> 'dashboard' and not exists (
            select 1 from unnest(new.admin_permission_ceiling) allowed(permission)
            where lower(allowed.permission) = lower(granted.permission)
          ))
      )
  ) then
    raise exception 'Align company Role Templates with the shared Admin ceiling before lowering it' using errcode = '42501';
  end if;

  return new;
end;
$function$;

drop trigger if exists trg_companies_guard_admin_permission_ceiling on public.companies;
create trigger trg_companies_guard_admin_permission_ceiling
before update of admin_permission_ceiling on public.companies
for each row execute function public.fn_guard_company_admin_permission_ceiling();

-- Keep the company-wide setting visible to authenticated members through the
-- existing tenant-scoped companies SELECT policy; no cross-tenant lookup is allowed.

-- The lock-screen verifier must return the same company-wide ceiling as the
-- regular authenticated session; otherwise a PIN unlock could restore stale
-- per-profile Admin permissions in the client.
do $verify_staff_pin_shared_ceiling$
declare
  v_definition text;
  v_old_select text := 'select p.id, p.full_name, p.role, p.role_id, p.login_pin, p.auth_user_id,';
  v_new_select text := 'select p.id, p.full_name, p.role, p.role_id, p.login_pin, p.auth_user_id, p.company_id,';
  v_old_permissions text := $old$
  if v_role_lower = 'owner' then
    v_permissions := array['all'];
  elsif v_role_lower = 'admin' then
    if v_profile.profile_permissions is not null then
      v_permissions := array_remove(v_profile.profile_permissions, 'all');
    end if;
  elsif v_profile.profile_permissions is not null then
$old$;
  v_new_permissions text := $new$
  if v_role_lower = 'owner' then
    v_permissions := array['all'];
  elsif v_role_lower = 'admin' then
    select c.admin_permission_ceiling into v_permissions
    from public.companies c where c.id = v_profile.company_id;
    v_permissions := coalesce(v_permissions, array[]::text[]);
  elsif v_profile.profile_permissions is not null then
$new$;
begin
  select pg_get_functiondef('public.verify_staff_pin(uuid,text)'::regprocedure)
    into v_definition;
  if position(v_old_permissions in v_definition) = 0 then
    raise exception 'Shared ceiling migration stopped: verify_staff_pin permission branch changed';
  end if;
  if position(v_old_select in v_definition) > 0 then
    v_definition := replace(v_definition, v_old_select, v_new_select);
  elsif position('select p.company_id,p.role,p.permissions as profile_permissions into v_profile' in v_definition) = 0 then
    raise exception 'Shared ceiling migration stopped: verify_staff_pin company identity field is unavailable';
  end if;
  v_definition := replace(v_definition, v_old_permissions, v_new_permissions);
  if (
       position(v_new_select in v_definition) = 0
       and position('select p.company_id,p.role,p.permissions as profile_permissions into v_profile' in v_definition) = 0
     )
     or position(v_old_permissions in v_definition) > 0
     or position(v_new_permissions in v_definition) = 0 then
    raise exception 'Shared ceiling migration stopped: verify_staff_pin replacement verification failed';
  end if;
  execute v_definition;
end;
$verify_staff_pin_shared_ceiling$;


-- Serialize Staff/Role grant changes against ceiling changes. A permission grant
-- takes a shared lock on its tenant row; an Owner ceiling update takes the row
-- update lock. This closes the concurrent-write window between subset checks.
create or replace function public.fn_lock_company_admin_ceiling_row()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_actor_company uuid;
  v_lock_company uuid;
begin
  if current_user = 'service_role' or auth.uid() is null then return new; end if;

  select p.company_id into v_actor_company
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and coalesce(p.is_deleted,false) = false
    and coalesce(p.is_active,true) = true
  order by p.created_at nulls last,p.id
  limit 1;

  if tg_table_name = 'profiles' then
    if tg_op = 'UPDATE' then
      v_lock_company := old.company_id;
    else
      v_lock_company := new.company_id;
    end if;
  else
    v_lock_company := new.company_id;
  end if;

  if v_actor_company is not null and v_lock_company = v_actor_company then
    perform 1 from public.companies c where c.id = v_lock_company for share;
  end if;
  return new;
end;
$function$;

drop trigger if exists a_lock_company_admin_ceiling_profiles on public.profiles;
create trigger a_lock_company_admin_ceiling_profiles
before insert or update on public.profiles
for each row execute function public.fn_lock_company_admin_ceiling_row();

drop trigger if exists a_lock_company_admin_ceiling_roles on public.roles;
create trigger a_lock_company_admin_ceiling_roles
before insert or update on public.roles
for each row execute function public.fn_lock_company_admin_ceiling_row();


-- Enforce the same Staff subset invariant for Owner writes as well as Admin
-- writes. Owner controls the ceiling, but cannot create Staff grants above it.
create or replace function public.fn_guard_staff_within_shared_admin_ceiling()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_ceiling text[];
  v_role_permissions jsonb;
  v_effective_permissions text[];
begin
  if auth.uid() is null then return new; end if;
  if lower(btrim(coalesce(new.role,''))) in ('admin','owner') then return new; end if;

  select c.admin_permission_ceiling into v_ceiling
  from public.companies c where c.id = new.company_id;
  if v_ceiling is null then
    raise exception 'Company Admin permission ceiling is unavailable' using errcode = '42501';
  end if;

  if new.permissions is not null then
    v_effective_permissions := new.permissions;
  elsif new.role_id is not null then
    select r.permissions into v_role_permissions
    from public.roles r
    where r.id = new.role_id
      and (r.company_id = new.company_id or r.company_id is null);
    if jsonb_typeof(v_role_permissions) = 'array' then
      select coalesce(array_agg(value),array[]::text[])
        into v_effective_permissions
      from jsonb_array_elements_text(v_role_permissions) as item(value);
    else
      v_effective_permissions := array[]::text[];
    end if;
  else
    v_effective_permissions := array[]::text[];
  end if;

  if 'all' = any(v_effective_permissions) or exists (
    select 1
    from unnest(v_effective_permissions) granted(permission)
    where lower(granted.permission) <> 'dashboard'
      and not exists (
        select 1 from unnest(v_ceiling) allowed(permission)
        where lower(allowed.permission) = lower(granted.permission)
      )
  ) then
    raise exception 'Staff permissions cannot exceed the shared company Admin ceiling' using errcode = '42501';
  end if;
  return new;
end;
$function$;

drop trigger if exists trg_profiles_staff_shared_ceiling on public.profiles;
create trigger trg_profiles_staff_shared_ceiling
before insert or update of company_id, role, role_id, permissions on public.profiles
for each row execute function public.fn_guard_staff_within_shared_admin_ceiling();

-- Company role templates are also bounded, including templates created by the
-- Owner, so a later assignment cannot silently exceed the company ceiling.
create or replace function public.fn_guard_role_template_shared_ceiling()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_ceiling text[];
  v_requested text[];
begin
  if auth.uid() is null or new.company_id is null then return new; end if;

  select c.admin_permission_ceiling into v_ceiling
  from public.companies c where c.id = new.company_id;
  if v_ceiling is null then
    raise exception 'Company Admin permission ceiling is unavailable' using errcode = '42501';
  end if;
  if jsonb_typeof(new.permissions) <> 'array' then
    raise exception 'Role permissions must be an explicit array' using errcode = '22023';
  end if;

  select coalesce(array_agg(value),array[]::text[])
    into v_requested
  from jsonb_array_elements_text(new.permissions) as item(value);

  if 'all' = any(v_requested) or exists (
    select 1
    from unnest(v_requested) granted(permission)
    where lower(granted.permission) <> 'dashboard'
      and not exists (
        select 1 from unnest(v_ceiling) allowed(permission)
        where lower(allowed.permission) = lower(granted.permission)
      )
  ) then
    raise exception 'Role template permissions cannot exceed the shared company Admin ceiling' using errcode = '42501';
  end if;
  return new;
end;
$function$;

drop trigger if exists trg_roles_shared_admin_ceiling on public.roles;
create trigger trg_roles_shared_admin_ceiling
before insert or update of company_id, permissions on public.roles
for each row execute function public.fn_guard_role_template_shared_ceiling();

commit;
