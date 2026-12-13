-- Owner grants to Staff are not constrained by the Admin ceiling.
-- Admin grants remain bounded by BOTH the Admin's own grants and Owner ceiling.
begin;

create or replace function public.fn_guard_staff_within_shared_admin_ceiling()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_actor_role text;
  v_actor_company uuid;
  v_requested text[];
  v_role_permissions jsonb;
begin
  -- Trusted server-side provisioning has no end-user JWT.
  if auth.uid() is null then return new; end if;
  if lower(btrim(coalesce(new.role,''))) in ('admin','owner') then return new; end if;

  select lower(btrim(coalesce(p.role,''))), p.company_id
    into v_actor_role, v_actor_company
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and coalesce(p.is_active,true)
    and not coalesce(p.is_deleted,false)
  order by p.created_at nulls last,p.id
  limit 1;

  if v_actor_company is null or v_actor_company <> new.company_id then
    raise exception 'Staff permission changes must remain inside the active company'
      using errcode='42501';
  end if;

  -- Owner is the highest authority within this tenant and may grant any
  -- permission shipped by the system, regardless of the Admin ceiling.
  if v_actor_role = 'owner' then return new; end if;

  if v_actor_role is distinct from 'admin' then
    raise exception 'Only the company Owner or an authorized Admin may manage Staff permissions'
      using errcode='42501';
  end if;

  if new.permissions is not null then
    v_requested := new.permissions;
  elsif new.role_id is not null then
    select r.permissions into v_role_permissions
    from public.roles r
    where r.id=new.role_id
      and (r.company_id=new.company_id or r.company_id is null);
    if jsonb_typeof(v_role_permissions)='array' then
      select coalesce(array_agg(value),array[]::text[])
        into v_requested
      from jsonb_array_elements_text(v_role_permissions) item(value);
    else
      v_requested := array[]::text[];
    end if;
  else
    v_requested := array[]::text[];
  end if;

  if not public.fn_admin_permission_ceiling_allows(v_requested) then
    raise exception 'Admin may grant Staff only permissions explicitly granted to that Admin and allowed by the Owner'
      using errcode='42501';
  end if;
  return new;
end;
$function$;

create or replace function public.fn_guard_role_template_shared_ceiling()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_actor_role text;
  v_actor_company uuid;
begin
  if auth.uid() is null or new.company_id is null then return new; end if;

  select lower(btrim(coalesce(p.role,''))),p.company_id
    into v_actor_role,v_actor_company
  from public.profiles p
  where p.auth_user_id=auth.uid()::text
    and coalesce(p.is_active,true)
    and not coalesce(p.is_deleted,false)
  order by p.created_at nulls last,p.id
  limit 1;

  if v_actor_company is null or v_actor_company<>new.company_id then
    raise exception 'Role templates must remain inside the active company'
      using errcode='42501';
  end if;

  -- Owner can create templates from the full system permission catalogue.
  if v_actor_role='owner' then return new; end if;

  if v_actor_role is distinct from 'admin' then
    raise exception 'Only Owner or an authorized Admin may manage Staff role templates'
      using errcode='42501';
  end if;

  if not public.fn_admin_role_permission_ceiling_allows(new.permissions) then
    raise exception 'Admin role templates cannot exceed the Admin individual grants or Owner ceiling'
      using errcode='42501';
  end if;
  return new;
end;
$function$;

commit;
