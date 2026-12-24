-- Disposable PostgreSQL 17 fixture for immutable Purchase reconciliation annotations.
do $roles$
begin
  if not exists(select 1 from pg_roles where rolname='anon') then create role anon nologin; end if;
  if not exists(select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
  if not exists(select 1 from pg_roles where rolname='service_role') then create role service_role nologin; end if;
end
$roles$;
create schema if not exists auth;
create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;
create or replace function auth.uid()
returns uuid language sql stable
as $$ select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;

create table public.companies(id uuid primary key);
create table public.profiles(
  id uuid primary key, company_id uuid not null, auth_user_id text, full_name text,
  role text not null default 'staff', is_active boolean default true,
  is_deleted boolean default false, created_at timestamptz default now()
);
create table public.purchases(id uuid primary key, company_id uuid not null, po_no text not null);
create table public.ledger(
  id uuid primary key, company_id uuid not null, ref_id uuid,
  entry_group_id uuid, debit numeric default 0, credit numeric default 0
);
create table public.audit_events(
  id uuid primary key default gen_random_uuid(), company_id uuid not null,
  user_id uuid, request_id uuid, event_name text not null,
  payload_json jsonb not null default '{}', created_at timestamptz not null default now()
);
create or replace function public.current_company_id()
returns uuid language sql stable security definer
set search_path=pg_catalog,public,pg_temp
as $$ select nullif(current_setting('test.company_id',true),'')::uuid $$;
create or replace function public.fn_has_manual_permission(p_required_permissions text[])
returns boolean language sql stable security definer
set search_path=pg_catalog,public,pg_temp
as $$
  select coalesce(string_to_array(current_setting('test.permissions',true),','),array[]::text[]) @> p_required_permissions
$$;

-- Minimal function-definition fixture for the Admin permission allow-list patch.
create or replace function public.rpc_owner_set_admin_permissions(p_profile_id uuid,p_permissions text[])
returns jsonb language plpgsql
as $function$
declare
  v_allowed text[] := array['support_contacts']::text[];
begin
  return jsonb_build_object('profile_id',p_profile_id,'permissions',v_allowed);
end;
$function$;

insert into public.companies values
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'),
 ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb');
insert into public.profiles(id,company_id,auth_user_id,full_name,role) values
 ('10000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','90000000-0000-4000-8000-000000000001','Preparer One','staff'),
 ('10000000-0000-4000-8000-000000000002','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','90000000-0000-4000-8000-000000000002','Reviewer Two','staff'),
 ('20000000-0000-4000-8000-000000000001','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','90000000-0000-4000-8000-000000000003','Tenant B User','staff');
insert into public.purchases(id,company_id,po_no) values
 ('30000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','PO-000012'),
 ('30000000-0000-4000-8000-000000000002','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','PO-OTHER');
insert into public.ledger(id,company_id,ref_id,entry_group_id,debit,credit) values
 ('40000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','30000000-0000-4000-8000-000000000001','50000000-0000-4000-8000-000000000001',300000,0),
 ('40000000-0000-4000-8000-000000000002','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','30000000-0000-4000-8000-000000000001','50000000-0000-4000-8000-000000000001',0,300000),
 ('40000000-0000-4000-8000-000000000003','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','30000000-0000-4000-8000-000000000001','50000000-0000-4000-8000-000000000002',300000,0),
 ('40000000-0000-4000-8000-000000000004','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','30000000-0000-4000-8000-000000000001','50000000-0000-4000-8000-000000000002',0,300000),
 ('40000000-0000-4000-8000-000000000005','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','30000000-0000-4000-8000-000000000001','50000000-0000-4000-8000-000000000003',0,300000),
 ('40000000-0000-4000-8000-000000000006','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','30000000-0000-4000-8000-000000000001','50000000-0000-4000-8000-000000000004',300000,0),
 ('40000000-0000-4000-8000-000000000007','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','30000000-0000-4000-8000-000000000001','50000000-0000-4000-8000-000000000004',0,0);
insert into public.ledger(id,company_id,ref_id,entry_group_id,debit,credit) values
 ('40000000-0000-4000-8000-000000000008','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','30000000-0000-4000-8000-000000000001',null,0,0);
