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
 id uuid primary key, company_id uuid not null, ref_type text, ref_id uuid,
 shipment_date date not null, carrier_type text, carrier_name text, vehicle_number text,
 tracking_number text, origin text, destination text, charge_type text not null,
 charge_rate numeric not null, quantity numeric, weight_kg numeric, notes text,
 status text not null, currency_code text,
 total_charge numeric(18,2) generated always as (
   case charge_type when 'fixed' then charge_rate
     when 'per_unit' then charge_rate*quantity
     when 'per_weight' then charge_rate*weight_kg end
 ) stored
);
alter table public.shipments enable row level security;
create policy shipments_company_select on public.shipments for select to authenticated
 using(company_id=public.get_my_company_id());
grant usage on schema public to authenticated,anon;
grant execute on function public.get_my_company_id() to authenticated;
grant select on public.shipments to authenticated;
insert into public.shipments(id,company_id,ref_type,shipment_date,carrier_type,carrier_name,destination,charge_type,charge_rate,status,currency_code)
select ('40000000-0000-0000-0000-'||lpad(i::text,12,'0'))::uuid,
 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid,'standalone',
 date '2026-01-01'+i,'road','Carrier '||i,
 case when i%2=0 then 'Taunggyi' else 'Yangon' end,
 'fixed',i*10,(array['pending','in_transit','delivered','cancelled'])[1+(i%4)],
 case when i%3=0 then 'USD' else 'MMK' end
from generate_series(1,63) g(i);
insert into public.shipments(id,company_id,ref_type,shipment_date,carrier_type,carrier_name,destination,charge_type,charge_rate,status,currency_code)
values('50000000-0000-0000-0000-000000000001','bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','standalone','2026-12-01','road','Other tenant','Other','fixed',999,'pending','MMK');
