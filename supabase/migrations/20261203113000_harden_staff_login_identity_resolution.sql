-- Harden staff identifier resolution:
-- 1) Username matching is case/whitespace insensitive and unique per company.
-- 2) Legacy full-name fallback applies only when a profile has no username.
-- 3) Ambiguous legacy names fail closed instead of selecting an arbitrary profile.

create unique index if not exists profiles_company_username_normalized_uidx
  on public.profiles (company_id, lower(btrim(username)))
  where username is not null
    and btrim(username) <> ''
    and coalesce(is_deleted, false) = false;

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
  v_match_count bigint := 0;
  v_login_identifier text := btrim(coalesce(p_username, ''));
begin
  if p_admin_email is null
     or v_login_identifier = ''
     or p_pin is null
     or p_pin !~ '^[0-9]{4}$' then
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

  v_identity_rate_key := encode(extensions.digest(
    'erp2-direct-staff-login|' || lower(trim(p_admin_email)) || '|' || lower(v_login_identifier),
    'sha256'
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

  -- Prefer an explicit username. The unique normalized index guarantees at most
  -- one non-deleted company profile can match this identifier.
  select count(*) into v_match_count
  from public.profiles p
  where p.company_id = v_company_id
    and p.username is not null
    and btrim(p.username) <> ''
    and lower(btrim(p.username)) = lower(v_login_identifier)
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false;

  if v_match_count = 0 then
    -- Backward compatibility for existing accounts: name fallback is allowed
    -- only for profiles that have not yet been assigned an explicit username.
    select count(*) into v_match_count
    from public.profiles p
    where p.company_id = v_company_id
      and (p.username is null or btrim(p.username) = '')
      and lower(btrim(p.full_name)) = lower(v_login_identifier)
      and coalesce(p.is_active, true) = true
      and coalesce(p.is_deleted, false) = false;

    if v_match_count <> 1 then
      return jsonb_build_object('success', false, 'error', 'Invalid credentials');
    end if;

    select p.id, p.company_id, p.full_name, p.role, p.role_id, p.login_pin,
           p.permissions as profile_permissions, r.permissions as role_permissions
      into v_profile
    from public.profiles p
    left join public.roles r on r.id = p.role_id
      and (r.company_id = p.company_id or r.company_id is null)
    where p.company_id = v_company_id
      and (p.username is null or btrim(p.username) = '')
      and lower(btrim(p.full_name)) = lower(v_login_identifier)
      and coalesce(p.is_active, true) = true
      and coalesce(p.is_deleted, false) = false;
  elsif v_match_count = 1 then
    select p.id, p.company_id, p.full_name, p.role, p.role_id, p.login_pin,
           p.permissions as profile_permissions, r.permissions as role_permissions
      into v_profile
    from public.profiles p
    left join public.roles r on r.id = p.role_id
      and (r.company_id = p.company_id or r.company_id is null)
    where p.company_id = v_company_id
      and p.username is not null
      and btrim(p.username) <> ''
      and lower(btrim(p.username)) = lower(v_login_identifier)
      and coalesce(p.is_active, true) = true
      and coalesce(p.is_deleted, false) = false;
  else
    -- Defensive fail-closed behavior even if the normalized index is absent.
    return jsonb_build_object('success', false, 'error', 'Invalid credentials');
  end if;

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

-- Keep credential verification server-only.
revoke all on function public.verify_staff_by_company(text, text, text) from public, anon, authenticated;
grant execute on function public.verify_staff_by_company(text, text, text) to service_role;
