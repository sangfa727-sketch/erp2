\set ON_ERROR_STOP on
do $roles$
begin
  if not exists (select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname='anon') then create role anon nologin; end if;
end
$roles$;
create or replace function public.get_my_company_id()
returns uuid language sql stable as $fn$
 select nullif(current_setting('app.company_id',true),'')::uuid
$fn$;
create table public.shipments(
 id uuid primary key, company_id uuid not null, shipment_date date not null,
 carrier_name text, destination text, tracking_number text, status text not null,
 currency_code text, total_charge numeric(18,2)
);
alter table public.shipments enable row level security;
create policy shipments_company_select on public.shipments for select to authenticated
 using(company_id=public.get_my_company_id());
grant usage on schema public to authenticated,anon;
grant execute on function public.get_my_company_id() to authenticated;
grant select on public.shipments to authenticated;
insert into public.shipments(id,company_id,shipment_date,carrier_name,destination,tracking_number,status,currency_code,total_charge)
select ('40000000-0000-0000-0000-'||lpad(i::text,12,'0'))::uuid,
 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid,
 date '2026-01-01'+i, 'Carrier '||i, case when i%2=0 then 'Taunggyi' else 'Yangon' end,
 'TRACK-'||i, (array['pending','in_transit','delivered','cancelled'])[1+(i%4)],
 case when i%3=0 then 'USD' else 'MMK' end, i*10
from generate_series(1,63) g(i);
insert into public.shipments values
 ('50000000-0000-0000-0000-000000000001','bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','2026-12-01','Other tenant','Other','OTHER','pending','MMK',999);
