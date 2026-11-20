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
  select public.current_company_id();
$function$;

-- The old setter trusted an arbitrary client-supplied company ID.
revoke all on function public.set_staff_company(uuid) from public, anon, authenticated;
grant execute on function public.set_staff_company(uuid) to service_role;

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
  if current_user = 'service_role' then
    return new;
  end if;

  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;

  -- When the actor edits their own row, OLD is the authoritative pre-change role.
  -- This avoids a same-statement self-promotion becoming visible to a SECURITY DEFINER lookup.
  if tg_op = 'UPDATE' and old.auth_user_id = auth.uid()::text then
    v_actor_company := old.company_id;
    v_actor_role := lower(coalesce(old.role, ''));
  else
    select p.company_id, lower(coalesce(p.role, ''))
      into v_actor_company, v_actor_role
    from public.profiles p
    where p.auth_user_id = auth.uid()::text
      and coalesce(p.is_deleted, false) = false
      and coalesce(p.is_active, true) = true
    order by p.created_at nulls last, p.id
    limit 1;
  end if;

  if v_actor_company is null or v_actor_role not in ('admin', 'owner') then
    raise exception 'Only an active company admin can manage staff profiles' using errcode = '42501';
  end if;

  if v_actor_role = 'owner' then
    return new;
  end if;

  if tg_op = 'INSERT' then
    if new.company_id <> v_actor_company or lower(coalesce(new.role, '')) = 'owner' then
      raise exception 'Company admins cannot create Owner profiles or cross-tenant profiles' using errcode = '42501';
    end if;
  elsif tg_op = 'UPDATE' then
    if old.company_id <> v_actor_company
       or new.company_id <> v_actor_company
       or lower(coalesce(old.role, '')) = 'owner'
       or lower(coalesce(new.role, '')) = 'owner' then
      raise exception 'Company admins cannot modify Owner or cross-tenant profiles' using errcode = '42501';
    end if;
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

drop policy if exists profiles_insert on public.profiles;
create policy profiles_insert
on public.profiles
for insert
to authenticated
with check (
  company_id = public.get_my_company_id()
  and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner')
  and (
    lower(coalesce(public.current_user_role(), '')) = 'owner'
    or lower(coalesce(role, '')) <> 'owner'
  )
);

drop policy if exists profiles_update on public.profiles;
create policy profiles_update
on public.profiles
for update
to authenticated
using (
  company_id = public.get_my_company_id()
  and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner')
  and (
    lower(coalesce(public.current_user_role(), '')) = 'owner'
    or lower(coalesce(role, '')) <> 'owner'
  )
)
with check (
  company_id = public.get_my_company_id()
  and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner')
  and (
    lower(coalesce(public.current_user_role(), '')) = 'owner'
    or lower(coalesce(role, '')) <> 'owner'
  )
);

drop policy if exists profiles_delete on public.profiles;
create policy profiles_delete
on public.profiles
for delete
to authenticated
using (
  company_id = public.get_my_company_id()
  and lower(coalesce(public.current_user_role(), '')) in ('admin', 'owner')
  and (
    lower(coalesce(public.current_user_role(), '')) = 'owner'
    or lower(coalesce(role, '')) <> 'owner'
  )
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

-- Restrict shared catalogs to authenticated users and keep tenant-specific UOM rows isolated.
drop policy if exists bank_account_types_select on public.bank_account_types;
create policy bank_account_types_select
on public.bank_account_types
for select
to authenticated
using (company_id is null or company_id = public.get_my_company_id());

drop policy if exists uom_select on public.uom;
create policy uom_select
on public.uom
for select
to authenticated
using (company_id is null or company_id = public.get_my_company_id());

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
create policy categories_select
on public.categories
for select
to authenticated
using (company_id = public.get_my_company_id());

drop policy if exists categories_insert on public.categories;
create policy categories_insert
on public.categories
for insert
to authenticated
with check (company_id = public.get_my_company_id());

drop policy if exists categories_update on public.categories;
create policy categories_update
on public.categories
for update
to authenticated
using (company_id = public.get_my_company_id())
with check (company_id = public.get_my_company_id());

drop policy if exists categories_delete on public.categories;
create policy categories_delete
on public.categories
for delete
to authenticated
using (company_id = public.get_my_company_id());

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

revoke all on function public.rpc_link_telegram_to_profile(text) from public, anon;
grant execute on function public.rpc_link_telegram_to_profile(text) to authenticated;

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
