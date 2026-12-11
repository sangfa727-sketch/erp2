-- Owner / Admin permission ceiling.
-- Admin access is explicit and can never exceed the module grants assigned by the Owner.

begin;

-- Never infer a broad permission grant from legacy NULL or wildcard Admin
-- grants. Existing explicit module arrays are preserved; NULL/'all' becomes
-- dashboard-only until the verified Owner explicitly grants individual access.
-- The legacy profile trigger requires an end-user JWT, so disable only that
-- trigger for this trusted migration backfill and restore it immediately.
do $disable_legacy_profile_guard$
begin
  if exists (
    select 1 from pg_trigger
    where tgrelid = 'public.profiles'::regclass
      and tgname = 'trg_profiles_guard_owner_role'
      and not tgisinternal
  ) then
    alter table public.profiles disable trigger trg_profiles_guard_owner_role;
  end if;
end;
$disable_legacy_profile_guard$;

update public.profiles
set permissions = array[]::text[]
where lower(btrim(coalesce(role,''))) = 'admin'
  and (permissions is null or 'all' = any(permissions));

do $restore_legacy_profile_guard$
begin
  if exists (
    select 1 from pg_trigger
    where tgrelid = 'public.profiles'::regclass
      and tgname = 'trg_profiles_guard_owner_role'
      and not tgisinternal
  ) then
    alter table public.profiles enable trigger trg_profiles_guard_owner_role;
  end if;
end;
$restore_legacy_profile_guard$;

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

  -- Admin never inherits a wildcard or a role-template grant. Only the
  -- explicit profile permission array assigned by the Owner is authoritative.
  if v_role = 'admin' then
    if v_profile_permissions is null
       or 'all' = any(v_profile_permissions) then
      return false;
    end if;
    return exists (
      select 1
      from unnest(v_profile_permissions) granted(permission)
      join unnest(p_required_permissions) required(permission)
        on lower(granted.permission) = lower(required.permission)
    );
  end if;

  if v_profile_permissions is not null then
    if 'all' = any(v_profile_permissions) then return true; end if;
    return exists (
      select 1
      from unnest(v_profile_permissions) granted(permission)
      join unnest(p_required_permissions) required(permission)
        on lower(granted.permission) = lower(required.permission)
    );
  end if;

  if jsonb_typeof(v_role_permissions) = 'array' then
    if v_role_permissions ? 'all' then return true; end if;
    return exists (
      select 1
      from jsonb_array_elements_text(v_role_permissions) granted(permission)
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
  v_ceiling text[];
begin
  if auth.uid() is null or p_requested_permissions is null then return false; end if;

  select lower(btrim(coalesce(p.role,''))), p.permissions
    into v_role, v_ceiling
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and coalesce(p.is_deleted,false) = false
    and coalesce(p.is_active,true) = true
  order by p.created_at nulls last, p.id
  limit 1;

  if v_role = 'owner' then return true; end if;
  if v_role <> 'admin' or v_ceiling is null then return false; end if;
  if not public.fn_has_manual_permission(array['employees']::text[]) then return false; end if;
  if 'all' = any(p_requested_permissions) then return false; end if;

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

-- Staff/profile management is an Admin module privilege, not a role-only privilege.
create or replace function public.fn_guard_profile_role_changes()
returns trigger
language plpgsql
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_actor_company uuid;
  v_actor_role text;
  v_role_permissions jsonb;
begin
  if new.role_id is not null and not exists (
    select 1 from public.roles r where r.id = new.role_id
      and (r.company_id is null or r.company_id = new.company_id)
  ) then
    raise exception 'Role must belong to this company or be a global role' using errcode = '42501';
  end if;

  if current_user = 'service_role' then return new; end if;
  if tg_op = 'INSERT' and new.auth_user_id is not null then
    raise exception 'Only trusted server operations can link a profile to an Auth identity' using errcode = '42501';
  elsif tg_op = 'UPDATE' and new.auth_user_id is distinct from old.auth_user_id then
    raise exception 'Only trusted server operations can change a profile Auth identity' using errcode = '42501';
  end if;
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;

  if tg_op = 'UPDATE' and old.auth_user_id = auth.uid()::text then
    v_actor_company := old.company_id;
    v_actor_role := lower(btrim(coalesce(old.role,'')));
  else
    select p.company_id, lower(btrim(coalesce(p.role,'')))
      into v_actor_company, v_actor_role
    from public.profiles p
    where p.auth_user_id = auth.uid()::text
      and coalesce(p.is_deleted,false) = false
      and coalesce(p.is_active,true) = true
    order by p.created_at nulls last, p.id
    limit 1;
  end if;

  if v_actor_company is null or v_actor_role not in ('admin','owner') then
    raise exception 'Only an active company Admin or Owner can manage staff profiles' using errcode = '42501';
  end if;
  if v_actor_role = 'owner' then return new; end if;

  if not public.fn_has_manual_permission(array['employees']::text[]) then
    raise exception 'Admin requires employees permission to manage staff profiles' using errcode = '42501';
  end if;

  -- set_staff_pin is SECURITY DEFINER and may initialize the PIN of a newly
  -- appointed Admin. Permit only a login_pin-only NULL -> hash transition;
  -- direct profile edits remain blocked by RLS and the privileged-target guard.
  if tg_op = 'UPDATE'
     and lower(btrim(coalesce(old.role,''))) = 'admin'
     and lower(btrim(coalesce(new.role,''))) = 'admin'
     and old.company_id = v_actor_company
     and old.login_pin is null
     and new.login_pin is not null
     and (to_jsonb(new) - 'login_pin') = (to_jsonb(old) - 'login_pin') then
    return new;
  end if;

  if tg_op = 'INSERT' then
    if new.company_id <> v_actor_company
       or lower(btrim(coalesce(new.role,''))) = 'owner' then
      raise exception 'Company admins cannot create Owner or cross-tenant profiles' using errcode = '42501';
    end if;
  elsif tg_op = 'UPDATE' then
    if old.company_id <> v_actor_company or new.company_id <> v_actor_company
       or lower(btrim(coalesce(old.role,''))) in ('admin','owner')
       or lower(btrim(coalesce(new.role,''))) = 'owner' then
      raise exception 'Company admins cannot modify privileged targets, create Owners, or cross tenants' using errcode = '42501';
    end if;
  end if;

  -- Admin profiles inherit the single company-wide ceiling; never persist
  -- per-Admin grants or a Staff role template on the promoted profile.
  if lower(btrim(coalesce(new.role,''))) = 'admin' then
    if new.role_id is not null or new.permissions is not null then
      raise exception 'Admin profiles must use the shared company permission ceiling' using errcode = '42501';
    end if;
    -- A promoted Staff member must receive a fresh Admin PIN. This prevents
    -- carrying forward a Staff credential after privilege elevation.
    new.login_pin := null;
  else
    if new.permissions is not null
       and not public.fn_admin_permission_ceiling_allows(new.permissions) then
      raise exception 'Staff permissions cannot exceed the Admin permission ceiling' using errcode = '42501';
    end if;
  end if;

  if new.role_id is not null then
    select r.permissions into v_role_permissions
    from public.roles r
    where r.id = new.role_id
      and (r.company_id is null or r.company_id = new.company_id);
    if not public.fn_admin_role_permission_ceiling_allows(v_role_permissions) then
      raise exception 'Assigned role permissions exceed the Admin permission ceiling' using errcode = '42501';
    end if;
  end if;

  return new;
end;
$function$;

drop trigger if exists trg_profiles_guard_owner_role on public.profiles;
create trigger trg_profiles_guard_owner_role
before insert or update on public.profiles
for each row execute function public.fn_guard_profile_role_changes();


-- Prevent an Owner from shrinking an Admin ceiling while existing Staff or
-- assigned role templates still contain permissions outside the new ceiling.
create or replace function public.fn_guard_owner_admin_permission_ceiling()
returns trigger
language plpgsql
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_actor_role text;
  v_company_id uuid;
  v_has_out_of_ceiling_grants boolean;
begin
  if current_user = 'service_role' then return new; end if;

  if tg_op = 'UPDATE' then
    if lower(btrim(coalesce(old.role,''))) <> 'admin'
       or lower(btrim(coalesce(new.role,''))) <> 'admin'
       or new.permissions is not distinct from old.permissions then
      return new;
    end if;
    v_company_id := old.company_id;
  elsif tg_op = 'INSERT' then
    if lower(btrim(coalesce(new.role,''))) <> 'admin' then return new; end if;
    v_company_id := new.company_id;
  else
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
  order by p.created_at nulls last,p.id
  limit 1;

  if v_actor_role is distinct from 'owner' then
    raise exception 'Only the Owner can create or change an Admin permission ceiling' using errcode = '42501';
  end if;
  if new.permissions is null or 'all' = any(new.permissions) then
    raise exception 'Admin permission ceiling must be an explicit module list' using errcode = '42501';
  end if;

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
      and staff.id <> new.id
      and lower(btrim(coalesce(staff.role,''))) not in ('admin','owner')
      and exists (
        select 1 from unnest(effective.effective_permissions) granted(permission)
        where lower(granted.permission) = 'all'
          or (lower(granted.permission) <> 'dashboard' and not exists (
            select 1 from unnest(new.permissions) allowed(permission)
            where lower(allowed.permission) = lower(granted.permission)
          ))
      )
  ) into v_has_out_of_ceiling_grants;

  if v_has_out_of_ceiling_grants then
    raise exception 'Align Staff and Role permissions before creating or lowering this Admin ceiling' using errcode = '42501';
  end if;

  return new;
end;
$function$;

drop trigger if exists trg_profiles_owner_admin_ceiling on public.profiles;
create trigger trg_profiles_owner_admin_ceiling
before insert or update on public.profiles
for each row execute function public.fn_guard_owner_admin_permission_ceiling();

drop policy if exists profiles_insert on public.profiles;
create policy profiles_insert on public.profiles
for insert to authenticated
with check (
  company_id = public.get_my_company_id()
  and (
    lower(btrim(coalesce(public.current_user_role(),''))) = 'owner'
    or (
      lower(btrim(coalesce(public.current_user_role(),''))) = 'admin'
      and public.fn_has_manual_permission(array['employees']::text[])
      and lower(btrim(coalesce(role,''))) <> 'owner'
    )
  )
);

drop policy if exists profiles_update on public.profiles;
create policy profiles_update on public.profiles
for update to authenticated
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
)
with check (
  company_id = public.get_my_company_id()
  and (
    lower(btrim(coalesce(public.current_user_role(),''))) = 'owner'
    or (
      lower(btrim(coalesce(public.current_user_role(),''))) = 'admin'
      and public.fn_has_manual_permission(array['employees']::text[])
      and lower(btrim(coalesce(role,''))) <> 'owner'
      and (
        lower(btrim(coalesce(role,''))) <> 'admin'
        or (role_id is null and permissions is null)
      )
    )
  )
);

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

-- Admin role templates must stay inside the Owner-granted module ceiling.
drop policy if exists roles_insert on public.roles;
create policy roles_insert on public.roles
for insert to authenticated
with check (
  company_id = public.get_my_company_id()
  and (
    lower(btrim(coalesce(public.current_user_role(),''))) = 'owner'
    or (
      lower(btrim(coalesce(public.current_user_role(),''))) = 'admin'
      and public.fn_admin_role_permission_ceiling_allows(permissions)
    )
  )
);

drop policy if exists roles_update on public.roles;
create policy roles_update on public.roles
for update to authenticated
using (
  company_id = public.get_my_company_id()
  and (
    lower(btrim(coalesce(public.current_user_role(),''))) = 'owner'
    or (
      lower(btrim(coalesce(public.current_user_role(),''))) = 'admin'
      and public.fn_has_manual_permission(array['employees']::text[])
    )
  )
)
with check (
  company_id = public.get_my_company_id()
  and (
    lower(btrim(coalesce(public.current_user_role(),''))) = 'owner'
    or (
      lower(btrim(coalesce(public.current_user_role(),''))) = 'admin'
      and public.fn_admin_role_permission_ceiling_allows(permissions)
    )
  )
);

drop policy if exists roles_delete on public.roles;
create policy roles_delete on public.roles
for delete to authenticated
using (
  company_id = public.get_my_company_id()
  and (
    lower(btrim(coalesce(public.current_user_role(),''))) = 'owner'
    or (
      lower(btrim(coalesce(public.current_user_role(),''))) = 'admin'
      and public.fn_has_manual_permission(array['employees']::text[])
    )
  )
);

-- Ordinary company settings require the settings module. Critical controls are
-- separately guarded by a trigger and remain Owner-only.
drop policy if exists companies_update on public.companies;
create policy companies_update on public.companies
for update to authenticated
using (
  id = public.get_my_company_id()
  and (
    lower(btrim(coalesce(public.current_user_role(),''))) = 'owner'
    or (
      lower(btrim(coalesce(public.current_user_role(),''))) = 'admin'
      and public.fn_has_manual_permission(array['settings']::text[])
    )
  )
)
with check (
  id = public.get_my_company_id()
  and (
    lower(btrim(coalesce(public.current_user_role(),''))) = 'owner'
    or (
      lower(btrim(coalesce(public.current_user_role(),''))) = 'admin'
      and public.fn_has_manual_permission(array['settings']::text[])
    )
  )
);

create or replace function public.fn_guard_company_critical_settings()
returns trigger
language plpgsql
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_role text := lower(btrim(coalesce(public.current_user_role(),'')));
begin
  if current_user = 'service_role' then return new; end if;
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

drop trigger if exists trg_companies_guard_critical_settings on public.companies;
create trigger trg_companies_guard_critical_settings
before update on public.companies
for each row execute function public.fn_guard_company_critical_settings();

-- PIN changes require employees permission. Admins may only change Staff PINs.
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

  select lower(btrim(coalesce(p.role,''))), p.login_pin into v_target_role, v_target_pin
  from public.profiles p
  where p.id = p_profile_id
    and p.company_id = v_company_id
    and coalesce(p.is_deleted,false) = false
    and coalesce(p.is_active,true) = true
  for update;

  if not found then
    raise exception 'Staff profile not found in your company' using errcode = '42501';
  end if;
  if v_target_role = 'owner' and v_role <> 'owner' then
    raise exception 'Only the company Owner can change an Owner PIN' using errcode = '42501';
  end if;
  if v_target_role = 'admin' and v_role <> 'owner' and v_target_pin is not null then
    raise exception 'Admins may only set the initial PIN for a newly appointed Admin' using errcode = '42501';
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
grant execute on function public.set_staff_pin(uuid,text) to authenticated;

-- Keep lock-screen authorization aligned with the same Owner/Admin model.
do $verify_staff_pin$
declare
  v_definition text;
  v_old text := $old$
  if v_role_lower in ('admin', 'owner') then
    v_permissions := array['all'];
  elsif v_profile.profile_permissions is not null then
$old$;
  v_new text := $new$
  if v_role_lower = 'owner' then
    v_permissions := array['all'];
  elsif v_role_lower = 'admin' then
    if v_profile.profile_permissions is not null then
      v_permissions := array_remove(v_profile.profile_permissions, 'all');
    end if;
  elsif v_profile.profile_permissions is not null then
$new$;
begin
  select pg_get_functiondef('public.verify_staff_pin(uuid,text)'::regprocedure)
    into v_definition;
  if position(v_old in v_definition) = 0 then
    raise exception 'Permission migration stopped: verify_staff_pin definition changed';
  end if;
  v_definition := replace(v_definition, v_old, v_new);
  if position(v_old in v_definition) > 0 or position(v_new in v_definition) = 0 then
    raise exception 'Permission migration stopped: verify_staff_pin replacement verification failed';
  end if;
  execute v_definition;
end;
$verify_staff_pin$;

-- Financial reconciliation requires the money_flow module, not merely an Admin role.
do $reconcile_guard$
declare
  v_definition text;
  v_old text := $old$
  if lower(coalesce(public.current_user_role(), '')) not in ('admin', 'owner') then
    raise exception 'Only a company admin can reconcile financial data' using errcode = '42501';
  end if;
$old$;
  v_new text := $new$
  perform public.fn_assert_manual_permission(array['money_flow']::text[]);
$new$;
begin
  select pg_get_functiondef('public.rpc_reconcile_company_money_flow()'::regprocedure)
    into v_definition;
  if position(v_old in v_definition) = 0 then
    raise exception 'Permission migration stopped: money-flow reconciliation guard changed';
  end if;
  v_definition := replace(v_definition, v_old, v_new);
  if position(v_old in v_definition) > 0 or position(v_new in v_definition) = 0 then
    raise exception 'Permission migration stopped: money-flow guard replacement failed';
  end if;
  execute v_definition;
end;
$reconcile_guard$;

-- POS reversal requires POS permission. Do not redefine is_admin(), which has
-- unrelated compatibility semantics in the existing application.
do $pos_reversal_guard$
declare
  v_definition text;
  v_old_decl text := '  v_is_admin boolean := public.is_admin();';
  v_old_check text := $old$
  if not v_is_admin then raise exception 'Admin only reversal' using errcode='42501'; end if;
$old$;
  v_new_check text := $new$
  perform public.fn_assert_manual_permission(array['pos']::text[]);
$new$;
begin
  select pg_get_functiondef('public.rpc_reverse_pos_sale(uuid,uuid,text)'::regprocedure)
    into v_definition;
  if position(v_old_decl in v_definition) = 0 or position(v_old_check in v_definition) = 0 then
    raise exception 'Permission migration stopped: POS reversal definition changed';
  end if;
  v_definition := replace(v_definition, v_old_decl, '');
  v_definition := replace(v_definition, v_old_check, v_new_check);
  if position(v_old_decl in v_definition) > 0 or position(v_old_check in v_definition) > 0
     or position(v_new_check in v_definition) = 0 then
    raise exception 'Permission migration stopped: POS reversal guard replacement failed';
  end if;
  execute v_definition;
end;
$pos_reversal_guard$;

-- Tenant-scoped Support data additionally requires its own module permission.
drop policy if exists support_conv_company_scoped on public.support_conversations;
create policy support_conv_company_scoped on public.support_conversations
for all to authenticated
using (
  company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['support_chat']::text[])
)
with check (
  company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['support_chat']::text[])
);

drop policy if exists support_msg_company_scoped on public.support_messages;
create policy support_msg_company_scoped on public.support_messages
for all to authenticated
using (
  conversation_id in (
    select c.id from public.support_conversations c
    where c.company_id = public.get_my_company_id()
  )
  and public.fn_has_manual_permission(array['support_chat']::text[])
)
with check (
  conversation_id in (
    select c.id from public.support_conversations c
    where c.company_id = public.get_my_company_id()
  )
  and public.fn_has_manual_permission(array['support_chat']::text[])
);

drop policy if exists support_tickets_company_scoped on public.support_tickets;
create policy support_tickets_company_scoped on public.support_tickets
for all to authenticated
using (
  company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['support_tickets']::text[])
)
with check (
  company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['support_tickets']::text[])
);

drop policy if exists support_pend_company_scoped on public.support_pending_orders;
create policy support_pend_company_scoped on public.support_pending_orders
for all to authenticated
using (
  company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['support_orders']::text[])
)
with check (
  company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['support_orders']::text[])
);

commit;
