-- Isolated PostgreSQL 17 runtime test for Company A/B tenant isolation.
-- This fixture mirrors the production current_company_id() trust boundary:
-- authenticated tenant context is derived from the active profile bound to auth.uid(),
-- never from app.current_company_id or a browser-supplied company UUID.

\set ON_ERROR_STOP on
begin;

create role anon nologin;
create role authenticated nologin;
create schema auth;

create or replace function auth.uid()
returns uuid language sql stable
as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;

create or replace function auth.jwt()
returns jsonb language sql stable
as $$ select coalesce(nullif(current_setting('request.jwt.claims', true), '')::jsonb, '{}'::jsonb) $$;

create table public.profiles (
  id uuid primary key,
  company_id uuid not null,
  auth_user_id text not null,
  is_active boolean default true,
  is_deleted boolean default false,
  created_at timestamptz default now()
);

create or replace function public.current_company_id()
returns uuid language sql stable security definer
set search_path = pg_catalog, public, pg_temp
as $$
  select case
    when auth.jwt() ->> 'role' = 'service_role'
      then nullif(current_setting('app.current_company_id', true), '')::uuid
    else (
      select p.company_id
      from public.profiles p
      where p.auth_user_id = auth.uid()::text
        and coalesce(p.is_deleted, false) = false
        and coalesce(p.is_active, true) = true
      order by p.created_at nulls last, p.id
      limit 1
    )
  end;
$$;

create or replace function public.get_my_company_id()
returns uuid language sql stable security definer
set search_path = pg_catalog, public, pg_temp
as $$ select public.current_company_id(); $$;

create table public.products (
  id uuid primary key, company_id uuid not null, name text not null
);
create table public.contacts (
  id uuid primary key, company_id uuid not null, contact_name text not null
);
create table public.transactions (
  id uuid primary key, company_id uuid not null, reference text not null
);
create table public.transaction_items (
  id uuid primary key, transaction_id uuid not null references public.transactions(id), description text not null
);
create table public.company_chart_of_accounts (
  id uuid primary key, company_id uuid not null, account_code text not null
);
create table public.ledger (
  id uuid primary key, company_id uuid not null, reference text not null
);

-- Company Registry and reporting view runtime coverage.
alter table public.profiles add column role text not null default 'staff';
create table public.companies (id uuid primary key, name text not null, allow_price_edit boolean not null default false);
insert into public.companies(id,name) values
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Company A'),
 ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','Company B');
create or replace function public.current_user_role()
returns text language sql stable security definer
set search_path = pg_catalog, public, pg_temp
as $$
  select p.role from public.profiles p
  where p.auth_user_id=auth.uid()::text
    and coalesce(p.is_deleted,false)=false and coalesce(p.is_active,true)=true
  order by p.created_at nulls last,p.id limit 1;
$$;
alter table public.companies enable row level security;
create policy companies_select on public.companies
for select to authenticated using (id = public.get_my_company_id());
create policy companies_update on public.companies
for update to authenticated
using (id = public.get_my_company_id() and lower(coalesce(public.current_user_role(),'')) in ('admin','owner'))
with check (id = public.get_my_company_id() and lower(coalesce(public.current_user_role(),'')) in ('admin','owner'));
create view public.v_ap_outstanding with (security_invoker = true)
as select company_id, reference from public.ledger;
grant select on public.companies, public.v_ap_outstanding to authenticated;
-- Table privileges are separate from RLS policies; grant UPDATE so the test
-- reaches the tenant/role policy instead of failing at the SQL privilege layer.
grant update on public.companies to authenticated;


grant usage on schema public, auth to authenticated;
grant execute on function auth.uid() to authenticated;
grant execute on function auth.jwt() to authenticated;
grant execute on function public.current_company_id() to authenticated;
grant execute on function public.get_my_company_id() to authenticated;

insert into public.profiles(id,company_id,auth_user_id) values
 ('a1000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','11111111-1111-4111-8111-111111111111'),
 ('b1000000-0000-4000-8000-000000000001','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','22222222-2222-4222-8222-222222222222'),
update public.profiles set role='owner'
where auth_user_id in ('11111111-1111-4111-8111-111111111111','22222222-2222-4222-8222-222222222222');
 ('a1000000-0000-4000-8000-000000000002','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','33333333-3333-4333-8333-333333333333'),
 ('b1000000-0000-4000-8000-000000000002','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','44444444-4444-4444-8444-444444444444');
update public.profiles set is_active=false where id='a1000000-0000-4000-8000-000000000002';
update public.profiles set is_deleted=true where id='b1000000-0000-4000-8000-000000000002';

insert into public.products values
 ('a2000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','A product'),
 ('b2000000-0000-4000-8000-000000000001','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','B product');
insert into public.contacts values
 ('a3000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','A contact'),
 ('b3000000-0000-4000-8000-000000000001','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','B contact');
insert into public.transactions values
 ('a4000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','A sale'),
 ('b4000000-0000-4000-8000-000000000001','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','B sale');
insert into public.transaction_items values
 ('a5000000-0000-4000-8000-000000000001','a4000000-0000-4000-8000-000000000001','A line'),
 ('b5000000-0000-4000-8000-000000000001','b4000000-0000-4000-8000-000000000001','B line');
insert into public.company_chart_of_accounts values
 ('a6000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','A-100'),
 ('b6000000-0000-4000-8000-000000000001','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','B-100');
insert into public.ledger values
 ('a7000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','A ledger entry'),
 ('b7000000-0000-4000-8000-000000000001','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','B ledger entry');

alter table public.products enable row level security;
alter table public.contacts enable row level security;
alter table public.transactions enable row level security;
alter table public.transaction_items enable row level security;
alter table public.company_chart_of_accounts enable row level security;
alter table public.ledger enable row level security;

create policy products_tenant on public.products for all to authenticated
using (company_id=public.get_my_company_id())
with check (company_id=public.get_my_company_id());
create policy contacts_tenant on public.contacts for all to authenticated
using (company_id=public.get_my_company_id())
with check (company_id=public.get_my_company_id());
create policy transactions_tenant on public.transactions for select to authenticated
using (company_id=public.get_my_company_id());
create policy transaction_items_tenant on public.transaction_items for select to authenticated
using (exists(select 1 from public.transactions t where t.id=transaction_id and t.company_id=public.get_my_company_id()));
create policy company_chart_tenant on public.company_chart_of_accounts for select to authenticated
using (company_id=public.get_my_company_id());
create policy ledger_tenant on public.ledger for select to authenticated
using (company_id=public.get_my_company_id());

grant select,insert,update,delete on public.products,public.contacts to authenticated;
grant select on public.transactions,public.transaction_items,public.company_chart_of_accounts,public.ledger to authenticated;

set local role authenticated;
select set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',true);
select set_config('request.jwt.claims','{"role":"authenticated","sub":"11111111-1111-4111-8111-111111111111"}',true);
-- A malicious browser-selected company context must not override the Auth-bound profile.
select set_config('app.current_company_id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',true);

do $test$
declare v_count integer; v_rows integer;
begin
  if public.current_company_id() <> 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::uuid then
    raise exception 'SECURITY: browser-selected company context overrode Auth-bound Company A';
  end if;
  select count(*) into v_count from public.products;
  if v_count <> 1 then raise exception 'TENANT: Company A product read returned % rows',v_count; end if;
  select count(*) into v_count from public.contacts;
  if v_count <> 1 then raise exception 'TENANT: Company A contact read returned % rows',v_count; end if;
  select count(*) into v_count from public.transactions;
  if v_count <> 1 then raise exception 'TENANT: Company A transaction read returned % rows',v_count; end if;
  select count(*) into v_count from public.transaction_items;
  if v_count <> 1 then raise exception 'TENANT: Company A transaction item read returned % rows',v_count; end if;
  select count(*) into v_count from public.company_chart_of_accounts;
  if v_count <> 1 then raise exception 'TENANT: Company A company chart read returned % rows',v_count; end if;
  select count(*) into v_count from public.ledger;
  if v_count <> 1 then raise exception 'TENANT: Company A financial report source read returned % rows',v_count; end if;

  select count(*) into v_count from public.companies;
  if v_count <> 1 then raise exception 'TENANT: Company Registry returned % rows for Company A',v_count; end if;
  if (select name from public.companies where id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa') <> 'Company A' then
    raise exception 'FUNCTIONAL: Company A Registry row missing';
  end if;
  select count(*) into v_count from public.v_ap_outstanding;
  if v_count <> 1 then raise exception 'TENANT: security-invoker AP report returned % rows for Company A',v_count; end if;
  update public.companies set name='Company A updated' where id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  get diagnostics v_rows=row_count;
  if v_rows <> 1 then raise exception 'FUNCTIONAL: Company A could not update own Registry row'; end if;
  update public.companies set name='tampered B' where id='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
  get diagnostics v_rows=row_count;
  if v_rows <> 0 then raise exception 'TENANT: Company A updated Company B Registry row'; end if;


  update public.products set name='A updated' where id='a2000000-0000-4000-8000-000000000001';
  get diagnostics v_rows=row_count;
  if v_rows <> 1 then raise exception 'FUNCTIONAL: Company A could not update own product'; end if;
  update public.products set name='tampered' where id='b2000000-0000-4000-8000-000000000001';
  get diagnostics v_rows=row_count;
  if v_rows <> 0 then raise exception 'TENANT: Company A updated Company B product'; end if;

  begin
    insert into public.contacts(id,company_id,contact_name)
    values('a3000000-0000-4000-8000-000000000099','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','forged B contact');
    raise exception 'TENANT: Company A inserted a Company B contact';
  exception when insufficient_privilege then null;
  end;

  begin
    update public.transactions set reference='tampered' where id='b4000000-0000-4000-8000-000000000001';
    raise exception 'SECURITY: authenticated client directly updated a transaction';
  exception when insufficient_privilege then null;
  end;

  begin
    insert into public.transaction_items(id,transaction_id,description)
    values('a5000000-0000-4000-8000-000000000099','b4000000-0000-4000-8000-000000000001','forged B line');
    raise exception 'SECURITY: authenticated client directly inserted a transaction item';
  exception when insufficient_privilege then null;
  end;

  begin
    insert into public.company_chart_of_accounts(id,company_id,account_code)
    values('a6000000-0000-4000-8000-000000000099','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','B-999');
    raise exception 'SECURITY: authenticated client directly inserted a company chart record';
  exception when insufficient_privilege then null;
  end;

  begin
    insert into public.ledger(id,company_id,reference)
    values('a7000000-0000-4000-8000-000000000099','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','forged ledger');
    raise exception 'SECURITY: authenticated client directly inserted a ledger row';
  exception when insufficient_privilege then null;
  end;
end;
$test$;

reset role;
-- Inactive/deleted Auth profiles must not resolve a company context.
select set_config('request.jwt.claim.sub','33333333-3333-4333-8333-333333333333',true);
select set_config('request.jwt.claims','{"role":"authenticated","sub":"33333333-3333-4333-8333-333333333333"}',true);
do $inactive$
begin
  if public.current_company_id() is not null then
    raise exception 'SECURITY: inactive profile resolved a company context';
  end if;
end;
$inactive$;
select set_config('request.jwt.claim.sub','44444444-4444-4444-8444-444444444444',true);
select set_config('request.jwt.claims','{"role":"authenticated","sub":"44444444-4444-4444-8444-444444444444"}',true);
do $deleted$
begin
  if public.current_company_id() is not null then
    raise exception 'SECURITY: deleted profile resolved a company context';
  end if;
end;
$deleted$;

rollback;
