\set ON_ERROR_STOP on

do $roles$
begin
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then
    create role authenticated nologin;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'anon') then
    create role anon nologin;
  end if;
end
$roles$;

create or replace function public.get_my_company_id()
returns uuid language sql stable
as $function$
  select nullif(current_setting('app.company_id', true), '')::uuid
$function$;

create table public.contacts (
  id uuid primary key,
  company_id uuid not null,
  contact_type text not null,
  contact_name text not null,
  phone text,
  address text,
  current_balance numeric default 0,
  credit_limit numeric default 0,
  credit_days integer default 0,
  internal_remarks text,
  is_blacklisted boolean default false,
  is_deleted boolean default false
);

alter table public.contacts enable row level security;
create policy contacts_company_select on public.contacts
for select to authenticated
using (company_id = public.get_my_company_id() and not coalesce(is_deleted, false));

grant usage on schema public to authenticated, anon;
grant execute on function public.get_my_company_id() to authenticated;
grant select on public.contacts to authenticated;

insert into public.contacts (
  id, company_id, contact_type, contact_name, phone, current_balance,
  credit_limit, credit_days, internal_remarks, is_blacklisted, is_deleted
)
select
  ('10000000-0000-0000-0000-' || lpad(i::text, 12, '0'))::uuid,
  'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid,
  'Supplier',
  'Supplier ' || lpad(i::text, 4, '0'),
  'PHONE-' || lpad(i::text, 4, '0'),
  case when i % 3 = 0 then 100 else -10 end,
  5000, 30, 'supplier note',
  i % 5 = 0, false
from generate_series(1, 63) as g(i);

insert into public.contacts (
  id, company_id, contact_type, contact_name, phone, current_balance,
  credit_limit, credit_days, internal_remarks, is_blacklisted, is_deleted
)
select
  ('20000000-0000-0000-0000-' || lpad(i::text, 12, '0'))::uuid,
  'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid,
  'Customer',
  'Customer ' || lpad(i::text, 4, '0'),
  'CUST-' || lpad(i::text, 4, '0'),
  case when i % 3 = 0 then 100 else 0 end,
  2500, 14, 'customer note',
  i % 4 = 0, false
from generate_series(1, 63) as g(i);

insert into public.contacts (id, company_id, contact_type, contact_name, phone, current_balance, is_deleted)
values
  ('30000000-0000-0000-0000-000000000001', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'Supplier', 'Other tenant', 'OTHER', 999, false),
  ('30000000-0000-0000-0000-000000000002', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Supplier', 'Deleted supplier', 'DELETED', 999, true);
