\set ON_ERROR_STOP on
do $roles$
begin
 if not exists(select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
 if not exists(select 1 from pg_roles where rolname='anon') then create role anon nologin; end if;
end $roles$;
create or replace function public.get_my_company_id() returns uuid language sql stable as $$
 select nullif(current_setting('app.company_id',true),'')::uuid
$$;

create or replace function public.fn_assert_manual_permission(p_permissions text[])
returns void language plpgsql stable as $function$
declare v_allowed text[] := string_to_array(coalesce(current_setting('test.permissions',true),'*'), ',');
begin
 if not ('*'=any(v_allowed) or exists(select 1 from unnest(p_permissions) p where p=any(v_allowed))) then
  raise exception 'Manual permission denied' using errcode='42501';
 end if;
end; $function$;

create table public.contacts(
 id uuid primary key, company_id uuid not null, contact_name text, contact_type text, phone text, current_balance numeric default 0, is_deleted boolean default false
);
create table public.products(
 id uuid primary key, company_id uuid not null, name text, unit text, selling_price numeric default 0, base_cost numeric default 0, stock_qty numeric default 0, is_deleted boolean default false
);
create table public.uom(name text primary key);
create table public.purchases(
 id uuid primary key, company_id uuid not null, supplier_id uuid, po_no text,
 created_at timestamptz not null, items_total numeric default 0, amount_paid numeric default 0,
 grand_total numeric default 0, is_received boolean default false, purchase_currency_code text
);
create table public.purchase_items(
 id uuid primary key, purchase_id uuid not null references public.purchases(id),
 product_id uuid, qty numeric not null, received_qty numeric default 0, unit_price numeric not null
);
create table public.grn_items(
 id uuid primary key, purchase_item_id uuid not null references public.purchase_items(id),
 qty_received numeric not null, qty_good numeric not null, qty_damaged numeric not null
);
create table public.grn(
 id uuid primary key, company_id uuid not null, grn_no text, received_date timestamptz not null default now(), supplier_id uuid, purchase_id uuid
);
create table public.grn_items_read_model(
 id uuid primary key, grn_id uuid not null references public.grn(id), product_id uuid
);
alter table public.purchases enable row level security;
alter table public.purchase_items enable row level security;
alter table public.grn_items enable row level security;
alter table public.grn enable row level security;
alter table public.grn_items_read_model enable row level security;
alter table public.contacts enable row level security;
alter table public.products enable row level security;
create policy purchases_company_select on public.purchases for select to authenticated using(company_id=public.get_my_company_id());
create policy purchase_items_company_select on public.purchase_items for select to authenticated using(exists(select 1 from public.purchases p where p.id=purchase_id and p.company_id=public.get_my_company_id()));
create policy grn_items_company_select on public.grn_items for select to authenticated using(exists(select 1 from public.purchase_items pi join public.purchases p on p.id=pi.purchase_id where pi.id=purchase_item_id and p.company_id=public.get_my_company_id()));
create policy grn_company_select on public.grn for select to authenticated using(company_id=public.get_my_company_id());
create policy grn_items_read_model_company_select on public.grn_items_read_model for select to authenticated using(exists(select 1 from public.grn g where g.id=grn_id and g.company_id=public.get_my_company_id()));
create policy contacts_company_select on public.contacts for select to authenticated using(company_id=public.get_my_company_id());
create policy products_company_select on public.products for select to authenticated using(company_id=public.get_my_company_id());
grant usage on schema public to authenticated,anon;
grant execute on function public.get_my_company_id() to authenticated;
grant select on public.purchases,public.purchase_items,public.grn_items,public.grn,public.grn_items_read_model,public.contacts,public.products,public.uom to authenticated;
insert into public.contacts(id,company_id,contact_name,contact_type,phone,current_balance,is_deleted) values
 ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','11111111-1111-1111-1111-111111111111','Supplier Alpha','Supplier','09123456789',250,false),
 ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','22222222-2222-2222-2222-222222222222','Other Supplier','Supplier','09999999999',0,false);
insert into public.products(id,company_id,name,unit,selling_price,base_cost,stock_qty,is_deleted) values
 ('cccccccc-cccc-cccc-cccc-cccccccccccc','11111111-1111-1111-1111-111111111111','Goods A','ခု',20,10,3,false);
insert into public.products(id,company_id,name,unit,selling_price,base_cost,stock_qty,is_deleted)
select ('70000000-0000-0000-0000-'||lpad(i::text,12,'0'))::uuid,
 '11111111-1111-1111-1111-111111111111','Product Bulk '||lpad(i::text,3,'0'),'ခု',20,10,3,false
from generate_series(1,60) g(i);
insert into public.products(id,company_id,name,unit,selling_price,base_cost,stock_qty,is_deleted)
values ('70000000-0000-0000-0000-000000000999','11111111-1111-1111-1111-111111111111','Deleted Product','ခု',20,10,3,true);
insert into public.contacts(id,company_id,contact_name,contact_type,phone,current_balance,is_deleted)
select ('80000000-0000-0000-0000-'||lpad(i::text,12,'0'))::uuid,
 '11111111-1111-1111-1111-111111111111','Supplier Bulk '||lpad(i::text,3,'0'),'Supplier','092000'||lpad(i::text,5,'0'),0,false
from generate_series(1,55) g(i);
insert into public.contacts(id,company_id,contact_name,contact_type,phone,current_balance,is_deleted)
values ('80000000-0000-0000-0000-000000000999','11111111-1111-1111-1111-111111111111','Deleted Supplier','Supplier','09000000000',0,true);
insert into public.uom(name) values ('ခု'),('ကီလို'),('ပုံး');
insert into public.purchases(id,company_id,supplier_id,po_no,created_at,items_total,amount_paid,grand_total,is_received,purchase_currency_code)
select ('30000000-0000-0000-0000-'||lpad(i::text,12,'0'))::uuid,
 '11111111-1111-1111-1111-111111111111'::uuid,
 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid,'PO-'||lpad(i::text,4,'0'),
 timestamptz '2026-01-01 00:00:00+00' + i*interval '1 minute',100,0,100,false,'MMK'
from generate_series(1,63) g(i);
insert into public.purchases(id,company_id,supplier_id,po_no,created_at,items_total,amount_paid,grand_total,is_received,purchase_currency_code)
values('40000000-0000-0000-0000-000000000001','22222222-2222-2222-2222-222222222222',
 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','PO-OTHER','2026-12-01',999,0,999,false,'MMK');
insert into public.purchase_items(id,purchase_id,product_id,qty,received_qty,unit_price)
values('50000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000063',
 'cccccccc-cccc-cccc-cccc-cccccccccccc',10,4,10);
insert into public.grn_items values
 ('60000000-0000-0000-0000-000000000001','50000000-0000-0000-0000-000000000001',4,3,1);
