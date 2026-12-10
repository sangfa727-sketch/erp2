-- Minimal PostgreSQL fixture for the Owner/Admin permission ceiling migration.
do $roles$
begin
  if not exists (select 1 from pg_roles where rolname='anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname='service_role') then create role service_role nologin; end if;
end
$roles$;

create schema if not exists auth;
create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;

create or replace function auth.uid()
returns uuid language sql stable as $fn$
  select nullif(current_setting('request.jwt.claim.sub', true),'')::uuid
$fn$;

grant usage on schema auth to authenticated, service_role;
grant execute on function auth.uid() to authenticated, service_role;

create table public.companies (
  id uuid primary key,
  name text not null,
  allow_price_edit boolean not null default false,
  allow_negative_stock boolean not null default false,
  is_active boolean not null default true,
  admin_permission_ceiling text[] not null default array[]::text[]
);

create table public.roles (
  id uuid primary key,
  company_id uuid,
  name text not null,
  permissions jsonb not null default '[]'::jsonb
);

create table public.profiles (
  id uuid primary key,
  company_id uuid not null,
  auth_user_id text,
  full_name text not null,
  role text not null,
  role_id uuid,
  permissions text[],
  login_pin text,
  is_active boolean default true,
  is_deleted boolean default false,
  created_at timestamptz default now()
);

create table public.support_conversations (id uuid primary key, company_id uuid not null);
create table public.support_messages (id uuid primary key, conversation_id uuid not null);
create table public.support_tickets (id uuid primary key, company_id uuid not null);
create table public.support_pending_orders (id uuid primary key, company_id uuid not null);

alter table public.profiles enable row level security;
alter table public.roles enable row level security;
alter table public.companies enable row level security;
alter table public.support_conversations enable row level security;
alter table public.support_messages enable row level security;
alter table public.support_tickets enable row level security;
alter table public.support_pending_orders enable row level security;

create or replace function public.current_company_id()
returns uuid language sql stable security definer set search_path=pg_catalog,public,pg_temp as $fn$
  select p.company_id from public.profiles p
  where p.auth_user_id=auth.uid()::text and coalesce(p.is_deleted,false)=false and coalesce(p.is_active,true)=true
  order by p.created_at nulls last,p.id limit 1
$fn$;
create or replace function public.get_my_company_id()
returns uuid language sql stable security definer set search_path=pg_catalog,public,pg_temp as $fn$
  select public.current_company_id()
$fn$;
create or replace function public.current_user_role()
returns text language sql stable security definer set search_path=pg_catalog,public,pg_temp as $fn$
  select p.role from public.profiles p
  where p.auth_user_id=auth.uid()::text and coalesce(p.is_deleted,false)=false and coalesce(p.is_active,true)=true
  order by p.created_at nulls last,p.id limit 1
$fn$;
create or replace function public.is_admin()
returns boolean language sql stable as $fn$
  select public.current_user_role()='Admin'
$fn$;
create or replace function public.fn_assert_manual_permission(p_required_permissions text[])
returns void language plpgsql security definer as $fn$
begin
  if not public.fn_has_manual_permission(p_required_permissions) then
    raise exception 'Permission denied' using errcode='42501';
  end if;
end
$fn$;

create policy profiles_select on public.profiles for select to authenticated
using (auth_user_id = auth.uid()::text or company_id = public.current_company_id());
create policy roles_select on public.roles for select to authenticated using (company_id is null or company_id = public.current_company_id());
create policy companies_select on public.companies for select to authenticated
using (id = public.current_company_id());

create or replace function public.rpc_staff_login_rate_limit(text[],integer,integer)
returns jsonb language sql security definer as $fn$ select '{"allowed":true}'::jsonb $fn$;
create or replace function public.rpc_reset_staff_login_rate_limit(text[])
returns void language plpgsql security definer as $fn$ begin return; end $fn$;

create or replace function public.verify_staff_pin(p_profile_id uuid,p_pin text)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,pg_temp as $fn$
declare
  v_profile record;
  v_login_pin text;
  v_role_lower text;
  v_permissions text[] := array[]::text[];
begin
  if auth.uid() is null or p_pin is null or length(p_pin) <> 4 or p_pin ~ '[^0-9]' then
    return jsonb_build_object('success',false);
  end if;
  select p.company_id,p.role,p.permissions as profile_permissions into v_profile
  from public.profiles p where p.id=p_profile_id and p.auth_user_id=auth.uid()::text
    and coalesce(p.is_active,true)=true and coalesce(p.is_deleted,false)=false;
  if not found then return jsonb_build_object('success',false); end if;
  select p.login_pin into v_login_pin from public.profiles p
  where p.id=p_profile_id and p.auth_user_id=auth.uid()::text;
  if v_login_pin is null then return jsonb_build_object('success',false); end if;
  if v_login_pin like '$2%' then
    if extensions.crypt(p_pin,v_login_pin) <> v_login_pin then
      return jsonb_build_object('success',false);
    end if;
  elsif v_login_pin <> p_pin then
    return jsonb_build_object('success',false);
  end if;
  v_role_lower := lower(btrim(coalesce(v_profile.role,'')));
  if v_role_lower in ('admin', 'owner') then
    v_permissions := array['all'];
  elsif v_profile.profile_permissions is not null then
    v_permissions := v_profile.profile_permissions;
  end if;
  return jsonb_build_object('success',true,'permissions',to_jsonb(v_permissions));
end
$fn$;
create or replace function public.set_staff_pin(p_profile_id uuid,p_pin text)
returns jsonb language plpgsql security definer as $fn$
begin return '{}'::jsonb; end
$fn$;

create or replace function public.rpc_reverse_pos_sale(p_request_id uuid,p_transaction_id uuid,p_reason text)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,pg_temp as $fn$
declare
  v_is_admin boolean := public.is_admin();
begin
  if not v_is_admin then raise exception 'Admin only reversal' using errcode='42501'; end if;
  return jsonb_build_object('status','REVERSED');
end
$fn$;

create or replace function public.rpc_reconcile_company_money_flow()
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,pg_temp as $fn$
begin
  if lower(coalesce(public.current_user_role(), '')) not in ('admin', 'owner') then
    raise exception 'Only a company admin can reconcile financial data' using errcode = '42501';
  end if;
  return '{}'::jsonb;
end
$fn$;

grant select,insert,update,delete on public.profiles,public.roles,public.companies,
  public.support_conversations,public.support_messages,public.support_tickets,
  public.support_pending_orders to authenticated;
grant execute on function public.set_staff_pin(uuid,text) to authenticated;
grant execute on function public.verify_staff_pin(uuid,text) to authenticated;
grant execute on function public.rpc_reverse_pos_sale(uuid,uuid,text) to authenticated;
grant execute on function public.rpc_reconcile_company_money_flow() to authenticated;

insert into public.companies(id,name) values
('10000000-0000-4000-8000-000000000001','Permission Fixture');
insert into public.profiles(id,company_id,auth_user_id,full_name,role,permissions,login_pin) values
('20000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001','Owner','Owner',array['all'],'1111'),
('20000000-0000-4000-8000-000000000002','10000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000002','Admin','Admin',array['pos','employees','settings','support_chat','support_tickets','support_orders'],'2222'),
('20000000-0000-4000-8000-000000000003','10000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000003','Staff','Sales',array['pos'],'3333'),
('20000000-0000-4000-8000-000000000004','10000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000004','Inactive Admin','Admin',null,'4444'),
('20000000-0000-4000-8000-000000000006','10000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000006','Second Staff','Sales',array['pos'],'8888');
update public.profiles set is_active=false where id='20000000-0000-4000-8000-000000000004';
insert into public.support_conversations(id,company_id) values
('40000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001');
insert into public.support_messages(id,conversation_id) values
('50000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000001');
insert into public.support_tickets(id,company_id) values
('60000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001');
insert into public.support_pending_orders(id,company_id) values
('70000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001');
 then
    return jsonb_build_object('success',false);
  end if;
  select p.company_id,p.role,p.permissions as profile_permissions into v_profile
  from public.profiles p where p.id=p_profile_id and p.auth_user_id=auth.uid()::text
    and coalesce(p.is_active,true)=true and coalesce(p.is_deleted,false)=false;
  if not found then return jsonb_build_object('success',false); end if;
  select p.login_pin into v_login_pin from public.profiles p
  where p.id=p_profile_id and p.auth_user_id=auth.uid()::text;
  if v_login_pin is null then return jsonb_build_object('success',false); end if;
  if v_login_pin like '$2%' then
    if extensions.crypt(p_pin,v_login_pin) <> v_login_pin then
      return jsonb_build_object('success',false);
    end if;
  elsif v_login_pin <> p_pin then
    return jsonb_build_object('success',false);
  end if;
  v_role_lower := lower(btrim(coalesce(v_profile.role,'')));
  if v_role_lower in ('admin', 'owner') then
    v_permissions := array['all'];
  elsif v_profile.profile_permissions is not null then
    v_permissions := v_profile.profile_permissions;
  end if;
  return jsonb_build_object('success',true,'permissions',to_jsonb(v_permissions));
end
$fn$;

create or replace function public.set_staff_pin(p_profile_id uuid,p_pin text)
returns jsonb language plpgsql security definer as $fn$
begin return '{}'::jsonb; end
$fn$;

create or replace function public.rpc_reverse_pos_sale(p_request_id uuid,p_transaction_id uuid,p_reason text)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,pg_temp as $fn$
declare
  v_is_admin boolean := public.is_admin();
begin
  if not v_is_admin then raise exception 'Admin only reversal' using errcode='42501'; end if;
  return jsonb_build_object('status','REVERSED');
end
$fn$;

create or replace function public.rpc_reconcile_company_money_flow()
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,pg_temp as $fn$
begin
  if lower(coalesce(public.current_user_role(), '')) not in ('admin', 'owner') then
    raise exception 'Only a company admin can reconcile financial data' using errcode = '42501';
  end if;
  return '{}'::jsonb;
end
$fn$;

grant select,insert,update,delete on public.profiles,public.roles,public.companies,
  public.support_conversations,public.support_messages,public.support_tickets,
  public.support_pending_orders to authenticated;
grant execute on function public.set_staff_pin(uuid,text) to authenticated;
grant execute on function public.verify_staff_pin(uuid,text) to authenticated;
grant execute on function public.rpc_reverse_pos_sale(uuid,uuid,text) to authenticated;
grant execute on function public.rpc_reconcile_company_money_flow() to authenticated;

insert into public.companies(id,name) values
('10000000-0000-4000-8000-000000000001','Permission Fixture');
insert into public.profiles(id,company_id,auth_user_id,full_name,role,permissions,login_pin) values
('20000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001','Owner','Owner',array['all'],'1111'),
('20000000-0000-4000-8000-000000000002','10000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000002','Admin','Admin',array['pos','employees','settings','support_chat','support_tickets','support_orders'],'2222'),
('20000000-0000-4000-8000-000000000003','10000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000003','Staff','Sales',array['pos'],'3333'),
('20000000-0000-4000-8000-000000000004','10000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000004','Inactive Admin','Admin',null,'4444'),
('20000000-0000-4000-8000-000000000006','10000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000006','Second Staff','Sales',array['pos'],'8888');
update public.profiles set is_active=false where id='20000000-0000-4000-8000-000000000004';
insert into public.support_conversations(id,company_id) values
('40000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001');
insert into public.support_messages(id,conversation_id) values
('50000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000001');
insert into public.support_tickets(id,company_id) values
('60000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001');
insert into public.support_pending_orders(id,company_id) values
('70000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001');
