create schema if not exists extensions;
\set ON_ERROR_STOP on
do $roles$
begin
 if not exists(select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
 if not exists(select 1 from pg_roles where rolname='anon') then create role anon nologin; end if;
end $roles$;
create or replace function public.get_my_company_id() returns uuid language sql stable as $$
 select nullif(current_setting('app.company_id',true),'')::uuid
$$;
create or replace function public.fn_assert_manual_permission(p_required_permissions text[])
returns void language plpgsql stable as $$
begin
 if not (p_required_permissions <@ string_to_array(coalesce(current_setting('app.permissions',true),''),',')) then
   raise exception 'Manual permission denied' using errcode='42501';
 end if;
end $$;
create table public.contacts(id uuid primary key,company_id uuid not null,contact_name text,contact_type text not null default 'Customer',is_deleted boolean not null default false);
create table public.bank_accounts(id uuid primary key,company_id uuid not null,account_name text,is_active boolean not null default true,is_deleted boolean not null default false);
create table public.sales_returns(id uuid primary key,company_id uuid not null,original_transaction_id uuid,customer_id uuid,bank_account_id uuid,total_amount numeric not null,refund_method text not null,created_at timestamptz not null);
alter table public.contacts enable row level security;
alter table public.bank_accounts enable row level security;
alter table public.sales_returns enable row level security;
create policy contacts_company_read on public.contacts for select to authenticated using(company_id=public.get_my_company_id());
create policy banks_company_read on public.bank_accounts for select to authenticated using(company_id=public.get_my_company_id());
create policy returns_company_read on public.sales_returns for select to authenticated using(company_id=public.get_my_company_id() and 'sales_return'=any(string_to_array(coalesce(current_setting('app.permissions',true),''),',')));
grant usage on schema public to authenticated,anon;
grant execute on function public.get_my_company_id(),public.fn_assert_manual_permission(text[]) to authenticated;
grant select on public.contacts,public.bank_accounts,public.sales_returns to authenticated;
insert into public.contacts(id,company_id,contact_name,contact_type,is_deleted) values
 ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','11111111-1111-1111-1111-111111111111','Customer Alpha','Customer',false),
 ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','22222222-2222-2222-2222-222222222222','Tenant B Customer','Customer',false);
insert into public.bank_accounts(id,company_id,account_name,is_active,is_deleted) values
 ('cccccccc-cccc-cccc-cccc-cccccccccccc','11111111-1111-1111-1111-111111111111','Main Cash',true,false),
 ('dddddddd-dddd-dddd-dddd-dddddddddddd','22222222-2222-2222-2222-222222222222','Tenant B Bank',true,false);
insert into public.contacts(id,company_id,contact_name,contact_type,is_deleted)
select ('71000000-0000-0000-0000-'||lpad(i::text,12,'0'))::uuid,
 '11111111-1111-1111-1111-111111111111','Lookup Customer '||lpad(i::text,3,'0'),'Customer',false
from generate_series(1,55) g(i);
insert into public.contacts(id,company_id,contact_name,contact_type,is_deleted) values
 ('73000000-0000-0000-0000-000000000001','11111111-1111-1111-1111-111111111111','Inactive Deleted Customer','Customer',true),
 ('73000000-0000-0000-0000-000000000002','11111111-1111-1111-1111-111111111111','Supplier Not Customer','Supplier',false);
insert into public.bank_accounts(id,company_id,account_name,is_active,is_deleted) values
 ('74000000-0000-0000-0000-000000000001','11111111-1111-1111-1111-111111111111','Inactive Bank',false,false),
 ('74000000-0000-0000-0000-000000000002','11111111-1111-1111-1111-111111111111','Deleted Bank',true,true);
insert into public.bank_accounts(id,company_id,account_name,is_active,is_deleted)
select ('72000000-0000-0000-0000-'||lpad(i::text,12,'0'))::uuid,
 '11111111-1111-1111-1111-111111111111','Reserve Cash '||lpad(i::text,3,'0'),true,false
from generate_series(1,55) g(i);
insert into public.sales_returns(id,company_id,original_transaction_id,customer_id,bank_account_id,total_amount,refund_method,created_at)
select ('90000000-0000-0000-0000-'||lpad(i::text,12,'0'))::uuid,'11111111-1111-1111-1111-111111111111',
 ('80000000-0000-0000-0000-'||lpad(i::text,12,'0'))::uuid,'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','cccccccc-cccc-cccc-cccc-cccccccccccc',
 i*100,'cash',timestamptz '2026-01-01 00:00:00+00'+i*interval '1 minute'
from generate_series(1,63) g(i);
insert into public.sales_returns(id,company_id,original_transaction_id,customer_id,bank_account_id,total_amount,refund_method,created_at)
values('90000000-0000-0000-0000-000000000999','22222222-2222-2222-2222-222222222222',null,'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','dddddddd-dddd-dddd-dddd-dddddddddddd',999,'cash',now());
