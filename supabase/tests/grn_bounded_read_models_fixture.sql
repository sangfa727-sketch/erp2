\set ON_ERROR_STOP on
do $roles$
begin
 if not exists(select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
 if not exists(select 1 from pg_roles where rolname='anon') then create role anon nologin; end if;
end $roles$;
create or replace function public.get_my_company_id() returns uuid language sql stable as $$
 select nullif(current_setting('app.company_id',true),'')::uuid
$$;
create table public.contacts(id uuid primary key,company_id uuid not null,contact_name text,contact_type text,is_deleted boolean default false);
create table public.products(id uuid primary key,company_id uuid not null,name text,unit text,is_deleted boolean default false);
create table public.purchases(
 id uuid primary key,company_id uuid not null,supplier_id uuid,po_no text,created_at timestamptz not null,
 is_received boolean not null default false,purchase_currency_code text
);
create table public.purchase_items(
 id uuid primary key,purchase_id uuid not null references public.purchases(id),product_id uuid not null,
 qty numeric not null,received_qty numeric not null default 0,unit_price numeric not null
);
create table public.grn(
 id uuid primary key,company_id uuid not null,grn_no text not null,supplier_id uuid,purchase_id uuid,
 received_date date not null,received_by text,vehicle_no text,carrier_name text,notes text,created_at timestamptz default now()
);
create table public.grn_items(
 id uuid primary key,grn_id uuid not null references public.grn(id),product_id uuid not null,
 purchase_item_id uuid,batch_no text,qty_received numeric not null,qty_good numeric not null,
 qty_damaged numeric not null,unit_cost numeric not null
);
alter table public.contacts enable row level security;
alter table public.products enable row level security;
alter table public.purchases enable row level security;
alter table public.purchase_items enable row level security;
alter table public.grn enable row level security;
alter table public.grn_items enable row level security;
create policy contacts_company_select on public.contacts for select to authenticated using(company_id=public.get_my_company_id());
create policy products_company_select on public.products for select to authenticated using(company_id=public.get_my_company_id());
create policy purchases_company_select on public.purchases for select to authenticated using(company_id=public.get_my_company_id());
create policy purchase_items_company_select on public.purchase_items for select to authenticated using(exists(select 1 from public.purchases p where p.id=purchase_id and p.company_id=public.get_my_company_id()));
create policy grn_company_select on public.grn for select to authenticated using(company_id=public.get_my_company_id());
create policy grn_items_company_select on public.grn_items for select to authenticated using(exists(select 1 from public.grn g where g.id=grn_id and g.company_id=public.get_my_company_id()));
grant usage on schema public to authenticated,anon;
grant execute on function public.get_my_company_id() to authenticated;
grant select on public.contacts,public.products,public.purchases,public.purchase_items,public.grn,public.grn_items to authenticated;

insert into public.contacts values
 ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','11111111-1111-1111-1111-111111111111','Supplier Alpha','Supplier',false),
 ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','22222222-2222-2222-2222-222222222222','Tenant B Supplier','Supplier',false);
insert into public.products values
 ('cccccccc-cccc-cccc-cccc-cccccccccccc','11111111-1111-1111-1111-111111111111','Goods A','ခု',false),
 ('dddddddd-dddd-dddd-dddd-dddddddddddd','22222222-2222-2222-2222-222222222222','Tenant B Goods','ခု',false);
insert into public.purchases(id,company_id,supplier_id,po_no,created_at,is_received,purchase_currency_code)
select ('30000000-0000-0000-0000-'||lpad(i::text,12,'0'))::uuid,
 '11111111-1111-1111-1111-111111111111','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
 'PO-'||lpad(i::text,4,'0'),timestamptz '2026-01-01 00:00:00+00'+i*interval '1 minute',false,'MMK'
from generate_series(1,63) g(i);
insert into public.purchase_items(id,purchase_id,product_id,qty,received_qty,unit_price)
select ('50000000-0000-0000-0000-'||lpad(i::text,12,'0'))::uuid,
 ('30000000-0000-0000-0000-'||lpad(i::text,12,'0'))::uuid,
 'cccccccc-cccc-cccc-cccc-cccccccccccc',10,2,100
from generate_series(1,63) g(i);
insert into public.grn(id,company_id,grn_no,supplier_id,purchase_id,received_date,received_by,vehicle_no,carrier_name,notes)
select ('90000000-0000-0000-0000-'||lpad(i::text,12,'0'))::uuid,
 '11111111-1111-1111-1111-111111111111','GRN-'||lpad(i::text,4,'0'),
 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
 ('30000000-0000-0000-0000-'||lpad(i::text,12,'0'))::uuid,
 date '2026-01-01'+i,'Runtime User','YGN-1234','Carrier A','fixture note'
from generate_series(1,63) g(i);
insert into public.grn_items(id,grn_id,product_id,purchase_item_id,batch_no,qty_received,qty_good,qty_damaged,unit_cost)
select ('60000000-0000-0000-0000-'||lpad(i::text,12,'0'))::uuid,
 ('90000000-0000-0000-0000-'||lpad(i::text,12,'0'))::uuid,
 'cccccccc-cccc-cccc-cccc-cccccccccccc',
 ('50000000-0000-0000-0000-'||lpad(i::text,12,'0'))::uuid,
 'BATCH-'||i,4,3,1,100
from generate_series(1,63) g(i);
insert into public.purchases values
 ('40000000-0000-0000-0000-000000000001','11111111-1111-1111-1111-111111111111',
 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','PO-FULL','2026-12-01',true,'MMK'),
 ('40000000-0000-0000-0000-000000000002','22222222-2222-2222-2222-222222222222',
 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','PO-TENANT-B','2026-12-02',false,'MMK');
insert into public.purchase_items values
 ('50000000-0000-0000-0000-000000000064','40000000-0000-0000-0000-000000000001','cccccccc-cccc-cccc-cccc-cccccccccccc',5,5,100),
 ('50000000-0000-0000-0000-000000000065','40000000-0000-0000-0000-000000000002','dddddddd-dddd-dddd-dddd-dddddddddddd',5,0,100);
