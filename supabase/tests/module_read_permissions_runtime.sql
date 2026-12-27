\set ON_ERROR_STOP on
begin;
select set_config('app.user_id','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',true);
select set_config('app.company_id','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',true);
set local role authenticated;

-- POS Cashier: POS product and customer references work; unrelated module tables do not.
select set_config('app.permissions','pos,customers,products',true);
do $tests$
declare n integer; v jsonb;
begin
  select count(*) into n from public.products;
  if n <> 63 then raise exception 'POS product reference access failed: %', n; end if;
  select count(*) into n from public.contacts where contact_type='Customer';
  if n <> 1 then raise exception 'POS customer reference access failed: %', n; end if;
  select count(*) into n from public.contacts where contact_type='Supplier';
  if n <> 0 then raise exception 'POS Cashier can read Supplier contacts'; end if;
  select count(*) into n from public.purchases;
  if n <> 0 then raise exception 'POS Cashier can read Purchases'; end if;
  select count(*) into n from public.purchase_items;
  if n <> 0 then raise exception 'POS Cashier can read Purchase Items'; end if;
  select count(*) into n from public.transactions;
  if n <> 0 then raise exception 'POS Cashier can read Transactions'; end if;
  select count(*) into n from public.transaction_items;
  if n <> 0 then raise exception 'POS Cashier can read Transaction Items'; end if;
  select count(*) into n from public.shipments;
  if n <> 0 then raise exception 'POS Cashier can read Shipments'; end if;
  select count(*) into n from public.damaged_stock;
  if n <> 0 then raise exception 'POS Cashier can read Damaged Stock'; end if;
  select count(*) into n from public.damage_inventory;
  if n <> 0 then raise exception 'POS Cashier can read Damage Inventory'; end if;
  select count(*) into n from public.employees;
  if n <> 0 then raise exception 'POS Cashier can read Employees'; end if;
  v := public.rpc_pos_products_search_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','',1,50,false);
  if jsonb_array_length(v->'products') <> 50 then raise exception 'POS product search RPC failed'; end if;
  begin
    perform public.rpc_grn_page_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','',1,50);
    raise exception 'POS-only Cashier was allowed to call GRN history';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.rpc_shipment_transaction_lookup_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',200);
    raise exception 'POS-only Cashier was allowed to call Shipment transaction lookup';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.rpc_shipment_purchase_lookup_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',200);
    raise exception 'POS-only Cashier was allowed to call Shipment purchase lookup';
  exception when insufficient_privilege then null;
  end;
end
$tests$;

-- POS product search RPC is independently permission-guarded, not just UI-gated.
select set_config('app.permissions','customers',true);
do $denied$
begin
  begin
    perform public.rpc_pos_products_search_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','',1,50,false);
    raise exception 'POS product search accepted a user without POS permission';
  exception when insufficient_privilege then null;
  end;
end
$denied$;

-- Cashier mgmg has reports/sales_return/GRN but no Purchases permission.
select set_config('app.permissions','pos,customers,reports,sales_return,expenses,grn,dashboard',true);
do $cashier_mgmg$
declare n integer; v jsonb;
begin
  select count(*) into n from public.transactions;
  if n <> 1 then raise exception 'Cashier mgmg Reports transaction read failed'; end if;
  select count(*) into n from public.transaction_items;
  if n <> 1 then raise exception 'Cashier mgmg Reports transaction item read failed'; end if;
  select count(*) into n from public.purchases;
  if n <> 0 then raise exception 'Cashier mgmg can read Purchases without permission'; end if;
  select count(*) into n from public.purchase_items;
  if n <> 0 then raise exception 'Cashier mgmg can read Purchase Items without permission'; end if;
  select count(*) into n from public.contacts where contact_type='Supplier';
  if n <> 0 then raise exception 'Cashier mgmg can read Supplier contacts without permission'; end if;
  v := public.rpc_grn_page_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','',1,50);
  if jsonb_array_length(v->'grns') <> 2 then raise exception 'Cashier mgmg GRN history access failed'; end if;
end
$cashier_mgmg$;

-- GRN-only Cashier can use GRN and see only its bounded PO/supplier/product projection.
select set_config('app.permissions','grn',true);
do $grn$
declare n integer; v jsonb;
begin
  select count(*) into n from public.products;
  if n <> 0 then raise exception 'GRN-only user can read the full Products table'; end if;
  select count(*) into n from public.contacts where contact_type='Supplier';
  if n <> 0 then raise exception 'GRN-only user can read full Supplier contacts'; end if;
  select count(*) into n from public.purchases;
  if n <> 0 then raise exception 'GRN-only user can read full Purchases table'; end if;
  v := public.rpc_grn_page_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','',1,50);
  if jsonb_array_length(v->'grns') <> 2
     or v->'grns'->1->'purchase'->>'po_no' <> 'PO-001'
     or v->'grns'->1->'supplier'->>'contact_name' <> 'GRN Supplier'
     or v->'grns'->1->'items'->0->'product'->>'name' <> 'Product 0001' then
    raise exception 'GRN bounded display projection failed: %', v;
  end if;
  if v->'grns'->0->>'grn_no' <> 'GRN-DELETED'
     or v->'grns'->0->'supplier' is distinct from 'null'::jsonb
     or v->'grns'->0->'items'->0->'product' is distinct from 'null'::jsonb then
    raise exception 'GRN projection exposed a soft-deleted supplier or product: %', v;
  end if;
  v := public.rpc_grn_page_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','Deleted Supplier',1,50);
  if (v->>'total_count')::integer <> 0 or jsonb_array_length(v->'grns') <> 0 then
    raise exception 'GRN search exposed a soft-deleted supplier';
  end if;
end
$grn$;

-- Shipments-only Cashier receives narrow transaction and PO references, not base tables.
select set_config('app.permissions','shipments',true);
do $shipments$
declare n integer; v_id uuid; v_no text;
begin
  select count(*) into n from public.shipments;
  if n <> 1 then raise exception 'Shipments permission should expose shipment records'; end if;
  select count(*) into n from public.transactions;
  if n <> 0 then raise exception 'Shipments-only user can read Transactions table'; end if;
  select count(*) into n from public.purchases;
  if n <> 0 then raise exception 'Shipments-only user can read Purchases table'; end if;
  select l.id,l.trans_no into v_id,v_no
  from public.rpc_shipment_transaction_lookup_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',200) l;
  if v_id is distinct from '40000000-0000-0000-0000-000000000001'::uuid or v_no <> 'TR-001' then
    raise exception 'Shipment transaction reference RPC failed';
  end if;
  select l.id,l.po_no into v_id,v_no
  from public.rpc_shipment_purchase_lookup_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',200) l;
  if v_id is distinct from '20000000-0000-0000-0000-000000000001'::uuid or v_no <> 'PO-001' then
    raise exception 'Shipment purchase reference RPC failed';
  end if;
end
$shipments$;

-- Purchases permission continues to expose purchase records and supplier/product references.
select set_config('app.permissions','purchases',true);
do $purchases$
declare n integer;
begin
  select count(*) into n from public.purchases;
  if n <> 1 then raise exception 'Purchases read permission failed'; end if;
  select count(*) into n from public.purchase_items;
  if n <> 1 then raise exception 'Purchase items read permission failed'; end if;
  select count(*) into n from public.contacts where contact_type='Supplier';
  if n <> 1 then raise exception 'Purchase supplier reference read failed'; end if;
end
$purchases$;

-- Employees and damaged-stock records remain module-specific.
select set_config('app.permissions','employees',true);
do $employees$
declare n integer;
begin
  select count(*) into n from public.employees;
  if n <> 1 then raise exception 'Employees permission should expose the company directory'; end if;
end
$employees$;

select set_config('app.permissions','damaged_stock',true);
do $damage$
declare n integer;
begin
  select count(*) into n from public.damaged_stock;
  if n <> 1 then raise exception 'Damaged Stock permission should expose damage records'; end if;
  select count(*) into n from public.damage_inventory;
  if n <> 1 then raise exception 'Damaged Stock permission should expose damage inventory'; end if;
end
$damage$;

select set_config('app.permissions','reports',true);
do $reports$
declare n integer;
begin
  select count(*) into n from public.transactions;
  if n <> 1 then raise exception 'Reports permission should expose posted transaction rows'; end if;
  select count(*) into n from public.transaction_items;
  if n <> 1 then raise exception 'Reports permission should expose transaction item rows'; end if;
end
$reports$;

reset role;
do $acl$
declare
  v_table text;
  v_count integer;
begin
  foreach v_table in array array[
    'products','contacts','purchases','purchase_items','transactions',
    'transaction_items','shipments','damaged_stock','damage_inventory','employees'
  ] loop
    select count(*) into v_count
    from pg_policies
    where schemaname='public' and tablename=v_table and cmd in ('SELECT','ALL');
    if v_count <> 1 then
      raise exception 'Expected exactly one non-bypass SELECT policy for %, found %', v_table, v_count;
    end if;
    if exists (
      select 1 from pg_policies
      where schemaname='public' and tablename=v_table
        and cmd in ('SELECT','ALL') and 'public'::name = any(roles)
    ) then
      raise exception 'PUBLIC SELECT policy remains on %', v_table;
    end if;
    if has_table_privilege('anon', format('public.%I',v_table), 'SELECT')
       or has_table_privilege('anon', format('public.%I',v_table), 'INSERT')
       or has_table_privilege('anon', format('public.%I',v_table), 'UPDATE')
       or has_table_privilege('anon', format('public.%I',v_table), 'DELETE') then
      raise exception 'Anonymous table-level privilege remains on %', v_table;
    end if;
    if exists (
      select 1 from information_schema.column_privileges cp
      where cp.table_schema='public' and cp.table_name=v_table and cp.grantee='anon'
    ) then
      raise exception 'Anonymous column-level privilege remains on %', v_table;
    end if;
  end loop;
  if has_function_privilege('anon','public.rpc_grn_page_v1(uuid,text,integer,integer)','EXECUTE')
     or has_function_privilege('anon','public.rpc_shipment_transaction_lookup_v1(uuid,integer)','EXECUTE')
     or has_function_privilege('anon','public.rpc_shipment_purchase_lookup_v1(uuid,integer)','EXECUTE') then
    raise exception 'Anonymous role can execute a bounded reference RPC';
  end if;
  if not exists (
    select 1 from pg_proc p
    where p.oid='public.rpc_grn_page_v1(uuid,text,integer,integer)'::regprocedure
      and p.prosecdef
      and p.proowner=(select oid from pg_roles where rolname='postgres')
      and p.proconfig @> array['search_path=pg_catalog, public, pg_temp']
  ) then
    raise exception 'GRN bounded RPC security definer owner/search_path contract failed';
  end if;
end
$acl$;

set local role anon;
do $anon$
begin
  begin
    perform 1 from public.products limit 1;
    raise exception 'Anonymous role can read Products';
  exception when insufficient_privilege then null;
  end;
  begin
    perform 1 from public.contacts limit 1;
    raise exception 'Anonymous role can read Contacts';
  exception when insufficient_privilege then null;
  end;
  begin
    perform 1 from public.employees limit 1;
    raise exception 'Anonymous role can read Employees';
  exception when insufficient_privilege then null;
  end;
end
$anon$;
reset role;
rollback;
select 'Module read permissions PostgreSQL 17 runtime: passed' as result;
