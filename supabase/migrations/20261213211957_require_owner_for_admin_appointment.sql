-- Only an Owner may appoint or promote an Admin in the active tenant.
-- This independent trigger closes the NULL-permissions escalation path even if
-- the existing profile guard accepts a structurally valid Admin profile.
begin;

create or replace function public.fn_require_owner_for_admin_appointment()
returns trigger
language plpgsql
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid;
  v_actor_role text;
begin
  -- No service-role bypass: Admin appointment is always an explicit
  -- same-tenant Owner action, including inserts performed by server workflows.
  -- Trusted signup creates Owners, not Admins, so it does not need an exception.

  if lower(btrim(coalesce(new.role, ''))) <> 'admin' then
    return new;
  end if;

  if tg_op = 'UPDATE'
     and lower(btrim(coalesce(old.role, ''))) = 'admin' then
    return new;
  end if;

  v_company_id := public.current_company_id();
  if v_company_id is null or new.company_id <> v_company_id then
    raise exception 'Admin appointment must remain inside the active company'
      using errcode = '42501';
  end if;

  select lower(btrim(coalesce(p.role, '')))
    into v_actor_role
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and p.company_id = v_company_id
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
  order by p.created_at nulls last, p.id
  limit 1;

  if v_actor_role is distinct from 'owner' then
    raise exception 'Only the active company Owner may appoint or promote an Admin'
      using errcode = '42501';
  end if;

  return new;
end;
$function$;

revoke all on function public.fn_require_owner_for_admin_appointment()
  from public, anon, authenticated, service_role;

drop trigger if exists trg_profiles_admin_appointment_owner_only on public.profiles;
create trigger trg_profiles_admin_appointment_owner_only
before insert or update on public.profiles
for each row execute function public.fn_require_owner_for_admin_appointment();


-- Harden the already-attached canonical profile guard as well. This is
-- intentionally independent of RLS evaluation and prevents the NULL-grant
-- escalation even if a legacy policy or privileged table owner bypass exists.
do $patch_profile_role_guard$
declare
  v_definition text;
  -- Migration 1500 already expanded the Owner branch into a tenant-scoped
  -- block. Anchor after that block, immediately before the Admin employee check,
  -- so this patch is compatible with the ordered migration chain.
  v_old text := '  if not public.fn_has_manual_permission(array[''employees'']::text[]) then';
  v_new text := $replacement$
  if v_actor_role = 'admin'
     and lower(btrim(coalesce(new.role,''))) = 'admin'
     and (tg_op = 'INSERT' or lower(btrim(coalesce(old.role,''))) <> 'admin') then
    raise exception 'Only the company Owner may appoint or promote an Admin'
      using errcode = '42501';
  end if;

  if not public.fn_has_manual_permission(array['employees']::text[]) then
$replacement$;
begin
  select pg_get_functiondef('public.fn_guard_profile_role_changes()'::regprocedure)
    into v_definition;
  if position(v_old in v_definition) = 0 then
    raise exception 'Owner appointment guard stopped: canonical profile guard definition changed';
  end if;
  v_definition := replace(v_definition, v_old, v_new);
  if position('Only the company Owner may appoint or promote an Admin' in v_definition) = 0 then
    raise exception 'Owner appointment guard stopped: profile guard patch verification failed';
  end if;
  execute v_definition;
end;
$patch_profile_role_guard$;


-- RLS must independently prevent Admins from inserting or promoting another
-- Admin. The previous WITH CHECK allowed role='Admin' when role_id and
-- permissions were NULL, which is exactly the escalation shape tested below.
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
      and lower(btrim(coalesce(role,''))) not in ('admin','owner')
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
      and lower(btrim(coalesce(role,''))) not in ('admin','owner')
    )
  )
);

-- Restrictive policies are required because permissive policies combine with OR.
-- These restrictions are ANDed with every permissive policy, including legacy
-- policies whose names may differ from the current canonical policy names.
drop policy if exists profiles_admin_role_guard_insert on public.profiles;
create policy profiles_admin_role_guard_insert on public.profiles
as restrictive
for insert to authenticated
with check (
  company_id = public.get_my_company_id()
  and (
    lower(btrim(coalesce(public.current_user_role(),''))) = 'owner'
    or lower(btrim(coalesce(role,''))) not in ('admin','owner')
  )
);

drop policy if exists profiles_admin_role_guard_update on public.profiles;
create policy profiles_admin_role_guard_update on public.profiles
as restrictive
for update to authenticated
using (
  company_id = public.get_my_company_id()
  and (
    lower(btrim(coalesce(public.current_user_role(),''))) = 'owner'
    or lower(btrim(coalesce(role,''))) not in ('admin','owner')
  )
)
with check (
  company_id = public.get_my_company_id()
  and (
    lower(btrim(coalesce(public.current_user_role(),''))) = 'owner'
    or lower(btrim(coalesce(role,''))) not in ('admin','owner')
  )
);

commit;
