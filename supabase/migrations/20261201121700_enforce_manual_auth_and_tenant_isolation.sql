-- Manual System P0: bind company context to Supabase Auth identity, not browser-controlled state.
-- Staff PIN login will establish a real Supabase Auth session before any client-side DB access.

create table if not exists public.staff_login_rate_limits (
  key_hash text primary key,
  attempts integer not null default 0 check (attempts >= 0),
  window_started_at timestamptz not null default now(),
  blocked_until timestamptz
);

alter table public.staff_login_rate_limits enable row level security;
revoke all on table public.staff_login_rate_limits from public, anon, authenticated;
grant all on table public.staff_login_rate_limits to service_role;

create or replace function public.rpc_staff_login_rate_limit(
  p_keys text[],
  p_max_attempts integer default 10,
  p_window_seconds integer default 900
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_key text;
  v_attempts integer;
  v_started timestamptz;
  v_blocked timestamptz;
  v_now timestamptz := clock_timestamp();
begin
  if coalesce(array_length(p_keys, 1), 0) = 0
     or p_max_attempts < 1
     or p_window_seconds < 1
     or exists (select 1 from unnest(p_keys) k where k is null or length(k) <> 64) then
    raise exception 'Invalid rate-limit parameters' using errcode = '22023';
  end if;

  delete from public.staff_login_rate_limits
  where window_started_at < v_now - interval '2 days'
    and (blocked_until is null or blocked_until < v_now);

  foreach v_key in array p_keys loop
    insert into public.staff_login_rate_limits as existing_limit(key_hash, attempts, window_started_at, blocked_until)
    values (v_key, 1, v_now, null)
    on conflict (key_hash) do update
      set attempts = case
            when existing_limit.window_started_at <= v_now - make_interval(secs => p_window_seconds)
              then 1
            else existing_limit.attempts + 1
          end,
          window_started_at = case
            when existing_limit.window_started_at <= v_now - make_interval(secs => p_window_seconds)
              then v_now
            else existing_limit.window_started_at
          end,
          blocked_until = case
            when existing_limit.blocked_until > v_now
              then existing_limit.blocked_until
            when (case
                    when existing_limit.window_started_at <= v_now - make_interval(secs => p_window_seconds)
                      then 1
                    else existing_limit.attempts + 1
                  end) >= p_max_attempts
              then v_now + make_interval(secs => p_window_seconds)
            else null
          end
    returning attempts, window_started_at, blocked_until
      into v_attempts, v_started, v_blocked;

    if v_blocked is not null and v_blocked > v_now then
      return jsonb_build_object(
        'allowed', false,
        'retry_after', greatest(1, ceil(extract(epoch from (v_blocked - v_now)))::integer)
      );
    end if;
  end loop;

  return jsonb_build_object('allowed', true, 'retry_after', 0);
end;
$function$;

create or replace function public.rpc_reset_staff_login_rate_limit(p_keys text[])
returns void
language sql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
  delete from public.staff_login_rate_limits where key_hash = any(coalesce(p_keys, array[]::text[]));
$function$;

revoke all on function public.rpc_staff_login_rate_limit(text[], integer, integer) from public, anon, authenticated;
revoke all on function public.rpc_reset_staff_login_rate_limit(text[]) from public, anon, authenticated;
grant execute on function public.rpc_staff_login_rate_limit(text[], integer, integer) to service_role;
grant execute on function public.rpc_reset_staff_login_rate_limit(text[]) to service_role;

-- Do not accept a company ID supplied by localStorage/sessionStorage or a browser RPC argument.
create or replace function public.current_company_id()
returns uuid
language sql
stable
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
  select case
    when auth.jwt() ->> 'role' = 'service_role'
      then nullif(current_setting('app.current_company_id', true), '')::uuid
    else (
      select p.company_id
      from public.profiles p
      where p.auth_user_id = auth.uid()::text
        and coalesce(p.is_deleted, false) = false
        and coalesce(p.is_active, true) = true
      order by p.created_at nulls last, p.id
      limit 1
    )
  end;
$function$;

create or replace function public.auth_company_id()
returns uuid
language sql
stable
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
  select public.current_company_id();
$function$;

create or replace function public.get_my_company_id()
returns uuid
language sql
stable
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
  select public.current_company_id();
$function$;

-- The old setter trusted an arbitrary client-supplied company ID.
revoke all on function public.set_staff_company(uuid) from public, anon, authenticated;
grant execute on function public.set_staff_company(uuid) to service_role;

-- Keep the login payload's effective permissions consistent with Sidebar and DB authorization:
-- a non-NULL profile array overrides the assigned role (including [] as deny-all).
create or replace function public.verify_staff_by_company(
  p_admin_email text, p_username text, p_pin text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid;
  v_company_lookup jsonb;
  v_profile record;
  v_permissions text[] := array[]::text[];
  v_identity_rate_key text;
  v_profile_rate_key text;
  v_rate_result jsonb;
begin
  if p_admin_email is null or p_username is null or p_pin is null or p_pin !~ '^[0-9]{4}$' then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;
  v_identity_rate_key := encode(extensions.digest(
    'erp2-direct-staff-login|' || lower(trim(p_admin_email)) || '|' || lower(trim(p_username)), 'sha256'
  ), 'hex');
  v_rate_result := public.rpc_staff_login_rate_limit(array[v_identity_rate_key], 10, 900);
  if coalesce((v_rate_result->>'allowed')::boolean, false) = false then
    return jsonb_build_object('success', false, 'error', 'Too many login attempts',
      'retry_after', coalesce((v_rate_result->>'retry_after')::integer, 900));
  end if;
  v_company_lookup := public.get_company_by_admin_email(p_admin_email);
  if coalesce(v_company_lookup->>'found', 'false') <> 'true' then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;
  v_company_id := nullif(v_company_lookup->>'company_id', '')::uuid;
  if v_company_id is null then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

  select p.id, p.company_id, p.full_name, p.role, p.role_id, p.login_pin,
         p.permissions as profile_permissions, r.permissions as role_permissions
    into v_profile
  from public.profiles p
  left join public.roles r on r.id = p.role_id
    and (r.company_id = p.company_id or r.company_id is null)
  where p.company_id = v_company_id
    and ((p.username is not null and lower(trim(p.username)) = lower(trim(p_username)))
      or lower(trim(p.full_name)) = lower(trim(p_username)))
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
  order by case when p.username is not null and lower(trim(p.username)) = lower(trim(p_username)) then 0 else 1 end,
    p.created_at nulls last, p.id
  limit 1;
  if not found then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

  v_profile_rate_key := encode(extensions.digest(
    'erp2-profile-staff-login|' || v_company_id::text || '|' || v_profile.id::text, 'sha256'
  ), 'hex');
  v_rate_result := public.rpc_staff_login_rate_limit(array[v_profile_rate_key], 10, 900);
  if coalesce((v_rate_result->>'allowed')::boolean, false) = false then
    return jsonb_build_object('success', false, 'error', 'Too many login attempts',
      'retry_after', coalesce((v_rate_result->>'retry_after')::integer, 900));
  end if;

  if v_profile.login_pin is null then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;
  if v_profile.login_pin like '$2%' then
    if extensions.crypt(p_pin, v_profile.login_pin) <> v_profile.login_pin then
      return jsonb_build_object('success', false, 'error', 'Invalid credentials');
    end if;
  elsif v_profile.login_pin <> p_pin then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

  if lower(btrim(coalesce(v_profile.role, ''))) in ('admin', 'owner') then
    v_permissions := array['all'];
  elsif v_profile.profile_permissions is not null then
    v_permissions := v_profile.profile_permissions;
  elsif jsonb_typeof(v_profile.role_permissions) = 'array' then
    select coalesce(array_agg(value), array[]::text[]) into v_permissions
    from jsonb_array_elements_text(v_profile.role_permissions) as x(value);
  else
    v_permissions := array[]::text[];
  end if;
  perform public.rpc_reset_staff_login_rate_limit(array[v_identity_rate_key, v_profile_rate_key]);
  return jsonb_build_object('success', true, 'id', v_profile.id, 'name', v_profile.full_name,
    'role', v_profile.role, 'role_id', v_profile.role_id, 'permissions', v_permissions,
    'company_id', v_company_id);
end;
$function$;

revoke all on function public.verify_staff_by_company(text, text, text) from public, anon, authenticated;
grant execute on function public.verify_staff_by_company(text, text, text) to service_role;
revoke all on function public.get_company_by_admin_email(text) from public, anon, authenticated;
grant execute on function public.get_company_by_admin_email(text) to service_role;

-- PIN changes require an authenticated owner/admin and a target profile in the same company.
drop function if exists public.set_staff_pin(uuid, text);
create or replace function public.set_staff_pin(p_profile_id uuid, p_pin text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_role text;
  v_target_role text;
  v_updated_rows integer;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode = '42501'; end if;
  if p_pin is null or p_pin !~ '^[0-9]{4}$' then
    raise exception 'PIN must contain exactly four digits' using errcode = '22023';
  end if;
  if v_company_id is null then raise exception 'Active company profile not found' using errcode = '42501'; end if;

  select lower(btrim(coalesce(p.role, ''))) into v_role
  from public.profiles p
  where p.auth_user_id = auth.uid()::text and p.company_id = v_company_id
    and coalesce(p.is_deleted, false) = false and coalesce(p.is_active, true) = true
  order by p.created_at nulls last, p.id limit 1;
  if coalesce(v_role, '') not in ('admin', 'owner') then
    raise exception 'Only an active company admin can change staff PINs' using errcode = '42501';
  end if;

  select lower(btrim(coalesce(p.role, ''))) into v_target_role
  from public.profiles p
  where p.id = p_profile_id and p.company_id = v_company_id
    and coalesce(p.is_deleted, false) = false and coalesce(p.is_active, true) = true
  for update;
  if not found then raise exception 'Staff profile not found in your company' using errcode = '42501'; end if;
  if v_target_role in ('admin', 'owner') and v_role <> 'owner' then
    raise exception 'Only the company Owner can change an Admin/Owner PIN' using errcode = '42501';
  end if;

  update public.profiles set login_pin = extensions.crypt(p_pin, extensions.gen_salt('bf'))
  where id = p_profile_id and company_id = v_company_id;
  get diagnostics v_updated_rows = row_count;
  if v_updated_rows <> 1 then
    raise exception 'Staff PIN update did not affect exactly one profile' using errcode = '55000';
  end if;
  return jsonb_build_object('success', true, 'profile_id', p_profile_id);
end;
$function$;

revoke all on function public.set_staff_pin(uuid, text) from public, anon;
grant execute on function public.set_staff_pin(uuid, text) to authenticated;

-- A locked-screen PIN can only unlock the profile belonging to the current Auth identity.
create or replace function public.verify_staff_pin(p_profile_id uuid, p_pin text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_profile record;
  v_permissions text[] := array[]::text[];
  v_role_lower text;
  v_unlock_rate_key text;
  v_rate_result jsonb;
begin
  if auth.uid() is null or p_pin is null or p_pin !~ '^[0-9]{4}$' then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;
  v_unlock_rate_key := encode(extensions.digest('erp2-unlock|' || auth.uid()::text, 'sha256'), 'hex');
  v_rate_result := public.rpc_staff_login_rate_limit(array[v_unlock_rate_key], 6, 900);
  if coalesce((v_rate_result->>'allowed')::boolean, false) = false then
    return jsonb_build_object('success', false, 'error', 'Too many unlock attempts',
      'retry_after', coalesce((v_rate_result->>'retry_after')::integer, 900));
  end if;

  select p.id, p.full_name, p.role, p.role_id, p.login_pin, p.auth_user_id,
         r.permissions as role_permissions, p.permissions as profile_permissions
    into v_profile
  from public.profiles p
  left join public.roles r on r.id = p.role_id
    and (r.company_id = p.company_id or r.company_id is null)
  where p.id = p_profile_id and p.auth_user_id = auth.uid()::text
    and coalesce(p.is_active, true) = true and coalesce(p.is_deleted, false) = false
  limit 1;
  if not found or v_profile.login_pin is null then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;
  if v_profile.login_pin like '$2%' then
    if v_profile.login_pin <> extensions.crypt(p_pin, v_profile.login_pin) then
      return jsonb_build_object('success', false, 'error', 'Invalid credentials');
    end if;
  elsif v_profile.login_pin <> p_pin then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

  v_role_lower := lower(btrim(coalesce(v_profile.role, '')));
  if v_role_lower in ('admin', 'owner') then
    v_permissions := array['all'];
  elsif v_profile.profile_permissions is not null then
    v_permissions := v_profile.profile_permissions;
  elsif jsonb_typeof(v_profile.role_permissions) = 'array' then
    select coalesce(array_agg(value), array[]::text[]) into v_permissions
    from jsonb_array_elements_text(v_profile.role_permissions) as x(value);
  else
    v_permissions := array[]::text[];
  end if;
  perform public.rpc_reset_staff_login_rate_limit(array[v_unlock_rate_key]);
  return jsonb_build_object('success', true, 'id', v_profile.id, 'name', v_profile.full_name,
    'role', v_profile.role, 'role_id', v_profile.role_id, 'permissions', v_permissions);
end;
$function$;

revoke all on function public.verify_staff_pin(uuid, text) from public, anon;
grant execute on function public.verify_staff_pin(uuid, text) to authenticated;

-- Legacy direct sale RPC is no longer a browser API. The server-side voice route uses service_role.
revoke all on function public.rpc_record_sale(uuid, uuid, uuid, jsonb, text, numeric) from public, anon, authenticated;
grant execute on function public.rpc_record_sale(uuid, uuid, uuid, jsonb, text, numeric) to service_role;

-- Profile management is a privileged operation. The previous same-company
-- UPDATE/DELETE policies let any staff member promote themselves or rebind identities.
create or replace function public.current_user_role()
returns text
language sql
stable
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
  select p.role
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and coalesce(p.is_deleted, false) = false
    and coalesce(p.is_active, true) = true
  order by p.created_at nulls last, p.id
  limit 1;
$function$;

-- RLS WITH CHECK expressions can observe the updated row. Use a BEFORE trigger
-- to evaluate the actor's role against the pre-update profile and block Owner escalation.
create or replace function public.fn_guard_profile_role_changes()
returns trigger
language plpgsql
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_actor_company uuid;
  v_actor_role text;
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
  if auth.uid() is null then raise exception 'Authentication required' using errcode = '42501'; end if;

  if tg_op = 'UPDATE' and old.auth_user_id = auth.uid()::text then
    v_actor_company := old.company_id;
    v_actor_role := lower(btrim(coalesce(old.role, '')));
  else
    select p.company_id, lower(btrim(coalesce(p.role, '')))
      into v_actor_company, v_actor_role
    from public.profiles p where p.auth_user_id = auth.uid()::text
      and coalesce(p.is_deleted, false) = false and coalesce(p.is_active, true) = true
    order by p.created_at nulls last, p.id limit 1;
  end if;
  if v_actor_company is null or v_actor_role not in ('admin', 'owner') then
    raise exception 'Only an active company admin can manage staff profiles' using errcode = '42501';
  end if;
  if v_actor_role = 'owner' then return new; end if;

  if tg_op = 'INSERT' then
    if new.company_id <> v_actor_company
       or lower(btrim(coalesce(new.role, ''))) in ('admin', 'owner') then
      raise exception 'Company admins cannot create privileged or cross-tenant profiles' using errcode = '42501';
    end if;
  elsif tg_op = 'UPDATE' then
    if old.company_id <> v_actor_company or new.company_id <> v_actor_company
       or lower(btrim(coalesce(old.role, ''))) in ('admin', 'owner')
       or lower(btrim(coalesce(new.role, ''))) in ('admin', 'owner') then
      raise exception 'Company admins cannot modify privileged or cross-tenant profiles' using errcode = '42501';
    end if;
  end if;
  if 'all' = any(coalesce(new.permissions, array[]::text[])) then
    raise exception 'Only the company Owner can grant the reserved all permission' using errcode = '42501';
  end if;
  if new.role_id is not null and exists (
    select 1 from public.roles r where r.id = new.role_id and coalesce(r.permissions ? 'all', false)
  ) then
    raise exception 'Company admins cannot assign a role with the reserved all permission' using errcode = '42501';
  end if;
  return new;
end;
$function$;

drop trigger if exists trg_profiles_guard_owner_role on public.profiles;
create trigger trg_profiles_guard_owner_role
before insert or update on public.profiles
for each row execute function public.fn_guard_profile_role_changes();

revoke all on function public.fn_guard_profile_role_changes() from public, anon;
grant execute on function public.fn_guard_profile_role_changes() to authenticated, service_role;

-- Boolean permission predicate for RLS policies. Permission values come from
-- the authenticated profile and its company/global role, never client metadata.
create or replace function public.fn_has_manual_permission(p_required_permissions text[])
returns boolean
language plpgsql
stable
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_role text;
  v_company_id uuid;
  v_profile_permissions text[];
  v_role_permissions jsonb;
begin
  if auth.uid() is null or p_required_permissions is null or cardinality(p_required_permissions) = 0 then return false; end if;
  select p.company_id, lower(btrim(coalesce(p.role, ''))), p.permissions, r.permissions
    into v_company_id, v_role, v_profile_permissions, v_role_permissions
  from public.profiles p
  left join public.roles r on r.id = p.role_id
    and (r.company_id = p.company_id or r.company_id is null)
  where p.auth_user_id = auth.uid()::text
    and coalesce(p.is_deleted, false) = false and coalesce(p.is_active, true) = true
  order by p.created_at nulls last, p.id limit 1;
  if v_company_id is null then return false; end if;
  if v_role in ('admin', 'owner') then return true; end if;
  if v_profile_permissions is not null then
    if 'all' = any(v_profile_permissions) then return true; end if;
    return exists (select 1 from unnest(v_profile_permissions) granted(permission)
      join unnest(p_required_permissions) required(permission)
        on lower(granted.permission) = lower(required.permission));
  end if;
  if jsonb_typeof(v_role_permissions) = 'array' then
    if v_role_permissions ? 'all' then return true; end if;
    return exists (select 1 from jsonb_array_elements_text(v_role_permissions) granted(permission)
      join unnest(p_required_permissions) required(permission)
        on lower(granted.permission) = lower(required.permission));
  end if;
  return false;
end;
$function$;

revoke all on function public.fn_has_manual_permission(text[]) from public, anon;
grant execute on function public.fn_has_manual_permission(text[]) to authenticated, service_role;

-- Roles are authorization data: only Admin/Owner may create or change them.
drop policy if exists roles_policy on public.roles;
drop policy if exists roles_select on public.roles;
drop policy if exists roles_select on public.roles;
create policy roles_select on public.roles
for select to authenticated
using (company_id = public.get_my_company_id() or company_id is null);
drop policy if exists roles_insert on public.roles;
create policy roles_insert on public.roles
for insert to authenticated
with check (
  company_id = public.get_my_company_id()
  and lower(btrim(coalesce(public.current_user_role(), ''))) in ('admin', 'owner')
  and (lower(btrim(coalesce(public.current_user_role(), ''))) = 'owner'
    or not coalesce(permissions ? 'all', false))
);
drop policy if exists roles_update on public.roles;
create policy roles_update on public.roles
for update to authenticated
using (
  company_id = public.get_my_company_id()
  and lower(btrim(coalesce(public.current_user_role(), ''))) in ('admin', 'owner')
  and (lower(btrim(coalesce(public.current_user_role(), ''))) = 'owner'
    or not coalesce(permissions ? 'all', false))
)
with check (
  company_id = public.get_my_company_id()
  and lower(btrim(coalesce(public.current_user_role(), ''))) in ('admin', 'owner')
  and (lower(btrim(coalesce(public.current_user_role(), ''))) = 'owner'
    or not coalesce(permissions ? 'all', false))
);
drop policy if exists roles_delete on public.roles;
create policy roles_delete on public.roles
for delete to authenticated
using (company_id = public.get_my_company_id()
  and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner'));

-- Contacts remain readable within the tenant, while writes require the relevant module.
drop policy if exists contacts_policy on public.contacts;
drop policy if exists contacts_select on public.contacts;
create policy contacts_select on public.contacts
for select to authenticated
using (company_id = public.get_my_company_id());
drop policy if exists contacts_insert on public.contacts;
create policy contacts_insert on public.contacts
for insert to authenticated
with check (
  company_id = public.get_my_company_id()
  and (
    (lower(coalesce(contact_type, '')) = 'customer' and public.fn_has_manual_permission(array['customers', 'ar']))
    or (lower(coalesce(contact_type, '')) = 'supplier' and public.fn_has_manual_permission(array['suppliers', 'ap', 'damaged_stock']))
    or (lower(coalesce(contact_type, '')) = 'both' and public.fn_has_manual_permission(array['customers', 'suppliers']))
  )
);
drop policy if exists contacts_update on public.contacts;
create policy contacts_update on public.contacts
for update to authenticated
using (
  company_id = public.get_my_company_id()
  and (
    (lower(coalesce(contact_type, '')) = 'customer' and public.fn_has_manual_permission(array['customers', 'ar']))
    or (lower(coalesce(contact_type, '')) = 'supplier' and public.fn_has_manual_permission(array['suppliers', 'ap', 'damaged_stock']))
    or (lower(coalesce(contact_type, '')) = 'both' and public.fn_has_manual_permission(array['customers', 'suppliers', 'ar', 'ap']))
  )
)
with check (
  company_id = public.get_my_company_id()
  and (
    (lower(coalesce(contact_type, '')) = 'customer' and public.fn_has_manual_permission(array['customers', 'ar']))
    or (lower(coalesce(contact_type, '')) = 'supplier' and public.fn_has_manual_permission(array['suppliers', 'ap', 'damaged_stock']))
    or (lower(coalesce(contact_type, '')) = 'both' and public.fn_has_manual_permission(array['customers', 'suppliers', 'ar', 'ap']))
  )
);
drop policy if exists contacts_delete on public.contacts;
create policy contacts_delete on public.contacts
for delete to authenticated
using (
  company_id = public.get_my_company_id()
  and (
    (lower(coalesce(contact_type, '')) = 'customer' and public.fn_has_manual_permission(array['customers']))
    or (lower(coalesce(contact_type, '')) = 'supplier' and public.fn_has_manual_permission(array['suppliers']))
    or (lower(coalesce(contact_type, '')) = 'both' and public.fn_has_manual_permission(array['customers', 'suppliers']))
  )
);

-- Contact receivable/payable balances are maintained only by posting RPCs.
revoke update on table public.contacts from public, anon, authenticated;
grant update (contact_name, contact_type, phone, address, is_blacklisted, blacklist_reason,
  credit_limit, credit_days, internal_remarks, is_deleted, telegram_chat_id)
  on table public.contacts to authenticated;
revoke insert on table public.contacts from public, anon, authenticated;
grant insert (company_id, contact_name, contact_type, phone, address, is_blacklisted,
  blacklist_reason, credit_limit, credit_days, internal_remarks, is_deleted, telegram_chat_id)
  on table public.contacts to authenticated;

-- Core inventory and purchasing writes require their corresponding module permission.
drop policy if exists products_policy on public.products;
drop policy if exists products_select on public.products;
create policy products_select on public.products
for select to authenticated using (company_id = public.get_my_company_id());
drop policy if exists products_insert on public.products;
create policy products_insert on public.products
for insert to authenticated
with check (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['products', 'purchases', 'grn']));
drop policy if exists products_update on public.products;
create policy products_update on public.products
for update to authenticated
using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['products', 'inventory', 'purchases', 'grn', 'damaged_stock']))
with check (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['products', 'inventory', 'purchases', 'grn', 'damaged_stock']));
drop policy if exists products_delete on public.products;
create policy products_delete on public.products
for delete to authenticated
using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['products']));

-- Stock quantity is ledger-controlled. Client stock adjustments use one locked RPC.
revoke update on table public.products from public, anon, authenticated;
grant update (category_id, sku, name, base_cost, landing_cost, selling_price,
  reorder_level, is_deleted, unit, min_selling_price, max_selling_price, ai_price_negotiable)
  on table public.products to authenticated;

create or replace function public.rpc_adjust_product_stock_v2(
  p_product_id uuid, p_delta numeric, p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_profile_id uuid;
  v_old_qty numeric;
  v_new_qty numeric;
  v_reason text := nullif(trim(p_reason), '');
begin
  perform public.fn_assert_manual_permission(array['products', 'inventory', 'grn']);
  if v_company_id is null then raise exception 'No company context' using errcode = '42501'; end if;
  if p_product_id is null or p_delta is null or p_delta = 0 then
    raise exception 'Product and non-zero stock delta are required' using errcode = '22023';
  end if;
  if v_reason is null or length(v_reason) > 500 then
    raise exception 'A stock adjustment reason (max 500 characters) is required' using errcode = '22023';
  end if;
  select coalesce(p.stock_qty, 0) into v_old_qty
  from public.products p
  where p.id = p_product_id and p.company_id = v_company_id and coalesce(p.is_deleted, false) = false
  for update;
  if not found then raise exception 'Product not found in current company' using errcode = '42501'; end if;
  v_new_qty := v_old_qty + p_delta;
  if v_new_qty < 0 then raise exception 'Stock cannot become negative' using errcode = '22023'; end if;
  select p.id into v_profile_id from public.profiles p
  where p.auth_user_id = auth.uid()::text and p.company_id = v_company_id
    and coalesce(p.is_active, true) and not coalesce(p.is_deleted, false)
  order by p.created_at nulls last, p.id limit 1;
  if v_profile_id is null then raise exception 'Active staff profile not found' using errcode = '42501'; end if;
  update public.products set stock_qty = v_new_qty where id = p_product_id and company_id = v_company_id;
  insert into public.audit_events(company_id, user_id, event_name, payload_json)
  values (v_company_id, v_profile_id, 'manual_stock_adjustment', jsonb_build_object(
    'product_id', p_product_id, 'previous_qty', v_old_qty, 'delta', p_delta,
    'new_qty', v_new_qty, 'reason', v_reason
  ));
  return jsonb_build_object('success', true, 'product_id', p_product_id,
    'previous_qty', v_old_qty, 'delta', p_delta, 'new_qty', v_new_qty);
end;
$function$;
revoke all on function public.rpc_adjust_product_stock_v2(uuid, numeric, text) from public, anon;
grant execute on function public.rpc_adjust_product_stock_v2(uuid, numeric, text) to authenticated, service_role;

-- GRN receipt/reversal is atomic: clients cannot write GRN headers/items independently of stock.
revoke all on table public.grn, public.grn_items from public, anon, authenticated;
grant select on table public.grn, public.grn_items to authenticated;

create or replace function public.rpc_create_grn_v2(
  p_grn_no text,
  p_supplier_id uuid,
  p_received_date date,
  p_vehicle_no text,
  p_carrier_name text,
  p_notes text,
  p_items jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_profile_id uuid;
  v_received_by text;
  v_grn_id uuid := uuid_generate_v4();
  v_line jsonb;
  v_product_id uuid;
  v_product_name text;
  v_qty numeric;
  v_cost numeric;
  v_old_qty numeric;
  v_new_qty numeric;
  v_count integer := 0;
  v_request_hash text;
  v_existing_id uuid;
  v_existing_hash text;
  v_existing_count integer;
begin
  perform public.fn_assert_manual_permission(array['grn']);
  if v_company_id is null then raise exception 'No company context' using errcode = '42501'; end if;
  if nullif(trim(p_grn_no), '') is null or length(p_grn_no) > 80 then
    raise exception 'Valid GRN number is required' using errcode = '22023';
  end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array'
     or jsonb_array_length(p_items) = 0 or jsonb_array_length(p_items) > 200 then
    raise exception 'GRN must contain between 1 and 200 items' using errcode = '22023';
  end if;

  v_request_hash := encode(digest(jsonb_build_object(
    'supplier_id', p_supplier_id,
    'received_date', coalesce(p_received_date, current_date),
    'vehicle_no', nullif(trim(p_vehicle_no), ''),
    'carrier_name', nullif(trim(p_carrier_name), ''),
    'notes', nullif(trim(p_notes), ''),
    'items', p_items
  )::text, 'sha256'), 'hex');
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text || ':grn:' || trim(p_grn_no), 0));
  select g.id, g.request_hash, (select count(*) from public.grn_items gi where gi.grn_id=g.id)
    into v_existing_id, v_existing_hash, v_existing_count
  from public.grn g
  where g.company_id=v_company_id and g.grn_no=trim(p_grn_no)
  for update;
  if found then
    if v_existing_hash is distinct from v_request_hash then
      raise exception 'GRN number was already used for a different receipt payload' using errcode = '22023';
    end if;
    return jsonb_build_object('success',true,'grn_id',v_existing_id,'grn_no',trim(p_grn_no),
      'item_count',v_existing_count,'idempotent_replay',true);
  end if;

  select p.id, p.full_name into v_profile_id, v_received_by
  from public.profiles p
  where p.auth_user_id = auth.uid()::text and p.company_id = v_company_id
    and coalesce(p.is_active, true) and not coalesce(p.is_deleted, false)
  order by p.created_at nulls last, p.id limit 1;
  if v_profile_id is null then raise exception 'Active staff profile not found' using errcode = '42501'; end if;

  if p_supplier_id is not null and not exists (
    select 1 from public.contacts c
    where c.id = p_supplier_id and c.company_id = v_company_id
      and lower(coalesce(c.contact_type, '')) in ('supplier', 'both')
      and not coalesce(c.is_deleted, false)
  ) then
    raise exception 'Supplier not found in current company' using errcode = '42501';
  end if;

  -- Pre-lock all existing products in stable UUID order. This prevents two
  -- multi-product GRN receipts with opposite line order from deadlocking.
  perform p.id
  from public.products p
  join (
    select distinct nullif(item->>'product_id', '')::uuid as product_id
    from jsonb_array_elements(p_items) as requested(item)
    where nullif(item->>'product_id', '') is not null
  ) requested on requested.product_id = p.id
  where p.company_id = v_company_id
    and not coalesce(p.is_deleted, false)
  order by p.id
  for update of p;

  insert into public.grn(id, company_id, grn_no, supplier_id, received_date, received_by,
    vehicle_no, carrier_name, notes, request_hash)
  values (v_grn_id, v_company_id, trim(p_grn_no), p_supplier_id,
    coalesce(p_received_date, current_date), v_received_by,
    nullif(trim(p_vehicle_no), ''), nullif(trim(p_carrier_name), ''), nullif(trim(p_notes), ''), v_request_hash);

  for v_line in select value from jsonb_array_elements(p_items) loop
    v_qty := coalesce(nullif(v_line->>'qty_received', '')::numeric, 0);
    v_cost := coalesce(nullif(v_line->>'unit_cost', '')::numeric, 0);
    if v_qty <= 0 or v_qty::text in ('NaN', 'Infinity', '-Infinity')
       or v_cost < 0 or v_cost::text in ('NaN', 'Infinity', '-Infinity') then
      raise exception 'GRN item quantity must be positive and quantity/cost must be finite non-negative numbers' using errcode = '22023';
    end if;

    v_product_id := nullif(v_line->>'product_id', '')::uuid;
    if v_product_id is null then
      perform public.fn_assert_manual_permission(array['products']);
      v_product_name := nullif(trim(v_line->>'new_name'), '');
      if v_product_name is null or length(v_product_name) > 200 then
        raise exception 'New product name is required' using errcode = '22023';
      end if;
      insert into public.products(company_id, name, base_cost, selling_price, stock_qty, unit, reorder_level)
      values (v_company_id, v_product_name, v_cost, v_cost, 0,
        coalesce(nullif(trim(v_line->>'unit'), ''), 'ခု'), 5)
      returning id into v_product_id;
      v_old_qty := 0;
    else
      select coalesce(p.stock_qty, 0) into v_old_qty
      from public.products p
      where p.id = v_product_id and p.company_id = v_company_id
        and not coalesce(p.is_deleted, false)
      for update;
      if not found then raise exception 'GRN product not found in current company' using errcode = '42501'; end if;
    end if;

    v_new_qty := v_old_qty + v_qty;
    update public.products set stock_qty = v_new_qty
    where id = v_product_id and company_id = v_company_id;

    insert into public.grn_items(grn_id, product_id, batch_no, qty_received, unit_cost)
    values (v_grn_id, v_product_id, coalesce(nullif(trim(v_line->>'batch_no'), ''), trim(p_grn_no)), v_qty, v_cost);

    insert into public.audit_events(company_id, user_id, event_name, payload_json)
    values (v_company_id, v_profile_id, 'grn_stock_received', jsonb_build_object(
      'grn_id', v_grn_id, 'product_id', v_product_id,
      'previous_qty', v_old_qty, 'delta', v_qty, 'new_qty', v_new_qty
    ));
    v_count := v_count + 1;
  end loop;

  return jsonb_build_object('success', true, 'grn_id', v_grn_id, 'grn_no', trim(p_grn_no), 'item_count', v_count);
end;
$function$;

create or replace function public.rpc_delete_grn_v2(p_grn_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_profile_id uuid;
  v_grn_no text;
  v_item record;
  v_old_qty numeric;
  v_new_qty numeric;
  v_count integer := 0;
begin
  perform public.fn_assert_manual_permission(array['grn']);
  if v_company_id is null then raise exception 'No company context' using errcode = '42501'; end if;
  if p_grn_id is null then raise exception 'GRN is required' using errcode = '22023'; end if;

  select g.grn_no into v_grn_no from public.grn g
  where g.id = p_grn_id and g.company_id = v_company_id for update;
  if not found then raise exception 'GRN not found in current company' using errcode = '42501'; end if;

  select p.id into v_profile_id
  from public.profiles p
  where p.auth_user_id = auth.uid()::text and p.company_id = v_company_id
    and coalesce(p.is_active, true) and not coalesce(p.is_deleted, false)
  order by p.created_at nulls last, p.id limit 1;
  if v_profile_id is null then raise exception 'Active staff profile not found' using errcode = '42501'; end if;

  if exists (
    select 1 from public.grn_items gi
    left join public.products p on p.id = gi.product_id and p.company_id = v_company_id
    where gi.grn_id = p_grn_id and p.id is null
  ) then raise exception 'GRN contains a product outside the current company' using errcode = '42501'; end if;

  -- Lock all affected product rows in a stable order before validating or changing any quantity.
  perform p.id
  from public.products p
  join (
    select gi.product_id from public.grn_items gi where gi.grn_id = p_grn_id group by gi.product_id
  ) gi on gi.product_id = p.id
  where p.company_id = v_company_id
  order by p.id
  for update of p;

  for v_item in
    select gi.product_id, sum(gi.qty_received) as qty
    from public.grn_items gi
    where gi.grn_id = p_grn_id
    group by gi.product_id
    order by gi.product_id
  loop
    select coalesce(p.stock_qty, 0) into v_old_qty
    from public.products p
    where p.id = v_item.product_id and p.company_id = v_company_id;
    if not found then raise exception 'GRN product no longer exists in current company' using errcode = '42501'; end if;
    if v_old_qty < v_item.qty then
      raise exception 'Cannot reverse GRN %: received stock has already been consumed', v_grn_no using errcode = '22023';
    end if;
  end loop;

  for v_item in
    select gi.product_id, sum(gi.qty_received) as qty
    from public.grn_items gi
    where gi.grn_id = p_grn_id
    group by gi.product_id
    order by gi.product_id
  loop
    select coalesce(p.stock_qty, 0) into v_old_qty
    from public.products p
    where p.id = v_item.product_id and p.company_id = v_company_id;
    v_new_qty := v_old_qty - v_item.qty;
    update public.products set stock_qty = v_new_qty
    where id = v_item.product_id and company_id = v_company_id;
    insert into public.audit_events(company_id, user_id, event_name, payload_json)
    values (v_company_id, v_profile_id, 'grn_stock_reversed', jsonb_build_object(
      'grn_id', p_grn_id, 'grn_no', v_grn_no, 'product_id', v_item.product_id,
      'previous_qty', v_old_qty, 'delta', -v_item.qty, 'new_qty', v_new_qty
    ));
    v_count := v_count + 1;
  end loop;

  delete from public.grn_items where grn_id = p_grn_id;
  delete from public.grn where id = p_grn_id and company_id = v_company_id;
  return jsonb_build_object('success', true, 'grn_id', p_grn_id, 'item_count', v_count);
end;
$function$;

revoke all on function public.rpc_create_grn_v2(text, uuid, date, text, text, text, jsonb) from public, anon;
revoke all on function public.rpc_delete_grn_v2(uuid) from public, anon;
grant execute on function public.rpc_create_grn_v2(text, uuid, date, text, text, text, jsonb) to authenticated, service_role;
grant execute on function public.rpc_delete_grn_v2(uuid) to authenticated, service_role;

drop policy if exists categories_select on public.categories;
drop policy if exists categories_select on public.categories;
create policy categories_select on public.categories
for select to authenticated using (company_id = public.get_my_company_id());
drop policy if exists categories_insert on public.categories;
drop policy if exists categories_insert on public.categories;
create policy categories_insert on public.categories
for insert to authenticated with check (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['products']));
drop policy if exists categories_update on public.categories;
drop policy if exists categories_update on public.categories;
create policy categories_update on public.categories
for update to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['products']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['products']));
drop policy if exists categories_delete on public.categories;
drop policy if exists categories_delete on public.categories;
create policy categories_delete on public.categories
for delete to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['products']));

drop policy if exists purchases_policy on public.purchases;
drop policy if exists purchases_select on public.purchases;
create policy purchases_select on public.purchases
for select to authenticated using (company_id = public.get_my_company_id());
drop policy if exists purchases_insert on public.purchases;
create policy purchases_insert on public.purchases
for insert to authenticated with check (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['purchases']));
drop policy if exists purchases_update on public.purchases;
create policy purchases_update on public.purchases
for update to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['purchases']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['purchases']));
drop policy if exists purchases_delete on public.purchases;
create policy purchases_delete on public.purchases
for delete to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['purchases']));

drop policy if exists purchase_items_policy on public.purchase_items;
drop policy if exists purchase_items_select on public.purchase_items;
create policy purchase_items_select on public.purchase_items
for select to authenticated using (exists (
  select 1 from public.purchases p
  where p.id = purchase_items.purchase_id and p.company_id = public.get_my_company_id()
));
drop policy if exists purchase_items_insert on public.purchase_items;
create policy purchase_items_insert on public.purchase_items
for insert to authenticated with check (public.fn_has_manual_permission(array['purchases']) and exists (
  select 1 from public.purchases p
  where p.id = purchase_items.purchase_id and p.company_id = public.get_my_company_id()
));
drop policy if exists purchase_items_update on public.purchase_items;
create policy purchase_items_update on public.purchase_items
for update to authenticated
using (public.fn_has_manual_permission(array['purchases']) and exists (
  select 1 from public.purchases p
  where p.id = purchase_items.purchase_id and p.company_id = public.get_my_company_id()
))
with check (public.fn_has_manual_permission(array['purchases']) and exists (
  select 1 from public.purchases p
  where p.id = purchase_items.purchase_id and p.company_id = public.get_my_company_id()
));
drop policy if exists purchase_items_delete on public.purchase_items;
create policy purchase_items_delete on public.purchase_items
for delete to authenticated using (public.fn_has_manual_permission(array['purchases']) and exists (
  select 1 from public.purchases p
  where p.id = purchase_items.purchase_id and p.company_id = public.get_my_company_id()
));

drop policy if exists grn_policy on public.grn;
drop policy if exists grn_select on public.grn;
create policy grn_select on public.grn
for select to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['grn']));
drop policy if exists grn_insert on public.grn;
create policy grn_insert on public.grn
for insert to authenticated with check (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['grn']));
drop policy if exists grn_update on public.grn;
create policy grn_update on public.grn
for update to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['grn']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['grn']));
drop policy if exists grn_delete on public.grn;
create policy grn_delete on public.grn
for delete to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['grn']));

drop policy if exists grn_items_policy on public.grn_items;
drop policy if exists grn_items_select on public.grn_items;
create policy grn_items_select on public.grn_items
for select to authenticated using (public.fn_has_manual_permission(array['grn']) and exists (
  select 1 from public.grn g
  where g.id = grn_items.grn_id and g.company_id = public.get_my_company_id()
));
drop policy if exists grn_items_insert on public.grn_items;
create policy grn_items_insert on public.grn_items
for insert to authenticated with check (public.fn_has_manual_permission(array['grn']) and exists (
  select 1 from public.grn g
  where g.id = grn_items.grn_id and g.company_id = public.get_my_company_id()
));
drop policy if exists grn_items_update on public.grn_items;
create policy grn_items_update on public.grn_items
for update to authenticated
using (public.fn_has_manual_permission(array['grn']) and exists (
  select 1 from public.grn g
  where g.id = grn_items.grn_id and g.company_id = public.get_my_company_id()
))
with check (public.fn_has_manual_permission(array['grn']) and exists (
  select 1 from public.grn g
  where g.id = grn_items.grn_id and g.company_id = public.get_my_company_id()
));
drop policy if exists grn_items_delete on public.grn_items;
create policy grn_items_delete on public.grn_items
for delete to authenticated using (public.fn_has_manual_permission(array['grn']) and exists (
  select 1 from public.grn g
  where g.id = grn_items.grn_id and g.company_id = public.get_my_company_id()
));

-- Expense, bank, settings and staff-facing modules are permission-bound at the database layer.
drop policy if exists expenses_policy on public.expenses;
drop policy if exists expenses_select on public.expenses;
create policy expenses_select on public.expenses
for select to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['expenses']));
drop policy if exists expenses_insert on public.expenses;
drop policy if exists expenses_update on public.expenses;
create policy expenses_update on public.expenses
for update to authenticated
using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['expenses'])
  and ledger_entry_group_id is null)
with check (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['expenses'])
  and ledger_entry_group_id is null);
drop policy if exists expenses_delete on public.expenses;
create policy expenses_delete on public.expenses
for delete to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['expenses'])
  and ledger_entry_group_id is null);
revoke insert on table public.expenses from public, anon, authenticated;

drop policy if exists bank_accounts_policy on public.bank_accounts;
drop policy if exists bank_accounts_select on public.bank_accounts;
create policy bank_accounts_select on public.bank_accounts
for select to authenticated using (company_id = public.get_my_company_id());
drop policy if exists bank_accounts_insert on public.bank_accounts;
create policy bank_accounts_insert on public.bank_accounts
for insert to authenticated with check (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['bank_accounts']));
drop policy if exists bank_accounts_update on public.bank_accounts;
create policy bank_accounts_update on public.bank_accounts
for update to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['bank_accounts']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['bank_accounts']));
drop policy if exists bank_accounts_delete on public.bank_accounts;
create policy bank_accounts_delete on public.bank_accounts
for delete to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['bank_accounts']));

-- Bank balances and opening balances are accounting values, not editable metadata.
-- RPCs run as the function owner; authenticated clients may update only descriptive/status fields.
revoke update on table public.bank_accounts from public, anon, authenticated;
grant update (account_name, account_number, account_type_id, is_active, is_deleted)
  on table public.bank_accounts to authenticated;

drop policy if exists bank_account_types_write on public.bank_account_types;
drop policy if exists bank_account_types_write on public.bank_account_types;
create policy bank_account_types_write on public.bank_account_types
for all to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['bank_accounts']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['bank_accounts']));

drop policy if exists uom_write on public.uom;
drop policy if exists uom_write on public.uom;
create policy uom_write on public.uom
for all to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['settings']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['settings']));

drop policy if exists printer_settings_policy on public.printer_settings;
drop policy if exists printer_settings_policy on public.printer_settings;
create policy printer_settings_policy on public.printer_settings
for all to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['settings']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['settings']));

drop policy if exists receipt_settings_policy on public.receipt_settings;
drop policy if exists receipt_settings_policy on public.receipt_settings;
create policy receipt_settings_policy on public.receipt_settings
for all to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['settings']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['settings']));

drop policy if exists profiles_insert on public.profiles;
drop policy if exists profiles_insert on public.profiles;
create policy profiles_insert
on public.profiles
for insert
to authenticated
with check (
  company_id = public.get_my_company_id()
  and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner')
  and (
    lower(btrim(coalesce(public.current_user_role(), ''))) = 'owner'
    or lower(btrim(coalesce(role, ''))) not in ('admin', 'owner')
  )
  and (role_id is null or exists (
    select 1 from public.roles r
    where r.id = public.profiles.role_id
      and (r.company_id = public.profiles.company_id or r.company_id is null)
  ))
);

drop policy if exists profiles_update on public.profiles;
drop policy if exists profiles_update on public.profiles;
create policy profiles_update
on public.profiles
for update
to authenticated
using (
  company_id = public.get_my_company_id()
  and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner')
  and (
    lower(btrim(coalesce(public.current_user_role(), ''))) = 'owner'
    or lower(btrim(coalesce(role, ''))) not in ('admin', 'owner')
  )
)
with check (
  company_id = public.get_my_company_id()
  and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner')
  and (
    lower(btrim(coalesce(public.current_user_role(), ''))) = 'owner'
    or lower(btrim(coalesce(role, ''))) not in ('admin', 'owner')
  )
  and (role_id is null or exists (
    select 1 from public.roles r
    where r.id = public.profiles.role_id
      and (r.company_id = public.profiles.company_id or r.company_id is null)
  ))
);

drop policy if exists profiles_delete on public.profiles;
drop policy if exists profiles_delete on public.profiles;
create policy profiles_delete
on public.profiles
for delete
to authenticated
using (
  company_id = public.get_my_company_id()
  and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner')
  and (
    lower(btrim(coalesce(public.current_user_role(), ''))) = 'owner'
    or lower(btrim(coalesce(role, ''))) not in ('admin', 'owner')
  )
);

-- Staff profiles begin unlinked; the trusted staff-login route provisions Auth identity on first login.
alter table public.profiles alter column auth_user_id drop not null;

-- PIN hashes are never readable through PostgREST. Only trusted SECURITY DEFINER
-- functions may verify or replace them.
revoke all on table public.profiles from anon, authenticated;
grant select (
  id, auth_user_id, company_id, full_name, role, is_deleted, created_at,
  role_id, is_active, permissions, username
) on public.profiles to authenticated;
grant insert (
  auth_user_id, company_id, full_name, role, role_id, permissions
) on public.profiles to authenticated;
grant update (
  full_name, role, role_id, permissions, is_active, is_deleted, username
) on public.profiles to authenticated;
grant delete on public.profiles to authenticated;

-- Restrict shared catalogs to authenticated users and keep tenant-specific UOM rows isolated.
drop policy if exists bank_account_types_select on public.bank_account_types;
drop policy if exists bank_account_types_select on public.bank_account_types;
create policy bank_account_types_select
on public.bank_account_types
for select
to authenticated
using (company_id is null or company_id = public.get_my_company_id());

drop policy if exists uom_select on public.uom;
drop policy if exists uom_select on public.uom;
create policy uom_select
on public.uom
for select
to authenticated
using (company_id is null or company_id = public.get_my_company_id());

drop policy if exists chart_of_accounts_select on public.chart_of_accounts;
drop policy if exists chart_of_accounts_select on public.chart_of_accounts;
create policy chart_of_accounts_select
on public.chart_of_accounts
for select
to authenticated
using (true);

-- Legacy users table must not expose every user's record to any signed-in account.
-- The remaining users_all policy is owner-row scoped by auth.uid().
drop policy if exists users_select on public.users;

-- Category policies previously queried profiles without checking active/deleted state.
drop policy if exists categories_select on public.categories;
drop policy if exists categories_select on public.categories;
create policy categories_select
on public.categories
for select
to authenticated
using (company_id = public.get_my_company_id());

drop policy if exists categories_insert on public.categories;
drop policy if exists categories_insert on public.categories;
create policy categories_insert
on public.categories
for insert
to authenticated
with check (
  company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['products'])
);

drop policy if exists categories_update on public.categories;
drop policy if exists categories_update on public.categories;
create policy categories_update
on public.categories
for update
to authenticated
using (
  company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['products'])
)
with check (
  company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['products'])
);

drop policy if exists categories_delete on public.categories;
drop policy if exists categories_delete on public.categories;
create policy categories_delete
on public.categories
for delete
to authenticated
using (
  company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['products'])
);

-- Repair incomplete tenant chart-of-accounts mappings before any financial posting.
-- Global defaults are copied to every existing company; existing customized account names are preserved.
insert into public.company_chart_of_accounts(company_id, code, name, account_type)
select c.id, defaults.code, defaults.name, defaults.account_type
from public.companies c
cross join (
  select code, name, account_type from public.chart_of_accounts
  union all
  values
    ('5200'::text, 'Operating Expenses'::text, 'Expense'::text),
    ('6000'::text, 'Operating Expenses'::text, 'Expense'::text)
) as defaults(code, name, account_type)
on conflict (company_id, code) do nothing;

-- Every newly registered tenant receives the same canonical account-code set.
create or replace function public.fn_seed_company_chart_accounts()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
begin
  insert into public.company_chart_of_accounts(company_id, code, name, account_type)
  select new.id, defaults.code, defaults.name, defaults.account_type
  from (
    select code, name, account_type from public.chart_of_accounts
    union all
    values
      ('5200'::text, 'Operating Expenses'::text, 'Expense'::text),
      ('6000'::text, 'Operating Expenses'::text, 'Expense'::text)
  ) as defaults(code, name, account_type)
  on conflict (company_id, code) do nothing;
  return new;
end;
$function$;

revoke all on function public.fn_seed_company_chart_accounts() from public, anon, authenticated, service_role;
drop trigger if exists trg_seed_company_chart_accounts on public.companies;
create trigger trg_seed_company_chart_accounts
after insert on public.companies
for each row execute function public.fn_seed_company_chart_accounts();

-- Accounting and posting tables are writable only through guarded SECURITY DEFINER RPCs.
-- Authenticated users retain tenant-scoped reads, but cannot forge ledger/payment rows directly.
-- Explicit table grants are required in addition to RLS policies. These posting tables
-- are read-only to authenticated clients; all writes must pass through guarded RPCs.
revoke all on table public.transactions, public.transaction_items, public.ledger,
  public.ar_payments, public.ap_payments, public.sales_returns
from public, anon, authenticated;
grant select on table public.transactions, public.transaction_items, public.ledger,
  public.ar_payments, public.ap_payments, public.sales_returns
to authenticated;
drop policy if exists sales_returns_policy on public.sales_returns;
drop policy if exists sales_returns_select on public.sales_returns;
create policy sales_returns_select on public.sales_returns
for select to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['sales_return']));

drop policy if exists ledger_policy on public.ledger;
drop policy if exists ledger_select on public.ledger;
create policy ledger_select on public.ledger
for select to authenticated using (company_id = public.get_my_company_id());

drop policy if exists ar_payments_policy on public.ar_payments;
drop policy if exists ar_payments_select on public.ar_payments;
create policy ar_payments_select on public.ar_payments
for select to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['ar']));

drop policy if exists ap_payments_policy on public.ap_payments;
drop policy if exists ap_payments_select on public.ap_payments;
create policy ap_payments_select on public.ap_payments
for select to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['ap']));

drop policy if exists audit_events_policy on public.audit_events;
drop policy if exists audit_events_select on public.audit_events;
create policy audit_events_select on public.audit_events
for select to authenticated using (company_id = public.get_my_company_id());

drop policy if exists idempotency_keys_policy on public.idempotency_keys;
drop policy if exists sequence_tracker_policy on public.sequence_tracker;
drop policy if exists request_log_policy on public.request_log;
drop policy if exists request_payloads_all on public.request_payloads;

drop policy if exists transactions_policy on public.transactions;
drop policy if exists transactions_select on public.transactions;
create policy transactions_select on public.transactions
for select to authenticated using (company_id = public.get_my_company_id());
-- All transaction posting goes through validated, idempotent SECURITY DEFINER RPCs.

drop policy if exists transaction_items_policy on public.transaction_items;
drop policy if exists transaction_items_select on public.transaction_items;
create policy transaction_items_select on public.transaction_items
for select to authenticated using (exists (
  select 1 from public.transactions t
  where t.id = transaction_items.transaction_id and t.company_id = public.get_my_company_id()
));

-- Company-owned catalog and operational modules.
drop policy if exists product_categories_policy on public.product_categories;
drop policy if exists product_categories_select on public.product_categories;
create policy product_categories_select on public.product_categories
for select to authenticated using (company_id = public.get_my_company_id());
drop policy if exists product_categories_insert on public.product_categories;
create policy product_categories_insert on public.product_categories
for insert to authenticated with check (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['products']));
drop policy if exists product_categories_update on public.product_categories;
create policy product_categories_update on public.product_categories
for update to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['products']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['products']));
drop policy if exists product_categories_delete on public.product_categories;
create policy product_categories_delete on public.product_categories
for delete to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['products']));

drop policy if exists employees_policy on public.employees;
drop policy if exists employees_select on public.employees;
create policy employees_select on public.employees
for select to authenticated using (company_id = public.get_my_company_id());
drop policy if exists employees_insert on public.employees;
create policy employees_insert on public.employees
for insert to authenticated with check (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['employees']));
drop policy if exists employees_update on public.employees;
create policy employees_update on public.employees
for update to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['employees']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['employees']));
drop policy if exists employees_delete on public.employees;
create policy employees_delete on public.employees
for delete to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['employees']));

drop policy if exists shipments_policy on public.shipments;
drop policy if exists shipments_select on public.shipments;
create policy shipments_select on public.shipments
for select to authenticated using (company_id = public.get_my_company_id());
drop policy if exists shipments_insert on public.shipments;
create policy shipments_insert on public.shipments
for insert to authenticated with check (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['shipments']));
drop policy if exists shipments_update on public.shipments;
create policy shipments_update on public.shipments
for update to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['shipments']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['shipments']));
drop policy if exists shipments_delete on public.shipments;
create policy shipments_delete on public.shipments
for delete to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['shipments']));

drop policy if exists damaged_stock_policy on public.damaged_stock;
drop policy if exists damaged_stock_select on public.damaged_stock;
create policy damaged_stock_select on public.damaged_stock
for select to authenticated using (company_id = public.get_my_company_id());
drop policy if exists damaged_stock_insert on public.damaged_stock;
create policy damaged_stock_insert on public.damaged_stock
for insert to authenticated with check (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['damaged_stock']));
drop policy if exists damaged_stock_update on public.damaged_stock;
create policy damaged_stock_update on public.damaged_stock
for update to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['damaged_stock']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['damaged_stock']));
drop policy if exists damaged_stock_delete on public.damaged_stock;
create policy damaged_stock_delete on public.damaged_stock
for delete to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['damaged_stock']));

drop policy if exists damage_inventory_policy on public.damage_inventory;
drop policy if exists damage_inventory_select on public.damage_inventory;
create policy damage_inventory_select on public.damage_inventory
for select to authenticated using (company_id = public.get_my_company_id());
drop policy if exists damage_inventory_insert on public.damage_inventory;
create policy damage_inventory_insert on public.damage_inventory
for insert to authenticated with check (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['damaged_stock']));
drop policy if exists damage_inventory_update on public.damage_inventory;
create policy damage_inventory_update on public.damage_inventory
for update to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['damaged_stock']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['damaged_stock']));
drop policy if exists damage_inventory_delete on public.damage_inventory;
create policy damage_inventory_delete on public.damage_inventory
for delete to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['damaged_stock']));

drop policy if exists transport_services_policy on public.transport_services;
drop policy if exists transport_services_select on public.transport_services;
create policy transport_services_select on public.transport_services
for select to authenticated using (company_id = public.get_my_company_id());
drop policy if exists transport_services_insert on public.transport_services;
create policy transport_services_insert on public.transport_services
for insert to authenticated with check (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['settings']));
drop policy if exists transport_services_update on public.transport_services;
create policy transport_services_update on public.transport_services
for update to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['settings']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['settings']));
drop policy if exists transport_services_delete on public.transport_services;
create policy transport_services_delete on public.transport_services
for delete to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['settings']));

drop policy if exists company_chart_of_accounts_policy on public.company_chart_of_accounts;
drop policy if exists company_chart_of_accounts_select on public.company_chart_of_accounts;
create policy company_chart_of_accounts_select on public.company_chart_of_accounts
for select to authenticated using (company_id = public.get_my_company_id());
drop policy if exists company_chart_of_accounts_insert on public.company_chart_of_accounts;
create policy company_chart_of_accounts_insert on public.company_chart_of_accounts
for insert to authenticated with check (company_id = public.get_my_company_id()
  and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner'));
drop policy if exists company_chart_of_accounts_update on public.company_chart_of_accounts;
create policy company_chart_of_accounts_update on public.company_chart_of_accounts
for update to authenticated
using (company_id = public.get_my_company_id() and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner'))
with check (company_id = public.get_my_company_id() and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner'));
drop policy if exists company_chart_of_accounts_delete on public.company_chart_of_accounts;
create policy company_chart_of_accounts_delete on public.company_chart_of_accounts
for delete to authenticated using (company_id = public.get_my_company_id()
  and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner'));

-- No anonymous company enumeration or direct anonymous contact creation.
drop policy if exists companies_insert on public.companies;
drop policy if exists companies_select on public.companies;
drop policy if exists companies_select on public.companies;
create policy companies_select
on public.companies
for select
to authenticated
using (id = public.get_my_company_id());

drop policy if exists companies_update on public.companies;
drop policy if exists companies_update on public.companies;
create policy companies_update
on public.companies
for update
to authenticated
using (
  id = public.get_my_company_id()
  and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner')
)
with check (
  id = public.get_my_company_id()
  and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner')
);

drop policy if exists "anon insert contacts" on public.contacts;

-- These helper functions expose only the caller's own identity context.
revoke all on function public.current_company_id() from public, anon;
grant execute on function public.current_company_id() to authenticated, service_role;
revoke all on function public.auth_company_id() from public, anon;
grant execute on function public.auth_company_id() to authenticated, service_role;
revoke all on function public.get_my_company_id() from public, anon;
grant execute on function public.get_my_company_id() to authenticated, service_role;
revoke all on function public.current_user_role() from public, anon;
grant execute on function public.current_user_role() to authenticated, service_role;

-- Legacy profile IDs are text placeholders for newly-created staff. Never cast them
-- to UUID before joining auth.users; compare the canonical Auth UUID as text.
create or replace function public.get_company_by_admin_email(p_email text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_rec record;
  v_matches integer;
begin
  if p_email is null or length(trim(p_email)) = 0 then
    return jsonb_build_object('found', false);
  end if;

  -- Prefer the exact Auth email of an active company Admin/Owner.
  select c.id, c.name, c.logo_url
    into v_rec
  from public.profiles p
  join auth.users u on u.id::text = p.auth_user_id
  join public.companies c on c.id = p.company_id
  where lower(u.email) = lower(trim(p_email))
    and lower(coalesce(p.role, '')) in ('admin', 'owner')
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
    and coalesce(c.is_active, true) = true
  order by p.created_at nulls last, p.id
  limit 1;

  if found then
    return jsonb_build_object(
      'found', true,
      'company_id', v_rec.id,
      'company_name', v_rec.name,
      'logo_url', v_rec.logo_url
    );
  end if;

  -- Legacy companies may not yet have an Auth-linked Admin email. Accept only
  -- an exact company name that resolves to one active tenant.
  select count(distinct c.id)
    into v_matches
  from public.companies c
  join public.profiles p on p.company_id = c.id
  where lower(trim(c.name)) = lower(trim(p_email))
    and lower(coalesce(p.role, '')) in ('admin', 'owner')
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
    and coalesce(c.is_active, true) = true;

  if v_matches <> 1 then
    return jsonb_build_object('found', false);
  end if;

  select c.id, c.name, c.logo_url
    into v_rec
  from public.companies c
  join public.profiles p on p.company_id = c.id
  where lower(trim(c.name)) = lower(trim(p_email))
    and lower(coalesce(p.role, '')) in ('admin', 'owner')
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
    and coalesce(c.is_active, true) = true
  order by p.created_at nulls last, p.id
  limit 1;

  return jsonb_build_object(
    'found', true,
    'company_id', v_rec.id,
    'company_name', v_rec.name,
    'logo_url', v_rec.logo_url
  );
end;
$function$;



create or replace function public.verify_staff_by_company(
  p_admin_email text, p_username text, p_pin text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid;
  v_company_lookup jsonb;
  v_profile record;
  v_permissions text[] := array[]::text[];
  v_identity_rate_key text;
  v_profile_rate_key text;
  v_rate_result jsonb;
begin
  if p_admin_email is null or p_username is null or p_pin is null or p_pin !~ '^[0-9]{4}$' then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;
  v_identity_rate_key := encode(extensions.digest(
    'erp2-direct-staff-login|' || lower(trim(p_admin_email)) || '|' || lower(trim(p_username)), 'sha256'
  ), 'hex');
  v_rate_result := public.rpc_staff_login_rate_limit(array[v_identity_rate_key], 10, 900);
  if coalesce((v_rate_result->>'allowed')::boolean, false) = false then
    return jsonb_build_object('success', false, 'error', 'Too many login attempts',
      'retry_after', coalesce((v_rate_result->>'retry_after')::integer, 900));
  end if;
  v_company_lookup := public.get_company_by_admin_email(p_admin_email);
  if coalesce(v_company_lookup->>'found', 'false') <> 'true' then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;
  v_company_id := nullif(v_company_lookup->>'company_id', '')::uuid;
  if v_company_id is null then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

  select p.id, p.company_id, p.full_name, p.role, p.role_id, p.login_pin,
         p.permissions as profile_permissions, r.permissions as role_permissions
    into v_profile
  from public.profiles p
  left join public.roles r on r.id = p.role_id
    and (r.company_id = p.company_id or r.company_id is null)
  where p.company_id = v_company_id
    and ((p.username is not null and lower(trim(p.username)) = lower(trim(p_username)))
      or lower(trim(p.full_name)) = lower(trim(p_username)))
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
  order by case when p.username is not null and lower(trim(p.username)) = lower(trim(p_username)) then 0 else 1 end,
    p.created_at nulls last, p.id
  limit 1;
  if not found then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

  v_profile_rate_key := encode(extensions.digest(
    'erp2-profile-staff-login|' || v_company_id::text || '|' || v_profile.id::text, 'sha256'
  ), 'hex');
  v_rate_result := public.rpc_staff_login_rate_limit(array[v_profile_rate_key], 10, 900);
  if coalesce((v_rate_result->>'allowed')::boolean, false) = false then
    return jsonb_build_object('success', false, 'error', 'Too many login attempts',
      'retry_after', coalesce((v_rate_result->>'retry_after')::integer, 900));
  end if;

  if v_profile.login_pin is null then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;
  if v_profile.login_pin like '$2%' then
    if extensions.crypt(p_pin, v_profile.login_pin) <> v_profile.login_pin then
      return jsonb_build_object('success', false, 'error', 'Invalid credentials');
    end if;
  elsif v_profile.login_pin <> p_pin then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

  if lower(btrim(coalesce(v_profile.role, ''))) in ('admin', 'owner') then
    v_permissions := array['all'];
  elsif v_profile.profile_permissions is not null then
    v_permissions := v_profile.profile_permissions;
  elsif jsonb_typeof(v_profile.role_permissions) = 'array' then
    select coalesce(array_agg(value), array[]::text[]) into v_permissions
    from jsonb_array_elements_text(v_profile.role_permissions) as x(value);
  else
    v_permissions := array[]::text[];
  end if;
  perform public.rpc_reset_staff_login_rate_limit(array[v_identity_rate_key, v_profile_rate_key]);
  return jsonb_build_object('success', true, 'id', v_profile.id, 'name', v_profile.full_name,
    'role', v_profile.role, 'role_id', v_profile.role_id, 'permissions', v_permissions,
    'company_id', v_company_id);
end;
$function$;

-- Newly-created staff must receive an explicit PIN from an authorized admin.
-- Existing PIN hashes remain unchanged; the current 13 active profiles already have bcrypt hashes.
alter table public.profiles alter column login_pin drop default;
alter table public.profiles alter column login_pin drop not null;

revoke all on function public.get_company_by_admin_email(text) from public, anon, authenticated;
grant execute on function public.get_company_by_admin_email(text) to service_role;
revoke all on function public.verify_staff_by_company(text, text, text) from public, anon, authenticated;
grant execute on function public.verify_staff_by_company(text, text, text) to service_role;

-- Company lookup accepts either a linked admin/owner email, an explicitly
-- configured company email, or an exact unique active company name. This allows
-- legacy companies whose profiles have no Auth user to reach PIN verification.
create or replace function public.get_company_by_admin_email(p_email text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_rec record;
  v_matches integer := 0;
  v_identifier text := lower(trim(coalesce(p_email, '')));
begin
  if v_identifier = '' then
    return jsonb_build_object('found', false);
  end if;

  select count(distinct p.company_id)
    into v_matches
  from public.profiles p
  join auth.users u on u.id::text = p.auth_user_id
  join public.companies c on c.id = p.company_id
  where lower(u.email) = v_identifier
    and lower(coalesce(p.role, '')) in ('admin', 'owner')
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
    and coalesce(c.is_active, true) = true;

  if v_matches = 1 then
    select c.id, c.name, c.logo_url
      into v_rec
    from public.profiles p
    join auth.users u on u.id::text = p.auth_user_id
    join public.companies c on c.id = p.company_id
    where lower(u.email) = v_identifier
      and lower(coalesce(p.role, '')) in ('admin', 'owner')
      and coalesce(p.is_active, true) = true
      and coalesce(p.is_deleted, false) = false
      and coalesce(c.is_active, true) = true
    order by p.created_at nulls last, p.id
    limit 1;
  elsif v_matches > 1 then
    return jsonb_build_object('found', false);
  else
    select count(*)
      into v_matches
    from public.companies c
    where coalesce(c.is_active, true) = true
      and (
        lower(trim(c.name)) = v_identifier
        or (c.email is not null and lower(trim(c.email)) = v_identifier)
      );

    if v_matches <> 1 then
      return jsonb_build_object('found', false);
    end if;

    select c.id, c.name, c.logo_url
      into v_rec
    from public.companies c
    where coalesce(c.is_active, true) = true
      and (
        lower(trim(c.name)) = v_identifier
        or (c.email is not null and lower(trim(c.email)) = v_identifier)
      )
    limit 1;
  end if;

  return jsonb_build_object(
    'found', true,
    'company_id', v_rec.id,
    'company_name', v_rec.name,
    'logo_url', v_rec.logo_url
  );
end;
$function$;

create or replace function public.verify_staff_by_company(
  p_admin_email text, p_username text, p_pin text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid;
  v_company_lookup jsonb;
  v_profile record;
  v_permissions text[] := array[]::text[];
  v_identity_rate_key text;
  v_profile_rate_key text;
  v_rate_result jsonb;
begin
  if p_admin_email is null or p_username is null or p_pin is null or p_pin !~ '^[0-9]{4}$' then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;
  v_identity_rate_key := encode(extensions.digest(
    'erp2-direct-staff-login|' || lower(trim(p_admin_email)) || '|' || lower(trim(p_username)), 'sha256'
  ), 'hex');
  v_rate_result := public.rpc_staff_login_rate_limit(array[v_identity_rate_key], 10, 900);
  if coalesce((v_rate_result->>'allowed')::boolean, false) = false then
    return jsonb_build_object('success', false, 'error', 'Too many login attempts',
      'retry_after', coalesce((v_rate_result->>'retry_after')::integer, 900));
  end if;
  v_company_lookup := public.get_company_by_admin_email(p_admin_email);
  if coalesce(v_company_lookup->>'found', 'false') <> 'true' then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;
  v_company_id := nullif(v_company_lookup->>'company_id', '')::uuid;
  if v_company_id is null then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

  select p.id, p.company_id, p.full_name, p.role, p.role_id, p.login_pin,
         p.permissions as profile_permissions, r.permissions as role_permissions
    into v_profile
  from public.profiles p
  left join public.roles r on r.id = p.role_id
    and (r.company_id = p.company_id or r.company_id is null)
  where p.company_id = v_company_id
    and ((p.username is not null and lower(trim(p.username)) = lower(trim(p_username)))
      or lower(trim(p.full_name)) = lower(trim(p_username)))
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
  order by case when p.username is not null and lower(trim(p.username)) = lower(trim(p_username)) then 0 else 1 end,
    p.created_at nulls last, p.id
  limit 1;
  if not found then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

  v_profile_rate_key := encode(extensions.digest(
    'erp2-profile-staff-login|' || v_company_id::text || '|' || v_profile.id::text, 'sha256'
  ), 'hex');
  v_rate_result := public.rpc_staff_login_rate_limit(array[v_profile_rate_key], 10, 900);
  if coalesce((v_rate_result->>'allowed')::boolean, false) = false then
    return jsonb_build_object('success', false, 'error', 'Too many login attempts',
      'retry_after', coalesce((v_rate_result->>'retry_after')::integer, 900));
  end if;

  if v_profile.login_pin is null then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;
  if v_profile.login_pin like '$2%' then
    if extensions.crypt(p_pin, v_profile.login_pin) <> v_profile.login_pin then
      return jsonb_build_object('success', false, 'error', 'Invalid credentials');
    end if;
  elsif v_profile.login_pin <> p_pin then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

  if lower(btrim(coalesce(v_profile.role, ''))) in ('admin', 'owner') then
    v_permissions := array['all'];
  elsif v_profile.profile_permissions is not null then
    v_permissions := v_profile.profile_permissions;
  elsif jsonb_typeof(v_profile.role_permissions) = 'array' then
    select coalesce(array_agg(value), array[]::text[]) into v_permissions
    from jsonb_array_elements_text(v_profile.role_permissions) as x(value);
  else
    v_permissions := array[]::text[];
  end if;
  perform public.rpc_reset_staff_login_rate_limit(array[v_identity_rate_key, v_profile_rate_key]);
  return jsonb_build_object('success', true, 'id', v_profile.id, 'name', v_profile.full_name,
    'role', v_profile.role, 'role_id', v_profile.role_id, 'permissions', v_permissions,
    'company_id', v_company_id);
end;
$function$;

revoke all on function public.get_company_by_admin_email(text) from public, anon, authenticated;
grant execute on function public.get_company_by_admin_email(text) to service_role;
revoke all on function public.verify_staff_by_company(text, text, text) from public, anon, authenticated;
grant execute on function public.verify_staff_by_company(text, text, text) to service_role;

CREATE OR REPLACE FUNCTION public.fn_delete_own_account()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path = pg_catalog, public, pg_temp
AS $function$
DECLARE
  v_user_id text;
  v_company_id uuid;
  v_auth_uid uuid;
BEGIN
  v_auth_uid := auth.uid();
  IF v_auth_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  IF lower(coalesce(public.current_user_role(), '')) NOT IN ('admin', 'owner') THEN
    RAISE EXCEPTION 'Only a company admin can delete the company account' USING ERRCODE = '42501';
  END IF;
  v_user_id := v_auth_uid::text;
  
  -- Get company_id
  SELECT company_id INTO v_company_id
  FROM profiles WHERE auth_user_id = v_user_id AND coalesce(is_active, true) = true AND coalesce(is_deleted, false) = false LIMIT 1;
  
  IF v_company_id IS NULL THEN
    RAISE EXCEPTION 'Company not found for this account';
  END IF;

  -- 1. transaction_items
  DELETE FROM transaction_items 
  WHERE transaction_id IN (SELECT id FROM transactions WHERE company_id = v_company_id);

  -- 2. transactions
  DELETE FROM transactions WHERE company_id = v_company_id;

  -- 3. sales_returns
  DELETE FROM sales_returns WHERE company_id = v_company_id;

  -- 4. ar_payments
  DELETE FROM ar_payments 
  WHERE contact_id IN (SELECT id FROM contacts WHERE company_id = v_company_id);

  -- 5. ap_payments
  DELETE FROM ap_payments 
  WHERE contact_id IN (SELECT id FROM contacts WHERE company_id = v_company_id);

  -- 6. contacts
  DELETE FROM contacts WHERE company_id = v_company_id;

  -- 7. grn_items
  DELETE FROM grn_items 
  WHERE grn_id IN (SELECT id FROM grn WHERE company_id = v_company_id);

  -- 8. grn
  DELETE FROM grn WHERE company_id = v_company_id;

  -- 9. purchase_items
  DELETE FROM purchase_items 
  WHERE purchase_id IN (SELECT id FROM purchases WHERE company_id = v_company_id);

  -- 10. purchases
  DELETE FROM purchases WHERE company_id = v_company_id;

  -- 11. shipments
  DELETE FROM shipments WHERE company_id = v_company_id;

  -- 12. damaged_stock + damage_inventory
  DELETE FROM damage_inventory WHERE company_id = v_company_id;
  DELETE FROM damaged_stock WHERE company_id = v_company_id;

  -- 13. expenses
  DELETE FROM expenses WHERE company_id = v_company_id;

  -- 14. employees
  DELETE FROM employees WHERE company_id = v_company_id;

  -- 15. ledger
  DELETE FROM ledger WHERE company_id = v_company_id;

  -- 16. audit_events
  DELETE FROM audit_events WHERE company_id = v_company_id;

  -- 17. n8n_chat_histories (session based)
  DELETE FROM n8n_chat_histories 
  WHERE session_id LIKE 'erp-%' AND metadata::text LIKE '%' || v_company_id::text || '%';

  -- 18. product_categories
  DELETE FROM product_categories 
  WHERE product_id IN (SELECT id FROM products WHERE company_id = v_company_id);

  -- 19. products
  DELETE FROM products WHERE company_id = v_company_id;

  -- 20. categories
  DELETE FROM categories WHERE company_id = v_company_id;

  -- 21. bank_accounts
  DELETE FROM bank_accounts WHERE company_id = v_company_id;

  -- 22. bank_account_types
  DELETE FROM bank_account_types WHERE company_id = v_company_id;

  -- 23. receipt_settings
  DELETE FROM receipt_settings WHERE company_id = v_company_id;

  -- 24. printer_settings
  DELETE FROM printer_settings WHERE company_id = v_company_id;

  -- 25. roles
  DELETE FROM roles WHERE company_id = v_company_id;

  -- 26. uom
  DELETE FROM uom WHERE company_id = v_company_id;

  -- 27. company_chart_of_accounts
  DELETE FROM company_chart_of_accounts WHERE company_id = v_company_id;

  -- 28. sequence_tracker
  DELETE FROM sequence_tracker WHERE company_id = v_company_id;

  -- 29. idempotency_keys
  DELETE FROM idempotency_keys WHERE company_id = v_company_id;

  -- 30. profile_telegram_map
  DELETE FROM profile_telegram_map 
  WHERE profile_id IN (SELECT id FROM profiles WHERE company_id = v_company_id);

  -- 31. request_log / request_payloads
  DELETE FROM request_log WHERE company_id = v_company_id;
  DELETE FROM request_payloads WHERE company_id = v_company_id;

  -- 32. transport_services
  DELETE FROM transport_services WHERE company_id = v_company_id;

  -- Delete every Auth identity linked to this tenant before removing profile mappings.
  DELETE FROM auth.users u
  USING profiles p
  WHERE p.company_id = v_company_id
    AND u.id::text = p.auth_user_id;

  -- 33. profiles (all staff + admin)
  DELETE FROM profiles WHERE company_id = v_company_id;

  -- 34. companies
  DELETE FROM companies WHERE id = v_company_id;

  -- 35. auth.users - permanently delete
  DELETE FROM auth.users WHERE id = v_auth_uid;

END;
$function$;


revoke all on function public.fn_delete_own_account() from public, anon, service_role;
grant execute on function public.fn_delete_own_account() to authenticated;

-- Legacy privileged RPCs are server APIs, not PostgREST browser APIs.
revoke all on function public.fn_signup_create_company(text, text, text) from public, anon, authenticated;
grant execute on function public.fn_signup_create_company(text, text, text) to service_role;
revoke all on function public.handle_new_user() from public, anon, authenticated, service_role;

-- Telegram profile linking is redefined below and remains disabled pending ownership verification.

-- The v2 manual POS entrypoint is the only browser-callable draft-posting function.
revoke all on function public.rpc_post_pos_sale_from_draft(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function public.rpc_post_pos_sale_from_draft(uuid, text, jsonb) to service_role;
-- Browser callers use the authenticated v2 wrapper; trusted server-side AI routes retain service_role access.

-- Legacy RPCs are only callable by trusted server-side service-role routes.
revoke all on function public.rpc_create_contact(uuid, text, text, text, text, numeric, integer) from public, anon, authenticated;
grant execute on function public.rpc_create_contact(uuid, text, text, text, text, numeric, integer) to service_role;
revoke all on function public.rpc_create_product(uuid, text, text, text, numeric, numeric, numeric, numeric) from public, anon, authenticated;
grant execute on function public.rpc_create_product(uuid, text, text, text, numeric, numeric, numeric, numeric) to service_role;
revoke all on function public.rpc_deactivate_contact(uuid, uuid) from public, anon, authenticated;
grant execute on function public.rpc_deactivate_contact(uuid, uuid) to service_role;
revoke all on function public.rpc_record_ap_payment(uuid, uuid, numeric, text, uuid, date, text) from public, anon, authenticated;
grant execute on function public.rpc_record_ap_payment(uuid, uuid, numeric, text, uuid, date, text) to service_role;
revoke all on function public.rpc_record_ar_payment(uuid, uuid, numeric, text, uuid, date, text) from public, anon, authenticated;
grant execute on function public.rpc_record_ar_payment(uuid, uuid, numeric, text, uuid, date, text) to service_role;
revoke all on function public.rpc_record_expense(uuid, text, numeric, text, date, text) from public, anon, authenticated;
grant execute on function public.rpc_record_expense(uuid, text, numeric, text, date, text) to service_role;
revoke all on function public.rpc_record_purchase(uuid, uuid, jsonb, text, numeric, numeric, boolean, text) from public, anon, authenticated;
grant execute on function public.rpc_record_purchase(uuid, uuid, jsonb, text, numeric, numeric, boolean, text) to service_role;
revoke all on function public.rpc_update_contact(uuid, uuid, text, text, text, numeric, integer) from public, anon, authenticated;
grant execute on function public.rpc_update_contact(uuid, uuid, text, text, text, numeric, integer) to service_role;

-- Eliminate the legacy session-GUC tenant resolver used by reporting views.
create or replace function public.get_staff_company()
returns uuid
language sql
stable
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
  select public.current_company_id();
$function$;

revoke all on function public.get_staff_company() from public, anon;
grant execute on function public.get_staff_company() to authenticated, service_role;

-- Views must execute with the querying role's privileges and underlying-table RLS.
alter view public.view_account_balances set (security_invoker = true);
alter view public.v_best_sellers set (security_invoker = true);
alter view public.v_ap_outstanding set (security_invoker = true);
alter view public.v_monthly_revenue set (security_invoker = true);
alter view public.v_ar_outstanding set (security_invoker = true);
alter view public.view_ar_aging set (security_invoker = true);
alter view public.view_export_sales_detailed set (security_invoker = true);
alter view public.view_inventory_status set (security_invoker = true);
alter view public.view_inventory_velocity set (security_invoker = true);
alter view public.view_low_stock_alerts set (security_invoker = true);
alter view public.view_monthly_pnl set (security_invoker = true);
alter view public.view_profit_by_product set (security_invoker = true);

revoke all on public.view_account_balances, public.v_best_sellers, public.v_ap_outstanding,
  public.v_monthly_revenue, public.v_ar_outstanding
from anon, authenticated, service_role;
grant select on public.view_account_balances, public.v_best_sellers, public.v_ap_outstanding,
  public.v_monthly_revenue, public.v_ar_outstanding
to authenticated, service_role;

-- Pin every public function to a trusted, deterministic search path. This also
-- prevents temporary-schema objects from shadowing objects used by SECURITY DEFINER code.
do $block$
declare
  v_function regprocedure;
begin
  for v_function in
    select p.oid::regprocedure
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.prokind = 'f'
  loop
    execute format(
      'alter function %s set search_path = pg_catalog, extensions, public, pg_temp',
      v_function
    );
  end loop;
end;
$block$;

CREATE OR REPLACE FUNCTION public.rpc_reconcile_company_money_flow()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
declare v_company uuid:=public.current_company_id(); r jsonb;
begin
 if lower(coalesce(public.current_user_role(), '')) not in ('admin', 'owner') then raise exception 'Only a company admin can reconcile financial data' using errcode = '42501'; end if;
 if v_company is null then raise exception 'No company context'; end if;
 select jsonb_build_object(
  'posted_sales_without_ledger',coalesce((select count(*) from transactions t where t.company_id=v_company and t.is_posted and t.ledger_entry_group_id is null),0),
  'sales_without_items',coalesce((select count(*) from transactions t where t.company_id=v_company and t.is_posted and not exists(select 1 from transaction_items ti where ti.transaction_id=t.id)),0),
  'sales_total_mismatch',coalesce((select count(*) from transactions t where t.company_id=v_company and t.is_posted and abs(t.total_amount-coalesce((select sum(ti.quantity*ti.unit_price) from transaction_items ti where ti.transaction_id=t.id),0))>.05),0),
  'sales_bank_payment_without_mapping',coalesce((select count(*) from transactions t where t.company_id=v_company and t.is_posted and lower(coalesce(t.payment_type,''))='bank' and t.bank_account_id is null),0),
  'transactions_ledger_link_missing_but_source_ledger_exists',coalesce((select count(*) from transactions t where t.company_id=v_company and t.is_posted and t.ledger_entry_group_id is null and exists(select 1 from ledger l where l.company_id=v_company and l.ref_id=t.id)),0),
  'purchases_received_without_ledger',coalesce((select count(*) from purchases p where p.company_id=v_company and p.is_received and p.ledger_entry_group_id is null),0),
  'purchases_total_mismatch',coalesce((select count(*) from purchases p where p.company_id=v_company and p.is_received and abs(p.grand_total-coalesce((select sum(pi.qty*pi.unit_price) from purchase_items pi where pi.purchase_id=p.id),0))>.05),0),
  'purchases_paid_over_total',coalesce((select count(*) from purchases p where p.company_id=v_company and coalesce(p.amount_paid,0)>coalesce(p.grand_total,0)),0),
  'purchases_ledger_link_missing_but_exact_single_group',coalesce((select count(*) from purchases p where p.company_id=v_company and p.is_received and p.ledger_entry_group_id is null and (select count(distinct l.entry_group_id) from ledger l where l.company_id=v_company and l.ref_id=p.id)=1 and exists(select 1 from ledger l where l.company_id=v_company and l.ref_id=p.id and l.account_code='1200' and abs(l.debit-p.grand_total)<=.01) and exists(select 1 from ledger l where l.company_id=v_company and l.ref_id=p.id and l.account_code='2100' and abs(l.credit-(p.grand_total-coalesce(p.amount_paid,0)))<=.01) and exists(select 1 from ledger l where l.company_id=v_company and l.ref_id=p.id and l.account_code='1001' and abs(l.credit-coalesce(p.amount_paid,0))<=.01)),0),
  'purchases_ledger_link_missing_but_source_ledger_exists',coalesce((select count(*) from purchases p where p.company_id=v_company and p.is_received and p.ledger_entry_group_id is null and exists(select 1 from ledger l where l.company_id=v_company and l.ref_id=p.id)),0),
  'ar_payment_without_bank_mapping',coalesce((select count(*) from ar_payments a where a.company_id=v_company and lower(a.payment_method)='bank' and a.bank_account_id is null),0),
  'ap_payment_without_bank_mapping',coalesce((select count(*) from ap_payments a where a.company_id=v_company and lower(a.payment_method)='bank' and a.bank_account_id is null),0),
  'bank_expense_without_mapping',coalesce((select count(*) from expenses e where e.company_id=v_company and lower(e.paid_by)='bank' and e.bank_account_id is null and not e.is_voided),0),
  'sales_return_without_ledger',coalesce((select count(*) from sales_returns s where s.company_id=v_company and not s.is_voided and s.ledger_entry_group_id is null),0),
  'bank_balance_mismatch',coalesce((select count(*) from bank_accounts b where b.company_id=v_company and not b.is_deleted and abs(coalesce(b.current_balance,0)-(coalesce(b.opening_balance,0)+coalesce((select sum(l.debit-l.credit) from ledger l where l.company_id=v_company and l.bank_account_id=b.id),0)))>.01),0),
  'unbalanced_ledger_groups',coalesce((select count(*) from (select entry_group_id from ledger where company_id=v_company and coalesce(description,'') not like 'REVERSAL:%' group by entry_group_id having abs(sum(debit)-sum(credit))>.01)x),0)
 ) into r;
 return r;
end;
$function$;



revoke all on function public.rpc_reconcile_company_money_flow() from public, anon;
grant execute on function public.rpc_reconcile_company_money_flow() to authenticated, service_role;

-- Database-enforced module permissions for SECURITY DEFINER manual write RPCs.
create or replace function public.fn_assert_manual_permission(p_required_permissions text[])
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  if p_required_permissions is null or cardinality(p_required_permissions) = 0 then
    raise exception 'Required permission list is empty' using errcode = '22023';
  end if;
  if not public.fn_has_manual_permission(p_required_permissions) then
    raise exception 'Permission denied: required module permission missing' using errcode = '42501';
  end if;
end;
$function$;

revoke all on function public.fn_assert_manual_permission(text[]) from public, anon;
grant execute on function public.fn_assert_manual_permission(text[]) to authenticated, service_role;

create or replace function public.rpc_post_pos_sale_from_draft_v2(
  p_request_id uuid,
  p_idempotency_key text,
  p_draft jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company uuid := public.current_company_id();
  v_profile_id uuid;
  v_draft jsonb := p_draft;
  v_allow_price_edit boolean := false;
  v_line jsonb;
  v_line_product uuid;
  v_line_qty numeric(18,2);
  v_line_price numeric(18,2);
  v_product_price numeric(18,2);
  v_line_total numeric(18,2) := 0;
  v_result jsonb;
  v_tx uuid;
  v_bank uuid;
  v_type text := lower(coalesce(p_draft #>> '{payment,payment_type}', 'cash'));
  v_paid numeric := coalesce(nullif(p_draft #>> '{totals,amount_paid}', '')::numeric, 0);
  v_total numeric := coalesce(nullif(p_draft #>> '{totals,grand_total}', '')::numeric, 0);
  v_customer uuid := nullif(p_draft #>> '{parties,customer_id}', '')::uuid;
  v_existing_type text;
  v_existing_bank uuid;
begin
  perform public.fn_assert_manual_permission(array['pos']);
  if v_company is null then raise exception 'No company context'; end if;

  select p.id into v_profile_id
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and p.company_id = v_company
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
  order by p.created_at nulls last, p.id
  limit 1;
  if v_profile_id is null then
    raise exception 'Active staff profile not found' using errcode = '42501';
  end if;

  v_draft := jsonb_set(
    jsonb_set(coalesce(v_draft, '{}'::jsonb), '{parties}', coalesce(v_draft->'parties', '{}'::jsonb), true),
    '{parties,staff_profile_id}',
    to_jsonb(v_profile_id::text),
    true
  );

  select coalesce(c.allow_price_edit, false) into v_allow_price_edit
  from public.companies c where c.id = v_company;
  if jsonb_typeof(v_draft->'lines') is distinct from 'array'
     or jsonb_array_length(v_draft->'lines') = 0 then
    raise exception 'Draft must contain at least one sale line';
  end if;

  for v_line in select * from jsonb_array_elements(v_draft->'lines')
  loop
    v_line_product := nullif(v_line->>'product_id', '')::uuid;
    v_line_qty := coalesce(nullif(v_line->>'qty', '')::numeric(18,2), 0);
    v_line_price := coalesce(nullif(v_line->>'unit_price', '')::numeric(18,2), 0);
    if v_line_product is null or v_line_qty <= 0 or v_line_price < 0 then
      raise exception 'Invalid sale line';
    end if;

    select p.selling_price into v_product_price
    from public.products p
    where p.id = v_line_product
      and p.company_id = v_company
      and coalesce(p.is_deleted, false) = false;
    if not found then
      raise exception 'Product not found in current company';
    end if;
    if not v_allow_price_edit and abs(v_line_price - v_product_price) > 0.01 then
      raise exception 'Price override is not allowed for this company';
    end if;

    v_line_total := v_line_total + (v_line_qty * v_line_price);
  end loop;

  if abs(v_line_total - v_total) > 0.05 then
    raise exception 'Draft line total does not match grand_total';
  end if;

  if v_customer is not null then
    perform 1
    from public.contacts c
    where c.id = v_customer
      and c.company_id = v_company
      and lower(coalesce(c.contact_type, '')) in ('customer', 'both')
      and coalesce(c.is_deleted, false) = false
    for update;
    if not found then
      raise exception 'Customer not found in current company';
    end if;
  end if;
  if v_type not in ('cash', 'bank', 'credit', 'split') then
    raise exception 'payment_type must be cash, bank, credit or split';
  end if;
  if v_total <= 0 or v_paid < 0 or v_paid > v_total then
    raise exception 'Invalid payment amount';
  end if;
  if v_type in ('cash', 'bank') and v_paid <> v_total then
    raise exception 'Cash and bank sales must be paid in full; use split or credit for outstanding balances';
  end if;

  if v_type in ('credit', 'split') and v_customer is null then
    raise exception 'Customer is required for credit or split sale';
  end if;
  if v_type = 'credit' and v_paid <> 0 then
    raise exception 'Credit sale must have amount_paid = 0';
  end if;
  if v_type = 'split' and (v_paid <= 0 or v_paid >= v_total) then
    raise exception 'Split sale requires partial payment between zero and grand_total';
  end if;

  -- A bank account is required for full bank sales. For split sales it is optional:
  -- when supplied, the paid portion is posted to that bank account; otherwise it is cash.
  if v_type = 'bank' or (v_type = 'split' and nullif(p_draft #>> '{payment,bank_account_id}', '') is not null) then
    v_bank := nullif(p_draft #>> '{payment,bank_account_id}', '')::uuid;
    if v_bank is null then raise exception 'Bank account is required'; end if;
    perform 1 from public.bank_accounts
      where id = v_bank and company_id = v_company and is_active = true and is_deleted = false
      for update;
    if not found then raise exception 'Bank account not found or inactive'; end if;
  end if;

  v_result := public.rpc_post_pos_sale_from_draft(p_request_id, p_idempotency_key, v_draft);
  if coalesce(v_result->>'status', '') <> 'POSTED' then return v_result; end if;
  v_tx := (v_result->>'transaction_id')::uuid;

  -- Lock the posted transaction and only adjust bank balance on the first transition.
  -- The canonical RPC may return the same POSTED transaction for an idempotent retry.
  select payment_type, bank_account_id into v_existing_type, v_existing_bank
    from public.transactions where id = v_tx and company_id = v_company for update;
  if not found then raise exception 'Posted transaction not found in current company'; end if;

  if v_type = 'bank' then
    update public.transactions set bank_account_id = v_bank, payment_type = 'bank'
      where id = v_tx and company_id = v_company;
    if v_existing_type is distinct from 'bank' or v_existing_bank is distinct from v_bank then
      -- Ledger is append-only. Reclassify the cash debit using a balanced
      -- credit/debit pair rather than mutating the posted ledger row.
      insert into public.ledger(
        company_id, account_code, debit, credit, entry_group_id, ref_id, bank_account_id, description
      ) values
        (v_company, '1001', 0, v_paid, (v_result->>'entry_group_id')::uuid, v_tx, null,
          'POS Bank Reclassification - reverse cash'),
        (v_company, '1001', v_paid, 0, (v_result->>'entry_group_id')::uuid, v_tx, v_bank,
          'POS Bank Reclassification - bank receipt');
      update public.bank_accounts set current_balance = coalesce(current_balance, 0) + v_paid
        where id = v_bank and company_id = v_company;
    end if;
  elsif v_type = 'split' then
    update public.transactions set bank_account_id = v_bank, payment_type = 'split'
      where id = v_tx and company_id = v_company;
    if v_bank is not null and (v_existing_type is distinct from 'split' or v_existing_bank is distinct from v_bank) then
      -- Keep the ledger append-only while attributing the paid portion to a bank account.
      insert into public.ledger(
        company_id, account_code, debit, credit, entry_group_id, ref_id, bank_account_id, description
      ) values
        (v_company, '1001', 0, v_paid, (v_result->>'entry_group_id')::uuid, v_tx, null,
          'POS Split Reclassification - reverse cash'),
        (v_company, '1001', v_paid, 0, (v_result->>'entry_group_id')::uuid, v_tx, v_bank,
          'POS Split Reclassification - bank receipt');
      update public.bank_accounts set current_balance = coalesce(current_balance, 0) + v_paid
        where id = v_bank and company_id = v_company;
    end if;
  elsif v_type = 'credit' then
    update public.transactions set payment_type = 'credit', bank_account_id = null
      where id = v_tx and company_id = v_company;
  else
    update public.transactions set payment_type = 'cash', bank_account_id = null
      where id = v_tx and company_id = v_company;
  end if;

  return v_result;
end
$function$;;;

-- The authenticated browser is the only public-facing caller of the manual POS v2 RPC.
-- Do not rely on inherited/default function EXECUTE privileges.
revoke all on function public.rpc_post_pos_sale_from_draft_v2(uuid, text, jsonb) from public, anon, service_role;
grant execute on function public.rpc_post_pos_sale_from_draft_v2(uuid, text, jsonb) to authenticated;

-- Purchase receiving is a tenant-scoped manual operation. Keep it off anon and
-- service_role so only an authenticated staff identity with the module permission
-- can invoke the SECURITY DEFINER trigger path.
revoke all on function public.rpc_receive_purchase(uuid, uuid, text) from public, anon, service_role;
grant execute on function public.rpc_receive_purchase(uuid, uuid, text) to authenticated;

-- Atomic draft purchase save: the header and all item rows commit or roll back
-- together. The caller's tenant and module permissions are derived in PostgreSQL.
create or replace function public.rpc_save_purchase_draft_v2(
  p_purchase_id uuid,
  p_supplier_id uuid,
  p_items jsonb,
  p_amount_paid numeric default 0
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid;
  v_purchase public.purchases%rowtype;
  v_item jsonb;
  v_product_id uuid;
  v_qty numeric;
  v_unit_price numeric;
  v_product_name text;
  v_unit text;
  v_items_total numeric := 0;
  v_resolved_items jsonb := '[]'::jsonb;
  v_new_products boolean := false;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;

  v_company_id := public.current_company_id();
  if v_company_id is null then
    raise exception 'Active company context required' using errcode = '42501';
  end if;
  perform public.fn_assert_manual_permission(array['purchases']);

  if p_items is null or jsonb_typeof(p_items) <> 'array'
     or jsonb_array_length(p_items) < 1 or jsonb_array_length(p_items) > 500 then
    raise exception 'Purchase must contain between 1 and 500 items';
  end if;
  if p_amount_paid is null or p_amount_paid < 0
     or p_amount_paid::text in ('NaN', 'Infinity', '-Infinity') then
    raise exception 'Purchase amount_paid is invalid';
  end if;

  if p_supplier_id is not null and not exists (
    select 1 from public.contacts c
    where c.id = p_supplier_id
      and c.company_id = v_company_id
      and lower(coalesce(c.contact_type, '')) = 'supplier'
      and coalesce(c.is_deleted, false) = false
  ) then
    raise exception 'Supplier does not belong to the active company';
  end if;

  select exists (
    select 1
    from jsonb_array_elements(p_items) item
    where nullif(trim(coalesce(item->>'product_id', '')), '') is null
      and nullif(trim(coalesce(item->>'new_name', item->>'newName', '')), '') is not null
  ) into v_new_products;
  if v_new_products then
    perform public.fn_assert_manual_permission(array['products']);
  end if;

  for v_item in select value from jsonb_array_elements(p_items)
  loop
    v_qty := nullif(trim(coalesce(v_item->>'qty', '')), '')::numeric;
    v_unit_price := nullif(trim(coalesce(v_item->>'unit_price', '')), '')::numeric;
    if v_qty is null or v_qty <= 0 or v_qty::text in ('NaN', 'Infinity', '-Infinity') then
      raise exception 'Purchase item quantity must be a positive finite number';
    end if;
    if v_unit_price is null or v_unit_price < 0
       or v_unit_price::text in ('NaN', 'Infinity', '-Infinity') then
      raise exception 'Purchase item unit price must be a non-negative finite number';
    end if;

    if nullif(trim(coalesce(v_item->>'product_id', '')), '') is not null then
      v_product_id := (v_item->>'product_id')::uuid;
    else
      v_product_name := nullif(trim(coalesce(v_item->>'new_name', v_item->>'newName', '')), '');
      if v_product_name is null then
        raise exception 'Each purchase item requires an existing product or a new product name';
      end if;
      v_unit := coalesce(nullif(trim(v_item->>'unit'), ''), 'ခု');
      insert into public.products (
        company_id, name, base_cost, selling_price, stock_qty, reorder_level, unit
      ) values (
        v_company_id, v_product_name, v_unit_price, v_unit_price, 0, 5, v_unit
      ) returning id into v_product_id;
    end if;

    if not exists (
      select 1 from public.products p
      where p.id = v_product_id
        and p.company_id = v_company_id
        and coalesce(p.is_deleted, false) = false
    ) then
      raise exception 'Purchase product does not belong to the active company or is deleted';
    end if;

    v_items_total := v_items_total + (v_qty * v_unit_price);
    v_resolved_items := v_resolved_items || jsonb_build_array(jsonb_build_object(
      'product_id', v_product_id, 'qty', v_qty, 'unit_price', v_unit_price
    ));
  end loop;

  -- Lock product rows in deterministic order before committing the draft.
  perform p.id
  from public.products p
  where p.id in (
    select (item->>'product_id')::uuid
    from jsonb_array_elements(v_resolved_items) item
  )
  order by p.id
  for key share;

  if p_purchase_id is null then
    insert into public.purchases (
      company_id, supplier_id, items_total, amount_paid, is_received
    ) values (
      v_company_id, p_supplier_id, v_items_total, p_amount_paid, false
    ) returning * into v_purchase;
  else
    select * into v_purchase
    from public.purchases p
    where p.id = p_purchase_id and p.company_id = v_company_id
    for update;
    if not found then
      raise exception 'Purchase not found in active company';
    end if;
    if coalesce(v_purchase.is_received, false) then
      raise exception 'Received purchase cannot be modified';
    end if;
    if p_amount_paid > v_items_total + coalesce(v_purchase.transport_fee, 0) then
      raise exception 'Amount paid cannot exceed purchase total';
    end if;
    update public.purchases
    set supplier_id = p_supplier_id,
        items_total = v_items_total,
        amount_paid = p_amount_paid
    where id = p_purchase_id and company_id = v_company_id
    returning * into v_purchase;
    delete from public.purchase_items where purchase_id = p_purchase_id;
  end if;

  if p_amount_paid > coalesce(v_purchase.grand_total, 0) then
    raise exception 'Amount paid cannot exceed purchase total';
  end if;

  insert into public.purchase_items (purchase_id, product_id, qty, unit_price)
  select v_purchase.id, (item->>'product_id')::uuid,
         (item->>'qty')::numeric, (item->>'unit_price')::numeric
  from jsonb_array_elements(v_resolved_items) item;

  return jsonb_build_object(
    'success', true,
    'purchase_id', v_purchase.id,
    'po_no', v_purchase.po_no,
    'items_total', v_items_total,
    'grand_total', v_items_total + coalesce(v_purchase.transport_fee, 0),
    'amount_paid', p_amount_paid,
    'is_received', false
  );
end;
$function$;

revoke all on function public.rpc_save_purchase_draft_v2(uuid, uuid, jsonb, numeric) from public, anon, service_role;
grant execute on function public.rpc_save_purchase_draft_v2(uuid, uuid, jsonb, numeric) to authenticated;

create or replace function public.rpc_delete_purchase_draft_v2(p_purchase_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid;
  v_purchase public.purchases%rowtype;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  v_company_id := public.current_company_id();
  if v_company_id is null then
    raise exception 'Active company context required' using errcode = '42501';
  end if;
  perform public.fn_assert_manual_permission(array['purchases']);

  select * into v_purchase
  from public.purchases p
  where p.id = p_purchase_id and p.company_id = v_company_id
  for update;
  if not found then
    raise exception 'Purchase not found in active company';
  end if;
  if coalesce(v_purchase.is_received, false) then
    raise exception 'Received purchase cannot be deleted';
  end if;

  delete from public.purchase_items where purchase_id = p_purchase_id;
  delete from public.purchases where id = p_purchase_id and company_id = v_company_id;

  return jsonb_build_object('success', true, 'purchase_id', p_purchase_id);
end;
$function$;

revoke all on function public.rpc_delete_purchase_draft_v2(uuid) from public, anon, service_role;
grant execute on function public.rpc_delete_purchase_draft_v2(uuid) to authenticated;




CREATE OR REPLACE FUNCTION public.rpc_receive_purchase(p_company_id uuid, p_purchase_id uuid, p_received_by text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
declare
  v_purchase record;
  v_now timestamptz := now();
  v_my_company_id uuid;
  v_received_by text;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;

  perform public.fn_assert_manual_permission(array['grn', 'purchases']);

  v_my_company_id := public.current_company_id();
  select coalesce(nullif(trim(p.full_name), ''), 'Staff') into v_received_by
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and p.company_id = v_my_company_id
    and p.is_deleted = false
    and coalesce(p.is_active, true) = true
  order by p.created_at nulls last, p.id
  limit 1;

  if v_my_company_id is null or p_company_id is null or v_my_company_id <> p_company_id then
    raise exception 'Forbidden: company context does not match authenticated user' using errcode = '42501';
  end if;

  if p_purchase_id is null then
    raise exception 'purchase_id is required';
  end if;

  select * into v_purchase
  from public.purchases
  where id = p_purchase_id
    and company_id = p_company_id
  for update;

  if not found then
    raise exception 'Purchase not found: id=% company=%', p_purchase_id, p_company_id;
  end if;

  if coalesce(v_purchase.is_received, false) = true then
    raise exception 'Purchase % already received (po_no=%, received_at=%)', p_purchase_id, v_purchase.po_no, v_purchase.received_at;
  end if;

  update public.purchases
     set is_received = true,
         received_at = v_now,
         received_by = v_received_by
   where id = p_purchase_id;

  return jsonb_build_object(
    'success', true,
    'purchase_id', p_purchase_id,
    'po_no', v_purchase.po_no,
    'received_at', v_now,
    'received_by', v_received_by,
    'items_total', v_purchase.items_total,
    'transport_fee', coalesce(v_purchase.transport_fee, 0),
    'grand_total', v_purchase.grand_total,
    'amount_paid', v_purchase.amount_paid,
    'ledger_entry_group_id', (
      select entry_group_id from public.ledger
      where ref_id = p_purchase_id and company_id = p_company_id
      order by created_at desc limit 1
    ),
    'note', 'Stock + ledger + supplier balance က trg_purchase_master trigger က handle'
  );
end;
$function$;



-- Views must execute with the caller's privileges so underlying table RLS remains effective.
alter view public.v_ap_outstanding set (security_invoker = true);
alter view public.v_ar_outstanding set (security_invoker = true);
alter view public.v_best_sellers set (security_invoker = true);
alter view public.v_monthly_revenue set (security_invoker = true);
alter view public.view_account_balances set (security_invoker = true);

-- Financial posting idempotency: retries after timeouts must return the original posting.
alter table public.ap_payments add column if not exists idempotency_key text;
alter table public.ap_payments add column if not exists request_hash text;
alter table public.ar_payments add column if not exists idempotency_key text;
alter table public.ar_payments add column if not exists request_hash text;
alter table public.expenses add column if not exists idempotency_key text;
alter table public.expenses add column if not exists request_hash text;
alter table public.transactions add column if not exists idempotency_key text;
alter table public.transactions add column if not exists request_hash text;
alter table public.sales_returns add column if not exists idempotency_key text;
alter table public.sales_returns add column if not exists request_hash text;
alter table public.grn add column if not exists request_hash text;
create unique index if not exists grn_company_grn_no_uidx on public.grn(company_id, grn_no);
create unique index if not exists sales_returns_company_idempotency_uidx
  on public.sales_returns(company_id, idempotency_key) where idempotency_key is not null;
create unique index if not exists transactions_company_idempotency_uidx
  on public.transactions(company_id, idempotency_key) where idempotency_key is not null;
create unique index if not exists ap_payments_company_idempotency_uidx
  on public.ap_payments(company_id, idempotency_key) where idempotency_key is not null;
create unique index if not exists ar_payments_company_idempotency_uidx
  on public.ar_payments(company_id, idempotency_key) where idempotency_key is not null;
create unique index if not exists expenses_company_idempotency_uidx
  on public.expenses(company_id, idempotency_key) where idempotency_key is not null;

DROP FUNCTION IF EXISTS public.rpc_record_ap_payment_v2(uuid, numeric, text, uuid, uuid, date, text);
CREATE OR REPLACE FUNCTION public.rpc_record_ap_payment_v2(p_idempotency_key text, p_contact_id uuid, p_amount numeric, p_payment_method text DEFAULT 'cash'::text, p_purchase_id uuid DEFAULT NULL::uuid, p_bank_account_id uuid DEFAULT NULL::uuid, p_payment_date date DEFAULT NULL::date, p_notes text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
declare
  v_company_id uuid := public.current_company_id();
  v_payment_id uuid := uuid_generate_v4();
  v_entry_group uuid := uuid_generate_v4();
  v_date date := coalesce(p_payment_date,current_date);
  v_balance numeric;
  v_name text;
  v_total numeric;
  v_paid numeric;
  v_request_hash text;
  v_existing_id uuid;
  v_existing_hash text;
  v_existing_group uuid;
begin
 perform public.fn_assert_manual_permission(array['ap']);
  if v_company_id is null then raise exception 'No company context'; end if;
  if p_idempotency_key is null or length(trim(p_idempotency_key)) < 8 or length(p_idempotency_key) > 128 then
    raise exception 'A valid idempotency key is required' using errcode = '22023';
  end if;
  v_request_hash := encode(digest(jsonb_build_object(
    'contact_id', p_contact_id, 'amount', p_amount,
    'payment_method', lower(coalesce(p_payment_method,'cash')),
    'purchase_id', p_purchase_id, 'bank_account_id', p_bank_account_id,
    'payment_date', coalesce(p_payment_date,current_date), 'notes', p_notes
  )::text, 'sha256'), 'hex');
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text || ':ap:' || p_idempotency_key, 0));
  select p.id, p.request_hash,
    (select l.entry_group_id from public.ledger l where l.company_id=v_company_id and l.ref_id=p.id order by l.created_at desc limit 1)
  into v_existing_id, v_existing_hash, v_existing_group
  from public.ap_payments p where p.company_id=v_company_id and p.idempotency_key=p_idempotency_key;
  if found then
    if v_existing_hash is distinct from v_request_hash then
      raise exception 'Idempotency key was already used for a different AP payment' using errcode = '22023';
    end if;
    return jsonb_build_object('success',true,'payment_id',v_existing_id,'ledger_entry_group_id',v_existing_group,'idempotent_replay',true);
  end if;
  if p_amount is null or p_amount <= 0 then raise exception 'amount must be positive'; end if;
  if lower(coalesce(p_payment_method,'cash')) not in ('cash','bank') then raise exception 'payment_method must be cash or bank'; end if;

  select current_balance,contact_name into v_balance,v_name
  from contacts
  where id=p_contact_id and company_id=v_company_id and lower(contact_type) in ('supplier','both') and is_deleted=false
  for update;
  if not found then raise exception 'Supplier not found'; end if;
  if coalesce(v_balance,0) <= 0 then raise exception 'Supplier has no outstanding balance'; end if;
  if p_amount > v_balance then raise exception 'Payment exceeds supplier balance'; end if;

  if p_purchase_id is not null then
    select coalesce(grand_total,items_total,0),coalesce(amount_paid,0) into v_total,v_paid
    from purchases where id=p_purchase_id and company_id=v_company_id and supplier_id=p_contact_id
    for update;
    if not found then raise exception 'Purchase not found for supplier'; end if;
    if p_amount > greatest(0,v_total-v_paid) then raise exception 'Payment exceeds purchase outstanding balance'; end if;
  end if;

  if lower(coalesce(p_payment_method,'cash'))='bank' then
    if p_bank_account_id is null then raise exception 'Bank account is required'; end if;
    perform 1 from bank_accounts where id=p_bank_account_id and company_id=v_company_id and is_active=true and is_deleted=false for update;
    if not found then raise exception 'Bank account not found or inactive'; end if;
  elsif p_bank_account_id is not null then
    raise exception 'Cash payment cannot include bank account';
  end if;

  insert into ap_payments(id,company_id,contact_id,purchase_id,payment_date,amount,bank_account_id,payment_method,notes,created_at,idempotency_key,request_hash)
  values(v_payment_id,v_company_id,p_contact_id,p_purchase_id,v_date,p_amount,p_bank_account_id,lower(coalesce(p_payment_method,'cash')),p_notes,now(),p_idempotency_key,v_request_hash);

  if p_purchase_id is not null then
    update purchases set amount_paid=coalesce(amount_paid,0)+p_amount where id=p_purchase_id and company_id=v_company_id;
  end if;

  update contacts set current_balance=coalesce(current_balance,0)-p_amount
  where id=p_contact_id and company_id=v_company_id;

  if p_bank_account_id is not null then
    update bank_accounts set current_balance=coalesce(current_balance,0)-p_amount
    where id=p_bank_account_id and company_id=v_company_id;
  end if;

  insert into ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at,bank_account_id)
  values
    (v_company_id,'2100',p_amount,0,v_entry_group,v_payment_id,'AP Payment - '||v_name,now(),null),
    (v_company_id,'1001',0,p_amount,v_entry_group,v_payment_id,'AP Payment - '||v_name,now(),p_bank_account_id);

  return jsonb_build_object('success',true,'payment_id',v_payment_id,'ledger_entry_group_id',v_entry_group);
end;
$function$;


CREATE OR REPLACE FUNCTION public.rpc_record_ar_payment_v2(p_idempotency_key text, p_contact_id uuid, p_amount numeric, p_payment_method text DEFAULT 'cash'::text, p_transaction_id uuid DEFAULT NULL::uuid, p_bank_account_id uuid DEFAULT NULL::uuid, p_payment_date date DEFAULT NULL::date, p_notes text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
declare
  v_company_id uuid := public.current_company_id();
  v_payment_id uuid := uuid_generate_v4();
  v_entry_group uuid := uuid_generate_v4();
  v_date date := coalesce(p_payment_date,current_date);
  v_balance numeric;
  v_name text;
  v_tx_total numeric;
  v_tx_received numeric;
  v_request_hash text;
  v_existing_id uuid;
  v_existing_hash text;
  v_existing_group uuid;
begin
 perform public.fn_assert_manual_permission(array['ar']);
  if v_company_id is null then raise exception 'No company context'; end if;
  if p_idempotency_key is null or length(trim(p_idempotency_key)) < 8 or length(p_idempotency_key) > 128 then
    raise exception 'A valid idempotency key is required' using errcode = '22023';
  end if;
  v_request_hash := encode(digest(jsonb_build_object(
    'contact_id', p_contact_id, 'amount', p_amount,
    'payment_method', lower(coalesce(p_payment_method,'cash')),
    'transaction_id', p_transaction_id, 'bank_account_id', p_bank_account_id,
    'payment_date', coalesce(p_payment_date,current_date), 'notes', p_notes
  )::text, 'sha256'), 'hex');
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text || ':ar:' || p_idempotency_key, 0));
  select p.id, p.request_hash,
    (select l.entry_group_id from public.ledger l where l.company_id=v_company_id and l.ref_id=p.id order by l.created_at desc limit 1)
  into v_existing_id, v_existing_hash, v_existing_group
  from public.ar_payments p where p.company_id=v_company_id and p.idempotency_key=p_idempotency_key;
  if found then
    if v_existing_hash is distinct from v_request_hash then
      raise exception 'Idempotency key was already used for a different AR payment' using errcode = '22023';
    end if;
    return jsonb_build_object('success',true,'payment_id',v_existing_id,'ledger_entry_group_id',v_existing_group,'idempotent_replay',true);
  end if;
  if p_amount is null or p_amount <= 0 then raise exception 'amount must be positive'; end if;
  if lower(coalesce(p_payment_method,'cash')) not in ('cash','bank') then raise exception 'payment_method must be cash or bank'; end if;

  -- Match sales-return lock order (transaction -> customer -> bank) to avoid
  -- a payment/return deadlock on the same invoice and customer.
  if p_transaction_id is not null then
    select total_amount,amount_received into v_tx_total,v_tx_received
    from transactions where id=p_transaction_id and company_id=v_company_id and customer_id=p_contact_id and is_posted=true
    for update;
    if not found then raise exception 'Transaction not found for customer'; end if;
    if p_amount > greatest(0,coalesce(v_tx_total,0)-coalesce(v_tx_received,0)) then
      raise exception 'Payment exceeds transaction outstanding balance';
    end if;
  end if;

  select current_balance, contact_name into v_balance,v_name
  from contacts
  where id=p_contact_id and company_id=v_company_id and lower(contact_type) in ('customer','both') and is_deleted=false
  for update;
  if not found then raise exception 'Customer not found'; end if;
  if coalesce(v_balance,0) <= 0 then raise exception 'Customer has no outstanding balance'; end if;
  if p_amount > v_balance then raise exception 'Payment exceeds customer balance'; end if;

  if lower(coalesce(p_payment_method,'cash'))='bank' then
    if p_bank_account_id is null then raise exception 'Bank account is required'; end if;
    perform 1 from bank_accounts where id=p_bank_account_id and company_id=v_company_id and is_active=true and is_deleted=false for update;
    if not found then raise exception 'Bank account not found or inactive'; end if;
  elsif p_bank_account_id is not null then
    raise exception 'Cash payment cannot include bank account';
  end if;

  insert into ar_payments(id,company_id,contact_id,transaction_id,payment_date,amount,bank_account_id,payment_method,notes,created_at,idempotency_key,request_hash)
  values(v_payment_id,v_company_id,p_contact_id,p_transaction_id,v_date,p_amount,p_bank_account_id,lower(coalesce(p_payment_method,'cash')),p_notes,now(),p_idempotency_key,v_request_hash);

  if p_transaction_id is not null then
    update transactions set amount_received=coalesce(amount_received,0)+p_amount where id=p_transaction_id and company_id=v_company_id;
  end if;

  update contacts set current_balance=coalesce(current_balance,0)-p_amount
  where id=p_contact_id and company_id=v_company_id;

  if p_bank_account_id is not null then
    update bank_accounts set current_balance=coalesce(current_balance,0)+p_amount
    where id=p_bank_account_id and company_id=v_company_id;
  end if;

  insert into ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at,bank_account_id)
  values
    (v_company_id,'1001',p_amount,0,v_entry_group,v_payment_id,'AR Payment - '||v_name,now(),p_bank_account_id),
    (v_company_id,'1100',0,p_amount,v_entry_group,v_payment_id,'AR Payment - '||v_name,now(),null);

  return jsonb_build_object('success',true,'payment_id',v_payment_id,'ledger_entry_group_id',v_entry_group);
end;
$function$;


CREATE OR REPLACE FUNCTION public.rpc_record_expense_v2(p_idempotency_key text, p_expense_date date, p_category text, p_description text, p_amount numeric, p_paid_by text DEFAULT 'cash'::text, p_bank_account_id uuid DEFAULT NULL::uuid, p_ref_type text DEFAULT 'general'::text, p_ref_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
declare
  v_company_id uuid := public.current_company_id();
  v_expense_id uuid := uuid_generate_v4();
  v_group uuid := uuid_generate_v4();
  v_request_hash text;
  v_existing_id uuid;
  v_existing_hash text;
  v_existing_group uuid;
begin
 perform public.fn_assert_manual_permission(array['expenses']);
  if v_company_id is null then raise exception 'No company context'; end if;
  if p_idempotency_key is null or length(trim(p_idempotency_key)) < 8 or length(p_idempotency_key) > 128 then
    raise exception 'A valid idempotency key is required' using errcode = '22023';
  end if;
  v_request_hash := encode(digest(jsonb_build_object(
    'expense_date', coalesce(p_expense_date,current_date), 'category', coalesce(p_category,'Other'),
    'description', p_description, 'amount', p_amount,
    'paid_by', lower(coalesce(p_paid_by,'cash')), 'bank_account_id', p_bank_account_id,
    'ref_type', coalesce(p_ref_type,'general'), 'ref_id', p_ref_id
  )::text, 'sha256'), 'hex');
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text || ':expense:' || p_idempotency_key, 0));
  select e.id, e.request_hash, e.ledger_entry_group_id
  into v_existing_id, v_existing_hash, v_existing_group
  from public.expenses e where e.company_id=v_company_id and e.idempotency_key=p_idempotency_key;
  if found then
    if v_existing_hash is distinct from v_request_hash then
      raise exception 'Idempotency key was already used for a different expense' using errcode = '22023';
    end if;
    return jsonb_build_object('success',true,'expense_id',v_existing_id,'ledger_entry_group_id',v_existing_group,'idempotent_replay',true);
  end if;
  if p_amount is null or p_amount <= 0 then raise exception 'amount must be positive'; end if;
  if lower(coalesce(p_paid_by,'cash')) not in ('cash','bank') then raise exception 'paid_by must be cash or bank'; end if;

  if lower(coalesce(p_paid_by,'cash'))='bank' then
    if p_bank_account_id is null then raise exception 'Bank account is required'; end if;
    perform 1 from bank_accounts where id=p_bank_account_id and company_id=v_company_id and is_active=true and is_deleted=false for update;
    if not found then raise exception 'Bank account not found or inactive'; end if;
  elsif p_bank_account_id is not null then
    raise exception 'Cash expense cannot include bank account';
  end if;

  insert into expenses(
    id,company_id,expense_date,category,description,amount,paid_by,bank_account_id,ref_type,ref_id,ledger_entry_group_id,is_voided,created_at,idempotency_key,request_hash
  ) values (
    v_expense_id,v_company_id,coalesce(p_expense_date,current_date),coalesce(p_category,'Other'),p_description,p_amount,
    lower(coalesce(p_paid_by,'cash')),p_bank_account_id,p_ref_type,p_ref_id,v_group,false,now(),p_idempotency_key,v_request_hash
  );

  if p_bank_account_id is not null then
    update bank_accounts set current_balance=coalesce(current_balance,0)-p_amount
    where id=p_bank_account_id and company_id=v_company_id;
  end if;

  insert into ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at,bank_account_id)
  values
    (v_company_id,'5200',p_amount,0,v_group,v_expense_id,'Expense - '||coalesce(p_category,'Other'),now(),null),
    (v_company_id,'1001',0,p_amount,v_group,v_expense_id,'Expense payment - '||coalesce(p_category,'Other'),now(),p_bank_account_id);

  return jsonb_build_object('success',true,'expense_id',v_expense_id,'ledger_entry_group_id',v_group);
end;
$function$;


DROP FUNCTION IF EXISTS public.rpc_record_sales_return_v2(uuid, uuid, jsonb, numeric, text, uuid, text);
CREATE OR REPLACE FUNCTION public.rpc_record_sales_return_v2(p_idempotency_key text, p_original_transaction_id uuid, p_customer_id uuid, p_items jsonb, p_total_amount numeric, p_refund_method text DEFAULT 'credit'::text, p_bank_account_id uuid DEFAULT NULL::uuid, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
declare
 v_company uuid:=public.current_company_id();
 v_return uuid:=uuid_generate_v4();
 v_group uuid:=uuid_generate_v4();
 v_name text;
 v_tx record;
 v_line jsonb;
 v_product uuid;
 v_qty numeric;
 v_price numeric;
 v_input_price numeric;
 v_original_qty numeric;
 v_already_returned numeric;
 v_cost numeric;
 v_cogs numeric:=0;
 v_calc_total numeric:=0;
 v_method text:=lower(coalesce(p_refund_method,'credit'));
 v_request_hash text;
 v_existing_id uuid;
 v_existing_hash text;
 v_existing_group uuid;
begin
 perform public.fn_assert_manual_permission(array['sales_return']);
 if v_company is null then raise exception 'No company context'; end if;
 if p_idempotency_key is null or length(trim(p_idempotency_key)) < 8 or length(p_idempotency_key) > 128 then
   raise exception 'A valid idempotency key is required' using errcode = '22023';
 end if;
 if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items)=0 or jsonb_array_length(p_items)>200 then
   raise exception 'Return must contain between 1 and 200 items' using errcode = '22023';
 end if;
 v_request_hash := encode(digest(jsonb_build_object(
   'original_transaction_id', p_original_transaction_id, 'customer_id', p_customer_id,
   'items', p_items, 'total_amount', p_total_amount, 'refund_method', v_method,
   'bank_account_id', case when v_method='cash' then p_bank_account_id else null end,
   'note', p_note
 )::text, 'sha256'), 'hex');
 perform pg_advisory_xact_lock(hashtextextended(v_company::text || ':sales_return:' || p_idempotency_key, 0));
 select sr.id, sr.request_hash, sr.ledger_entry_group_id
 into v_existing_id, v_existing_hash, v_existing_group
 from public.sales_returns sr
 where sr.company_id=v_company and sr.idempotency_key=p_idempotency_key;
 if found then
   if v_existing_hash is distinct from v_request_hash then
     raise exception 'Idempotency key was already used for a different sales return' using errcode = '22023';
   end if;
   return jsonb_build_object('success',true,'sales_return_id',v_existing_id,
     'ledger_entry_group_id',v_existing_group,'idempotent_replay',true);
 end if;
 if p_original_transaction_id is null then raise exception 'Original transaction is required'; end if;
 if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items)=0 or jsonb_array_length(p_items)>200 then raise exception 'Return must contain between 1 and 200 items'; end if;
 if p_total_amount is null or p_total_amount<=0 then raise exception 'return amount must be positive'; end if;
 if v_method not in ('credit','cash') then raise exception 'refund_method must be credit or cash'; end if;
 if exists (
   select 1 from (
     select nullif(item->>'product_id','')::uuid as product_id
     from jsonb_array_elements(p_items) as x(item)
     group by nullif(item->>'product_id','')::uuid
     having count(*) > 1
   ) duplicates
 ) then
   raise exception 'Duplicate product lines are not allowed in a sales return' using errcode = '22023';
 end if;

 select t.* into v_tx
 from transactions t
 where t.id=p_original_transaction_id and t.company_id=v_company and t.is_posted=true
 for update;
 if not found then raise exception 'Original posted transaction not found'; end if;
 if v_tx.customer_id is distinct from p_customer_id then raise exception 'Return customer does not match original sale'; end if;

 select contact_name into v_name from contacts
 where id=p_customer_id and company_id=v_company and is_deleted=false for update;
 if not found then raise exception 'Customer not found'; end if;

 if v_method='cash' then
   if p_bank_account_id is null then raise exception 'Bank/cash account is required for cash refund'; end if;
   perform 1 from bank_accounts where id=p_bank_account_id and company_id=v_company and is_active=true and is_deleted=false for update;
   if not found then raise exception 'Bank account not found or inactive'; end if;
 elsif p_bank_account_id is not null then
   raise exception 'Credit refund cannot include bank account';
 end if;

 for v_line in select * from jsonb_array_elements(p_items) loop
   v_product:=nullif(v_line->>'product_id','')::uuid;
   v_qty:=coalesce(nullif(v_line->>'return_qty','')::numeric,0);
   v_input_price:=coalesce(nullif(v_line->>'unit_price','')::numeric,0);
   if v_product is null or v_qty<=0 then raise exception 'Invalid return item'; end if;

   select ti.quantity,ti.unit_price,ti.cost_at_sale into v_original_qty,v_price,v_cost
   from transaction_items ti
   where ti.transaction_id=p_original_transaction_id and ti.product_id=v_product
   for update;
   if not found then raise exception 'Product was not sold on original transaction'; end if;
   if abs(v_input_price-v_price) > 0.01 then raise exception 'Return unit price does not match original sale'; end if;

   select coalesce(sum((sr_item->>'return_qty')::numeric),0) into v_already_returned
   from sales_returns sr
   cross join lateral jsonb_array_elements(sr.items) sr_item
   where sr.original_transaction_id=p_original_transaction_id
     and sr.is_voided=false
     and nullif(sr_item->>'product_id','')::uuid=v_product;

   if v_qty > (v_original_qty-coalesce(v_already_returned,0)) then
     raise exception 'Return quantity exceeds sold quantity for product %',v_product;
   end if;

   perform 1 from products where id=v_product and company_id=v_company and is_deleted=false for update;
   if not found then raise exception 'Product not found'; end if;

   update products set stock_qty=stock_qty+v_qty where id=v_product and company_id=v_company;
   v_calc_total:=v_calc_total+(v_qty*v_price);
   v_cogs:=v_cogs+(v_qty*coalesce(v_cost,0));
 end loop;

 if abs(v_calc_total-p_total_amount)>0.01 then raise exception 'Return total does not match item totals'; end if;

 insert into sales_returns(id,company_id,original_transaction_id,customer_id,items,total_amount,refund_method,bank_account_id,note,ledger_entry_group_id,is_voided,created_at,idempotency_key,request_hash)
 values(v_return,v_company,p_original_transaction_id,p_customer_id,p_items,p_total_amount,v_method,
 case when v_method='cash' then p_bank_account_id end,p_note,v_group,false,now(),p_idempotency_key,v_request_hash);

 insert into ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at,bank_account_id)
 values
 (v_company,'4000',p_total_amount,0,v_group,v_return,'Sales Return - Revenue reversal',now(),null),
 (v_company,'1200',v_cogs,0,v_group,v_return,'Sales Return - Inventory restored',now(),null),
 (v_company,'5000',0,v_cogs,v_group,v_return,'Sales Return - COGS reversal',now(),null);

 if v_method='credit' then
   update contacts set current_balance=coalesce(current_balance,0)-p_total_amount
   where id=p_customer_id and company_id=v_company;
   insert into ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at)
   values(v_company,'1100',0,p_total_amount,v_group,v_return,'Sales Return - Customer credit',now());
 else
   update bank_accounts set current_balance=coalesce(current_balance,0)-p_total_amount
   where id=p_bank_account_id and company_id=v_company;
   insert into ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at,bank_account_id)
   values(v_company,'1001',0,p_total_amount,v_group,v_return,'Sales Return - Refund',now(),p_bank_account_id);
 end if;

 return jsonb_build_object('success',true,'sales_return_id',v_return,'ledger_entry_group_id',v_group,'cogs_reversed',v_cogs);
end;
$function$;

drop function if exists public.rpc_create_manual_ar(uuid, numeric, date, text);
create or replace function public.rpc_create_manual_ar(
  p_idempotency_key text,
  p_customer_id uuid,
  p_amount numeric,
  p_transaction_date date default current_date,
  p_notes text default null
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_profile_id uuid;
  v_customer_name text;
  v_transaction_id uuid := uuid_generate_v4();
  v_entry_group_id uuid := uuid_generate_v4();
  v_created_at timestamptz;
  v_trans_no text;
  v_request_hash text;
  v_existing_id uuid;
  v_existing_hash text;
  v_existing_trans_no text;
  v_existing_group uuid;
begin
  perform public.fn_assert_manual_permission(array['ar']);

  if v_company_id is null then
    raise exception 'No company context' using errcode = '42501';
  end if;
  if p_idempotency_key is null or length(trim(p_idempotency_key)) < 8 or length(p_idempotency_key) > 128 then
    raise exception 'A valid idempotency key is required' using errcode = '22023';
  end if;
  v_request_hash := encode(digest(jsonb_build_object(
    'customer_id', p_customer_id, 'amount', p_amount,
    'transaction_date', coalesce(p_transaction_date,current_date), 'notes', p_notes
  )::text, 'sha256'), 'hex');
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text || ':manual_ar:' || p_idempotency_key, 0));
  select t.id, t.request_hash, t.trans_no, t.ledger_entry_group_id
  into v_existing_id, v_existing_hash, v_existing_trans_no, v_existing_group
  from public.transactions t
  where t.company_id=v_company_id and t.idempotency_key=p_idempotency_key;
  if found then
    if v_existing_hash is distinct from v_request_hash then
      raise exception 'Idempotency key was already used for a different manual AR posting' using errcode = '22023';
    end if;
    return jsonb_build_object(
      'success', true, 'transaction_id', v_existing_id, 'transaction_no', v_existing_trans_no,
      'ledger_entry_group_id', v_existing_group, 'amount', p_amount, 'customer_id', p_customer_id,
      'idempotent_replay', true
    );
  end if;
  if p_customer_id is null then
    raise exception 'Customer is required' using errcode = '22023';
  end if;
  if p_amount is null or p_amount <= 0 then
    raise exception 'Amount must be positive' using errcode = '22023';
  end if;

  v_created_at := coalesce(p_transaction_date, current_date)::timestamp at time zone 'Asia/Yangon';

  select p.id into v_profile_id
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and p.company_id = v_company_id
    and coalesce(p.is_deleted, false) = false
    and coalesce(p.is_active, true) = true
  order by p.created_at nulls last, p.id
  limit 1;
  if v_profile_id is null then
    raise exception 'Active staff profile not found' using errcode = '42501';
  end if;

  select c.contact_name into v_customer_name
  from public.contacts c
  where c.id = p_customer_id
    and c.company_id = v_company_id
    and lower(coalesce(c.contact_type, '')) in ('customer', 'both')
    and coalesce(c.is_deleted, false) = false
  for update;
  if not found then
    raise exception 'Customer not found in current company' using errcode = '42501';
  end if;

  insert into public.transactions(
    id, company_id, customer_id, staff_id, total_amount, amount_received,
    is_posted, created_at, ledger_entry_group_id, payment_type, idempotency_key, request_hash
  ) values (
    v_transaction_id, v_company_id, p_customer_id, v_profile_id, p_amount, 0,
    true, v_created_at, v_entry_group_id, 'credit', p_idempotency_key, v_request_hash
  );

  update public.contacts
  set current_balance = coalesce(current_balance, 0) + p_amount
  where id = p_customer_id and company_id = v_company_id;

  insert into public.ledger(
    company_id, account_code, debit, credit, entry_group_id, ref_id, description, created_at
  ) values
    (v_company_id, '1100', p_amount, 0, v_entry_group_id, v_transaction_id,
      'Manual AR - ' || v_customer_name || coalesce(' - ' || nullif(trim(p_notes), ''), ''), v_created_at),
    (v_company_id, '4000', 0, p_amount, v_entry_group_id, v_transaction_id,
      'Manual AR Revenue - ' || v_customer_name, v_created_at);

  select trans_no into v_trans_no
  from public.transactions
  where id = v_transaction_id and company_id = v_company_id;

  return jsonb_build_object(
    'success', true,
    'transaction_id', v_transaction_id,
    'transaction_no', v_trans_no,
    'ledger_entry_group_id', v_entry_group_id,
    'amount', p_amount,
    'customer_id', p_customer_id
  );
end;
$function$;

revoke all on function public.rpc_create_manual_ar(text, uuid, numeric, date, text) from public, anon;
grant execute on function public.rpc_create_manual_ar(text, uuid, numeric, date, text) to authenticated, service_role;

revoke all on function public.rpc_record_ap_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text) from public, anon;
revoke all on function public.rpc_record_ar_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text) from public, anon;
revoke all on function public.rpc_record_expense_v2(text,date,text,text,numeric,text,uuid,text,uuid) from public, anon;
grant execute on function public.rpc_record_ap_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text) to authenticated;
grant execute on function public.rpc_record_ar_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text) to authenticated;
grant execute on function public.rpc_record_expense_v2(text,date,text,text,numeric,text,uuid,text,uuid) to authenticated;
revoke all on function public.rpc_create_manual_ar(text,uuid,numeric,date,text) from public, anon;
grant execute on function public.rpc_create_manual_ar(text,uuid,numeric,date,text) to authenticated, service_role;
revoke all on function public.rpc_record_sales_return_v2(text,uuid,uuid,jsonb,numeric,text,uuid,text) from public, anon;
grant execute on function public.rpc_record_sales_return_v2(text,uuid,uuid,jsonb,numeric,text,uuid,text) to authenticated, service_role;
revoke all on function public.rpc_create_grn_v2(text,uuid,date,text,text,text,jsonb) from public, anon;
grant execute on function public.rpc_create_grn_v2(text,uuid,date,text,text,text,jsonb) to authenticated, service_role;

-- Company-wide account deletion is destructive: enforce an active Admin/Owner
-- authorization check in the database, not only in the Settings UI.
create or replace function public.fn_delete_own_account()
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, extensions, pg_temp
as $function$
declare
  v_auth_uid uuid := auth.uid();
  v_company_id uuid := public.current_company_id();
  v_role text;
  v_company_auth_user_ids uuid[] := array[]::uuid[];
begin
  if v_auth_uid is null or v_company_id is null then
    raise exception 'Active company profile not found' using errcode = '42501';
  end if;

  -- Resolve the role again within the exact active tenant context. The legacy
  -- helper is retained as a consistency check, but is not trusted across tenants.
  v_role := lower(coalesce(public.current_user_role(), ''));
  select lower(coalesce(p.role, '')) into v_role
  from public.profiles p
  where p.auth_user_id = v_auth_uid::text
    and p.company_id = v_company_id
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
  order by p.created_at nulls last, p.id
  limit 1;

  if v_role not in ('admin', 'owner') then
    raise exception 'Only an active company Admin or Owner can delete company data' using errcode = '42501';
  end if;

  -- Storage objects must be removed through the Storage API, never by deleting
  -- storage.objects rows in SQL. Fail before any company data is changed.
  if exists (
    select 1
    from storage.objects o
    where o.bucket_id = 'company-logos'
      and o.name like v_company_id::text || '.%'
  ) or exists (
    select 1
    from public.profiles p
    join auth.users u
      on u.id = case
        when p.auth_user_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
        then p.auth_user_id::uuid
        else null
      end
    join storage.objects o on o.owner_id = u.id::text
    where p.company_id = v_company_id
      and not exists (
        select 1
        from public.profiles other_profile
        where other_profile.auth_user_id = p.auth_user_id
          and other_profile.company_id <> v_company_id
      )
  ) then
    raise exception 'Company-owned or staff-owned Storage objects must be removed through the Supabase Storage API before deleting the company'
      using errcode = '55000';
  end if;

  -- Remove company-scoped support/AI records before their referenced contacts,
  -- conversations, and Auth identities are deleted.
  delete from public.support_pending_orders where company_id = v_company_id;
  delete from public.support_tickets where company_id = v_company_id;
  delete from public.support_conversations where company_id = v_company_id;
  delete from public.ai_config where company_id = v_company_id;

  delete from public.transaction_items
  where transaction_id in (select id from public.transactions where company_id = v_company_id);
  delete from public.transactions where company_id = v_company_id;
  delete from public.sales_returns where company_id = v_company_id;
  delete from public.ar_payments
  where contact_id in (select id from public.contacts where company_id = v_company_id);
  delete from public.ap_payments
  where contact_id in (select id from public.contacts where company_id = v_company_id);
  delete from public.contacts where company_id = v_company_id;
  delete from public.grn_items
  where grn_id in (select id from public.grn where company_id = v_company_id);
  delete from public.grn where company_id = v_company_id;
  delete from public.purchase_items
  where purchase_id in (select id from public.purchases where company_id = v_company_id);
  delete from public.purchases where company_id = v_company_id;
  delete from public.shipments where company_id = v_company_id;
  delete from public.damage_inventory where company_id = v_company_id;
  delete from public.damaged_stock where company_id = v_company_id;
  delete from public.expenses where company_id = v_company_id;
  delete from public.employees where company_id = v_company_id;
  delete from public.ledger where company_id = v_company_id;
  delete from public.audit_events where company_id = v_company_id;
  delete from public.n8n_chat_histories
  where session_id like 'erp-%' and metadata::text like '%' || v_company_id::text || '%';
  delete from public.product_categories
  where product_id in (select id from public.products where company_id = v_company_id);
  delete from public.products where company_id = v_company_id;
  delete from public.categories where company_id = v_company_id;
  delete from public.bank_accounts where company_id = v_company_id;
  delete from public.bank_account_types where company_id = v_company_id;
  delete from public.receipt_settings where company_id = v_company_id;
  delete from public.printer_settings where company_id = v_company_id;
  delete from public.roles where company_id = v_company_id;
  delete from public.uom where company_id = v_company_id;
  delete from public.company_chart_of_accounts where company_id = v_company_id;
  delete from public.sequence_tracker where company_id = v_company_id;
  delete from public.idempotency_keys where company_id = v_company_id;
  delete from public.profile_telegram_map
  where profile_id in (select id from public.profiles where company_id = v_company_id);
  delete from public.request_log where company_id = v_company_id;
  delete from public.request_payloads where company_id = v_company_id;
  delete from public.transport_services where company_id = v_company_id;
  -- Capture only real Auth users linked exclusively to this company. Staff rows
  -- may contain legacy non-UUID placeholders, and a shared Auth identity must
  -- remain intact if it is still linked to another tenant.
  select coalesce(array_agg(distinct u.id), array[]::uuid[])
    into v_company_auth_user_ids
  from public.profiles p
  join auth.users u
    on u.id = case
      when p.auth_user_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      then p.auth_user_id::uuid
      else null
    end
  where p.company_id = v_company_id
    and not exists (
      select 1
      from public.profiles other_profile
      where other_profile.auth_user_id = p.auth_user_id
        and other_profile.company_id <> v_company_id
    );

  delete from public.profiles where company_id = v_company_id;
  delete from public.companies where id = v_company_id;
  -- Remove all Auth identities owned only by this tenant, including the caller.
  delete from auth.users where id = any(v_company_auth_user_ids);
end;
$function$;

revoke all on function public.fn_delete_own_account() from public, anon;
grant execute on function public.fn_delete_own_account() to authenticated;

-- This legacy helper accepts an arbitrary auth user ID and seeds a default PIN.
-- The production signup route provisions users through the trusted server instead.
revoke all on function public.fn_signup_create_company(text, text, text) from public, anon, authenticated;
grant execute on function public.fn_signup_create_company(text, text, text) to service_role;

-- Trigger-only and authenticated-only SECURITY DEFINER entry points must not be
-- callable through the anonymous Data API role.
revoke all on function public.handle_new_user() from public, anon, authenticated;
-- Harden Telegram linking to the caller's active profile in the current tenant.
-- This RPC scopes the mapping but does not itself prove Telegram account ownership;
-- callers must obtain the Telegram ID through a verified bot-linking flow.
create or replace function public.rpc_link_telegram_to_profile(p_telegram_user_id text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, extensions, pg_temp
as $function$
declare
  v_profile_id uuid;
  v_company_id uuid := public.current_company_id();
begin
  if auth.uid() is null or v_company_id is null then
    raise exception 'Not authenticated or active company profile not found'
      using errcode = '42501';
  end if;

  if p_telegram_user_id is null
     or length(trim(p_telegram_user_id)) = 0
     or length(p_telegram_user_id) > 64
     or p_telegram_user_id <> trim(p_telegram_user_id) then
    raise exception 'A valid Telegram user ID is required' using errcode = '22023';
  end if;

  select p.id into v_profile_id
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and p.company_id = v_company_id
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
  order by p.created_at nulls last, p.id
  limit 1;

  if v_profile_id is null then
    raise exception 'Active profile not found in current company'
      using errcode = '42501';
  end if;

  insert into public.profile_telegram_map(profile_id, telegram_user_id)
  values (v_profile_id, p_telegram_user_id)
  on conflict (profile_id) do update
    set telegram_user_id = excluded.telegram_user_id;

  return jsonb_build_object(
    'status', 'LINKED',
    'profile_id', v_profile_id,
    'telegram_user_id', p_telegram_user_id
  );
end;
$function$;

-- Telegram ID ownership is not yet verified by a one-time bot challenge.
-- Keep this integration unavailable to runtime roles until that flow is implemented.
revoke all on function public.rpc_link_telegram_to_profile(text)
  from public, anon, authenticated, service_role;
 then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

  v_identity_rate_key := encode(
    extensions.digest(
      'erp2-direct-staff-login|' || lower(trim(p_admin_email)) || '|' || lower(trim(p_username)),
      'sha256'
    ), 'hex'
  );
  v_rate_result := public.rpc_staff_login_rate_limit(array[v_identity_rate_key], 10, 900);
  if coalesce((v_rate_result->>'allowed')::boolean, false) = false then
    return jsonb_build_object('success', false, 'error', 'Too many login attempts',
      'retry_after', coalesce((v_rate_result->>'retry_after')::integer, 900));
  end if;

  v_company_lookup := public.get_company_by_admin_email(p_admin_email);
  if coalesce(v_company_lookup->>'found', 'false') <> 'true' then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;
  v_company_id := nullif(v_company_lookup->>'company_id', '')::uuid;
  if v_company_id is null then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

  select p.id, p.company_id, p.full_name, p.role, p.role_id, p.login_pin,
         p.permissions as profile_permissions, r.permissions as role_permissions
    into v_profile
  from public.profiles p
  left join public.roles r
    on r.id = p.role_id and r.company_id = p.company_id
  where p.company_id = v_company_id
    and ((p.username is not null and lower(p.username) = lower(trim(p_username)))
      or lower(p.full_name) = lower(trim(p_username)))
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
  order by case when p.username is not null and lower(p.username) = lower(trim(p_username)) then 0 else 1 end,
           p.created_at nulls last, p.id
  limit 1;

  if not found then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

  v_profile_rate_key := encode(
    extensions.digest('erp2-profile-staff-login|' || v_company_id::text || '|' || v_profile.id::text, 'sha256'),
    'hex'
  );
  v_rate_result := public.rpc_staff_login_rate_limit(array[v_profile_rate_key], 10, 900);
  if coalesce((v_rate_result->>'allowed')::boolean, false) = false then
    return jsonb_build_object('success', false, 'error', 'Too many login attempts',
      'retry_after', coalesce((v_rate_result->>'retry_after')::integer, 900));
  end if;

  if v_profile.login_pin is null then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;
  if v_profile.login_pin like '$2%' then
    if extensions.crypt(p_pin, v_profile.login_pin) <> v_profile.login_pin then
      return jsonb_build_object('success', false, 'error', 'Invalid credentials');
    end if;
  elsif v_profile.login_pin <> p_pin then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

  if lower(coalesce(v_profile.role, '')) in ('admin', 'owner') then
    v_permissions := array['all'];
  elsif v_profile.profile_permissions is not null then
    v_permissions := v_profile.profile_permissions;
  elsif jsonb_typeof(v_profile.role_permissions) = 'array' then
    select coalesce(array_agg(value), array[]::text[])
      into v_permissions
    from jsonb_array_elements_text(v_profile.role_permissions) as x(value);
  end if;

  perform public.rpc_reset_staff_login_rate_limit(array[v_identity_rate_key, v_profile_rate_key]);
  return jsonb_build_object(
    'success', true, 'id', v_profile.id, 'name', v_profile.full_name,
    'role', v_profile.role, 'role_id', v_profile.role_id,
    'permissions', v_permissions, 'company_id', v_company_id
  );
end;
$function$;

-- Staff credential verification and company lookup must only run inside the trusted server route.
revoke all on function public.verify_staff_by_company(text, text, text) from public, anon, authenticated;
grant execute on function public.verify_staff_by_company(text, text, text) to service_role;
revoke all on function public.get_company_by_admin_email(text) from public, anon, authenticated;
grant execute on function public.get_company_by_admin_email(text) to service_role;

-- PIN changes require an authenticated owner/admin and a target profile in the same company.
create or replace function public.set_staff_pin(p_profile_id uuid, p_pin text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_role text;
  v_target_role text;
  v_updated_rows integer;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode = '42501'; end if;
  if p_pin is null or p_pin !~ '^[0-9]{4}$' then
    raise exception 'PIN must contain exactly four digits' using errcode = '22023';
  end if;
  if v_company_id is null then raise exception 'Active company profile not found' using errcode = '42501'; end if;

  select lower(btrim(coalesce(p.role, ''))) into v_role
  from public.profiles p
  where p.auth_user_id = auth.uid()::text and p.company_id = v_company_id
    and coalesce(p.is_deleted, false) = false and coalesce(p.is_active, true) = true
  order by p.created_at nulls last, p.id limit 1;
  if coalesce(v_role, '') not in ('admin', 'owner') then
    raise exception 'Only an active company admin can change staff PINs' using errcode = '42501';
  end if;

  select lower(btrim(coalesce(p.role, ''))) into v_target_role
  from public.profiles p
  where p.id = p_profile_id and p.company_id = v_company_id
    and coalesce(p.is_deleted, false) = false and coalesce(p.is_active, true) = true
  for update;
  if not found then raise exception 'Staff profile not found in your company' using errcode = '42501'; end if;
  if v_target_role in ('admin', 'owner') and v_role <> 'owner' then
    raise exception 'Only the company Owner can change an Admin/Owner PIN' using errcode = '42501';
  end if;

  update public.profiles set login_pin = extensions.crypt(p_pin, extensions.gen_salt('bf'))
  where id = p_profile_id and company_id = v_company_id;
  get diagnostics v_updated_rows = row_count;
  if v_updated_rows <> 1 then
    raise exception 'Staff PIN update did not affect exactly one profile' using errcode = '55000';
  end if;
  return jsonb_build_object('success', true, 'profile_id', p_profile_id);
end;
$function$;

revoke all on function public.set_staff_pin(uuid, text) from public, anon;
grant execute on function public.set_staff_pin(uuid, text) to authenticated;

-- A locked-screen PIN can only unlock the profile belonging to the current Auth identity.
create or replace function public.verify_staff_pin(p_profile_id uuid, p_pin text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_profile record;
  v_permissions text[] := array[]::text[];
  v_role_lower text;
  v_unlock_rate_key text;
  v_rate_result jsonb;
begin
  if auth.uid() is null or p_pin is null or p_pin !~ '^[0-9]{4}$' then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;
  v_unlock_rate_key := encode(extensions.digest('erp2-unlock|' || auth.uid()::text, 'sha256'), 'hex');
  v_rate_result := public.rpc_staff_login_rate_limit(array[v_unlock_rate_key], 6, 900);
  if coalesce((v_rate_result->>'allowed')::boolean, false) = false then
    return jsonb_build_object('success', false, 'error', 'Too many unlock attempts',
      'retry_after', coalesce((v_rate_result->>'retry_after')::integer, 900));
  end if;

  select p.id, p.full_name, p.role, p.role_id, p.login_pin, p.auth_user_id,
         r.permissions as role_permissions, p.permissions as profile_permissions
    into v_profile
  from public.profiles p
  left join public.roles r on r.id = p.role_id
    and (r.company_id = p.company_id or r.company_id is null)
  where p.id = p_profile_id and p.auth_user_id = auth.uid()::text
    and coalesce(p.is_active, true) = true and coalesce(p.is_deleted, false) = false
  limit 1;
  if not found or v_profile.login_pin is null then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;
  if v_profile.login_pin like '$2%' then
    if v_profile.login_pin <> extensions.crypt(p_pin, v_profile.login_pin) then
      return jsonb_build_object('success', false, 'error', 'Invalid credentials');
    end if;
  elsif v_profile.login_pin <> p_pin then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

  v_role_lower := lower(btrim(coalesce(v_profile.role, '')));
  if v_role_lower in ('admin', 'owner') then
    v_permissions := array['all'];
  elsif v_profile.profile_permissions is not null then
    v_permissions := v_profile.profile_permissions;
  elsif jsonb_typeof(v_profile.role_permissions) = 'array' then
    select coalesce(array_agg(value), array[]::text[]) into v_permissions
    from jsonb_array_elements_text(v_profile.role_permissions) as x(value);
  else
    v_permissions := array[]::text[];
  end if;
  perform public.rpc_reset_staff_login_rate_limit(array[v_unlock_rate_key]);
  return jsonb_build_object('success', true, 'id', v_profile.id, 'name', v_profile.full_name,
    'role', v_profile.role, 'role_id', v_profile.role_id, 'permissions', v_permissions);
end;
$function$;

revoke all on function public.verify_staff_pin(uuid, text) from public, anon;
grant execute on function public.verify_staff_pin(uuid, text) to authenticated;

-- Legacy direct sale RPC is no longer a browser API. The server-side voice route uses service_role.
revoke all on function public.rpc_record_sale(uuid, uuid, uuid, jsonb, text, numeric) from public, anon, authenticated;
grant execute on function public.rpc_record_sale(uuid, uuid, uuid, jsonb, text, numeric) to service_role;

-- Profile management is a privileged operation. The previous same-company
-- UPDATE/DELETE policies let any staff member promote themselves or rebind identities.
create or replace function public.current_user_role()
returns text
language sql
stable
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
  select p.role
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and coalesce(p.is_deleted, false) = false
    and coalesce(p.is_active, true) = true
  order by p.created_at nulls last, p.id
  limit 1;
$function$;

-- RLS WITH CHECK expressions can observe the updated row. Use a BEFORE trigger
-- to evaluate the actor's role against the pre-update profile and block Owner escalation.
create or replace function public.fn_guard_profile_role_changes()
returns trigger
language plpgsql
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_actor_company uuid;
  v_actor_role text;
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
  if auth.uid() is null then raise exception 'Authentication required' using errcode = '42501'; end if;

  if tg_op = 'UPDATE' and old.auth_user_id = auth.uid()::text then
    v_actor_company := old.company_id;
    v_actor_role := lower(btrim(coalesce(old.role, '')));
  else
    select p.company_id, lower(btrim(coalesce(p.role, '')))
      into v_actor_company, v_actor_role
    from public.profiles p where p.auth_user_id = auth.uid()::text
      and coalesce(p.is_deleted, false) = false and coalesce(p.is_active, true) = true
    order by p.created_at nulls last, p.id limit 1;
  end if;
  if v_actor_company is null or v_actor_role not in ('admin', 'owner') then
    raise exception 'Only an active company admin can manage staff profiles' using errcode = '42501';
  end if;
  if v_actor_role = 'owner' then return new; end if;

  if tg_op = 'INSERT' then
    if new.company_id <> v_actor_company
       or lower(btrim(coalesce(new.role, ''))) in ('admin', 'owner') then
      raise exception 'Company admins cannot create privileged or cross-tenant profiles' using errcode = '42501';
    end if;
  elsif tg_op = 'UPDATE' then
    if old.company_id <> v_actor_company or new.company_id <> v_actor_company
       or lower(btrim(coalesce(old.role, ''))) in ('admin', 'owner')
       or lower(btrim(coalesce(new.role, ''))) in ('admin', 'owner') then
      raise exception 'Company admins cannot modify privileged or cross-tenant profiles' using errcode = '42501';
    end if;
  end if;
  if 'all' = any(coalesce(new.permissions, array[]::text[])) then
    raise exception 'Only the company Owner can grant the reserved all permission' using errcode = '42501';
  end if;
  if new.role_id is not null and exists (
    select 1 from public.roles r where r.id = new.role_id and coalesce(r.permissions ? 'all', false)
  ) then
    raise exception 'Company admins cannot assign a role with the reserved all permission' using errcode = '42501';
  end if;
  return new;
end;
$function$;

drop trigger if exists trg_profiles_guard_owner_role on public.profiles;
create trigger trg_profiles_guard_owner_role
before insert or update on public.profiles
for each row execute function public.fn_guard_profile_role_changes();

revoke all on function public.fn_guard_profile_role_changes() from public, anon;
grant execute on function public.fn_guard_profile_role_changes() to authenticated, service_role;

-- Boolean permission predicate for RLS policies. Permission values come from
-- the authenticated profile and its company/global role, never client metadata.
create or replace function public.fn_has_manual_permission(p_required_permissions text[])
returns boolean
language plpgsql
stable
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_role text;
  v_company_id uuid;
  v_profile_permissions text[];
  v_role_permissions jsonb;
begin
  if auth.uid() is null or p_required_permissions is null or cardinality(p_required_permissions) = 0 then return false; end if;
  select p.company_id, lower(btrim(coalesce(p.role, ''))), p.permissions, r.permissions
    into v_company_id, v_role, v_profile_permissions, v_role_permissions
  from public.profiles p
  left join public.roles r on r.id = p.role_id
    and (r.company_id = p.company_id or r.company_id is null)
  where p.auth_user_id = auth.uid()::text
    and coalesce(p.is_deleted, false) = false and coalesce(p.is_active, true) = true
  order by p.created_at nulls last, p.id limit 1;
  if v_company_id is null then return false; end if;
  if v_role in ('admin', 'owner') then return true; end if;
  if v_profile_permissions is not null then
    if 'all' = any(v_profile_permissions) then return true; end if;
    return exists (select 1 from unnest(v_profile_permissions) granted(permission)
      join unnest(p_required_permissions) required(permission)
        on lower(granted.permission) = lower(required.permission));
  end if;
  if jsonb_typeof(v_role_permissions) = 'array' then
    if v_role_permissions ? 'all' then return true; end if;
    return exists (select 1 from jsonb_array_elements_text(v_role_permissions) granted(permission)
      join unnest(p_required_permissions) required(permission)
        on lower(granted.permission) = lower(required.permission));
  end if;
  return false;
end;
$function$;

revoke all on function public.fn_has_manual_permission(text[]) from public, anon;
grant execute on function public.fn_has_manual_permission(text[]) to authenticated, service_role;

-- Roles are authorization data: only Admin/Owner may create or change them.
drop policy if exists roles_policy on public.roles;
drop policy if exists roles_select on public.roles;
drop policy if exists roles_select on public.roles;
create policy roles_select on public.roles
for select to authenticated
using (company_id = public.get_my_company_id() or company_id is null);
drop policy if exists roles_insert on public.roles;
create policy roles_insert on public.roles
for insert to authenticated
with check (
  company_id = public.get_my_company_id()
  and lower(btrim(coalesce(public.current_user_role(), ''))) in ('admin', 'owner')
  and (lower(btrim(coalesce(public.current_user_role(), ''))) = 'owner'
    or not coalesce(permissions ? 'all', false))
);
drop policy if exists roles_update on public.roles;
create policy roles_update on public.roles
for update to authenticated
using (
  company_id = public.get_my_company_id()
  and lower(btrim(coalesce(public.current_user_role(), ''))) in ('admin', 'owner')
  and (lower(btrim(coalesce(public.current_user_role(), ''))) = 'owner'
    or not coalesce(permissions ? 'all', false))
)
with check (
  company_id = public.get_my_company_id()
  and lower(btrim(coalesce(public.current_user_role(), ''))) in ('admin', 'owner')
  and (lower(btrim(coalesce(public.current_user_role(), ''))) = 'owner'
    or not coalesce(permissions ? 'all', false))
);
drop policy if exists roles_delete on public.roles;
create policy roles_delete on public.roles
for delete to authenticated
using (company_id = public.get_my_company_id()
  and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner'));

-- Contacts remain readable within the tenant, while writes require the relevant module.
drop policy if exists contacts_policy on public.contacts;
drop policy if exists contacts_select on public.contacts;
create policy contacts_select on public.contacts
for select to authenticated
using (company_id = public.get_my_company_id());
drop policy if exists contacts_insert on public.contacts;
create policy contacts_insert on public.contacts
for insert to authenticated
with check (
  company_id = public.get_my_company_id()
  and (
    (lower(coalesce(contact_type, '')) = 'customer' and public.fn_has_manual_permission(array['customers', 'ar']))
    or (lower(coalesce(contact_type, '')) = 'supplier' and public.fn_has_manual_permission(array['suppliers', 'ap', 'damaged_stock']))
    or (lower(coalesce(contact_type, '')) = 'both' and public.fn_has_manual_permission(array['customers', 'suppliers']))
  )
);
drop policy if exists contacts_update on public.contacts;
create policy contacts_update on public.contacts
for update to authenticated
using (
  company_id = public.get_my_company_id()
  and (
    (lower(coalesce(contact_type, '')) = 'customer' and public.fn_has_manual_permission(array['customers', 'ar']))
    or (lower(coalesce(contact_type, '')) = 'supplier' and public.fn_has_manual_permission(array['suppliers', 'ap', 'damaged_stock']))
    or (lower(coalesce(contact_type, '')) = 'both' and public.fn_has_manual_permission(array['customers', 'suppliers', 'ar', 'ap']))
  )
)
with check (
  company_id = public.get_my_company_id()
  and (
    (lower(coalesce(contact_type, '')) = 'customer' and public.fn_has_manual_permission(array['customers', 'ar']))
    or (lower(coalesce(contact_type, '')) = 'supplier' and public.fn_has_manual_permission(array['suppliers', 'ap', 'damaged_stock']))
    or (lower(coalesce(contact_type, '')) = 'both' and public.fn_has_manual_permission(array['customers', 'suppliers', 'ar', 'ap']))
  )
);
drop policy if exists contacts_delete on public.contacts;
create policy contacts_delete on public.contacts
for delete to authenticated
using (
  company_id = public.get_my_company_id()
  and (
    (lower(coalesce(contact_type, '')) = 'customer' and public.fn_has_manual_permission(array['customers']))
    or (lower(coalesce(contact_type, '')) = 'supplier' and public.fn_has_manual_permission(array['suppliers']))
    or (lower(coalesce(contact_type, '')) = 'both' and public.fn_has_manual_permission(array['customers', 'suppliers']))
  )
);

-- Contact receivable/payable balances are maintained only by posting RPCs.
revoke update on table public.contacts from public, anon, authenticated;
grant update (contact_name, contact_type, phone, address, is_blacklisted, blacklist_reason,
  credit_limit, credit_days, internal_remarks, is_deleted, telegram_chat_id)
  on table public.contacts to authenticated;
revoke insert on table public.contacts from public, anon, authenticated;
grant insert (company_id, contact_name, contact_type, phone, address, is_blacklisted,
  blacklist_reason, credit_limit, credit_days, internal_remarks, is_deleted, telegram_chat_id)
  on table public.contacts to authenticated;

-- Core inventory and purchasing writes require their corresponding module permission.
drop policy if exists products_policy on public.products;
drop policy if exists products_select on public.products;
create policy products_select on public.products
for select to authenticated using (company_id = public.get_my_company_id());
drop policy if exists products_insert on public.products;
create policy products_insert on public.products
for insert to authenticated
with check (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['products', 'purchases', 'grn']));
drop policy if exists products_update on public.products;
create policy products_update on public.products
for update to authenticated
using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['products', 'inventory', 'purchases', 'grn', 'damaged_stock']))
with check (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['products', 'inventory', 'purchases', 'grn', 'damaged_stock']));
drop policy if exists products_delete on public.products;
create policy products_delete on public.products
for delete to authenticated
using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['products']));

-- Stock quantity is ledger-controlled. Client stock adjustments use one locked RPC.
revoke update on table public.products from public, anon, authenticated;
grant update (category_id, sku, name, base_cost, landing_cost, selling_price,
  reorder_level, is_deleted, unit, min_selling_price, max_selling_price, ai_price_negotiable)
  on table public.products to authenticated;

create or replace function public.rpc_adjust_product_stock_v2(
  p_product_id uuid, p_delta numeric, p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_profile_id uuid;
  v_old_qty numeric;
  v_new_qty numeric;
  v_reason text := nullif(trim(p_reason), '');
begin
  perform public.fn_assert_manual_permission(array['products', 'inventory', 'grn']);
  if v_company_id is null then raise exception 'No company context' using errcode = '42501'; end if;
  if p_product_id is null or p_delta is null or p_delta = 0 then
    raise exception 'Product and non-zero stock delta are required' using errcode = '22023';
  end if;
  if v_reason is null or length(v_reason) > 500 then
    raise exception 'A stock adjustment reason (max 500 characters) is required' using errcode = '22023';
  end if;
  select coalesce(p.stock_qty, 0) into v_old_qty
  from public.products p
  where p.id = p_product_id and p.company_id = v_company_id and coalesce(p.is_deleted, false) = false
  for update;
  if not found then raise exception 'Product not found in current company' using errcode = '42501'; end if;
  v_new_qty := v_old_qty + p_delta;
  if v_new_qty < 0 then raise exception 'Stock cannot become negative' using errcode = '22023'; end if;
  select p.id into v_profile_id from public.profiles p
  where p.auth_user_id = auth.uid()::text and p.company_id = v_company_id
    and coalesce(p.is_active, true) and not coalesce(p.is_deleted, false)
  order by p.created_at nulls last, p.id limit 1;
  if v_profile_id is null then raise exception 'Active staff profile not found' using errcode = '42501'; end if;
  update public.products set stock_qty = v_new_qty where id = p_product_id and company_id = v_company_id;
  insert into public.audit_events(company_id, user_id, event_name, payload_json)
  values (v_company_id, v_profile_id, 'manual_stock_adjustment', jsonb_build_object(
    'product_id', p_product_id, 'previous_qty', v_old_qty, 'delta', p_delta,
    'new_qty', v_new_qty, 'reason', v_reason
  ));
  return jsonb_build_object('success', true, 'product_id', p_product_id,
    'previous_qty', v_old_qty, 'delta', p_delta, 'new_qty', v_new_qty);
end;
$function$;
revoke all on function public.rpc_adjust_product_stock_v2(uuid, numeric, text) from public, anon;
grant execute on function public.rpc_adjust_product_stock_v2(uuid, numeric, text) to authenticated, service_role;

-- GRN receipt/reversal is atomic: clients cannot write GRN headers/items independently of stock.
revoke all on table public.grn, public.grn_items from public, anon, authenticated;
grant select on table public.grn, public.grn_items to authenticated;

create or replace function public.rpc_create_grn_v2(
  p_grn_no text,
  p_supplier_id uuid,
  p_received_date date,
  p_vehicle_no text,
  p_carrier_name text,
  p_notes text,
  p_items jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_profile_id uuid;
  v_received_by text;
  v_grn_id uuid := uuid_generate_v4();
  v_line jsonb;
  v_product_id uuid;
  v_product_name text;
  v_qty numeric;
  v_cost numeric;
  v_old_qty numeric;
  v_new_qty numeric;
  v_count integer := 0;
  v_request_hash text;
  v_existing_id uuid;
  v_existing_hash text;
  v_existing_count integer;
begin
  perform public.fn_assert_manual_permission(array['grn']);
  if v_company_id is null then raise exception 'No company context' using errcode = '42501'; end if;
  if nullif(trim(p_grn_no), '') is null or length(p_grn_no) > 80 then
    raise exception 'Valid GRN number is required' using errcode = '22023';
  end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array'
     or jsonb_array_length(p_items) = 0 or jsonb_array_length(p_items) > 200 then
    raise exception 'GRN must contain between 1 and 200 items' using errcode = '22023';
  end if;

  v_request_hash := encode(digest(jsonb_build_object(
    'supplier_id', p_supplier_id,
    'received_date', coalesce(p_received_date, current_date),
    'vehicle_no', nullif(trim(p_vehicle_no), ''),
    'carrier_name', nullif(trim(p_carrier_name), ''),
    'notes', nullif(trim(p_notes), ''),
    'items', p_items
  )::text, 'sha256'), 'hex');
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text || ':grn:' || trim(p_grn_no), 0));
  select g.id, g.request_hash, (select count(*) from public.grn_items gi where gi.grn_id=g.id)
    into v_existing_id, v_existing_hash, v_existing_count
  from public.grn g
  where g.company_id=v_company_id and g.grn_no=trim(p_grn_no)
  for update;
  if found then
    if v_existing_hash is distinct from v_request_hash then
      raise exception 'GRN number was already used for a different receipt payload' using errcode = '22023';
    end if;
    return jsonb_build_object('success',true,'grn_id',v_existing_id,'grn_no',trim(p_grn_no),
      'item_count',v_existing_count,'idempotent_replay',true);
  end if;

  select p.id, p.full_name into v_profile_id, v_received_by
  from public.profiles p
  where p.auth_user_id = auth.uid()::text and p.company_id = v_company_id
    and coalesce(p.is_active, true) and not coalesce(p.is_deleted, false)
  order by p.created_at nulls last, p.id limit 1;
  if v_profile_id is null then raise exception 'Active staff profile not found' using errcode = '42501'; end if;

  if p_supplier_id is not null and not exists (
    select 1 from public.contacts c
    where c.id = p_supplier_id and c.company_id = v_company_id
      and lower(coalesce(c.contact_type, '')) in ('supplier', 'both')
      and not coalesce(c.is_deleted, false)
  ) then
    raise exception 'Supplier not found in current company' using errcode = '42501';
  end if;

  -- Pre-lock all existing products in stable UUID order. This prevents two
  -- multi-product GRN receipts with opposite line order from deadlocking.
  perform p.id
  from public.products p
  join (
    select distinct nullif(item->>'product_id', '')::uuid as product_id
    from jsonb_array_elements(p_items) as requested(item)
    where nullif(item->>'product_id', '') is not null
  ) requested on requested.product_id = p.id
  where p.company_id = v_company_id
    and not coalesce(p.is_deleted, false)
  order by p.id
  for update of p;

  insert into public.grn(id, company_id, grn_no, supplier_id, received_date, received_by,
    vehicle_no, carrier_name, notes, request_hash)
  values (v_grn_id, v_company_id, trim(p_grn_no), p_supplier_id,
    coalesce(p_received_date, current_date), v_received_by,
    nullif(trim(p_vehicle_no), ''), nullif(trim(p_carrier_name), ''), nullif(trim(p_notes), ''), v_request_hash);

  for v_line in select value from jsonb_array_elements(p_items) loop
    v_qty := coalesce(nullif(v_line->>'qty_received', '')::numeric, 0);
    v_cost := coalesce(nullif(v_line->>'unit_cost', '')::numeric, 0);
    if v_qty <= 0 or v_qty::text in ('NaN', 'Infinity', '-Infinity')
       or v_cost < 0 or v_cost::text in ('NaN', 'Infinity', '-Infinity') then
      raise exception 'GRN item quantity must be positive and quantity/cost must be finite non-negative numbers' using errcode = '22023';
    end if;

    v_product_id := nullif(v_line->>'product_id', '')::uuid;
    if v_product_id is null then
      perform public.fn_assert_manual_permission(array['products']);
      v_product_name := nullif(trim(v_line->>'new_name'), '');
      if v_product_name is null or length(v_product_name) > 200 then
        raise exception 'New product name is required' using errcode = '22023';
      end if;
      insert into public.products(company_id, name, base_cost, selling_price, stock_qty, unit, reorder_level)
      values (v_company_id, v_product_name, v_cost, v_cost, 0,
        coalesce(nullif(trim(v_line->>'unit'), ''), 'ခု'), 5)
      returning id into v_product_id;
      v_old_qty := 0;
    else
      select coalesce(p.stock_qty, 0) into v_old_qty
      from public.products p
      where p.id = v_product_id and p.company_id = v_company_id
        and not coalesce(p.is_deleted, false)
      for update;
      if not found then raise exception 'GRN product not found in current company' using errcode = '42501'; end if;
    end if;

    v_new_qty := v_old_qty + v_qty;
    update public.products set stock_qty = v_new_qty
    where id = v_product_id and company_id = v_company_id;

    insert into public.grn_items(grn_id, product_id, batch_no, qty_received, unit_cost)
    values (v_grn_id, v_product_id, coalesce(nullif(trim(v_line->>'batch_no'), ''), trim(p_grn_no)), v_qty, v_cost);

    insert into public.audit_events(company_id, user_id, event_name, payload_json)
    values (v_company_id, v_profile_id, 'grn_stock_received', jsonb_build_object(
      'grn_id', v_grn_id, 'product_id', v_product_id,
      'previous_qty', v_old_qty, 'delta', v_qty, 'new_qty', v_new_qty
    ));
    v_count := v_count + 1;
  end loop;

  return jsonb_build_object('success', true, 'grn_id', v_grn_id, 'grn_no', trim(p_grn_no), 'item_count', v_count);
end;
$function$;

create or replace function public.rpc_delete_grn_v2(p_grn_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_profile_id uuid;
  v_grn_no text;
  v_item record;
  v_old_qty numeric;
  v_new_qty numeric;
  v_count integer := 0;
begin
  perform public.fn_assert_manual_permission(array['grn']);
  if v_company_id is null then raise exception 'No company context' using errcode = '42501'; end if;
  if p_grn_id is null then raise exception 'GRN is required' using errcode = '22023'; end if;

  select g.grn_no into v_grn_no from public.grn g
  where g.id = p_grn_id and g.company_id = v_company_id for update;
  if not found then raise exception 'GRN not found in current company' using errcode = '42501'; end if;

  select p.id into v_profile_id
  from public.profiles p
  where p.auth_user_id = auth.uid()::text and p.company_id = v_company_id
    and coalesce(p.is_active, true) and not coalesce(p.is_deleted, false)
  order by p.created_at nulls last, p.id limit 1;
  if v_profile_id is null then raise exception 'Active staff profile not found' using errcode = '42501'; end if;

  if exists (
    select 1 from public.grn_items gi
    left join public.products p on p.id = gi.product_id and p.company_id = v_company_id
    where gi.grn_id = p_grn_id and p.id is null
  ) then raise exception 'GRN contains a product outside the current company' using errcode = '42501'; end if;

  -- Lock all affected product rows in a stable order before validating or changing any quantity.
  perform p.id
  from public.products p
  join (
    select gi.product_id from public.grn_items gi where gi.grn_id = p_grn_id group by gi.product_id
  ) gi on gi.product_id = p.id
  where p.company_id = v_company_id
  order by p.id
  for update of p;

  for v_item in
    select gi.product_id, sum(gi.qty_received) as qty
    from public.grn_items gi
    where gi.grn_id = p_grn_id
    group by gi.product_id
    order by gi.product_id
  loop
    select coalesce(p.stock_qty, 0) into v_old_qty
    from public.products p
    where p.id = v_item.product_id and p.company_id = v_company_id;
    if not found then raise exception 'GRN product no longer exists in current company' using errcode = '42501'; end if;
    if v_old_qty < v_item.qty then
      raise exception 'Cannot reverse GRN %: received stock has already been consumed', v_grn_no using errcode = '22023';
    end if;
  end loop;

  for v_item in
    select gi.product_id, sum(gi.qty_received) as qty
    from public.grn_items gi
    where gi.grn_id = p_grn_id
    group by gi.product_id
    order by gi.product_id
  loop
    select coalesce(p.stock_qty, 0) into v_old_qty
    from public.products p
    where p.id = v_item.product_id and p.company_id = v_company_id;
    v_new_qty := v_old_qty - v_item.qty;
    update public.products set stock_qty = v_new_qty
    where id = v_item.product_id and company_id = v_company_id;
    insert into public.audit_events(company_id, user_id, event_name, payload_json)
    values (v_company_id, v_profile_id, 'grn_stock_reversed', jsonb_build_object(
      'grn_id', p_grn_id, 'grn_no', v_grn_no, 'product_id', v_item.product_id,
      'previous_qty', v_old_qty, 'delta', -v_item.qty, 'new_qty', v_new_qty
    ));
    v_count := v_count + 1;
  end loop;

  delete from public.grn_items where grn_id = p_grn_id;
  delete from public.grn where id = p_grn_id and company_id = v_company_id;
  return jsonb_build_object('success', true, 'grn_id', p_grn_id, 'item_count', v_count);
end;
$function$;

revoke all on function public.rpc_create_grn_v2(text, uuid, date, text, text, text, jsonb) from public, anon;
revoke all on function public.rpc_delete_grn_v2(uuid) from public, anon;
grant execute on function public.rpc_create_grn_v2(text, uuid, date, text, text, text, jsonb) to authenticated, service_role;
grant execute on function public.rpc_delete_grn_v2(uuid) to authenticated, service_role;

drop policy if exists categories_select on public.categories;
drop policy if exists categories_select on public.categories;
create policy categories_select on public.categories
for select to authenticated using (company_id = public.get_my_company_id());
drop policy if exists categories_insert on public.categories;
drop policy if exists categories_insert on public.categories;
create policy categories_insert on public.categories
for insert to authenticated with check (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['products']));
drop policy if exists categories_update on public.categories;
drop policy if exists categories_update on public.categories;
create policy categories_update on public.categories
for update to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['products']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['products']));
drop policy if exists categories_delete on public.categories;
drop policy if exists categories_delete on public.categories;
create policy categories_delete on public.categories
for delete to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['products']));

drop policy if exists purchases_policy on public.purchases;
drop policy if exists purchases_select on public.purchases;
create policy purchases_select on public.purchases
for select to authenticated using (company_id = public.get_my_company_id());
drop policy if exists purchases_insert on public.purchases;
create policy purchases_insert on public.purchases
for insert to authenticated with check (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['purchases']));
drop policy if exists purchases_update on public.purchases;
create policy purchases_update on public.purchases
for update to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['purchases']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['purchases']));
drop policy if exists purchases_delete on public.purchases;
create policy purchases_delete on public.purchases
for delete to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['purchases']));

drop policy if exists purchase_items_policy on public.purchase_items;
drop policy if exists purchase_items_select on public.purchase_items;
create policy purchase_items_select on public.purchase_items
for select to authenticated using (exists (
  select 1 from public.purchases p
  where p.id = purchase_items.purchase_id and p.company_id = public.get_my_company_id()
));
drop policy if exists purchase_items_insert on public.purchase_items;
create policy purchase_items_insert on public.purchase_items
for insert to authenticated with check (public.fn_has_manual_permission(array['purchases']) and exists (
  select 1 from public.purchases p
  where p.id = purchase_items.purchase_id and p.company_id = public.get_my_company_id()
));
drop policy if exists purchase_items_update on public.purchase_items;
create policy purchase_items_update on public.purchase_items
for update to authenticated
using (public.fn_has_manual_permission(array['purchases']) and exists (
  select 1 from public.purchases p
  where p.id = purchase_items.purchase_id and p.company_id = public.get_my_company_id()
))
with check (public.fn_has_manual_permission(array['purchases']) and exists (
  select 1 from public.purchases p
  where p.id = purchase_items.purchase_id and p.company_id = public.get_my_company_id()
));
drop policy if exists purchase_items_delete on public.purchase_items;
create policy purchase_items_delete on public.purchase_items
for delete to authenticated using (public.fn_has_manual_permission(array['purchases']) and exists (
  select 1 from public.purchases p
  where p.id = purchase_items.purchase_id and p.company_id = public.get_my_company_id()
));

drop policy if exists grn_policy on public.grn;
drop policy if exists grn_select on public.grn;
create policy grn_select on public.grn
for select to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['grn']));
drop policy if exists grn_insert on public.grn;
create policy grn_insert on public.grn
for insert to authenticated with check (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['grn']));
drop policy if exists grn_update on public.grn;
create policy grn_update on public.grn
for update to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['grn']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['grn']));
drop policy if exists grn_delete on public.grn;
create policy grn_delete on public.grn
for delete to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['grn']));

drop policy if exists grn_items_policy on public.grn_items;
drop policy if exists grn_items_select on public.grn_items;
create policy grn_items_select on public.grn_items
for select to authenticated using (public.fn_has_manual_permission(array['grn']) and exists (
  select 1 from public.grn g
  where g.id = grn_items.grn_id and g.company_id = public.get_my_company_id()
));
drop policy if exists grn_items_insert on public.grn_items;
create policy grn_items_insert on public.grn_items
for insert to authenticated with check (public.fn_has_manual_permission(array['grn']) and exists (
  select 1 from public.grn g
  where g.id = grn_items.grn_id and g.company_id = public.get_my_company_id()
));
drop policy if exists grn_items_update on public.grn_items;
create policy grn_items_update on public.grn_items
for update to authenticated
using (public.fn_has_manual_permission(array['grn']) and exists (
  select 1 from public.grn g
  where g.id = grn_items.grn_id and g.company_id = public.get_my_company_id()
))
with check (public.fn_has_manual_permission(array['grn']) and exists (
  select 1 from public.grn g
  where g.id = grn_items.grn_id and g.company_id = public.get_my_company_id()
));
drop policy if exists grn_items_delete on public.grn_items;
create policy grn_items_delete on public.grn_items
for delete to authenticated using (public.fn_has_manual_permission(array['grn']) and exists (
  select 1 from public.grn g
  where g.id = grn_items.grn_id and g.company_id = public.get_my_company_id()
));

-- Expense, bank, settings and staff-facing modules are permission-bound at the database layer.
drop policy if exists expenses_policy on public.expenses;
drop policy if exists expenses_select on public.expenses;
create policy expenses_select on public.expenses
for select to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['expenses']));
drop policy if exists expenses_insert on public.expenses;
drop policy if exists expenses_update on public.expenses;
create policy expenses_update on public.expenses
for update to authenticated
using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['expenses'])
  and ledger_entry_group_id is null)
with check (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['expenses'])
  and ledger_entry_group_id is null);
drop policy if exists expenses_delete on public.expenses;
create policy expenses_delete on public.expenses
for delete to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['expenses'])
  and ledger_entry_group_id is null);
revoke insert on table public.expenses from public, anon, authenticated;

drop policy if exists bank_accounts_policy on public.bank_accounts;
drop policy if exists bank_accounts_select on public.bank_accounts;
create policy bank_accounts_select on public.bank_accounts
for select to authenticated using (company_id = public.get_my_company_id());
drop policy if exists bank_accounts_insert on public.bank_accounts;
create policy bank_accounts_insert on public.bank_accounts
for insert to authenticated with check (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['bank_accounts']));
drop policy if exists bank_accounts_update on public.bank_accounts;
create policy bank_accounts_update on public.bank_accounts
for update to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['bank_accounts']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['bank_accounts']));
drop policy if exists bank_accounts_delete on public.bank_accounts;
create policy bank_accounts_delete on public.bank_accounts
for delete to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['bank_accounts']));

-- Bank balances and opening balances are accounting values, not editable metadata.
-- RPCs run as the function owner; authenticated clients may update only descriptive/status fields.
revoke update on table public.bank_accounts from public, anon, authenticated;
grant update (account_name, account_number, account_type_id, is_active, is_deleted)
  on table public.bank_accounts to authenticated;

drop policy if exists bank_account_types_write on public.bank_account_types;
drop policy if exists bank_account_types_write on public.bank_account_types;
create policy bank_account_types_write on public.bank_account_types
for all to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['bank_accounts']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['bank_accounts']));

drop policy if exists uom_write on public.uom;
drop policy if exists uom_write on public.uom;
create policy uom_write on public.uom
for all to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['settings']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['settings']));

drop policy if exists printer_settings_policy on public.printer_settings;
drop policy if exists printer_settings_policy on public.printer_settings;
create policy printer_settings_policy on public.printer_settings
for all to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['settings']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['settings']));

drop policy if exists receipt_settings_policy on public.receipt_settings;
drop policy if exists receipt_settings_policy on public.receipt_settings;
create policy receipt_settings_policy on public.receipt_settings
for all to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['settings']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['settings']));

drop policy if exists profiles_insert on public.profiles;
drop policy if exists profiles_insert on public.profiles;
create policy profiles_insert
on public.profiles
for insert
to authenticated
with check (
  company_id = public.get_my_company_id()
  and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner')
  and (
    lower(btrim(coalesce(public.current_user_role(), ''))) = 'owner'
    or lower(btrim(coalesce(role, ''))) not in ('admin', 'owner')
  )
);

drop policy if exists profiles_update on public.profiles;
drop policy if exists profiles_update on public.profiles;
create policy profiles_update
on public.profiles
for update
to authenticated
using (
  company_id = public.get_my_company_id()
  and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner')
  and (
    lower(btrim(coalesce(public.current_user_role(), ''))) = 'owner'
    or lower(btrim(coalesce(role, ''))) not in ('admin', 'owner')
  )
)
with check (
  company_id = public.get_my_company_id()
  and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner')
  and (
    lower(btrim(coalesce(public.current_user_role(), ''))) = 'owner'
    or lower(btrim(coalesce(role, ''))) not in ('admin', 'owner')
  )
);

drop policy if exists profiles_delete on public.profiles;
drop policy if exists profiles_delete on public.profiles;
create policy profiles_delete
on public.profiles
for delete
to authenticated
using (
  company_id = public.get_my_company_id()
  and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner')
  and (
    lower(btrim(coalesce(public.current_user_role(), ''))) = 'owner'
    or lower(btrim(coalesce(role, ''))) not in ('admin', 'owner')
  )
);

-- Staff profiles begin unlinked; the trusted staff-login route provisions Auth identity on first login.
alter table public.profiles alter column auth_user_id drop not null;

-- PIN hashes are never readable through PostgREST. Only trusted SECURITY DEFINER
-- functions may verify or replace them.
revoke all on table public.profiles from anon, authenticated;
grant select (
  id, auth_user_id, company_id, full_name, role, is_deleted, created_at,
  role_id, is_active, permissions, username
) on public.profiles to authenticated;
grant insert (
  auth_user_id, company_id, full_name, role, role_id, permissions
) on public.profiles to authenticated;
grant update (
  full_name, role, role_id, permissions, is_active, is_deleted, username
) on public.profiles to authenticated;
grant delete on public.profiles to authenticated;

-- Restrict shared catalogs to authenticated users and keep tenant-specific UOM rows isolated.
drop policy if exists bank_account_types_select on public.bank_account_types;
drop policy if exists bank_account_types_select on public.bank_account_types;
create policy bank_account_types_select
on public.bank_account_types
for select
to authenticated
using (company_id is null or company_id = public.get_my_company_id());

drop policy if exists uom_select on public.uom;
drop policy if exists uom_select on public.uom;
create policy uom_select
on public.uom
for select
to authenticated
using (company_id is null or company_id = public.get_my_company_id());

drop policy if exists chart_of_accounts_select on public.chart_of_accounts;
drop policy if exists chart_of_accounts_select on public.chart_of_accounts;
create policy chart_of_accounts_select
on public.chart_of_accounts
for select
to authenticated
using (true);

-- Legacy users table must not expose every user's record to any signed-in account.
-- The remaining users_all policy is owner-row scoped by auth.uid().
drop policy if exists users_select on public.users;

-- Category policies previously queried profiles without checking active/deleted state.
drop policy if exists categories_select on public.categories;
drop policy if exists categories_select on public.categories;
create policy categories_select
on public.categories
for select
to authenticated
using (company_id = public.get_my_company_id());

drop policy if exists categories_insert on public.categories;
drop policy if exists categories_insert on public.categories;
create policy categories_insert
on public.categories
for insert
to authenticated
with check (
  company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['products'])
);

drop policy if exists categories_update on public.categories;
drop policy if exists categories_update on public.categories;
create policy categories_update
on public.categories
for update
to authenticated
using (
  company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['products'])
)
with check (
  company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['products'])
);

drop policy if exists categories_delete on public.categories;
drop policy if exists categories_delete on public.categories;
create policy categories_delete
on public.categories
for delete
to authenticated
using (
  company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['products'])
);

-- Repair incomplete tenant chart-of-accounts mappings before any financial posting.
-- Global defaults are copied to every existing company; existing customized account names are preserved.
insert into public.company_chart_of_accounts(company_id, code, name, account_type)
select c.id, defaults.code, defaults.name, defaults.account_type
from public.companies c
cross join (
  select code, name, account_type from public.chart_of_accounts
  union all
  values
    ('5200'::text, 'Operating Expenses'::text, 'Expense'::text),
    ('6000'::text, 'Operating Expenses'::text, 'Expense'::text)
) as defaults(code, name, account_type)
on conflict (company_id, code) do nothing;

-- Every newly registered tenant receives the same canonical account-code set.
create or replace function public.fn_seed_company_chart_accounts()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
begin
  insert into public.company_chart_of_accounts(company_id, code, name, account_type)
  select new.id, defaults.code, defaults.name, defaults.account_type
  from (
    select code, name, account_type from public.chart_of_accounts
    union all
    values
      ('5200'::text, 'Operating Expenses'::text, 'Expense'::text),
      ('6000'::text, 'Operating Expenses'::text, 'Expense'::text)
  ) as defaults(code, name, account_type)
  on conflict (company_id, code) do nothing;
  return new;
end;
$function$;

revoke all on function public.fn_seed_company_chart_accounts() from public, anon, authenticated, service_role;
drop trigger if exists trg_seed_company_chart_accounts on public.companies;
create trigger trg_seed_company_chart_accounts
after insert on public.companies
for each row execute function public.fn_seed_company_chart_accounts();

-- Accounting and posting tables are writable only through guarded SECURITY DEFINER RPCs.
-- Authenticated users retain tenant-scoped reads, but cannot forge ledger/payment rows directly.
-- Explicit table grants are required in addition to RLS policies. These posting tables
-- are read-only to authenticated clients; all writes must pass through guarded RPCs.
revoke all on table public.transactions, public.transaction_items, public.ledger,
  public.ar_payments, public.ap_payments, public.sales_returns
from public, anon, authenticated;
grant select on table public.transactions, public.transaction_items, public.ledger,
  public.ar_payments, public.ap_payments, public.sales_returns
to authenticated;
drop policy if exists sales_returns_policy on public.sales_returns;
drop policy if exists sales_returns_select on public.sales_returns;
create policy sales_returns_select on public.sales_returns
for select to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['sales_return']));

drop policy if exists ledger_policy on public.ledger;
drop policy if exists ledger_select on public.ledger;
create policy ledger_select on public.ledger
for select to authenticated using (company_id = public.get_my_company_id());

drop policy if exists ar_payments_policy on public.ar_payments;
drop policy if exists ar_payments_select on public.ar_payments;
create policy ar_payments_select on public.ar_payments
for select to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['ar']));

drop policy if exists ap_payments_policy on public.ap_payments;
drop policy if exists ap_payments_select on public.ap_payments;
create policy ap_payments_select on public.ap_payments
for select to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['ap']));

drop policy if exists audit_events_policy on public.audit_events;
drop policy if exists audit_events_select on public.audit_events;
create policy audit_events_select on public.audit_events
for select to authenticated using (company_id = public.get_my_company_id());

drop policy if exists idempotency_keys_policy on public.idempotency_keys;
drop policy if exists sequence_tracker_policy on public.sequence_tracker;
drop policy if exists request_log_policy on public.request_log;
drop policy if exists request_payloads_all on public.request_payloads;

drop policy if exists transactions_policy on public.transactions;
drop policy if exists transactions_select on public.transactions;
create policy transactions_select on public.transactions
for select to authenticated using (company_id = public.get_my_company_id());
-- All transaction posting goes through validated, idempotent SECURITY DEFINER RPCs.

drop policy if exists transaction_items_policy on public.transaction_items;
drop policy if exists transaction_items_select on public.transaction_items;
create policy transaction_items_select on public.transaction_items
for select to authenticated using (exists (
  select 1 from public.transactions t
  where t.id = transaction_items.transaction_id and t.company_id = public.get_my_company_id()
));

-- Company-owned catalog and operational modules.
drop policy if exists product_categories_policy on public.product_categories;
drop policy if exists product_categories_select on public.product_categories;
create policy product_categories_select on public.product_categories
for select to authenticated using (company_id = public.get_my_company_id());
drop policy if exists product_categories_insert on public.product_categories;
create policy product_categories_insert on public.product_categories
for insert to authenticated with check (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['products']));
drop policy if exists product_categories_update on public.product_categories;
create policy product_categories_update on public.product_categories
for update to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['products']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['products']));
drop policy if exists product_categories_delete on public.product_categories;
create policy product_categories_delete on public.product_categories
for delete to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['products']));

drop policy if exists employees_policy on public.employees;
drop policy if exists employees_select on public.employees;
create policy employees_select on public.employees
for select to authenticated using (company_id = public.get_my_company_id());
drop policy if exists employees_insert on public.employees;
create policy employees_insert on public.employees
for insert to authenticated with check (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['employees']));
drop policy if exists employees_update on public.employees;
create policy employees_update on public.employees
for update to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['employees']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['employees']));
drop policy if exists employees_delete on public.employees;
create policy employees_delete on public.employees
for delete to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['employees']));

drop policy if exists shipments_policy on public.shipments;
drop policy if exists shipments_select on public.shipments;
create policy shipments_select on public.shipments
for select to authenticated using (company_id = public.get_my_company_id());
drop policy if exists shipments_insert on public.shipments;
create policy shipments_insert on public.shipments
for insert to authenticated with check (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['shipments']));
drop policy if exists shipments_update on public.shipments;
create policy shipments_update on public.shipments
for update to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['shipments']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['shipments']));
drop policy if exists shipments_delete on public.shipments;
create policy shipments_delete on public.shipments
for delete to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['shipments']));

drop policy if exists damaged_stock_policy on public.damaged_stock;
drop policy if exists damaged_stock_select on public.damaged_stock;
create policy damaged_stock_select on public.damaged_stock
for select to authenticated using (company_id = public.get_my_company_id());
drop policy if exists damaged_stock_insert on public.damaged_stock;
create policy damaged_stock_insert on public.damaged_stock
for insert to authenticated with check (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['damaged_stock']));
drop policy if exists damaged_stock_update on public.damaged_stock;
create policy damaged_stock_update on public.damaged_stock
for update to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['damaged_stock']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['damaged_stock']));
drop policy if exists damaged_stock_delete on public.damaged_stock;
create policy damaged_stock_delete on public.damaged_stock
for delete to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['damaged_stock']));

drop policy if exists damage_inventory_policy on public.damage_inventory;
drop policy if exists damage_inventory_select on public.damage_inventory;
create policy damage_inventory_select on public.damage_inventory
for select to authenticated using (company_id = public.get_my_company_id());
drop policy if exists damage_inventory_insert on public.damage_inventory;
create policy damage_inventory_insert on public.damage_inventory
for insert to authenticated with check (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['damaged_stock']));
drop policy if exists damage_inventory_update on public.damage_inventory;
create policy damage_inventory_update on public.damage_inventory
for update to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['damaged_stock']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['damaged_stock']));
drop policy if exists damage_inventory_delete on public.damage_inventory;
create policy damage_inventory_delete on public.damage_inventory
for delete to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['damaged_stock']));

drop policy if exists transport_services_policy on public.transport_services;
drop policy if exists transport_services_select on public.transport_services;
create policy transport_services_select on public.transport_services
for select to authenticated using (company_id = public.get_my_company_id());
drop policy if exists transport_services_insert on public.transport_services;
create policy transport_services_insert on public.transport_services
for insert to authenticated with check (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['settings']));
drop policy if exists transport_services_update on public.transport_services;
create policy transport_services_update on public.transport_services
for update to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['settings']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['settings']));
drop policy if exists transport_services_delete on public.transport_services;
create policy transport_services_delete on public.transport_services
for delete to authenticated using (company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['settings']));

drop policy if exists company_chart_of_accounts_policy on public.company_chart_of_accounts;
drop policy if exists company_chart_of_accounts_select on public.company_chart_of_accounts;
create policy company_chart_of_accounts_select on public.company_chart_of_accounts
for select to authenticated using (company_id = public.get_my_company_id());
drop policy if exists company_chart_of_accounts_insert on public.company_chart_of_accounts;
create policy company_chart_of_accounts_insert on public.company_chart_of_accounts
for insert to authenticated with check (company_id = public.get_my_company_id()
  and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner'));
drop policy if exists company_chart_of_accounts_update on public.company_chart_of_accounts;
create policy company_chart_of_accounts_update on public.company_chart_of_accounts
for update to authenticated
using (company_id = public.get_my_company_id() and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner'))
with check (company_id = public.get_my_company_id() and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner'));
drop policy if exists company_chart_of_accounts_delete on public.company_chart_of_accounts;
create policy company_chart_of_accounts_delete on public.company_chart_of_accounts
for delete to authenticated using (company_id = public.get_my_company_id()
  and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner'));

-- No anonymous company enumeration or direct anonymous contact creation.
drop policy if exists companies_insert on public.companies;
drop policy if exists companies_select on public.companies;
drop policy if exists companies_select on public.companies;
create policy companies_select
on public.companies
for select
to authenticated
using (id = public.get_my_company_id());

drop policy if exists companies_update on public.companies;
drop policy if exists companies_update on public.companies;
create policy companies_update
on public.companies
for update
to authenticated
using (
  id = public.get_my_company_id()
  and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner')
)
with check (
  id = public.get_my_company_id()
  and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner')
);

drop policy if exists "anon insert contacts" on public.contacts;

-- These helper functions expose only the caller's own identity context.
revoke all on function public.current_company_id() from public, anon;
grant execute on function public.current_company_id() to authenticated, service_role;
revoke all on function public.auth_company_id() from public, anon;
grant execute on function public.auth_company_id() to authenticated, service_role;
revoke all on function public.get_my_company_id() from public, anon;
grant execute on function public.get_my_company_id() to authenticated, service_role;
revoke all on function public.current_user_role() from public, anon;
grant execute on function public.current_user_role() to authenticated, service_role;

-- Legacy profile IDs are text placeholders for newly-created staff. Never cast them
-- to UUID before joining auth.users; compare the canonical Auth UUID as text.
create or replace function public.get_company_by_admin_email(p_email text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_rec record;
  v_matches integer;
begin
  if p_email is null or length(trim(p_email)) = 0 then
    return jsonb_build_object('found', false);
  end if;

  -- Prefer the exact Auth email of an active company Admin/Owner.
  select c.id, c.name, c.logo_url
    into v_rec
  from public.profiles p
  join auth.users u on u.id::text = p.auth_user_id
  join public.companies c on c.id = p.company_id
  where lower(u.email) = lower(trim(p_email))
    and lower(coalesce(p.role, '')) in ('admin', 'owner')
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
    and coalesce(c.is_active, true) = true
  order by p.created_at nulls last, p.id
  limit 1;

  if found then
    return jsonb_build_object(
      'found', true,
      'company_id', v_rec.id,
      'company_name', v_rec.name,
      'logo_url', v_rec.logo_url
    );
  end if;

  -- Legacy companies may not yet have an Auth-linked Admin email. Accept only
  -- an exact company name that resolves to one active tenant.
  select count(distinct c.id)
    into v_matches
  from public.companies c
  join public.profiles p on p.company_id = c.id
  where lower(trim(c.name)) = lower(trim(p_email))
    and lower(coalesce(p.role, '')) in ('admin', 'owner')
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
    and coalesce(c.is_active, true) = true;

  if v_matches <> 1 then
    return jsonb_build_object('found', false);
  end if;

  select c.id, c.name, c.logo_url
    into v_rec
  from public.companies c
  join public.profiles p on p.company_id = c.id
  where lower(trim(c.name)) = lower(trim(p_email))
    and lower(coalesce(p.role, '')) in ('admin', 'owner')
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
    and coalesce(c.is_active, true) = true
  order by p.created_at nulls last, p.id
  limit 1;

  return jsonb_build_object(
    'found', true,
    'company_id', v_rec.id,
    'company_name', v_rec.name,
    'logo_url', v_rec.logo_url
  );
end;
$function$;



create or replace function public.verify_staff_by_company(
  p_admin_email text, p_username text, p_pin text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid;
  v_company_lookup jsonb;
  v_profile record;
  v_permissions text[] := array[]::text[];
  v_identity_rate_key text;
  v_profile_rate_key text;
  v_rate_result jsonb;
begin
  if p_admin_email is null or p_username is null or p_pin is null or p_pin !~ '^[0-9]{4}$' then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;
  v_identity_rate_key := encode(extensions.digest(
    'erp2-direct-staff-login|' || lower(trim(p_admin_email)) || '|' || lower(trim(p_username)), 'sha256'
  ), 'hex');
  v_rate_result := public.rpc_staff_login_rate_limit(array[v_identity_rate_key], 10, 900);
  if coalesce((v_rate_result->>'allowed')::boolean, false) = false then
    return jsonb_build_object('success', false, 'error', 'Too many login attempts',
      'retry_after', coalesce((v_rate_result->>'retry_after')::integer, 900));
  end if;
  v_company_lookup := public.get_company_by_admin_email(p_admin_email);
  if coalesce(v_company_lookup->>'found', 'false') <> 'true' then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;
  v_company_id := nullif(v_company_lookup->>'company_id', '')::uuid;
  if v_company_id is null then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

  select p.id, p.company_id, p.full_name, p.role, p.role_id, p.login_pin,
         p.permissions as profile_permissions, r.permissions as role_permissions
    into v_profile
  from public.profiles p
  left join public.roles r on r.id = p.role_id
    and (r.company_id = p.company_id or r.company_id is null)
  where p.company_id = v_company_id
    and ((p.username is not null and lower(trim(p.username)) = lower(trim(p_username)))
      or lower(trim(p.full_name)) = lower(trim(p_username)))
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
  order by case when p.username is not null and lower(trim(p.username)) = lower(trim(p_username)) then 0 else 1 end,
    p.created_at nulls last, p.id
  limit 1;
  if not found then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

  v_profile_rate_key := encode(extensions.digest(
    'erp2-profile-staff-login|' || v_company_id::text || '|' || v_profile.id::text, 'sha256'
  ), 'hex');
  v_rate_result := public.rpc_staff_login_rate_limit(array[v_profile_rate_key], 10, 900);
  if coalesce((v_rate_result->>'allowed')::boolean, false) = false then
    return jsonb_build_object('success', false, 'error', 'Too many login attempts',
      'retry_after', coalesce((v_rate_result->>'retry_after')::integer, 900));
  end if;

  if v_profile.login_pin is null then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;
  if v_profile.login_pin like '$2%' then
    if extensions.crypt(p_pin, v_profile.login_pin) <> v_profile.login_pin then
      return jsonb_build_object('success', false, 'error', 'Invalid credentials');
    end if;
  elsif v_profile.login_pin <> p_pin then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

  if lower(btrim(coalesce(v_profile.role, ''))) in ('admin', 'owner') then
    v_permissions := array['all'];
  elsif v_profile.profile_permissions is not null then
    v_permissions := v_profile.profile_permissions;
  elsif jsonb_typeof(v_profile.role_permissions) = 'array' then
    select coalesce(array_agg(value), array[]::text[]) into v_permissions
    from jsonb_array_elements_text(v_profile.role_permissions) as x(value);
  else
    v_permissions := array[]::text[];
  end if;
  perform public.rpc_reset_staff_login_rate_limit(array[v_identity_rate_key, v_profile_rate_key]);
  return jsonb_build_object('success', true, 'id', v_profile.id, 'name', v_profile.full_name,
    'role', v_profile.role, 'role_id', v_profile.role_id, 'permissions', v_permissions,
    'company_id', v_company_id);
end;
$function$;

-- Newly-created staff must receive an explicit PIN from an authorized admin.
-- Existing PIN hashes remain unchanged; the current 13 active profiles already have bcrypt hashes.
alter table public.profiles alter column login_pin drop default;
alter table public.profiles alter column login_pin drop not null;

revoke all on function public.get_company_by_admin_email(text) from public, anon, authenticated;
grant execute on function public.get_company_by_admin_email(text) to service_role;
revoke all on function public.verify_staff_by_company(text, text, text) from public, anon, authenticated;
grant execute on function public.verify_staff_by_company(text, text, text) to service_role;

-- Company lookup accepts either a linked admin/owner email, an explicitly
-- configured company email, or an exact unique active company name. This allows
-- legacy companies whose profiles have no Auth user to reach PIN verification.
create or replace function public.get_company_by_admin_email(p_email text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_rec record;
  v_matches integer := 0;
  v_identifier text := lower(trim(coalesce(p_email, '')));
begin
  if v_identifier = '' then
    return jsonb_build_object('found', false);
  end if;

  select count(distinct p.company_id)
    into v_matches
  from public.profiles p
  join auth.users u on u.id::text = p.auth_user_id
  join public.companies c on c.id = p.company_id
  where lower(u.email) = v_identifier
    and lower(coalesce(p.role, '')) in ('admin', 'owner')
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
    and coalesce(c.is_active, true) = true;

  if v_matches = 1 then
    select c.id, c.name, c.logo_url
      into v_rec
    from public.profiles p
    join auth.users u on u.id::text = p.auth_user_id
    join public.companies c on c.id = p.company_id
    where lower(u.email) = v_identifier
      and lower(coalesce(p.role, '')) in ('admin', 'owner')
      and coalesce(p.is_active, true) = true
      and coalesce(p.is_deleted, false) = false
      and coalesce(c.is_active, true) = true
    order by p.created_at nulls last, p.id
    limit 1;
  elsif v_matches > 1 then
    return jsonb_build_object('found', false);
  else
    select count(*)
      into v_matches
    from public.companies c
    where coalesce(c.is_active, true) = true
      and (
        lower(trim(c.name)) = v_identifier
        or (c.email is not null and lower(trim(c.email)) = v_identifier)
      );

    if v_matches <> 1 then
      return jsonb_build_object('found', false);
    end if;

    select c.id, c.name, c.logo_url
      into v_rec
    from public.companies c
    where coalesce(c.is_active, true) = true
      and (
        lower(trim(c.name)) = v_identifier
        or (c.email is not null and lower(trim(c.email)) = v_identifier)
      )
    limit 1;
  end if;

  return jsonb_build_object(
    'found', true,
    'company_id', v_rec.id,
    'company_name', v_rec.name,
    'logo_url', v_rec.logo_url
  );
end;
$function$;

create or replace function public.verify_staff_by_company(
  p_admin_email text, p_username text, p_pin text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid;
  v_company_lookup jsonb;
  v_profile record;
  v_permissions text[] := array[]::text[];
  v_identity_rate_key text;
  v_profile_rate_key text;
  v_rate_result jsonb;
begin
  if p_admin_email is null or p_username is null or p_pin is null or p_pin !~ '^[0-9]{4}$' then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;
  v_identity_rate_key := encode(extensions.digest(
    'erp2-direct-staff-login|' || lower(trim(p_admin_email)) || '|' || lower(trim(p_username)), 'sha256'
  ), 'hex');
  v_rate_result := public.rpc_staff_login_rate_limit(array[v_identity_rate_key], 10, 900);
  if coalesce((v_rate_result->>'allowed')::boolean, false) = false then
    return jsonb_build_object('success', false, 'error', 'Too many login attempts',
      'retry_after', coalesce((v_rate_result->>'retry_after')::integer, 900));
  end if;
  v_company_lookup := public.get_company_by_admin_email(p_admin_email);
  if coalesce(v_company_lookup->>'found', 'false') <> 'true' then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;
  v_company_id := nullif(v_company_lookup->>'company_id', '')::uuid;
  if v_company_id is null then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

  select p.id, p.company_id, p.full_name, p.role, p.role_id, p.login_pin,
         p.permissions as profile_permissions, r.permissions as role_permissions
    into v_profile
  from public.profiles p
  left join public.roles r on r.id = p.role_id
    and (r.company_id = p.company_id or r.company_id is null)
  where p.company_id = v_company_id
    and ((p.username is not null and lower(trim(p.username)) = lower(trim(p_username)))
      or lower(trim(p.full_name)) = lower(trim(p_username)))
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
  order by case when p.username is not null and lower(trim(p.username)) = lower(trim(p_username)) then 0 else 1 end,
    p.created_at nulls last, p.id
  limit 1;
  if not found then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

  v_profile_rate_key := encode(extensions.digest(
    'erp2-profile-staff-login|' || v_company_id::text || '|' || v_profile.id::text, 'sha256'
  ), 'hex');
  v_rate_result := public.rpc_staff_login_rate_limit(array[v_profile_rate_key], 10, 900);
  if coalesce((v_rate_result->>'allowed')::boolean, false) = false then
    return jsonb_build_object('success', false, 'error', 'Too many login attempts',
      'retry_after', coalesce((v_rate_result->>'retry_after')::integer, 900));
  end if;

  if v_profile.login_pin is null then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;
  if v_profile.login_pin like '$2%' then
    if extensions.crypt(p_pin, v_profile.login_pin) <> v_profile.login_pin then
      return jsonb_build_object('success', false, 'error', 'Invalid credentials');
    end if;
  elsif v_profile.login_pin <> p_pin then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

  if lower(btrim(coalesce(v_profile.role, ''))) in ('admin', 'owner') then
    v_permissions := array['all'];
  elsif v_profile.profile_permissions is not null then
    v_permissions := v_profile.profile_permissions;
  elsif jsonb_typeof(v_profile.role_permissions) = 'array' then
    select coalesce(array_agg(value), array[]::text[]) into v_permissions
    from jsonb_array_elements_text(v_profile.role_permissions) as x(value);
  else
    v_permissions := array[]::text[];
  end if;
  perform public.rpc_reset_staff_login_rate_limit(array[v_identity_rate_key, v_profile_rate_key]);
  return jsonb_build_object('success', true, 'id', v_profile.id, 'name', v_profile.full_name,
    'role', v_profile.role, 'role_id', v_profile.role_id, 'permissions', v_permissions,
    'company_id', v_company_id);
end;
$function$;

revoke all on function public.get_company_by_admin_email(text) from public, anon, authenticated;
grant execute on function public.get_company_by_admin_email(text) to service_role;
revoke all on function public.verify_staff_by_company(text, text, text) from public, anon, authenticated;
grant execute on function public.verify_staff_by_company(text, text, text) to service_role;

CREATE OR REPLACE FUNCTION public.fn_delete_own_account()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path = pg_catalog, public, pg_temp
AS $function$
DECLARE
  v_user_id text;
  v_company_id uuid;
  v_auth_uid uuid;
BEGIN
  v_auth_uid := auth.uid();
  IF v_auth_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  IF lower(coalesce(public.current_user_role(), '')) NOT IN ('admin', 'owner') THEN
    RAISE EXCEPTION 'Only a company admin can delete the company account' USING ERRCODE = '42501';
  END IF;
  v_user_id := v_auth_uid::text;
  
  -- Get company_id
  SELECT company_id INTO v_company_id
  FROM profiles WHERE auth_user_id = v_user_id AND coalesce(is_active, true) = true AND coalesce(is_deleted, false) = false LIMIT 1;
  
  IF v_company_id IS NULL THEN
    RAISE EXCEPTION 'Company not found for this account';
  END IF;

  -- 1. transaction_items
  DELETE FROM transaction_items 
  WHERE transaction_id IN (SELECT id FROM transactions WHERE company_id = v_company_id);

  -- 2. transactions
  DELETE FROM transactions WHERE company_id = v_company_id;

  -- 3. sales_returns
  DELETE FROM sales_returns WHERE company_id = v_company_id;

  -- 4. ar_payments
  DELETE FROM ar_payments 
  WHERE contact_id IN (SELECT id FROM contacts WHERE company_id = v_company_id);

  -- 5. ap_payments
  DELETE FROM ap_payments 
  WHERE contact_id IN (SELECT id FROM contacts WHERE company_id = v_company_id);

  -- 6. contacts
  DELETE FROM contacts WHERE company_id = v_company_id;

  -- 7. grn_items
  DELETE FROM grn_items 
  WHERE grn_id IN (SELECT id FROM grn WHERE company_id = v_company_id);

  -- 8. grn
  DELETE FROM grn WHERE company_id = v_company_id;

  -- 9. purchase_items
  DELETE FROM purchase_items 
  WHERE purchase_id IN (SELECT id FROM purchases WHERE company_id = v_company_id);

  -- 10. purchases
  DELETE FROM purchases WHERE company_id = v_company_id;

  -- 11. shipments
  DELETE FROM shipments WHERE company_id = v_company_id;

  -- 12. damaged_stock + damage_inventory
  DELETE FROM damage_inventory WHERE company_id = v_company_id;
  DELETE FROM damaged_stock WHERE company_id = v_company_id;

  -- 13. expenses
  DELETE FROM expenses WHERE company_id = v_company_id;

  -- 14. employees
  DELETE FROM employees WHERE company_id = v_company_id;

  -- 15. ledger
  DELETE FROM ledger WHERE company_id = v_company_id;

  -- 16. audit_events
  DELETE FROM audit_events WHERE company_id = v_company_id;

  -- 17. n8n_chat_histories (session based)
  DELETE FROM n8n_chat_histories 
  WHERE session_id LIKE 'erp-%' AND metadata::text LIKE '%' || v_company_id::text || '%';

  -- 18. product_categories
  DELETE FROM product_categories 
  WHERE product_id IN (SELECT id FROM products WHERE company_id = v_company_id);

  -- 19. products
  DELETE FROM products WHERE company_id = v_company_id;

  -- 20. categories
  DELETE FROM categories WHERE company_id = v_company_id;

  -- 21. bank_accounts
  DELETE FROM bank_accounts WHERE company_id = v_company_id;

  -- 22. bank_account_types
  DELETE FROM bank_account_types WHERE company_id = v_company_id;

  -- 23. receipt_settings
  DELETE FROM receipt_settings WHERE company_id = v_company_id;

  -- 24. printer_settings
  DELETE FROM printer_settings WHERE company_id = v_company_id;

  -- 25. roles
  DELETE FROM roles WHERE company_id = v_company_id;

  -- 26. uom
  DELETE FROM uom WHERE company_id = v_company_id;

  -- 27. company_chart_of_accounts
  DELETE FROM company_chart_of_accounts WHERE company_id = v_company_id;

  -- 28. sequence_tracker
  DELETE FROM sequence_tracker WHERE company_id = v_company_id;

  -- 29. idempotency_keys
  DELETE FROM idempotency_keys WHERE company_id = v_company_id;

  -- 30. profile_telegram_map
  DELETE FROM profile_telegram_map 
  WHERE profile_id IN (SELECT id FROM profiles WHERE company_id = v_company_id);

  -- 31. request_log / request_payloads
  DELETE FROM request_log WHERE company_id = v_company_id;
  DELETE FROM request_payloads WHERE company_id = v_company_id;

  -- 32. transport_services
  DELETE FROM transport_services WHERE company_id = v_company_id;

  -- Delete every Auth identity linked to this tenant before removing profile mappings.
  DELETE FROM auth.users u
  USING profiles p
  WHERE p.company_id = v_company_id
    AND u.id::text = p.auth_user_id;

  -- 33. profiles (all staff + admin)
  DELETE FROM profiles WHERE company_id = v_company_id;

  -- 34. companies
  DELETE FROM companies WHERE id = v_company_id;

  -- 35. auth.users - permanently delete
  DELETE FROM auth.users WHERE id = v_auth_uid;

END;
$function$;


revoke all on function public.fn_delete_own_account() from public, anon, service_role;
grant execute on function public.fn_delete_own_account() to authenticated;

-- Legacy privileged RPCs are server APIs, not PostgREST browser APIs.
revoke all on function public.fn_signup_create_company(text, text, text) from public, anon, authenticated;
grant execute on function public.fn_signup_create_company(text, text, text) to service_role;
revoke all on function public.handle_new_user() from public, anon, authenticated, service_role;

-- Telegram profile linking is redefined below and remains disabled pending ownership verification.

-- The v2 manual POS entrypoint is the only browser-callable draft-posting function.
revoke all on function public.rpc_post_pos_sale_from_draft(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function public.rpc_post_pos_sale_from_draft(uuid, text, jsonb) to service_role;
-- Browser callers use the authenticated v2 wrapper; trusted server-side AI routes retain service_role access.

-- Legacy RPCs are only callable by trusted server-side service-role routes.
revoke all on function public.rpc_create_contact(uuid, text, text, text, text, numeric, integer) from public, anon, authenticated;
grant execute on function public.rpc_create_contact(uuid, text, text, text, text, numeric, integer) to service_role;
revoke all on function public.rpc_create_product(uuid, text, text, text, numeric, numeric, numeric, numeric) from public, anon, authenticated;
grant execute on function public.rpc_create_product(uuid, text, text, text, numeric, numeric, numeric, numeric) to service_role;
revoke all on function public.rpc_deactivate_contact(uuid, uuid) from public, anon, authenticated;
grant execute on function public.rpc_deactivate_contact(uuid, uuid) to service_role;
revoke all on function public.rpc_record_ap_payment(uuid, uuid, numeric, text, uuid, date, text) from public, anon, authenticated;
grant execute on function public.rpc_record_ap_payment(uuid, uuid, numeric, text, uuid, date, text) to service_role;
revoke all on function public.rpc_record_ar_payment(uuid, uuid, numeric, text, uuid, date, text) from public, anon, authenticated;
grant execute on function public.rpc_record_ar_payment(uuid, uuid, numeric, text, uuid, date, text) to service_role;
revoke all on function public.rpc_record_expense(uuid, text, numeric, text, date, text) from public, anon, authenticated;
grant execute on function public.rpc_record_expense(uuid, text, numeric, text, date, text) to service_role;
revoke all on function public.rpc_record_purchase(uuid, uuid, jsonb, text, numeric, numeric, boolean, text) from public, anon, authenticated;
grant execute on function public.rpc_record_purchase(uuid, uuid, jsonb, text, numeric, numeric, boolean, text) to service_role;
revoke all on function public.rpc_update_contact(uuid, uuid, text, text, text, numeric, integer) from public, anon, authenticated;
grant execute on function public.rpc_update_contact(uuid, uuid, text, text, text, numeric, integer) to service_role;

-- Eliminate the legacy session-GUC tenant resolver used by reporting views.
create or replace function public.get_staff_company()
returns uuid
language sql
stable
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
  select public.current_company_id();
$function$;

revoke all on function public.get_staff_company() from public, anon;
grant execute on function public.get_staff_company() to authenticated, service_role;

-- Views must execute with the querying role's privileges and underlying-table RLS.
alter view public.view_account_balances set (security_invoker = true);
alter view public.v_best_sellers set (security_invoker = true);
alter view public.v_ap_outstanding set (security_invoker = true);
alter view public.v_monthly_revenue set (security_invoker = true);
alter view public.v_ar_outstanding set (security_invoker = true);
alter view public.view_ar_aging set (security_invoker = true);
alter view public.view_export_sales_detailed set (security_invoker = true);
alter view public.view_inventory_status set (security_invoker = true);
alter view public.view_inventory_velocity set (security_invoker = true);
alter view public.view_low_stock_alerts set (security_invoker = true);
alter view public.view_monthly_pnl set (security_invoker = true);
alter view public.view_profit_by_product set (security_invoker = true);

revoke all on public.view_account_balances, public.v_best_sellers, public.v_ap_outstanding,
  public.v_monthly_revenue, public.v_ar_outstanding
from anon, authenticated, service_role;
grant select on public.view_account_balances, public.v_best_sellers, public.v_ap_outstanding,
  public.v_monthly_revenue, public.v_ar_outstanding
to authenticated, service_role;

-- Pin every public function to a trusted, deterministic search path. This also
-- prevents temporary-schema objects from shadowing objects used by SECURITY DEFINER code.
do $block$
declare
  v_function regprocedure;
begin
  for v_function in
    select p.oid::regprocedure
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.prokind = 'f'
  loop
    execute format(
      'alter function %s set search_path = pg_catalog, extensions, public, pg_temp',
      v_function
    );
  end loop;
end;
$block$;

CREATE OR REPLACE FUNCTION public.rpc_reconcile_company_money_flow()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
declare v_company uuid:=public.current_company_id(); r jsonb;
begin
 if lower(coalesce(public.current_user_role(), '')) not in ('admin', 'owner') then raise exception 'Only a company admin can reconcile financial data' using errcode = '42501'; end if;
 if v_company is null then raise exception 'No company context'; end if;
 select jsonb_build_object(
  'posted_sales_without_ledger',coalesce((select count(*) from transactions t where t.company_id=v_company and t.is_posted and t.ledger_entry_group_id is null),0),
  'sales_without_items',coalesce((select count(*) from transactions t where t.company_id=v_company and t.is_posted and not exists(select 1 from transaction_items ti where ti.transaction_id=t.id)),0),
  'sales_total_mismatch',coalesce((select count(*) from transactions t where t.company_id=v_company and t.is_posted and abs(t.total_amount-coalesce((select sum(ti.quantity*ti.unit_price) from transaction_items ti where ti.transaction_id=t.id),0))>.05),0),
  'sales_bank_payment_without_mapping',coalesce((select count(*) from transactions t where t.company_id=v_company and t.is_posted and lower(coalesce(t.payment_type,''))='bank' and t.bank_account_id is null),0),
  'transactions_ledger_link_missing_but_source_ledger_exists',coalesce((select count(*) from transactions t where t.company_id=v_company and t.is_posted and t.ledger_entry_group_id is null and exists(select 1 from ledger l where l.company_id=v_company and l.ref_id=t.id)),0),
  'purchases_received_without_ledger',coalesce((select count(*) from purchases p where p.company_id=v_company and p.is_received and p.ledger_entry_group_id is null),0),
  'purchases_total_mismatch',coalesce((select count(*) from purchases p where p.company_id=v_company and p.is_received and abs(p.grand_total-coalesce((select sum(pi.qty*pi.unit_price) from purchase_items pi where pi.purchase_id=p.id),0))>.05),0),
  'purchases_paid_over_total',coalesce((select count(*) from purchases p where p.company_id=v_company and coalesce(p.amount_paid,0)>coalesce(p.grand_total,0)),0),
  'purchases_ledger_link_missing_but_exact_single_group',coalesce((select count(*) from purchases p where p.company_id=v_company and p.is_received and p.ledger_entry_group_id is null and (select count(distinct l.entry_group_id) from ledger l where l.company_id=v_company and l.ref_id=p.id)=1 and exists(select 1 from ledger l where l.company_id=v_company and l.ref_id=p.id and l.account_code='1200' and abs(l.debit-p.grand_total)<=.01) and exists(select 1 from ledger l where l.company_id=v_company and l.ref_id=p.id and l.account_code='2100' and abs(l.credit-(p.grand_total-coalesce(p.amount_paid,0)))<=.01) and exists(select 1 from ledger l where l.company_id=v_company and l.ref_id=p.id and l.account_code='1001' and abs(l.credit-coalesce(p.amount_paid,0))<=.01)),0),
  'purchases_ledger_link_missing_but_source_ledger_exists',coalesce((select count(*) from purchases p where p.company_id=v_company and p.is_received and p.ledger_entry_group_id is null and exists(select 1 from ledger l where l.company_id=v_company and l.ref_id=p.id)),0),
  'ar_payment_without_bank_mapping',coalesce((select count(*) from ar_payments a where a.company_id=v_company and lower(a.payment_method)='bank' and a.bank_account_id is null),0),
  'ap_payment_without_bank_mapping',coalesce((select count(*) from ap_payments a where a.company_id=v_company and lower(a.payment_method)='bank' and a.bank_account_id is null),0),
  'bank_expense_without_mapping',coalesce((select count(*) from expenses e where e.company_id=v_company and lower(e.paid_by)='bank' and e.bank_account_id is null and not e.is_voided),0),
  'sales_return_without_ledger',coalesce((select count(*) from sales_returns s where s.company_id=v_company and not s.is_voided and s.ledger_entry_group_id is null),0),
  'bank_balance_mismatch',coalesce((select count(*) from bank_accounts b where b.company_id=v_company and not b.is_deleted and abs(coalesce(b.current_balance,0)-(coalesce(b.opening_balance,0)+coalesce((select sum(l.debit-l.credit) from ledger l where l.company_id=v_company and l.bank_account_id=b.id),0)))>.01),0),
  'unbalanced_ledger_groups',coalesce((select count(*) from (select entry_group_id from ledger where company_id=v_company and coalesce(description,'') not like 'REVERSAL:%' group by entry_group_id having abs(sum(debit)-sum(credit))>.01)x),0)
 ) into r;
 return r;
end;
$function$;



revoke all on function public.rpc_reconcile_company_money_flow() from public, anon;
grant execute on function public.rpc_reconcile_company_money_flow() to authenticated, service_role;

-- Database-enforced module permissions for SECURITY DEFINER manual write RPCs.
create or replace function public.fn_assert_manual_permission(p_required_permissions text[])
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  if p_required_permissions is null or cardinality(p_required_permissions) = 0 then
    raise exception 'Required permission list is empty' using errcode = '22023';
  end if;
  if not public.fn_has_manual_permission(p_required_permissions) then
    raise exception 'Permission denied: required module permission missing' using errcode = '42501';
  end if;
end;
$function$;

revoke all on function public.fn_assert_manual_permission(text[]) from public, anon;
grant execute on function public.fn_assert_manual_permission(text[]) to authenticated, service_role;

create or replace function public.rpc_post_pos_sale_from_draft_v2(
  p_request_id uuid,
  p_idempotency_key text,
  p_draft jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company uuid := public.current_company_id();
  v_profile_id uuid;
  v_draft jsonb := p_draft;
  v_allow_price_edit boolean := false;
  v_line jsonb;
  v_line_product uuid;
  v_line_qty numeric(18,2);
  v_line_price numeric(18,2);
  v_product_price numeric(18,2);
  v_line_total numeric(18,2) := 0;
  v_result jsonb;
  v_tx uuid;
  v_bank uuid;
  v_type text := lower(coalesce(p_draft #>> '{payment,payment_type}', 'cash'));
  v_paid numeric := coalesce(nullif(p_draft #>> '{totals,amount_paid}', '')::numeric, 0);
  v_total numeric := coalesce(nullif(p_draft #>> '{totals,grand_total}', '')::numeric, 0);
  v_customer uuid := nullif(p_draft #>> '{parties,customer_id}', '')::uuid;
  v_existing_type text;
  v_existing_bank uuid;
begin
  perform public.fn_assert_manual_permission(array['pos']);
  if v_company is null then raise exception 'No company context'; end if;

  select p.id into v_profile_id
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and p.company_id = v_company
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
  order by p.created_at nulls last, p.id
  limit 1;
  if v_profile_id is null then
    raise exception 'Active staff profile not found' using errcode = '42501';
  end if;

  v_draft := jsonb_set(
    jsonb_set(coalesce(v_draft, '{}'::jsonb), '{parties}', coalesce(v_draft->'parties', '{}'::jsonb), true),
    '{parties,staff_profile_id}',
    to_jsonb(v_profile_id::text),
    true
  );

  select coalesce(c.allow_price_edit, false) into v_allow_price_edit
  from public.companies c where c.id = v_company;
  if jsonb_typeof(v_draft->'lines') is distinct from 'array'
     or jsonb_array_length(v_draft->'lines') = 0 then
    raise exception 'Draft must contain at least one sale line';
  end if;

  for v_line in select * from jsonb_array_elements(v_draft->'lines')
  loop
    v_line_product := nullif(v_line->>'product_id', '')::uuid;
    v_line_qty := coalesce(nullif(v_line->>'qty', '')::numeric(18,2), 0);
    v_line_price := coalesce(nullif(v_line->>'unit_price', '')::numeric(18,2), 0);
    if v_line_product is null or v_line_qty <= 0 or v_line_price < 0 then
      raise exception 'Invalid sale line';
    end if;

    select p.selling_price into v_product_price
    from public.products p
    where p.id = v_line_product
      and p.company_id = v_company
      and coalesce(p.is_deleted, false) = false;
    if not found then
      raise exception 'Product not found in current company';
    end if;
    if not v_allow_price_edit and abs(v_line_price - v_product_price) > 0.01 then
      raise exception 'Price override is not allowed for this company';
    end if;

    v_line_total := v_line_total + (v_line_qty * v_line_price);
  end loop;

  if abs(v_line_total - v_total) > 0.05 then
    raise exception 'Draft line total does not match grand_total';
  end if;

  if v_customer is not null then
    perform 1
    from public.contacts c
    where c.id = v_customer
      and c.company_id = v_company
      and lower(coalesce(c.contact_type, '')) in ('customer', 'both')
      and coalesce(c.is_deleted, false) = false
    for update;
    if not found then
      raise exception 'Customer not found in current company';
    end if;
  end if;
  if v_type not in ('cash', 'bank', 'credit', 'split') then
    raise exception 'payment_type must be cash, bank, credit or split';
  end if;
  if v_total <= 0 or v_paid < 0 or v_paid > v_total then
    raise exception 'Invalid payment amount';
  end if;
  if v_type in ('cash', 'bank') and v_paid <> v_total then
    raise exception 'Cash and bank sales must be paid in full; use split or credit for outstanding balances';
  end if;

  if v_type in ('credit', 'split') and v_customer is null then
    raise exception 'Customer is required for credit or split sale';
  end if;
  if v_type = 'credit' and v_paid <> 0 then
    raise exception 'Credit sale must have amount_paid = 0';
  end if;
  if v_type = 'split' and (v_paid <= 0 or v_paid >= v_total) then
    raise exception 'Split sale requires partial payment between zero and grand_total';
  end if;

  -- A bank account is required for full bank sales. For split sales it is optional:
  -- when supplied, the paid portion is posted to that bank account; otherwise it is cash.
  if v_type = 'bank' or (v_type = 'split' and nullif(p_draft #>> '{payment,bank_account_id}', '') is not null) then
    v_bank := nullif(p_draft #>> '{payment,bank_account_id}', '')::uuid;
    if v_bank is null then raise exception 'Bank account is required'; end if;
    perform 1 from public.bank_accounts
      where id = v_bank and company_id = v_company and is_active = true and is_deleted = false
      for update;
    if not found then raise exception 'Bank account not found or inactive'; end if;
  end if;

  v_result := public.rpc_post_pos_sale_from_draft(p_request_id, p_idempotency_key, v_draft);
  if coalesce(v_result->>'status', '') <> 'POSTED' then return v_result; end if;
  v_tx := (v_result->>'transaction_id')::uuid;

  -- Lock the posted transaction and only adjust bank balance on the first transition.
  -- The canonical RPC may return the same POSTED transaction for an idempotent retry.
  select payment_type, bank_account_id into v_existing_type, v_existing_bank
    from public.transactions where id = v_tx and company_id = v_company for update;
  if not found then raise exception 'Posted transaction not found in current company'; end if;

  if v_type = 'bank' then
    update public.transactions set bank_account_id = v_bank, payment_type = 'bank'
      where id = v_tx and company_id = v_company;
    if v_existing_type is distinct from 'bank' or v_existing_bank is distinct from v_bank then
      -- Ledger is append-only. Reclassify the cash debit using a balanced
      -- credit/debit pair rather than mutating the posted ledger row.
      insert into public.ledger(
        company_id, account_code, debit, credit, entry_group_id, ref_id, bank_account_id, description
      ) values
        (v_company, '1001', 0, v_paid, (v_result->>'entry_group_id')::uuid, v_tx, null,
          'POS Bank Reclassification - reverse cash'),
        (v_company, '1001', v_paid, 0, (v_result->>'entry_group_id')::uuid, v_tx, v_bank,
          'POS Bank Reclassification - bank receipt');
      update public.bank_accounts set current_balance = coalesce(current_balance, 0) + v_paid
        where id = v_bank and company_id = v_company;
    end if;
  elsif v_type = 'split' then
    update public.transactions set bank_account_id = v_bank, payment_type = 'split'
      where id = v_tx and company_id = v_company;
    if v_bank is not null and (v_existing_type is distinct from 'split' or v_existing_bank is distinct from v_bank) then
      -- Keep the ledger append-only while attributing the paid portion to a bank account.
      insert into public.ledger(
        company_id, account_code, debit, credit, entry_group_id, ref_id, bank_account_id, description
      ) values
        (v_company, '1001', 0, v_paid, (v_result->>'entry_group_id')::uuid, v_tx, null,
          'POS Split Reclassification - reverse cash'),
        (v_company, '1001', v_paid, 0, (v_result->>'entry_group_id')::uuid, v_tx, v_bank,
          'POS Split Reclassification - bank receipt');
      update public.bank_accounts set current_balance = coalesce(current_balance, 0) + v_paid
        where id = v_bank and company_id = v_company;
    end if;
  elsif v_type = 'credit' then
    update public.transactions set payment_type = 'credit', bank_account_id = null
      where id = v_tx and company_id = v_company;
  else
    update public.transactions set payment_type = 'cash', bank_account_id = null
      where id = v_tx and company_id = v_company;
  end if;

  return v_result;
end
$function$;;;

-- The authenticated browser is the only public-facing caller of the manual POS v2 RPC.
-- Do not rely on inherited/default function EXECUTE privileges.
revoke all on function public.rpc_post_pos_sale_from_draft_v2(uuid, text, jsonb) from public, anon, service_role;
grant execute on function public.rpc_post_pos_sale_from_draft_v2(uuid, text, jsonb) to authenticated;

-- Purchase receiving is a tenant-scoped manual operation. Keep it off anon and
-- service_role so only an authenticated staff identity with the module permission
-- can invoke the SECURITY DEFINER trigger path.
revoke all on function public.rpc_receive_purchase(uuid, uuid, text) from public, anon, service_role;
grant execute on function public.rpc_receive_purchase(uuid, uuid, text) to authenticated;

-- Atomic draft purchase save: the header and all item rows commit or roll back
-- together. The caller's tenant and module permissions are derived in PostgreSQL.
create or replace function public.rpc_save_purchase_draft_v2(
  p_purchase_id uuid,
  p_supplier_id uuid,
  p_items jsonb,
  p_amount_paid numeric default 0
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid;
  v_purchase public.purchases%rowtype;
  v_item jsonb;
  v_product_id uuid;
  v_qty numeric;
  v_unit_price numeric;
  v_product_name text;
  v_unit text;
  v_items_total numeric := 0;
  v_resolved_items jsonb := '[]'::jsonb;
  v_new_products boolean := false;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;

  v_company_id := public.current_company_id();
  if v_company_id is null then
    raise exception 'Active company context required' using errcode = '42501';
  end if;
  perform public.fn_assert_manual_permission(array['purchases']);

  if p_items is null or jsonb_typeof(p_items) <> 'array'
     or jsonb_array_length(p_items) < 1 or jsonb_array_length(p_items) > 500 then
    raise exception 'Purchase must contain between 1 and 500 items';
  end if;
  if p_amount_paid is null or p_amount_paid < 0
     or p_amount_paid::text in ('NaN', 'Infinity', '-Infinity') then
    raise exception 'Purchase amount_paid is invalid';
  end if;

  if p_supplier_id is not null and not exists (
    select 1 from public.contacts c
    where c.id = p_supplier_id
      and c.company_id = v_company_id
      and lower(coalesce(c.contact_type, '')) = 'supplier'
      and coalesce(c.is_deleted, false) = false
  ) then
    raise exception 'Supplier does not belong to the active company';
  end if;

  select exists (
    select 1
    from jsonb_array_elements(p_items) item
    where nullif(trim(coalesce(item->>'product_id', '')), '') is null
      and nullif(trim(coalesce(item->>'new_name', item->>'newName', '')), '') is not null
  ) into v_new_products;
  if v_new_products then
    perform public.fn_assert_manual_permission(array['products']);
  end if;

  for v_item in select value from jsonb_array_elements(p_items)
  loop
    v_qty := nullif(trim(coalesce(v_item->>'qty', '')), '')::numeric;
    v_unit_price := nullif(trim(coalesce(v_item->>'unit_price', '')), '')::numeric;
    if v_qty is null or v_qty <= 0 or v_qty::text in ('NaN', 'Infinity', '-Infinity') then
      raise exception 'Purchase item quantity must be a positive finite number';
    end if;
    if v_unit_price is null or v_unit_price < 0
       or v_unit_price::text in ('NaN', 'Infinity', '-Infinity') then
      raise exception 'Purchase item unit price must be a non-negative finite number';
    end if;

    if nullif(trim(coalesce(v_item->>'product_id', '')), '') is not null then
      v_product_id := (v_item->>'product_id')::uuid;
    else
      v_product_name := nullif(trim(coalesce(v_item->>'new_name', v_item->>'newName', '')), '');
      if v_product_name is null then
        raise exception 'Each purchase item requires an existing product or a new product name';
      end if;
      v_unit := coalesce(nullif(trim(v_item->>'unit'), ''), 'ခု');
      insert into public.products (
        company_id, name, base_cost, selling_price, stock_qty, reorder_level, unit
      ) values (
        v_company_id, v_product_name, v_unit_price, v_unit_price, 0, 5, v_unit
      ) returning id into v_product_id;
    end if;

    if not exists (
      select 1 from public.products p
      where p.id = v_product_id
        and p.company_id = v_company_id
        and coalesce(p.is_deleted, false) = false
    ) then
      raise exception 'Purchase product does not belong to the active company or is deleted';
    end if;

    v_items_total := v_items_total + (v_qty * v_unit_price);
    v_resolved_items := v_resolved_items || jsonb_build_array(jsonb_build_object(
      'product_id', v_product_id, 'qty', v_qty, 'unit_price', v_unit_price
    ));
  end loop;

  -- Lock product rows in deterministic order before committing the draft.
  perform p.id
  from public.products p
  where p.id in (
    select (item->>'product_id')::uuid
    from jsonb_array_elements(v_resolved_items) item
  )
  order by p.id
  for key share;

  if p_purchase_id is null then
    insert into public.purchases (
      company_id, supplier_id, items_total, amount_paid, is_received
    ) values (
      v_company_id, p_supplier_id, v_items_total, p_amount_paid, false
    ) returning * into v_purchase;
  else
    select * into v_purchase
    from public.purchases p
    where p.id = p_purchase_id and p.company_id = v_company_id
    for update;
    if not found then
      raise exception 'Purchase not found in active company';
    end if;
    if coalesce(v_purchase.is_received, false) then
      raise exception 'Received purchase cannot be modified';
    end if;
    if p_amount_paid > v_items_total + coalesce(v_purchase.transport_fee, 0) then
      raise exception 'Amount paid cannot exceed purchase total';
    end if;
    update public.purchases
    set supplier_id = p_supplier_id,
        items_total = v_items_total,
        amount_paid = p_amount_paid
    where id = p_purchase_id and company_id = v_company_id
    returning * into v_purchase;
    delete from public.purchase_items where purchase_id = p_purchase_id;
  end if;

  if p_amount_paid > coalesce(v_purchase.grand_total, 0) then
    raise exception 'Amount paid cannot exceed purchase total';
  end if;

  insert into public.purchase_items (purchase_id, product_id, qty, unit_price)
  select v_purchase.id, (item->>'product_id')::uuid,
         (item->>'qty')::numeric, (item->>'unit_price')::numeric
  from jsonb_array_elements(v_resolved_items) item;

  return jsonb_build_object(
    'success', true,
    'purchase_id', v_purchase.id,
    'po_no', v_purchase.po_no,
    'items_total', v_items_total,
    'grand_total', v_items_total + coalesce(v_purchase.transport_fee, 0),
    'amount_paid', p_amount_paid,
    'is_received', false
  );
end;
$function$;

revoke all on function public.rpc_save_purchase_draft_v2(uuid, uuid, jsonb, numeric) from public, anon, service_role;
grant execute on function public.rpc_save_purchase_draft_v2(uuid, uuid, jsonb, numeric) to authenticated;

create or replace function public.rpc_delete_purchase_draft_v2(p_purchase_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid;
  v_purchase public.purchases%rowtype;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  v_company_id := public.current_company_id();
  if v_company_id is null then
    raise exception 'Active company context required' using errcode = '42501';
  end if;
  perform public.fn_assert_manual_permission(array['purchases']);

  select * into v_purchase
  from public.purchases p
  where p.id = p_purchase_id and p.company_id = v_company_id
  for update;
  if not found then
    raise exception 'Purchase not found in active company';
  end if;
  if coalesce(v_purchase.is_received, false) then
    raise exception 'Received purchase cannot be deleted';
  end if;

  delete from public.purchase_items where purchase_id = p_purchase_id;
  delete from public.purchases where id = p_purchase_id and company_id = v_company_id;

  return jsonb_build_object('success', true, 'purchase_id', p_purchase_id);
end;
$function$;

revoke all on function public.rpc_delete_purchase_draft_v2(uuid) from public, anon, service_role;
grant execute on function public.rpc_delete_purchase_draft_v2(uuid) to authenticated;




CREATE OR REPLACE FUNCTION public.rpc_receive_purchase(p_company_id uuid, p_purchase_id uuid, p_received_by text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
declare
  v_purchase record;
  v_now timestamptz := now();
  v_my_company_id uuid;
  v_received_by text;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;

  perform public.fn_assert_manual_permission(array['grn', 'purchases']);

  v_my_company_id := public.current_company_id();
  select coalesce(nullif(trim(p.full_name), ''), 'Staff') into v_received_by
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and p.company_id = v_my_company_id
    and p.is_deleted = false
    and coalesce(p.is_active, true) = true
  order by p.created_at nulls last, p.id
  limit 1;

  if v_my_company_id is null or p_company_id is null or v_my_company_id <> p_company_id then
    raise exception 'Forbidden: company context does not match authenticated user' using errcode = '42501';
  end if;

  if p_purchase_id is null then
    raise exception 'purchase_id is required';
  end if;

  select * into v_purchase
  from public.purchases
  where id = p_purchase_id
    and company_id = p_company_id
  for update;

  if not found then
    raise exception 'Purchase not found: id=% company=%', p_purchase_id, p_company_id;
  end if;

  if coalesce(v_purchase.is_received, false) = true then
    raise exception 'Purchase % already received (po_no=%, received_at=%)', p_purchase_id, v_purchase.po_no, v_purchase.received_at;
  end if;

  update public.purchases
     set is_received = true,
         received_at = v_now,
         received_by = v_received_by
   where id = p_purchase_id;

  return jsonb_build_object(
    'success', true,
    'purchase_id', p_purchase_id,
    'po_no', v_purchase.po_no,
    'received_at', v_now,
    'received_by', v_received_by,
    'items_total', v_purchase.items_total,
    'transport_fee', coalesce(v_purchase.transport_fee, 0),
    'grand_total', v_purchase.grand_total,
    'amount_paid', v_purchase.amount_paid,
    'ledger_entry_group_id', (
      select entry_group_id from public.ledger
      where ref_id = p_purchase_id and company_id = p_company_id
      order by created_at desc limit 1
    ),
    'note', 'Stock + ledger + supplier balance က trg_purchase_master trigger က handle'
  );
end;
$function$;



-- Views must execute with the caller's privileges so underlying table RLS remains effective.
alter view public.v_ap_outstanding set (security_invoker = true);
alter view public.v_ar_outstanding set (security_invoker = true);
alter view public.v_best_sellers set (security_invoker = true);
alter view public.v_monthly_revenue set (security_invoker = true);
alter view public.view_account_balances set (security_invoker = true);

-- Financial posting idempotency: retries after timeouts must return the original posting.
alter table public.ap_payments add column if not exists idempotency_key text;
alter table public.ap_payments add column if not exists request_hash text;
alter table public.ar_payments add column if not exists idempotency_key text;
alter table public.ar_payments add column if not exists request_hash text;
alter table public.expenses add column if not exists idempotency_key text;
alter table public.expenses add column if not exists request_hash text;
alter table public.transactions add column if not exists idempotency_key text;
alter table public.transactions add column if not exists request_hash text;
alter table public.sales_returns add column if not exists idempotency_key text;
alter table public.sales_returns add column if not exists request_hash text;
alter table public.grn add column if not exists request_hash text;
create unique index if not exists grn_company_grn_no_uidx on public.grn(company_id, grn_no);
create unique index if not exists sales_returns_company_idempotency_uidx
  on public.sales_returns(company_id, idempotency_key) where idempotency_key is not null;
create unique index if not exists transactions_company_idempotency_uidx
  on public.transactions(company_id, idempotency_key) where idempotency_key is not null;
create unique index if not exists ap_payments_company_idempotency_uidx
  on public.ap_payments(company_id, idempotency_key) where idempotency_key is not null;
create unique index if not exists ar_payments_company_idempotency_uidx
  on public.ar_payments(company_id, idempotency_key) where idempotency_key is not null;
create unique index if not exists expenses_company_idempotency_uidx
  on public.expenses(company_id, idempotency_key) where idempotency_key is not null;

DROP FUNCTION IF EXISTS public.rpc_record_ap_payment_v2(uuid, numeric, text, uuid, uuid, date, text);
CREATE OR REPLACE FUNCTION public.rpc_record_ap_payment_v2(p_idempotency_key text, p_contact_id uuid, p_amount numeric, p_payment_method text DEFAULT 'cash'::text, p_purchase_id uuid DEFAULT NULL::uuid, p_bank_account_id uuid DEFAULT NULL::uuid, p_payment_date date DEFAULT NULL::date, p_notes text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
declare
  v_company_id uuid := public.current_company_id();
  v_payment_id uuid := uuid_generate_v4();
  v_entry_group uuid := uuid_generate_v4();
  v_date date := coalesce(p_payment_date,current_date);
  v_balance numeric;
  v_name text;
  v_total numeric;
  v_paid numeric;
  v_request_hash text;
  v_existing_id uuid;
  v_existing_hash text;
  v_existing_group uuid;
begin
 perform public.fn_assert_manual_permission(array['ap']);
  if v_company_id is null then raise exception 'No company context'; end if;
  if p_idempotency_key is null or length(trim(p_idempotency_key)) < 8 or length(p_idempotency_key) > 128 then
    raise exception 'A valid idempotency key is required' using errcode = '22023';
  end if;
  v_request_hash := encode(digest(jsonb_build_object(
    'contact_id', p_contact_id, 'amount', p_amount,
    'payment_method', lower(coalesce(p_payment_method,'cash')),
    'purchase_id', p_purchase_id, 'bank_account_id', p_bank_account_id,
    'payment_date', coalesce(p_payment_date,current_date), 'notes', p_notes
  )::text, 'sha256'), 'hex');
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text || ':ap:' || p_idempotency_key, 0));
  select p.id, p.request_hash,
    (select l.entry_group_id from public.ledger l where l.company_id=v_company_id and l.ref_id=p.id order by l.created_at desc limit 1)
  into v_existing_id, v_existing_hash, v_existing_group
  from public.ap_payments p where p.company_id=v_company_id and p.idempotency_key=p_idempotency_key;
  if found then
    if v_existing_hash is distinct from v_request_hash then
      raise exception 'Idempotency key was already used for a different AP payment' using errcode = '22023';
    end if;
    return jsonb_build_object('success',true,'payment_id',v_existing_id,'ledger_entry_group_id',v_existing_group,'idempotent_replay',true);
  end if;
  if p_amount is null or p_amount <= 0 then raise exception 'amount must be positive'; end if;
  if lower(coalesce(p_payment_method,'cash')) not in ('cash','bank') then raise exception 'payment_method must be cash or bank'; end if;

  select current_balance,contact_name into v_balance,v_name
  from contacts
  where id=p_contact_id and company_id=v_company_id and lower(contact_type) in ('supplier','both') and is_deleted=false
  for update;
  if not found then raise exception 'Supplier not found'; end if;
  if coalesce(v_balance,0) <= 0 then raise exception 'Supplier has no outstanding balance'; end if;
  if p_amount > v_balance then raise exception 'Payment exceeds supplier balance'; end if;

  if p_purchase_id is not null then
    select coalesce(grand_total,items_total,0),coalesce(amount_paid,0) into v_total,v_paid
    from purchases where id=p_purchase_id and company_id=v_company_id and supplier_id=p_contact_id
    for update;
    if not found then raise exception 'Purchase not found for supplier'; end if;
    if p_amount > greatest(0,v_total-v_paid) then raise exception 'Payment exceeds purchase outstanding balance'; end if;
  end if;

  if lower(coalesce(p_payment_method,'cash'))='bank' then
    if p_bank_account_id is null then raise exception 'Bank account is required'; end if;
    perform 1 from bank_accounts where id=p_bank_account_id and company_id=v_company_id and is_active=true and is_deleted=false for update;
    if not found then raise exception 'Bank account not found or inactive'; end if;
  elsif p_bank_account_id is not null then
    raise exception 'Cash payment cannot include bank account';
  end if;

  insert into ap_payments(id,company_id,contact_id,purchase_id,payment_date,amount,bank_account_id,payment_method,notes,created_at,idempotency_key,request_hash)
  values(v_payment_id,v_company_id,p_contact_id,p_purchase_id,v_date,p_amount,p_bank_account_id,lower(coalesce(p_payment_method,'cash')),p_notes,now(),p_idempotency_key,v_request_hash);

  if p_purchase_id is not null then
    update purchases set amount_paid=coalesce(amount_paid,0)+p_amount where id=p_purchase_id and company_id=v_company_id;
  end if;

  update contacts set current_balance=coalesce(current_balance,0)-p_amount
  where id=p_contact_id and company_id=v_company_id;

  if p_bank_account_id is not null then
    update bank_accounts set current_balance=coalesce(current_balance,0)-p_amount
    where id=p_bank_account_id and company_id=v_company_id;
  end if;

  insert into ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at,bank_account_id)
  values
    (v_company_id,'2100',p_amount,0,v_entry_group,v_payment_id,'AP Payment - '||v_name,now(),null),
    (v_company_id,'1001',0,p_amount,v_entry_group,v_payment_id,'AP Payment - '||v_name,now(),p_bank_account_id);

  return jsonb_build_object('success',true,'payment_id',v_payment_id,'ledger_entry_group_id',v_entry_group);
end;
$function$;


CREATE OR REPLACE FUNCTION public.rpc_record_ar_payment_v2(p_idempotency_key text, p_contact_id uuid, p_amount numeric, p_payment_method text DEFAULT 'cash'::text, p_transaction_id uuid DEFAULT NULL::uuid, p_bank_account_id uuid DEFAULT NULL::uuid, p_payment_date date DEFAULT NULL::date, p_notes text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
declare
  v_company_id uuid := public.current_company_id();
  v_payment_id uuid := uuid_generate_v4();
  v_entry_group uuid := uuid_generate_v4();
  v_date date := coalesce(p_payment_date,current_date);
  v_balance numeric;
  v_name text;
  v_tx_total numeric;
  v_tx_received numeric;
  v_request_hash text;
  v_existing_id uuid;
  v_existing_hash text;
  v_existing_group uuid;
begin
 perform public.fn_assert_manual_permission(array['ar']);
  if v_company_id is null then raise exception 'No company context'; end if;
  if p_idempotency_key is null or length(trim(p_idempotency_key)) < 8 or length(p_idempotency_key) > 128 then
    raise exception 'A valid idempotency key is required' using errcode = '22023';
  end if;
  v_request_hash := encode(digest(jsonb_build_object(
    'contact_id', p_contact_id, 'amount', p_amount,
    'payment_method', lower(coalesce(p_payment_method,'cash')),
    'transaction_id', p_transaction_id, 'bank_account_id', p_bank_account_id,
    'payment_date', coalesce(p_payment_date,current_date), 'notes', p_notes
  )::text, 'sha256'), 'hex');
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text || ':ar:' || p_idempotency_key, 0));
  select p.id, p.request_hash,
    (select l.entry_group_id from public.ledger l where l.company_id=v_company_id and l.ref_id=p.id order by l.created_at desc limit 1)
  into v_existing_id, v_existing_hash, v_existing_group
  from public.ar_payments p where p.company_id=v_company_id and p.idempotency_key=p_idempotency_key;
  if found then
    if v_existing_hash is distinct from v_request_hash then
      raise exception 'Idempotency key was already used for a different AR payment' using errcode = '22023';
    end if;
    return jsonb_build_object('success',true,'payment_id',v_existing_id,'ledger_entry_group_id',v_existing_group,'idempotent_replay',true);
  end if;
  if p_amount is null or p_amount <= 0 then raise exception 'amount must be positive'; end if;
  if lower(coalesce(p_payment_method,'cash')) not in ('cash','bank') then raise exception 'payment_method must be cash or bank'; end if;

  -- Match sales-return lock order (transaction -> customer -> bank) to avoid
  -- a payment/return deadlock on the same invoice and customer.
  if p_transaction_id is not null then
    select total_amount,amount_received into v_tx_total,v_tx_received
    from transactions where id=p_transaction_id and company_id=v_company_id and customer_id=p_contact_id and is_posted=true
    for update;
    if not found then raise exception 'Transaction not found for customer'; end if;
    if p_amount > greatest(0,coalesce(v_tx_total,0)-coalesce(v_tx_received,0)) then
      raise exception 'Payment exceeds transaction outstanding balance';
    end if;
  end if;

  select current_balance, contact_name into v_balance,v_name
  from contacts
  where id=p_contact_id and company_id=v_company_id and lower(contact_type) in ('customer','both') and is_deleted=false
  for update;
  if not found then raise exception 'Customer not found'; end if;
  if coalesce(v_balance,0) <= 0 then raise exception 'Customer has no outstanding balance'; end if;
  if p_amount > v_balance then raise exception 'Payment exceeds customer balance'; end if;

  if lower(coalesce(p_payment_method,'cash'))='bank' then
    if p_bank_account_id is null then raise exception 'Bank account is required'; end if;
    perform 1 from bank_accounts where id=p_bank_account_id and company_id=v_company_id and is_active=true and is_deleted=false for update;
    if not found then raise exception 'Bank account not found or inactive'; end if;
  elsif p_bank_account_id is not null then
    raise exception 'Cash payment cannot include bank account';
  end if;

  insert into ar_payments(id,company_id,contact_id,transaction_id,payment_date,amount,bank_account_id,payment_method,notes,created_at,idempotency_key,request_hash)
  values(v_payment_id,v_company_id,p_contact_id,p_transaction_id,v_date,p_amount,p_bank_account_id,lower(coalesce(p_payment_method,'cash')),p_notes,now(),p_idempotency_key,v_request_hash);

  if p_transaction_id is not null then
    update transactions set amount_received=coalesce(amount_received,0)+p_amount where id=p_transaction_id and company_id=v_company_id;
  end if;

  update contacts set current_balance=coalesce(current_balance,0)-p_amount
  where id=p_contact_id and company_id=v_company_id;

  if p_bank_account_id is not null then
    update bank_accounts set current_balance=coalesce(current_balance,0)+p_amount
    where id=p_bank_account_id and company_id=v_company_id;
  end if;

  insert into ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at,bank_account_id)
  values
    (v_company_id,'1001',p_amount,0,v_entry_group,v_payment_id,'AR Payment - '||v_name,now(),p_bank_account_id),
    (v_company_id,'1100',0,p_amount,v_entry_group,v_payment_id,'AR Payment - '||v_name,now(),null);

  return jsonb_build_object('success',true,'payment_id',v_payment_id,'ledger_entry_group_id',v_entry_group);
end;
$function$;


CREATE OR REPLACE FUNCTION public.rpc_record_expense_v2(p_idempotency_key text, p_expense_date date, p_category text, p_description text, p_amount numeric, p_paid_by text DEFAULT 'cash'::text, p_bank_account_id uuid DEFAULT NULL::uuid, p_ref_type text DEFAULT 'general'::text, p_ref_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
declare
  v_company_id uuid := public.current_company_id();
  v_expense_id uuid := uuid_generate_v4();
  v_group uuid := uuid_generate_v4();
  v_request_hash text;
  v_existing_id uuid;
  v_existing_hash text;
  v_existing_group uuid;
begin
 perform public.fn_assert_manual_permission(array['expenses']);
  if v_company_id is null then raise exception 'No company context'; end if;
  if p_idempotency_key is null or length(trim(p_idempotency_key)) < 8 or length(p_idempotency_key) > 128 then
    raise exception 'A valid idempotency key is required' using errcode = '22023';
  end if;
  v_request_hash := encode(digest(jsonb_build_object(
    'expense_date', coalesce(p_expense_date,current_date), 'category', coalesce(p_category,'Other'),
    'description', p_description, 'amount', p_amount,
    'paid_by', lower(coalesce(p_paid_by,'cash')), 'bank_account_id', p_bank_account_id,
    'ref_type', coalesce(p_ref_type,'general'), 'ref_id', p_ref_id
  )::text, 'sha256'), 'hex');
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text || ':expense:' || p_idempotency_key, 0));
  select e.id, e.request_hash, e.ledger_entry_group_id
  into v_existing_id, v_existing_hash, v_existing_group
  from public.expenses e where e.company_id=v_company_id and e.idempotency_key=p_idempotency_key;
  if found then
    if v_existing_hash is distinct from v_request_hash then
      raise exception 'Idempotency key was already used for a different expense' using errcode = '22023';
    end if;
    return jsonb_build_object('success',true,'expense_id',v_existing_id,'ledger_entry_group_id',v_existing_group,'idempotent_replay',true);
  end if;
  if p_amount is null or p_amount <= 0 then raise exception 'amount must be positive'; end if;
  if lower(coalesce(p_paid_by,'cash')) not in ('cash','bank') then raise exception 'paid_by must be cash or bank'; end if;

  if lower(coalesce(p_paid_by,'cash'))='bank' then
    if p_bank_account_id is null then raise exception 'Bank account is required'; end if;
    perform 1 from bank_accounts where id=p_bank_account_id and company_id=v_company_id and is_active=true and is_deleted=false for update;
    if not found then raise exception 'Bank account not found or inactive'; end if;
  elsif p_bank_account_id is not null then
    raise exception 'Cash expense cannot include bank account';
  end if;

  insert into expenses(
    id,company_id,expense_date,category,description,amount,paid_by,bank_account_id,ref_type,ref_id,ledger_entry_group_id,is_voided,created_at,idempotency_key,request_hash
  ) values (
    v_expense_id,v_company_id,coalesce(p_expense_date,current_date),coalesce(p_category,'Other'),p_description,p_amount,
    lower(coalesce(p_paid_by,'cash')),p_bank_account_id,p_ref_type,p_ref_id,v_group,false,now(),p_idempotency_key,v_request_hash
  );

  if p_bank_account_id is not null then
    update bank_accounts set current_balance=coalesce(current_balance,0)-p_amount
    where id=p_bank_account_id and company_id=v_company_id;
  end if;

  insert into ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at,bank_account_id)
  values
    (v_company_id,'5200',p_amount,0,v_group,v_expense_id,'Expense - '||coalesce(p_category,'Other'),now(),null),
    (v_company_id,'1001',0,p_amount,v_group,v_expense_id,'Expense payment - '||coalesce(p_category,'Other'),now(),p_bank_account_id);

  return jsonb_build_object('success',true,'expense_id',v_expense_id,'ledger_entry_group_id',v_group);
end;
$function$;


DROP FUNCTION IF EXISTS public.rpc_record_sales_return_v2(uuid, uuid, jsonb, numeric, text, uuid, text);
CREATE OR REPLACE FUNCTION public.rpc_record_sales_return_v2(p_idempotency_key text, p_original_transaction_id uuid, p_customer_id uuid, p_items jsonb, p_total_amount numeric, p_refund_method text DEFAULT 'credit'::text, p_bank_account_id uuid DEFAULT NULL::uuid, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
declare
 v_company uuid:=public.current_company_id();
 v_return uuid:=uuid_generate_v4();
 v_group uuid:=uuid_generate_v4();
 v_name text;
 v_tx record;
 v_line jsonb;
 v_product uuid;
 v_qty numeric;
 v_price numeric;
 v_input_price numeric;
 v_original_qty numeric;
 v_already_returned numeric;
 v_cost numeric;
 v_cogs numeric:=0;
 v_calc_total numeric:=0;
 v_method text:=lower(coalesce(p_refund_method,'credit'));
 v_request_hash text;
 v_existing_id uuid;
 v_existing_hash text;
 v_existing_group uuid;
begin
 perform public.fn_assert_manual_permission(array['sales_return']);
 if v_company is null then raise exception 'No company context'; end if;
 if p_idempotency_key is null or length(trim(p_idempotency_key)) < 8 or length(p_idempotency_key) > 128 then
   raise exception 'A valid idempotency key is required' using errcode = '22023';
 end if;
 if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items)=0 or jsonb_array_length(p_items)>200 then
   raise exception 'Return must contain between 1 and 200 items' using errcode = '22023';
 end if;
 v_request_hash := encode(digest(jsonb_build_object(
   'original_transaction_id', p_original_transaction_id, 'customer_id', p_customer_id,
   'items', p_items, 'total_amount', p_total_amount, 'refund_method', v_method,
   'bank_account_id', case when v_method='cash' then p_bank_account_id else null end,
   'note', p_note
 )::text, 'sha256'), 'hex');
 perform pg_advisory_xact_lock(hashtextextended(v_company::text || ':sales_return:' || p_idempotency_key, 0));
 select sr.id, sr.request_hash, sr.ledger_entry_group_id
 into v_existing_id, v_existing_hash, v_existing_group
 from public.sales_returns sr
 where sr.company_id=v_company and sr.idempotency_key=p_idempotency_key;
 if found then
   if v_existing_hash is distinct from v_request_hash then
     raise exception 'Idempotency key was already used for a different sales return' using errcode = '22023';
   end if;
   return jsonb_build_object('success',true,'sales_return_id',v_existing_id,
     'ledger_entry_group_id',v_existing_group,'idempotent_replay',true);
 end if;
 if p_original_transaction_id is null then raise exception 'Original transaction is required'; end if;
 if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items)=0 or jsonb_array_length(p_items)>200 then raise exception 'Return must contain between 1 and 200 items'; end if;
 if p_total_amount is null or p_total_amount<=0 then raise exception 'return amount must be positive'; end if;
 if v_method not in ('credit','cash') then raise exception 'refund_method must be credit or cash'; end if;
 if exists (
   select 1 from (
     select nullif(item->>'product_id','')::uuid as product_id
     from jsonb_array_elements(p_items) as x(item)
     group by nullif(item->>'product_id','')::uuid
     having count(*) > 1
   ) duplicates
 ) then
   raise exception 'Duplicate product lines are not allowed in a sales return' using errcode = '22023';
 end if;

 select t.* into v_tx
 from transactions t
 where t.id=p_original_transaction_id and t.company_id=v_company and t.is_posted=true
 for update;
 if not found then raise exception 'Original posted transaction not found'; end if;
 if v_tx.customer_id is distinct from p_customer_id then raise exception 'Return customer does not match original sale'; end if;

 select contact_name into v_name from contacts
 where id=p_customer_id and company_id=v_company and is_deleted=false for update;
 if not found then raise exception 'Customer not found'; end if;

 if v_method='cash' then
   if p_bank_account_id is null then raise exception 'Bank/cash account is required for cash refund'; end if;
   perform 1 from bank_accounts where id=p_bank_account_id and company_id=v_company and is_active=true and is_deleted=false for update;
   if not found then raise exception 'Bank account not found or inactive'; end if;
 elsif p_bank_account_id is not null then
   raise exception 'Credit refund cannot include bank account';
 end if;

 for v_line in select * from jsonb_array_elements(p_items) loop
   v_product:=nullif(v_line->>'product_id','')::uuid;
   v_qty:=coalesce(nullif(v_line->>'return_qty','')::numeric,0);
   v_input_price:=coalesce(nullif(v_line->>'unit_price','')::numeric,0);
   if v_product is null or v_qty<=0 then raise exception 'Invalid return item'; end if;

   select ti.quantity,ti.unit_price,ti.cost_at_sale into v_original_qty,v_price,v_cost
   from transaction_items ti
   where ti.transaction_id=p_original_transaction_id and ti.product_id=v_product
   for update;
   if not found then raise exception 'Product was not sold on original transaction'; end if;
   if abs(v_input_price-v_price) > 0.01 then raise exception 'Return unit price does not match original sale'; end if;

   select coalesce(sum((sr_item->>'return_qty')::numeric),0) into v_already_returned
   from sales_returns sr
   cross join lateral jsonb_array_elements(sr.items) sr_item
   where sr.original_transaction_id=p_original_transaction_id
     and sr.is_voided=false
     and nullif(sr_item->>'product_id','')::uuid=v_product;

   if v_qty > (v_original_qty-coalesce(v_already_returned,0)) then
     raise exception 'Return quantity exceeds sold quantity for product %',v_product;
   end if;

   perform 1 from products where id=v_product and company_id=v_company and is_deleted=false for update;
   if not found then raise exception 'Product not found'; end if;

   update products set stock_qty=stock_qty+v_qty where id=v_product and company_id=v_company;
   v_calc_total:=v_calc_total+(v_qty*v_price);
   v_cogs:=v_cogs+(v_qty*coalesce(v_cost,0));
 end loop;

 if abs(v_calc_total-p_total_amount)>0.01 then raise exception 'Return total does not match item totals'; end if;

 insert into sales_returns(id,company_id,original_transaction_id,customer_id,items,total_amount,refund_method,bank_account_id,note,ledger_entry_group_id,is_voided,created_at,idempotency_key,request_hash)
 values(v_return,v_company,p_original_transaction_id,p_customer_id,p_items,p_total_amount,v_method,
 case when v_method='cash' then p_bank_account_id end,p_note,v_group,false,now(),p_idempotency_key,v_request_hash);

 insert into ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at,bank_account_id)
 values
 (v_company,'4000',p_total_amount,0,v_group,v_return,'Sales Return - Revenue reversal',now(),null),
 (v_company,'1200',v_cogs,0,v_group,v_return,'Sales Return - Inventory restored',now(),null),
 (v_company,'5000',0,v_cogs,v_group,v_return,'Sales Return - COGS reversal',now(),null);

 if v_method='credit' then
   update contacts set current_balance=coalesce(current_balance,0)-p_total_amount
   where id=p_customer_id and company_id=v_company;
   insert into ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at)
   values(v_company,'1100',0,p_total_amount,v_group,v_return,'Sales Return - Customer credit',now());
 else
   update bank_accounts set current_balance=coalesce(current_balance,0)-p_total_amount
   where id=p_bank_account_id and company_id=v_company;
   insert into ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at,bank_account_id)
   values(v_company,'1001',0,p_total_amount,v_group,v_return,'Sales Return - Refund',now(),p_bank_account_id);
 end if;

 return jsonb_build_object('success',true,'sales_return_id',v_return,'ledger_entry_group_id',v_group,'cogs_reversed',v_cogs);
end;
$function$;

drop function if exists public.rpc_create_manual_ar(uuid, numeric, date, text);
create or replace function public.rpc_create_manual_ar(
  p_idempotency_key text,
  p_customer_id uuid,
  p_amount numeric,
  p_transaction_date date default current_date,
  p_notes text default null
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_profile_id uuid;
  v_customer_name text;
  v_transaction_id uuid := uuid_generate_v4();
  v_entry_group_id uuid := uuid_generate_v4();
  v_created_at timestamptz;
  v_trans_no text;
  v_request_hash text;
  v_existing_id uuid;
  v_existing_hash text;
  v_existing_trans_no text;
  v_existing_group uuid;
begin
  perform public.fn_assert_manual_permission(array['ar']);

  if v_company_id is null then
    raise exception 'No company context' using errcode = '42501';
  end if;
  if p_idempotency_key is null or length(trim(p_idempotency_key)) < 8 or length(p_idempotency_key) > 128 then
    raise exception 'A valid idempotency key is required' using errcode = '22023';
  end if;
  v_request_hash := encode(digest(jsonb_build_object(
    'customer_id', p_customer_id, 'amount', p_amount,
    'transaction_date', coalesce(p_transaction_date,current_date), 'notes', p_notes
  )::text, 'sha256'), 'hex');
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text || ':manual_ar:' || p_idempotency_key, 0));
  select t.id, t.request_hash, t.trans_no, t.ledger_entry_group_id
  into v_existing_id, v_existing_hash, v_existing_trans_no, v_existing_group
  from public.transactions t
  where t.company_id=v_company_id and t.idempotency_key=p_idempotency_key;
  if found then
    if v_existing_hash is distinct from v_request_hash then
      raise exception 'Idempotency key was already used for a different manual AR posting' using errcode = '22023';
    end if;
    return jsonb_build_object(
      'success', true, 'transaction_id', v_existing_id, 'transaction_no', v_existing_trans_no,
      'ledger_entry_group_id', v_existing_group, 'amount', p_amount, 'customer_id', p_customer_id,
      'idempotent_replay', true
    );
  end if;
  if p_customer_id is null then
    raise exception 'Customer is required' using errcode = '22023';
  end if;
  if p_amount is null or p_amount <= 0 then
    raise exception 'Amount must be positive' using errcode = '22023';
  end if;

  v_created_at := coalesce(p_transaction_date, current_date)::timestamp at time zone 'Asia/Yangon';

  select p.id into v_profile_id
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and p.company_id = v_company_id
    and coalesce(p.is_deleted, false) = false
    and coalesce(p.is_active, true) = true
  order by p.created_at nulls last, p.id
  limit 1;
  if v_profile_id is null then
    raise exception 'Active staff profile not found' using errcode = '42501';
  end if;

  select c.contact_name into v_customer_name
  from public.contacts c
  where c.id = p_customer_id
    and c.company_id = v_company_id
    and lower(coalesce(c.contact_type, '')) in ('customer', 'both')
    and coalesce(c.is_deleted, false) = false
  for update;
  if not found then
    raise exception 'Customer not found in current company' using errcode = '42501';
  end if;

  insert into public.transactions(
    id, company_id, customer_id, staff_id, total_amount, amount_received,
    is_posted, created_at, ledger_entry_group_id, payment_type, idempotency_key, request_hash
  ) values (
    v_transaction_id, v_company_id, p_customer_id, v_profile_id, p_amount, 0,
    true, v_created_at, v_entry_group_id, 'credit', p_idempotency_key, v_request_hash
  );

  update public.contacts
  set current_balance = coalesce(current_balance, 0) + p_amount
  where id = p_customer_id and company_id = v_company_id;

  insert into public.ledger(
    company_id, account_code, debit, credit, entry_group_id, ref_id, description, created_at
  ) values
    (v_company_id, '1100', p_amount, 0, v_entry_group_id, v_transaction_id,
      'Manual AR - ' || v_customer_name || coalesce(' - ' || nullif(trim(p_notes), ''), ''), v_created_at),
    (v_company_id, '4000', 0, p_amount, v_entry_group_id, v_transaction_id,
      'Manual AR Revenue - ' || v_customer_name, v_created_at);

  select trans_no into v_trans_no
  from public.transactions
  where id = v_transaction_id and company_id = v_company_id;

  return jsonb_build_object(
    'success', true,
    'transaction_id', v_transaction_id,
    'transaction_no', v_trans_no,
    'ledger_entry_group_id', v_entry_group_id,
    'amount', p_amount,
    'customer_id', p_customer_id
  );
end;
$function$;

revoke all on function public.rpc_create_manual_ar(text, uuid, numeric, date, text) from public, anon;
grant execute on function public.rpc_create_manual_ar(text, uuid, numeric, date, text) to authenticated, service_role;

revoke all on function public.rpc_record_ap_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text) from public, anon;
revoke all on function public.rpc_record_ar_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text) from public, anon;
revoke all on function public.rpc_record_expense_v2(text,date,text,text,numeric,text,uuid,text,uuid) from public, anon;
grant execute on function public.rpc_record_ap_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text) to authenticated;
grant execute on function public.rpc_record_ar_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text) to authenticated;
grant execute on function public.rpc_record_expense_v2(text,date,text,text,numeric,text,uuid,text,uuid) to authenticated;
revoke all on function public.rpc_create_manual_ar(text,uuid,numeric,date,text) from public, anon;
grant execute on function public.rpc_create_manual_ar(text,uuid,numeric,date,text) to authenticated, service_role;
revoke all on function public.rpc_record_sales_return_v2(text,uuid,uuid,jsonb,numeric,text,uuid,text) from public, anon;
grant execute on function public.rpc_record_sales_return_v2(text,uuid,uuid,jsonb,numeric,text,uuid,text) to authenticated, service_role;
revoke all on function public.rpc_create_grn_v2(text,uuid,date,text,text,text,jsonb) from public, anon;
grant execute on function public.rpc_create_grn_v2(text,uuid,date,text,text,text,jsonb) to authenticated, service_role;

-- Company-wide account deletion is destructive: enforce an active Admin/Owner
-- authorization check in the database, not only in the Settings UI.
create or replace function public.fn_delete_own_account()
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, extensions, pg_temp
as $function$
declare
  v_auth_uid uuid := auth.uid();
  v_company_id uuid := public.current_company_id();
  v_role text;
  v_company_auth_user_ids uuid[] := array[]::uuid[];
begin
  if v_auth_uid is null or v_company_id is null then
    raise exception 'Active company profile not found' using errcode = '42501';
  end if;

  -- Resolve the role again within the exact active tenant context. The legacy
  -- helper is retained as a consistency check, but is not trusted across tenants.
  v_role := lower(coalesce(public.current_user_role(), ''));
  select lower(coalesce(p.role, '')) into v_role
  from public.profiles p
  where p.auth_user_id = v_auth_uid::text
    and p.company_id = v_company_id
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
  order by p.created_at nulls last, p.id
  limit 1;

  if v_role not in ('admin', 'owner') then
    raise exception 'Only an active company Admin or Owner can delete company data' using errcode = '42501';
  end if;

  -- Storage objects must be removed through the Storage API, never by deleting
  -- storage.objects rows in SQL. Fail before any company data is changed.
  if exists (
    select 1
    from storage.objects o
    where o.bucket_id = 'company-logos'
      and o.name like v_company_id::text || '.%'
  ) or exists (
    select 1
    from public.profiles p
    join auth.users u
      on u.id = case
        when p.auth_user_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
        then p.auth_user_id::uuid
        else null
      end
    join storage.objects o on o.owner_id = u.id::text
    where p.company_id = v_company_id
      and not exists (
        select 1
        from public.profiles other_profile
        where other_profile.auth_user_id = p.auth_user_id
          and other_profile.company_id <> v_company_id
      )
  ) then
    raise exception 'Company-owned or staff-owned Storage objects must be removed through the Supabase Storage API before deleting the company'
      using errcode = '55000';
  end if;

  -- Remove company-scoped support/AI records before their referenced contacts,
  -- conversations, and Auth identities are deleted.
  delete from public.support_pending_orders where company_id = v_company_id;
  delete from public.support_tickets where company_id = v_company_id;
  delete from public.support_conversations where company_id = v_company_id;
  delete from public.ai_config where company_id = v_company_id;

  delete from public.transaction_items
  where transaction_id in (select id from public.transactions where company_id = v_company_id);
  delete from public.transactions where company_id = v_company_id;
  delete from public.sales_returns where company_id = v_company_id;
  delete from public.ar_payments
  where contact_id in (select id from public.contacts where company_id = v_company_id);
  delete from public.ap_payments
  where contact_id in (select id from public.contacts where company_id = v_company_id);
  delete from public.contacts where company_id = v_company_id;
  delete from public.grn_items
  where grn_id in (select id from public.grn where company_id = v_company_id);
  delete from public.grn where company_id = v_company_id;
  delete from public.purchase_items
  where purchase_id in (select id from public.purchases where company_id = v_company_id);
  delete from public.purchases where company_id = v_company_id;
  delete from public.shipments where company_id = v_company_id;
  delete from public.damage_inventory where company_id = v_company_id;
  delete from public.damaged_stock where company_id = v_company_id;
  delete from public.expenses where company_id = v_company_id;
  delete from public.employees where company_id = v_company_id;
  delete from public.ledger where company_id = v_company_id;
  delete from public.audit_events where company_id = v_company_id;
  delete from public.n8n_chat_histories
  where session_id like 'erp-%' and metadata::text like '%' || v_company_id::text || '%';
  delete from public.product_categories
  where product_id in (select id from public.products where company_id = v_company_id);
  delete from public.products where company_id = v_company_id;
  delete from public.categories where company_id = v_company_id;
  delete from public.bank_accounts where company_id = v_company_id;
  delete from public.bank_account_types where company_id = v_company_id;
  delete from public.receipt_settings where company_id = v_company_id;
  delete from public.printer_settings where company_id = v_company_id;
  delete from public.roles where company_id = v_company_id;
  delete from public.uom where company_id = v_company_id;
  delete from public.company_chart_of_accounts where company_id = v_company_id;
  delete from public.sequence_tracker where company_id = v_company_id;
  delete from public.idempotency_keys where company_id = v_company_id;
  delete from public.profile_telegram_map
  where profile_id in (select id from public.profiles where company_id = v_company_id);
  delete from public.request_log where company_id = v_company_id;
  delete from public.request_payloads where company_id = v_company_id;
  delete from public.transport_services where company_id = v_company_id;
  -- Capture only real Auth users linked exclusively to this company. Staff rows
  -- may contain legacy non-UUID placeholders, and a shared Auth identity must
  -- remain intact if it is still linked to another tenant.
  select coalesce(array_agg(distinct u.id), array[]::uuid[])
    into v_company_auth_user_ids
  from public.profiles p
  join auth.users u
    on u.id = case
      when p.auth_user_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      then p.auth_user_id::uuid
      else null
    end
  where p.company_id = v_company_id
    and not exists (
      select 1
      from public.profiles other_profile
      where other_profile.auth_user_id = p.auth_user_id
        and other_profile.company_id <> v_company_id
    );

  delete from public.profiles where company_id = v_company_id;
  delete from public.companies where id = v_company_id;
  -- Remove all Auth identities owned only by this tenant, including the caller.
  delete from auth.users where id = any(v_company_auth_user_ids);
end;
$function$;

revoke all on function public.fn_delete_own_account() from public, anon;
grant execute on function public.fn_delete_own_account() to authenticated;

-- This legacy helper accepts an arbitrary auth user ID and seeds a default PIN.
-- The production signup route provisions users through the trusted server instead.
revoke all on function public.fn_signup_create_company(text, text, text) from public, anon, authenticated;
grant execute on function public.fn_signup_create_company(text, text, text) to service_role;

-- Trigger-only and authenticated-only SECURITY DEFINER entry points must not be
-- callable through the anonymous Data API role.
revoke all on function public.handle_new_user() from public, anon, authenticated;
-- Harden Telegram linking to the caller's active profile in the current tenant.
-- This RPC scopes the mapping but does not itself prove Telegram account ownership;
-- callers must obtain the Telegram ID through a verified bot-linking flow.
create or replace function public.rpc_link_telegram_to_profile(p_telegram_user_id text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, extensions, pg_temp
as $function$
declare
  v_profile_id uuid;
  v_company_id uuid := public.current_company_id();
begin
  if auth.uid() is null or v_company_id is null then
    raise exception 'Not authenticated or active company profile not found'
      using errcode = '42501';
  end if;

  if p_telegram_user_id is null
     or length(trim(p_telegram_user_id)) = 0
     or length(p_telegram_user_id) > 64
     or p_telegram_user_id <> trim(p_telegram_user_id) then
    raise exception 'A valid Telegram user ID is required' using errcode = '22023';
  end if;

  select p.id into v_profile_id
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and p.company_id = v_company_id
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
  order by p.created_at nulls last, p.id
  limit 1;

  if v_profile_id is null then
    raise exception 'Active profile not found in current company'
      using errcode = '42501';
  end if;

  insert into public.profile_telegram_map(profile_id, telegram_user_id)
  values (v_profile_id, p_telegram_user_id)
  on conflict (profile_id) do update
    set telegram_user_id = excluded.telegram_user_id;

  return jsonb_build_object(
    'status', 'LINKED',
    'profile_id', v_profile_id,
    'telegram_user_id', p_telegram_user_id
  );
end;
$function$;

-- Telegram ID ownership is not yet verified by a one-time bot challenge.
-- Keep this integration unavailable to runtime roles until that flow is implemented.
revoke all on function public.rpc_link_telegram_to_profile(text)
  from public, anon, authenticated, service_role;
