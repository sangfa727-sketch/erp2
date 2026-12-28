\set ON_ERROR_STOP on

do $roles$
begin
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'service_role') then create role service_role nologin; end if;
end
$roles$;

create schema if not exists auth;
create or replace function auth.uid()
returns uuid language sql stable
as $fn$ select nullif(current_setting('app.user_id', true), '')::uuid $fn$;

create or replace function public.current_company_id()
returns uuid language sql stable
as $fn$ select nullif(current_setting('app.company_id', true), '')::uuid $fn$;
create or replace function public.get_my_company_id()
returns uuid language sql stable
as $fn$ select public.current_company_id() $fn$;

create or replace function public.fn_has_manual_permission(p_required_permissions text[])
returns boolean language sql stable
as $fn$
  select coalesce(current_setting('app.permissions', true), '') = 'all'
    or exists (
      select 1 from unnest(coalesce(p_required_permissions, array[]::text[])) p
      where p = any(string_to_array(coalesce(current_setting('app.permissions', true), ''), ','))
    )
$fn$;

create or replace function public.fn_assert_manual_permission(p_required_permissions text[])
returns void language plpgsql stable
as $fn$
begin
  if not public.fn_has_manual_permission(p_required_permissions) then
    raise exception 'Permission denied' using errcode = '42501';
  end if;
end
$fn$;

create table public.products (
  id uuid primary key, company_id uuid not null, name text not null, unit text,
  sku text, stock_qty numeric, selling_price numeric, base_cost numeric,
  is_deleted boolean default false
);
create table public.contacts (
  id uuid primary key, company_id uuid not null, contact_name text not null,
  contact_type text not null, is_deleted boolean default false, internal_remarks text
);
create table public.purchases (
  id uuid primary key, company_id uuid not null, po_no text not null,
  is_received boolean default false, created_at timestamptz default now()
);
create table public.purchase_items (
  id uuid primary key, purchase_id uuid not null, product_id uuid,
  qty numeric default 1, received_qty numeric default 0
);
create table public.transactions (
  id uuid primary key, company_id uuid not null, trans_no text not null,
  is_posted boolean default true, created_at timestamptz default now()
);
create table public.transaction_items (
  id uuid primary key, transaction_id uuid not null
);
create table public.shipments (id uuid primary key, company_id uuid not null);
create table public.damaged_stock (id uuid primary key, company_id uuid not null);
create table public.damage_inventory (id uuid primary key, company_id uuid not null);
create table public.employees (id uuid primary key, company_id uuid not null, full_name text, base_salary numeric);
create table public.grn (
  id uuid primary key, company_id uuid not null, grn_no text not null,
  supplier_id uuid, purchase_id uuid, received_date timestamptz default now()
);
create table public.grn_items (
  id uuid primary key, grn_id uuid not null, product_id uuid, qty_received numeric default 1
);

grant usage on schema public, auth to authenticated, anon;
grant execute on function auth.uid(), public.current_company_id(), public.get_my_company_id(),
  public.fn_has_manual_permission(text[]), public.fn_assert_manual_permission(text[])
to authenticated;
grant select, insert, update, delete on public.contacts to authenticated;
grant select on public.products, public.contacts, public.purchases, public.purchase_items,
  public.transactions, public.transaction_items, public.shipments, public.damaged_stock,
  public.damage_inventory, public.employees, public.grn, public.grn_items to authenticated;
grant select on public.products, public.contacts, public.purchases, public.purchase_items to anon;
grant select (base_cost) on public.products to anon;
grant select (internal_remarks) on public.contacts to anon;
grant select (qty) on public.purchase_items to anon;
grant select (id) on public.damage_inventory to anon;
grant select (base_salary) on public.employees to anon;
grant insert (full_name, base_salary) on public.employees to anon;
grant update (base_salary) on public.employees to anon;

do $rls$
declare t text;
begin
  foreach t in array array['products','contacts','purchases','purchase_items','transactions',
    'transaction_items','shipments','damaged_stock','damage_inventory','employees'] loop
    execute format('alter table public.%I enable row level security', t);
    if t in ('products','contacts') then
      execute format('create policy %I on public.%I for select to public using (company_id = public.get_my_company_id())',
        t || '_legacy_select', t);
    elsif t = 'purchase_items' then
      execute format('create policy %I on public.%I for select to authenticated using (exists (select 1 from public.purchases p where p.id = purchase_items.purchase_id and p.company_id = public.get_my_company_id()))',
        t || '_legacy_select', t);
    elsif t = 'transaction_items' then
      execute format('create policy %I on public.%I for select to authenticated using (exists (select 1 from public.transactions tx where tx.id = transaction_items.transaction_id and tx.company_id = public.get_my_company_id()))',
        t || '_legacy_select', t);
    else
      execute format('create policy %I on public.%I for select to authenticated using (company_id = public.get_my_company_id())',
        t || '_legacy_select', t);
    end if;
  end loop;
end
$rls$;

insert into public.products(id,company_id,name,unit,sku,stock_qty,selling_price,base_cost)
select ('00000000-0000-0000-0000-'||lpad(i::text,12,'0'))::uuid,
  'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','Product '||lpad(i::text,4,'0'),'pcs',
  'SKU-'||lpad(i::text,4,'0'),20,100,50
from generate_series(1,63) g(i);
insert into public.products(id,company_id,name,unit,sku,stock_qty,selling_price,base_cost)
values ('00000000-0000-0000-0000-000000000201','bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','Other tenant product','pcs','OTHER-1',1,100,50);
insert into public.products(id,company_id,name,unit,sku,stock_qty,selling_price,base_cost,is_deleted)
values ('00000000-0000-0000-0000-000000000202','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','Deleted product','pcs','DEL-1',1,100,50,true);

insert into public.contacts(id,company_id,contact_name,contact_type,is_deleted) values
('10000000-0000-0000-0000-000000000001','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','POS Customer','Customer',false),
('10000000-0000-0000-0000-000000000002','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','GRN Supplier','Supplier',false),
('10000000-0000-0000-0000-000000000003','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','Deleted Supplier','Supplier',true),
('10000000-0000-0000-0000-000000000004','bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','Other tenant Both','Both',false),
('10000000-0000-0000-0000-000000000005','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','Shared Both Contact','Both',false),
('10000000-0000-0000-0000-000000000006','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','Shared Both Contact To Delete','Both',false);
insert into public.purchases(id,company_id,po_no,is_received)
values ('20000000-0000-0000-0000-000000000001','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','PO-001',false);
insert into public.purchase_items(id,purchase_id,product_id,qty,received_qty)
values ('30000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000001',1,0);
insert into public.transactions(id,company_id,trans_no,is_posted)
values ('40000000-0000-0000-0000-000000000001','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','TR-001',true);
insert into public.transaction_items(id,transaction_id)
values ('41000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-000000000001');
insert into public.shipments(id,company_id) values ('42000000-0000-0000-0000-000000000001','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa');
insert into public.damaged_stock(id,company_id) values ('43000000-0000-0000-0000-000000000001','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa');
insert into public.damage_inventory(id,company_id) values ('44000000-0000-0000-0000-000000000001','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa');
insert into public.employees(id,company_id) values ('45000000-0000-0000-0000-000000000001','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa');
insert into public.grn(id,company_id,grn_no,supplier_id,purchase_id)
values ('50000000-0000-0000-0000-000000000001','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','GRN-001',
'10000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-000000000001');
insert into public.grn(id,company_id,grn_no,supplier_id,purchase_id,received_date)
values ('50000000-0000-0000-0000-000000000002','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','GRN-DELETED',
'10000000-0000-0000-0000-000000000003',null,now() + interval '1 second');
insert into public.grn_items(id,grn_id,product_id,qty_received)
values
('60000000-0000-0000-0000-000000000001','50000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000001',1),
('60000000-0000-0000-0000-000000000002','50000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000202',1);
