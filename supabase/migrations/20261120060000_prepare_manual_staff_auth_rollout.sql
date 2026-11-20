-- Phase A: backward-compatible staff-auth prerequisites.
-- Apply before deploying the Manual System frontend. Existing client RPC grants remain intact.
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

  v_identity_rate_key := encode(
    extensions.digest(
      'erp2-direct-staff-login|' || lower(trim(p_admin_email)) || '|' || lower(trim(p_username)),
      'sha256'
    ),
    'hex'
  );
  v_rate_result := public.rpc_staff_login_rate_limit(array[v_identity_rate_key], 10, 900);
  if coalesce((v_rate_result->>'allowed')::boolean, false) = false then
    return jsonb_build_object(
      'success', false,
      'error', 'Too many login attempts',
      'retry_after', coalesce((v_rate_result->>'retry_after')::integer, 900)
    );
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

  if not found then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

  v_profile_rate_key := encode(
    extensions.digest(
      'erp2-profile-staff-login|' || v_company_id::text || '|' || v_profile.id::text,
      'sha256'
    ),
    'hex'
  );
  v_rate_result := public.rpc_staff_login_rate_limit(array[v_profile_rate_key], 10, 900);
  if coalesce((v_rate_result->>'allowed')::boolean, false) = false then
    return jsonb_build_object(
      'success', false,
      'error', 'Too many login attempts',
      'retry_after', coalesce((v_rate_result->>'retry_after')::integer, 900)
    );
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
  elsif jsonb_typeof(v_profile.role_permissions) = 'array' then
    select coalesce(array_agg(value), array[]::text[])
      into v_permissions
    from jsonb_array_elements_text(v_profile.role_permissions) as x(value);
  else
    v_permissions := coalesce(v_profile.profile_permissions, array[]::text[]);
  end if;

  perform public.rpc_reset_staff_login_rate_limit(array[v_identity_rate_key, v_profile_rate_key]);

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
grant execute on function public.get_company_by_admin_email(text) to service_role;
grant execute on function public.verify_staff_by_company(text, text, text) to service_role;

-- New staff profiles must be created without a shared default PIN.
-- Existing hashes remain unchanged; admins must set a PIN before a new profile can log in.
alter table public.profiles alter column login_pin drop default;
alter table public.profiles alter column login_pin drop not null;
