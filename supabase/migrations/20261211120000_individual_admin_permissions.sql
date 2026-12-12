-- Individual Admin grants bounded by the company-wide Owner ceiling.
-- This migration changes schema/code only; it is not applied to Production here.
begin;

alter table public.profiles
  add column if not exists admin_permission_template text not null default 'custom';

do $constraint$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.profiles'::regclass
      and conname = 'profiles_admin_permission_template_check'
  ) then
    alter table public.profiles
      add constraint profiles_admin_permission_template_check
      check (admin_permission_template in (
        'operations','hr','finance','support','custom'
      ));
  end if;
end;
$constraint$;

-- Existing Admin grants are narrowed to the intersection during rollout so
-- every legacy Admin remains editable and no permission is widened. The prior
-- guard requires an end-user JWT, so disable only that trigger during this
-- trusted schema backfill; transaction rollback restores it on failure.
alter table public.profiles disable trigger trg_profiles_guard_owner_role;
update public.profiles p
set permissions = coalesce((
      select array_agg(distinct lower(btrim(granted.permission)) order by lower(btrim(granted.permission)))
      from unnest(coalesce(p.permissions,array[]::text[])) granted(permission)
      join public.companies c on c.id = p.company_id
      cross join lateral unnest(c.admin_permission_ceiling) allowed(permission)
      where lower(btrim(granted.permission)) = lower(btrim(allowed.permission))
        and lower(btrim(granted.permission)) not in ('all','dashboard')
    ), array[]::text[]),
    admin_permission_template = coalesce(nullif(p.admin_permission_template,''),'custom')
where lower(btrim(coalesce(p.role,''))) = 'admin';
alter table public.profiles enable trigger trg_profiles_guard_owner_role;

-- Admin effective access is the intersection of the Owner's ceiling and the
-- explicit profile grants. An empty grant list means dashboard only.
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
  if v_admin_ceiling is null or 'all' = any(v_admin_ceiling) then return false; end if;

  if v_role = 'admin' then
    if v_profile_permissions is null or 'all' = any(v_profile_permissions) then
      return false;
    end if;
    return exists (
      select 1
      from unnest(v_profile_permissions) individual(permission)
      join unnest(v_admin_ceiling) ceiling(permission)
        on lower(individual.permission) = lower(ceiling.permission)
      join unnest(p_required_permissions) required(permission)
        on lower(individual.permission) = lower(required.permission)
    );
  end if;

  -- Existing Staff profile grants and role-template grants are intersected
  -- with the same company ceiling, including legacy grants already in the DB.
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

-- POS reversal is an Admin-only operation, but Admin status alone is not
-- sufficient: the individual Admin must also hold the Owner-approved POS grant.
-- Owners retain their implicit highest authority. Rewrite only the known legacy
-- guard and fail the migration if the deployed RPC definition has drifted.
do $pos_reversal_admin_permission$
declare
  v_definition text;
begin
  if to_regprocedure('public.rpc_reverse_pos_sale(uuid,uuid,text)') is null then
    raise exception 'POS permission migration stopped: reversal RPC is missing';
  end if;
  select pg_get_functiondef('public.rpc_reverse_pos_sale(uuid,uuid,text)'::regprocedure)
    into v_definition;
  if position('v_is_admin boolean := public.is_admin();' in v_definition)=0
     or position('Admin only reversal' in v_definition)=0 then
    raise exception 'POS permission migration stopped: reversal authorization definition drifted';
  end if;

  -- Match the guard independent of source indentation/line wrapping. Keep the
  -- existing Admin-only restriction, add the individual POS grant, and allow
  -- Owner explicitly even if the legacy is_admin() helper excludes Owner.
  v_definition := regexp_replace(
    v_definition,
    $pattern$if not v_is_admin then[[:space:]]*raise exception 'Admin only reversal' using errcode='42501';[[:space:]]*end if;$pattern$,
    $replacement$
      if lower(btrim(coalesce(public.current_user_role(),''))) not in ('admin','owner') then
        raise exception 'Admin only reversal' using errcode='42501';
      end if;
      if lower(btrim(coalesce(public.current_user_role(),''))) = 'admin'
         and not public.fn_has_manual_permission(array['pos']::text[]) then
        raise exception 'Admin lacks POS permission' using errcode='42501';
      end if;
$replacement$,
    'g'
  );

  if position('if not v_is_admin then' in v_definition)>0
     or position('fn_has_manual_permission' in v_definition)=0
     or position('Admin lacks POS permission' in v_definition)=0
     or position('not in (''admin'',''owner'')' in v_definition)=0 then
    raise exception 'POS permission migration stopped: replacement verification failed';
  end if;
  execute v_definition;
end;
$pos_reversal_admin_permission$;

-- Admins may manage Staff only within BOTH their own individual grants and
-- the Owner's company-wide ceiling. The company ceiling alone is not sufficient:
-- otherwise an Admin with employees permission could delegate modules they do
-- not personally possess to Staff or create over-privileged Role Templates.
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
  v_individual_permissions text[];
  v_company_ceiling text[];
begin
  if auth.uid() is null or p_requested_permissions is null then return false; end if;
  if 'all' = any(p_requested_permissions) then return false; end if;

  select p.company_id, lower(btrim(coalesce(p.role,''))), p.permissions
    into v_company_id, v_role, v_individual_permissions
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and coalesce(p.is_deleted,false) = false
    and coalesce(p.is_active,true) = true
  order by p.created_at nulls last, p.id
  limit 1;

  if v_role = 'owner' then return true; end if;
  if v_role is distinct from 'admin' or v_company_id is null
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

-- A non-Owner cannot create, promote, edit, or change credentials/grants of an
-- Admin profile. Existing Admin-to-Staff restrictions remain in the prior guard.
create or replace function public.fn_guard_admin_profile_owner_only()
returns trigger
language plpgsql
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_actor_role text;
  v_actor_company uuid;
  v_target_is_admin boolean;
begin
  if current_user in ('service_role','postgres','supabase_admin') then return new; end if;
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;

  v_target_is_admin :=
    lower(btrim(coalesce(new.role,''))) = 'admin'
    or (tg_op = 'UPDATE' and lower(btrim(coalesce(old.role,''))) = 'admin');

  if not v_target_is_admin then return new; end if;

  select lower(btrim(coalesce(p.role,''))), p.company_id
    into v_actor_role, v_actor_company
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and coalesce(p.is_deleted,false) = false
    and coalesce(p.is_active,true) = true
  order by p.created_at nulls last, p.id
  limit 1;

  if v_actor_role is distinct from 'owner' then
    raise exception 'Only the company Owner can create or manage Admin accounts and permissions' using errcode = '42501';
  end if;
  if v_actor_company is null or new.company_id <> v_actor_company then
    raise exception 'Admin profile must belong to the Owner company' using errcode = '42501';
  end if;
  if lower(btrim(coalesce(new.role,''))) = 'admin' then
    if new.role_id is not null then
      raise exception 'Admin accounts cannot use Staff role templates' using errcode = '22023';
    end if;
    if new.permissions is null or 'all' = any(new.permissions) then
      raise exception 'Admin permissions must be an explicit list' using errcode = '22023';
    end if;
    if exists (
      select 1 from unnest(new.permissions) requested(permission)
      where lower(requested.permission) <> 'dashboard'
        and not exists (
          select 1 from public.companies c
          cross join lateral unnest(c.admin_permission_ceiling) allowed(permission)
          where c.id = new.company_id
            and lower(allowed.permission) = lower(requested.permission)
        )
    ) then
      raise exception 'Admin permissions cannot exceed the Owner permission ceiling' using errcode = '42501';
    end if;
  end if;
  return new;
end;
$function$;

drop trigger if exists trg_profiles_admin_owner_only on public.profiles;
create trigger trg_profiles_admin_owner_only
before insert or update on public.profiles
for each row execute function public.fn_guard_admin_profile_owner_only();

-- Do not let a ceiling reduction silently leave an Admin with out-of-ceiling
-- grants. Owner must edit those Admin grants first.
create or replace function public.fn_guard_admin_grants_within_ceiling()
returns trigger
language plpgsql
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_actor_role text;
begin
  if new.admin_permission_ceiling is not distinct from old.admin_permission_ceiling then
    return new;
  end if;
  if current_user in ('service_role','postgres','supabase_admin') then return new; end if;

  select lower(btrim(coalesce(p.role,''))) into v_actor_role
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and coalesce(p.is_deleted,false) = false
    and coalesce(p.is_active,true) = true
  order by p.created_at nulls last, p.id
  limit 1;

  if v_actor_role is distinct from 'owner' then
    raise exception 'Only the company Owner can change the Admin permission ceiling' using errcode = '42501';
  end if;

  if exists (
    select 1 from public.profiles p
    cross join lateral unnest(coalesce(p.permissions,array[]::text[])) granted(permission)
    where p.company_id = new.id
      and lower(btrim(coalesce(p.role,''))) = 'admin'
      and coalesce(p.is_active,true) = true
      and coalesce(p.is_deleted,false) = false
      and lower(granted.permission) <> 'dashboard'
      and not exists (
        select 1 from unnest(new.admin_permission_ceiling) allowed(permission)
        where lower(allowed.permission) = lower(granted.permission)
      )
  ) then
    raise exception 'Reduce Admin individual grants before lowering the company ceiling' using errcode = '42501';
  end if;
  return new;
end;
$function$;

drop trigger if exists zzz_companies_admin_grants_ceiling_guard on public.companies;
create trigger zzz_companies_admin_grants_ceiling_guard
before update of admin_permission_ceiling on public.companies
for each row execute function public.fn_guard_admin_grants_within_ceiling();

-- PIN unlock must return effective Admin grants, not the company ceiling alone.
do $verify_staff_pin_individual_admin$
declare
  v_definition text;
  v_old text := $old$
  elsif v_role_lower = 'admin' then
    select c.admin_permission_ceiling into v_permissions
    from public.companies c where c.id = v_profile.company_id;
    v_permissions := coalesce(v_permissions, array[]::text[]);
$old$;
  v_new text := $new$
  elsif v_role_lower = 'admin' then
    select coalesce(array_agg(granted.permission order by granted.permission), array[]::text[])
      into v_permissions
    from unnest(coalesce(v_profile.profile_permissions,array[]::text[])) granted(permission)
    join public.companies c on c.id = v_profile.company_id
    cross join lateral unnest(c.admin_permission_ceiling) allowed(permission)
    where lower(granted.permission) = lower(allowed.permission)
      and lower(granted.permission) <> 'all';
$new$;
begin
  select pg_get_functiondef('public.verify_staff_pin(uuid,text)'::regprocedure)
    into v_definition;
  if position(v_old in v_definition) = 0 then
    raise exception 'Individual Admin migration stopped: verify_staff_pin definition changed';
  end if;
  v_definition := replace(v_definition, v_old, v_new);
  if position(v_old in v_definition) > 0 or position(v_new in v_definition) = 0 then
    raise exception 'Individual Admin migration stopped: PIN permission replacement verification failed';
  end if;
  execute v_definition;
end;
$verify_staff_pin_individual_admin$;

commit;
