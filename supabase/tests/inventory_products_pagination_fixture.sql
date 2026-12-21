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
returns uuid
language sql
stable
as $function$
  select nullif(current_setting('app.company_id', true), '')::uuid
$function$;

create table public.products (
  id uuid primary key,
  company_id uuid not null,
  name text not null,
  sku text not null,
  stock_qty numeric,
  reorder_level numeric,
  selling_price numeric,
  base_cost numeric,
  landing_cost numeric,
  is_deleted boolean default false
);

alter table public.products enable row level security;
create policy products_company_select on public.products
for select to authenticated
using (
  company_id = public.get_my_company_id()
  and not coalesce(is_deleted, false)
);

grant usage on schema public to authenticated, anon;
grant execute on function public.get_my_company_id() to authenticated;
grant select on public.products to authenticated;

insert into public.products (id, company_id, name, sku, stock_qty, reorder_level, selling_price, base_cost, landing_cost, is_deleted)
select
  ('00000000-0000-0000-0000-' || lpad(i::text, 12, '0'))::uuid,
  'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid,
  'Product ' || lpad(i::text, 4, '0'),
  'SKU-' || lpad(i::text, 4, '0'),
  case when i in (2, 61) then 1 else 20 end,
  5,
  100,
  50,
  55,
  false
from generate_series(1, 63) as g(i);

insert into public.products (id, company_id, name, sku, stock_qty, reorder_level, is_deleted)
values
  ('00000000-0000-0000-0000-000000000101', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'Other tenant product', 'OTHER-1', 0, 5, false),
  ('00000000-0000-0000-0000-000000000102', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Deleted product', 'DEL-1', 0, 5, true);
