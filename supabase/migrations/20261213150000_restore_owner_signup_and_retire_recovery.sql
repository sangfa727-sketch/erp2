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
    array['all']::text[], 'custom', null, true, false
  );

  return v_company_id;
end;
$function$;

revoke all on function public.fn_signup_create_company(text, text, text)
  from public, anon, authenticated;
grant execute on function public.fn_signup_create_company(text, text, text)
  to service_role;

-- Keep the legacy Auth trigger aligned with the same Owner provisioning contract.
-- Never assign a shared/default PIN; the Owner must establish credentials through Auth.
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid;
  v_company_name text;
begin
  -- The trusted /api/signup route provisions its company and Owner profile
  -- explicitly. Do not let a future attached Auth trigger create a duplicate.
  if coalesce(new.raw_app_meta_data->>'erp2_signup_flow', '') = 'api' then
    return new;
  end if;

  v_company_name := split_part(new.email, '@', 1) || '''s Company';

  insert into public.companies(name, created_at)
  values (v_company_name, now())
  returning id into v_company_id;

  insert into public.profiles(
    auth_user_id, company_id, full_name, role, role_id,
    permissions, admin_permission_template, login_pin,
    is_active, is_deleted, created_at
  )
  values (
    new.id::text,
    v_company_id,
    coalesce(new.raw_user_meta_data->>'full_name', split_part(new.email, '@', 1)),
    'Owner', null, array['all']::text[], 'custom', null,
    true, false, now()
  );

  return new;
end;
$function$;

-- Owner profile management is tenant-scoped. Only trusted server operations
-- may assign the Owner role; an Owner may manage Admin/Staff in their company.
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
    select 1 from public.roles r
    where r.id = new.role_id
      and (r.company_id is null or r.company_id = new.company_id)
  ) then
    raise exception 'Role must belong to this company or be a global role'
      using errcode = '42501';
  end if;

  -- SECURITY DEFINER signup helpers execute as their trusted owner (postgres),
  -- while direct PostgREST service-role writes execute as service_role.
  if current_user = 'service_role' or current_user = 'postgres' or current_user = 'supabase_auth_admin' then
    return new;
  end if;

  if tg_op = 'INSERT' and new.auth_user_id is not null then
    raise exception 'Only trusted server operations can link a profile to an Auth identity'
      using errcode = '42501';
  elsif tg_op = 'UPDATE' and new.auth_user_id is distinct from old.auth_user_id then
    raise exception 'Only trusted server operations can change a profile Auth identity'
      using errcode = '42501';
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
    raise exception 'Only an active company Admin or Owner can manage staff profiles'
      using errcode = '42501';
  end if;

  if v_actor_role = 'owner' then
    if new.company_id <> v_actor_company
       or (tg_op = 'UPDATE' and old.company_id <> v_actor_company) then
      raise exception 'Owners may manage profiles only inside their own company'
        using errcode = '42501';
    end if;

    if tg_op = 'INSERT' and lower(btrim(coalesce(new.role,''))) = 'owner' then
      raise exception 'Only trusted server operations can assign the Owner role'
        using errcode = '42501';
    elsif tg_op = 'UPDATE' then
      if lower(btrim(coalesce(new.role,''))) = 'owner'
         and lower(btrim(coalesce(old.role,''))) <> 'owner' then
        raise exception 'Only trusted server operations can promote a profile to Owner'
          using errcode = '42501';
      end if;
      if lower(btrim(coalesce(old.role,''))) = 'owner'
         and old.auth_user_id <> auth.uid()::text then
        raise exception 'Owners cannot modify another Owner profile'
          using errcode = '42501';
      end if;
      if lower(btrim(coalesce(old.role,''))) = 'owner'
         and lower(btrim(coalesce(new.role,''))) <> 'owner' then
        raise exception 'An Owner cannot demote their own account'
          using errcode = '42501';
      end if;
    end if;
    return new;
  end if;

  if not public.fn_has_manual_permission(array['employees']::text[]) then
    raise exception 'Admin requires employees permission to manage staff profiles'
      using errcode = '42501';
  end if;

  -- set_staff_pin may initialize a newly appointed Admin PIN only.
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
      raise exception 'Company admins cannot create Owner or cross-tenant profiles'
        using errcode = '42501';
    end if;
  elsif tg_op = 'UPDATE' then
    if old.company_id <> v_actor_company or new.company_id <> v_actor_company
       or lower(btrim(coalesce(old.role,''))) in ('admin','owner')
       or lower(btrim(coalesce(new.role,''))) = 'owner' then
      raise exception 'Company admins cannot modify privileged targets, create Owners, or cross tenants'
        using errcode = '42501';
    end if;
  end if;

  if lower(btrim(coalesce(new.role,''))) = 'admin' then
    if new.role_id is not null or new.permissions is not null then
      raise exception 'Admin profiles must use the shared company permission ceiling'
        using errcode = '42501';
    end if;
    new.login_pin := null;
  else
    if new.permissions is not null
       and not public.fn_admin_permission_ceiling_allows(new.permissions) then
      raise exception 'Staff permissions cannot exceed the Admin permission ceiling'
        using errcode = '42501';
    end if;
  end if;

  if new.role_id is not null then
    select r.permissions into v_role_permissions
    from public.roles r
    where r.id = new.role_id
      and (r.company_id is null or r.company_id = new.company_id);
    if not public.fn_admin_role_permission_ceiling_allows(v_role_permissions) then
      raise exception 'Assigned role permissions exceed the Admin permission ceiling'
        using errcode = '42501';
    end if;
  end if;

  return new;
end;
$function$;

-- Persist every profile role assignment/change in the company audit stream.
create or replace function public.fn_audit_profile_role_change()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
begin
  if tg_op = 'UPDATE' and old.role is not distinct from new.role then
    return new;
  end if;

  insert into public.audit_events(company_id, user_id, event_name, payload_json)
  values (
    new.company_id,
    auth.uid(),
    case when tg_op = 'INSERT' then 'profile.role_assigned' else 'profile.role_changed' end,
    jsonb_build_object(
      'target_profile_id', new.id,
      'target_auth_user_id', new.auth_user_id,
      'previous_role', case when tg_op = 'UPDATE' then old.role else null end,
      'new_role', new.role,
      'actor_type', case when auth.uid() is null then 'trusted_backend' else 'authenticated_user' end
    )
  );

  return new;
end;
$function$;

revoke all on function public.fn_audit_profile_role_change()
  from public, anon, authenticated, service_role;

drop trigger if exists trg_profiles_audit_role_change on public.profiles;
create trigger trg_profiles_audit_role_change
after insert or update of role on public.profiles
for each row execute function public.fn_audit_profile_role_change();

-- The one-time recovery path is retired: all approved promotions are complete.
do $retire_recovery$
begin
  if to_regprocedure('public.rpc_recover_company_owner(uuid,uuid,text)') is not null then
    revoke all on function public.rpc_recover_company_owner(uuid, uuid, text)
      from public, anon, authenticated, service_role;
    drop function public.rpc_recover_company_owner(uuid, uuid, text);
  end if;
end;
$retire_recovery$;

commit;
