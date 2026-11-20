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
  select p.company_id
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and coalesce(p.is_deleted, false) = false
    and coalesce(p.is_active, true) = true
  order by p.created_at nulls last, p.id
  limit 1;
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
  select p.company_id
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and coalesce(p.is_deleted, false) = false
    and coalesce(p.is_active, true) = true
  order by p.created_at nulls last, p.id
  limit 1;
$function$;

-- The old setter trusted an arbitrary client-supplied company ID.
revoke all on function public.set_staff_company(uuid) from public, anon, authenticated, service_role;

-- Staff credential verification and company lookup must only run inside the trusted server route.
revoke all on function public.verify_staff_by_company(text, text, text) from public, anon, authenticated;
grant execute on function public.verify_staff_by_company(text, text, text) to service_role;
revoke all on function public.get_company_by_admin_email(text) from public, anon, authenticated;
grant execute on function public.get_company_by_admin_email(text) to service_role;

-- PIN changes require an authenticated owner/admin and a target profile in the same company.
create or replace function public.set_staff_pin(p_profile_id uuid, p_pin text)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid;
  v_role text;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  if p_pin is null or p_pin !~ '^[0-9]{4}$' then
    raise exception 'PIN must contain exactly four digits' using errcode = '22023';
  end if;

  select p.company_id, lower(coalesce(p.role, ''))
    into v_company_id, v_role
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and coalesce(p.is_deleted, false) = false
    and coalesce(p.is_active, true) = true
  limit 1;

  if v_company_id is null or v_role not in ('admin', 'owner') then
    raise exception 'Only an active company admin can change staff PINs' using errcode = '42501';
  end if;

  update public.profiles
     set login_pin = extensions.crypt(p_pin, extensions.gen_salt('bf'))
   where id = p_profile_id
     and company_id = v_company_id
     and coalesce(is_deleted, false) = false
     and coalesce(is_active, true) = true;

  if not found then
    raise exception 'Staff profile not found in your company' using errcode = '42501';
  end if;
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
begin
  if auth.uid() is null or p_pin is null or p_pin !~ '^[0-9]{4}$' then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

  select p.id, p.full_name, p.role, p.role_id, p.login_pin, p.auth_user_id,
         r.permissions as role_permissions, p.permissions as profile_permissions
    into v_profile
  from public.profiles p
  left join public.roles r on r.id = p.role_id
  where p.id = p_profile_id
    and p.auth_user_id = auth.uid()::text
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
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

  v_role_lower := lower(coalesce(v_profile.role, ''));
  if v_role_lower in ('admin', 'owner') then
    v_permissions := array['all'];
  elsif v_profile.role_permissions is not null then
    select coalesce(array_agg(value), array[]::text[])
      into v_permissions
    from jsonb_array_elements_text(v_profile.role_permissions) as x(value);
  else
    v_permissions := coalesce(v_profile.profile_permissions, array[]::text[]);
  end if;

  return jsonb_build_object(
    'success', true,
    'id', v_profile.id,
    'name', v_profile.full_name,
    'role', v_profile.role,
    'role_id', v_profile.role_id,
    'permissions', v_permissions
  );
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

drop policy if exists profiles_insert on public.profiles;
create policy profiles_insert
on public.profiles
for insert
to authenticated
with check (
  company_id = public.get_my_company_id()
  and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner')
);

drop policy if exists profiles_update on public.profiles;
create policy profiles_update
on public.profiles
for update
to authenticated
using (
  company_id = public.get_my_company_id()
  and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner')
)
with check (
  company_id = public.get_my_company_id()
  and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner')
);

drop policy if exists profiles_delete on public.profiles;
create policy profiles_delete
on public.profiles
for delete
to authenticated
using (
  company_id = public.get_my_company_id()
  and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner')
);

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

-- No anonymous company enumeration or direct anonymous contact creation.
drop policy if exists companies_insert on public.companies;
drop policy if exists companies_select on public.companies;
create policy companies_select
on public.companies
for select
to authenticated
using (id = public.get_my_company_id());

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
begin
  if p_email is null or length(trim(p_email)) = 0 then
    return jsonb_build_object('found', false);
  end if;

  select c.id, c.name, c.logo_url
    into v_rec
  from public.profiles p
  join auth.users u on u.id::text = p.auth_user_id
  join public.companies c on c.id = p.company_id
  where lower(u.email) = lower(trim(p_email))
    and lower(coalesce(p.role, '')) in ('admin', 'owner')
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
  order by p.created_at nulls last, p.id
  limit 1;

  if not found then
    return jsonb_build_object('found', false);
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
  p_admin_email text,
  p_username text,
  p_pin text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid;
  v_profile record;
  v_permissions text[] := array[]::text[];
begin
  if p_admin_email is null or p_username is null or p_pin is null or p_pin !~ '^[0-9]{4}$' then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

  select p.company_id
    into v_company_id
  from public.profiles p
  join auth.users u on u.id::text = p.auth_user_id
  where lower(u.email) = lower(trim(p_admin_email))
    and lower(coalesce(p.role, '')) in ('admin', 'owner')
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
  order by p.created_at nulls last, p.id
  limit 1;

  if v_company_id is null then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

  select p.id, p.company_id, p.full_name, p.role, p.role_id, p.login_pin,
         p.permissions as profile_permissions,
         r.permissions as role_permissions
    into v_profile
  from public.profiles p
  left join public.roles r on r.id = p.role_id
  where p.company_id = v_company_id
    and (
      (p.username is not null and lower(p.username) = lower(trim(p_username)))
      or lower(p.full_name) = lower(trim(p_username))
    )
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
  order by case when p.username is not null and lower(p.username) = lower(trim(p_username)) then 0 else 1 end,
           p.created_at nulls last, p.id
  limit 1;

  if not found or v_profile.login_pin is null then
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
  elsif jsonb_typeof(v_profile.role_permissions) = 'array' then
    select coalesce(array_agg(value), array[]::text[])
      into v_permissions
    from jsonb_array_elements_text(v_profile.role_permissions) as x(value);
  else
    v_permissions := coalesce(v_profile.profile_permissions, array[]::text[]);
  end if;

  return jsonb_build_object(
    'success', true,
    'id', v_profile.id,
    'name', v_profile.full_name,
    'role', v_profile.role,
    'role_id', v_profile.role_id,
    'permissions', v_permissions,
    'company_id', v_company_id
  );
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
  p_admin_email text,
  p_username text,
  p_pin text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid;
  v_lookup jsonb;
  v_profile record;
  v_permissions text[] := array[]::text[];
begin
  if p_admin_email is null or p_username is null or p_pin is null or p_pin !~ '^[0-9]{4}$' then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

  v_lookup := public.get_company_by_admin_email(p_admin_email);
  if coalesce((v_lookup ->> 'found')::boolean, false) then
    v_company_id := (v_lookup ->> 'company_id')::uuid;
  end if;

  if v_company_id is null then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

  select p.id, p.company_id, p.full_name, p.role, p.role_id, p.login_pin,
         p.permissions as profile_permissions,
         r.permissions as role_permissions
    into v_profile
  from public.profiles p
  left join public.roles r on r.id = p.role_id
  where p.company_id = v_company_id
    and (
      (p.username is not null and lower(p.username) = lower(trim(p_username)))
      or lower(p.full_name) = lower(trim(p_username))
    )
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
  order by case when p.username is not null and lower(p.username) = lower(trim(p_username)) then 0 else 1 end,
           p.created_at nulls last, p.id
  limit 1;

  if not found or v_profile.login_pin is null then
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
  elsif jsonb_typeof(v_profile.role_permissions) = 'array' then
    select coalesce(array_agg(value), array[]::text[])
      into v_permissions
    from jsonb_array_elements_text(v_profile.role_permissions) as x(value);
  else
    v_permissions := coalesce(v_profile.profile_permissions, array[]::text[]);
  end if;

  return jsonb_build_object(
    'success', true,
    'id', v_profile.id,
    'name', v_profile.full_name,
    'role', v_profile.role,
    'role_id', v_profile.role_id,
    'permissions', v_permissions,
    'company_id', v_company_id
  );
end;
$function$;

revoke all on function public.get_company_by_admin_email(text) from public, anon, authenticated;
grant execute on function public.get_company_by_admin_email(text) to service_role;
revoke all on function public.verify_staff_by_company(text, text, text) from public, anon, authenticated;
grant execute on function public.verify_staff_by_company(text, text, text) to service_role;
