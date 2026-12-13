-- Trusted, one-time recovery for companies that have no active Owner.
-- Callable only by the trusted Supabase service_role; never exposed to clients.
begin;

create or replace function public.rpc_recover_company_owner(
  p_company_id uuid,
  p_auth_user_id uuid,
  p_expected_email text
)
returns jsonb
language plpgsql
security invoker
set search_path = pg_catalog, public, auth, pg_temp
as $function$
declare
  v_email text;
  v_confirmed_at timestamptz;
  v_profile_id uuid;
  v_old_role text;
  v_profile_count integer;
  v_owner_count integer;
  v_company_active boolean;
begin
  if p_company_id is null or p_auth_user_id is null
     or nullif(btrim(p_expected_email), '') is null then
    raise exception 'Owner recovery requires company, Auth identity, and verified email'
      using errcode = '22023';
  end if;

  select lower(btrim(u.email)), u.email_confirmed_at
    into v_email, v_confirmed_at
  from auth.users u
  where u.id = p_auth_user_id;

  if not found or v_confirmed_at is null
     or v_email <> lower(btrim(p_expected_email)) then
    raise exception 'Owner recovery Auth identity or confirmed email mismatch'
      using errcode = '42501';
  end if;

  select c.is_active into v_company_active
  from public.companies c
  where c.id = p_company_id
  for update;

  if not found or v_company_active is not true then
    raise exception 'Owner recovery company is missing or inactive'
      using errcode = '42501';
  end if;

  select count(*)::integer into v_owner_count
  from public.profiles p
  where p.company_id = p_company_id
    and lower(btrim(coalesce(p.role, ''))) = 'owner'
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false;

  if v_owner_count <> 0 then
    raise exception 'Owner recovery is allowed only when the company has no active Owner'
      using errcode = '42501';
  end if;

  select count(*)::integer, (array_agg(p.id))[1], (array_agg(p.role))[1]
    into v_profile_count, v_profile_id, v_old_role
  from public.profiles p
  where p.company_id = p_company_id
    and p.auth_user_id = p_auth_user_id::text
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false;

  if v_profile_count <> 1 or v_profile_id is null then
    raise exception 'Owner recovery requires exactly one active profile linked to the Auth identity'
      using errcode = '42501';
  end if;

  if lower(btrim(coalesce(v_old_role, ''))) not in ('staff', 'admin') then
    raise exception 'Owner recovery target must currently be Staff or Admin'
      using errcode = '42501';
  end if;

  update public.profiles
  set role = 'Owner',
      role_id = null,
      permissions = array['all']::text[],
      admin_permission_template = 'custom',
      login_pin = null
  where id = v_profile_id
    and company_id = p_company_id
    and auth_user_id = p_auth_user_id::text
    and coalesce(is_active, true) = true
    and coalesce(is_deleted, false) = false;

  if not found then
    raise exception 'Owner recovery profile changed during promotion'
      using errcode = '40001';
  end if;

  insert into public.audit_events (
    company_id, user_id, event_name, payload_json
  ) values (
    p_company_id,
    null,
    'company.owner_recovered',
    jsonb_build_object(
      'target_profile_id', v_profile_id,
      'target_auth_user_id', p_auth_user_id,
      'verified_email', v_email,
      'previous_role', v_old_role,
      'new_role', 'Owner',
      'actor_type', 'trusted_system',
      'recovery_method', 'verified_auth_identity_no_active_owner'
    )
  );

  return jsonb_build_object(
    'success', true,
    'company_id', p_company_id,
    'profile_id', v_profile_id,
    'auth_user_id', p_auth_user_id,
    'role', 'Owner'
  );
end;
$function$;

revoke all on function public.rpc_recover_company_owner(uuid, uuid, text)
  from public, anon, authenticated;
grant execute on function public.rpc_recover_company_owner(uuid, uuid, text)
  to service_role;

commit;
