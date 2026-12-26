-- Fix profile-role audit attribution: audit_events.user_id references profiles.id,
-- not auth.users.id. Resolve the authenticated actor within the target tenant.
begin;

do $preflight$
begin
  if to_regprocedure('public.fn_audit_profile_role_change()') is null then
    raise exception 'Required trigger function public.fn_audit_profile_role_change() is missing';
  end if;
  if not exists (
    select 1 from information_schema.columns
    where table_schema='public' and table_name='profiles'
      and column_name='auth_user_id'
  ) then
    raise exception 'Required profiles.auth_user_id column is missing';
  end if;
  if not exists (
    select 1 from information_schema.columns
    where table_schema='public' and table_name='profiles'
      and column_name='is_active'
  ) or not exists (
    select 1 from information_schema.columns
    where table_schema='public' and table_name='profiles'
      and column_name='is_deleted'
  ) then
    raise exception 'Required profile lifecycle columns are missing';
  end if;
end
$preflight$;

create or replace function public.fn_audit_profile_role_change()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_actor_auth_user_id uuid := auth.uid();
  v_actor_profile_id uuid;
begin
  if tg_op = 'UPDATE' and old.role is not distinct from new.role then
    return new;
  end if;

  if v_actor_auth_user_id is not null then
    select p.id
      into v_actor_profile_id
    from public.profiles p
    where p.auth_user_id = v_actor_auth_user_id::text
      and p.company_id = new.company_id
      and p.is_active is true
      and coalesce(p.is_deleted, false) is false
    limit 1;

    if v_actor_profile_id is null then
      raise exception 'Profile role audit actor is not an active profile in the target company'
        using errcode = '42501';
    end if;
  end if;

  insert into public.audit_events(company_id, user_id, event_name, payload_json)
  values (
    new.company_id,
    v_actor_profile_id,
    case when tg_op = 'INSERT' then 'profile.role_assigned' else 'profile.role_changed' end,
    jsonb_build_object(
      'target_profile_id', new.id,
      'target_auth_user_id', new.auth_user_id,
      'previous_role', case when tg_op = 'UPDATE' then old.role else null end,
      'new_role', new.role,
      'actor_type', case when v_actor_auth_user_id is null then 'trusted_backend' else 'authenticated_user' end
    )
  );

  return new;
end;
$function$;

-- Preserve the existing trigger, owner, SECURITY DEFINER mode, pinned search_path,
-- and function ACL. Only the actor identifier written to audit_events.user_id changes.
commit;
