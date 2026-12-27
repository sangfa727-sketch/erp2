-- Enforce module-level read authorization for direct PostgREST table reads.
-- Keep narrow cross-module reference reads behind bounded, tenant-scoped RPCs.
begin;

-- Replace every permissive SELECT policy on these tables: PostgreSQL ORs permissive policies.
do $policy_cleanup$
declare
  v_policy record;
begin
  -- An ALL policy can also authorize SELECT and may carry write rules. Fail closed
  -- instead of silently dropping unrelated INSERT/UPDATE/DELETE authorization.
  if exists (
    select 1 from pg_policies
    where schemaname = 'public'
      and tablename = any(array[
        'products','contacts','purchases','purchase_items',
        'transactions','transaction_items','shipments',
        'damaged_stock','damage_inventory','employees'
      ])
      and cmd = 'ALL'
      and permissive = 'PERMISSIVE'
  ) then
    raise exception 'Unexpected permissive ALL policy on a protected module table; review before migration';
  end if;

  -- Drop only permissive SELECT policies. Preserve restrictive policies and all write policies.
  for v_policy in
    select schemaname, tablename, policyname
    from pg_policies
    where schemaname = 'public'
      and tablename = any(array[
        'products','contacts','purchases','purchase_items',
        'transactions','transaction_items','shipments',
        'damaged_stock','damage_inventory','employees'
      ])
      and cmd = 'SELECT'
      and permissive = 'PERMISSIVE'
  loop
    execute format('drop policy %I on %I.%I',
      v_policy.policyname, v_policy.schemaname, v_policy.tablename);
  end loop;
end;
$policy_cleanup$;

-- Product master is a reference dependency for these existing modules.
create policy products_select on public.products
for select to authenticated
using (
  company_id = public.current_company_id()
  and not coalesce(is_deleted, false)
  and public.fn_has_manual_permission(array[
    'products','pos','inventory','purchases',
    'sales_return','damaged_stock','reports','ar'
  ]::text[])
);

-- Contact reads are filtered by contact type and the consuming module.
create policy contacts_select on public.contacts
for select to authenticated
using (
  company_id = public.current_company_id()
  and not coalesce(is_deleted, false)
  and (
    (
      lower(btrim(coalesce(contact_type, ''))) = 'customer'
      and public.fn_has_manual_permission(array['customers','pos','sales_return','ar']::text[])
    )
    or (
      lower(btrim(coalesce(contact_type, ''))) = 'supplier'
      and public.fn_has_manual_permission(array['suppliers','purchases','ap','damaged_stock']::text[])
    )
    or (
      lower(btrim(coalesce(contact_type, ''))) = 'both'
      and public.fn_has_manual_permission(array[
        'customers','pos','sales_return','ar','suppliers','purchases','ap','damaged_stock'
      ]::text[])
    )
  )
);

create policy purchases_select on public.purchases
for select to authenticated
using (
  company_id = public.current_company_id()
  and public.fn_has_manual_permission(array['purchases']::text[])
);

create policy purchase_items_select on public.purchase_items
for select to authenticated
using (
  public.fn_has_manual_permission(array['purchases']::text[])
  and exists (
    select 1 from public.purchases p
    where p.id = purchase_items.purchase_id
      and p.company_id = public.current_company_id()
  )
);

create policy transactions_select on public.transactions
for select to authenticated
using (
  company_id = public.current_company_id()
  and public.fn_has_manual_permission(array['reports','sales_return','ar','money_flow']::text[])
);

create policy transaction_items_select on public.transaction_items
for select to authenticated
using (
  public.fn_has_manual_permission(array['reports','sales_return','ar','money_flow']::text[])
  and exists (
    select 1 from public.transactions t
    where t.id = transaction_items.transaction_id
      and t.company_id = public.current_company_id()
  )
);

create policy shipments_select on public.shipments
for select to authenticated
using (
  company_id = public.current_company_id()
  and public.fn_has_manual_permission(array['shipments']::text[])
);

create policy damaged_stock_select on public.damaged_stock
for select to authenticated
using (
  company_id = public.current_company_id()
  and public.fn_has_manual_permission(array['damaged_stock']::text[])
);

create policy damage_inventory_select on public.damage_inventory
for select to authenticated
using (
  company_id = public.current_company_id()
  and public.fn_has_manual_permission(array['damaged_stock']::text[])
);

create policy employees_select on public.employees
for select to authenticated
using (
  company_id = public.current_company_id()
  and public.fn_has_manual_permission(array['employees']::text[])
);

-- These are authenticated application tables, never anonymous API surfaces.
-- REVOKE ALL removes table-level privileges; PostgreSQL column grants need separate revocation.
revoke all privileges on table
  public.products, public.contacts, public.purchases, public.purchase_items,
  public.transactions, public.transaction_items, public.shipments,
  public.damaged_stock, public.damage_inventory, public.employees
from anon;

do $anon_column_grants$
declare
  v_grant record;
begin
  for v_grant in
    select table_name, privilege_type,
      string_agg(quote_ident(column_name), ', ' order by column_name) as column_list
    from information_schema.column_privileges
    where table_schema = 'public'
      and grantee = 'anon'
      and table_name = any(array[
        'products','contacts','purchases','purchase_items','transactions',
        'transaction_items','shipments','damaged_stock','damage_inventory','employees'
      ])
      and privilege_type in ('SELECT','INSERT','UPDATE','REFERENCES')
    group by table_name, privilege_type
  loop
    execute format(
      'revoke %s (%s) on table public.%I from anon',
      v_grant.privilege_type, v_grant.column_list, v_grant.table_name
    );
  end loop;
end;
$anon_column_grants$;

-- GRN history needs only GRN permission. It returns GRN rows and a bounded PO/supplier/product
-- display projection without granting GRN-only users direct access to full Purchase records.
create or replace function public.rpc_grn_page_v1(
  p_company_id uuid,
  p_search text default '',
  p_page integer default 1,
  p_page_size integer default 50
) returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_search text := lower(btrim(coalesce(p_search, '')));
  v_offset bigint;
  v_result jsonb;
begin
  if auth.uid() is null or v_company_id is null
     or p_company_id is distinct from v_company_id then
    raise exception 'GRN company scope mismatch' using errcode = '42501';
  end if;
  perform public.fn_assert_manual_permission(array['grn']);
  if p_page is null or p_page < 1 or p_page > 10000 then
    raise exception 'GRN page is outside the supported range' using errcode = '22023';
  end if;
  if p_page_size is null or p_page_size < 1 or p_page_size > 100 then
    raise exception 'GRN page size must be between 1 and 100' using errcode = '22023';
  end if;
  if length(v_search) > 100 then
    raise exception 'GRN search must not exceed 100 characters' using errcode = '22023';
  end if;
  v_offset := (p_page::bigint - 1) * p_page_size::bigint;

  select jsonb_build_object(
    'grns', coalesce((
      select jsonb_agg(
        to_jsonb(g) || jsonb_build_object(
          'supplier', case when c.id is null then null else jsonb_build_object('contact_name', c.contact_name) end,
          'purchase', case when p.id is null then null else jsonb_build_object('po_no', p.po_no, 'is_received', p.is_received) end,
          'items', coalesce((
            select jsonb_agg(
              to_jsonb(gi) || jsonb_build_object(
                'product', case when pr.id is null then null else jsonb_build_object('name', pr.name, 'unit', pr.unit) end
              ) order by gi.id
            )
            from public.grn_items gi
            left join public.products pr
              on pr.id = gi.product_id and pr.company_id = v_company_id
              and not coalesce(pr.is_deleted, false)
            where gi.grn_id = g.id
          ), '[]'::jsonb)
        ) order by g.received_date desc, g.id desc
      )
      from (
        select g0.*
        from public.grn g0
        left join public.contacts c0
          on c0.id = g0.supplier_id and c0.company_id = v_company_id
          and not coalesce(c0.is_deleted, false)
        left join public.purchases p0
          on p0.id = g0.purchase_id and p0.company_id = v_company_id
        where g0.company_id = v_company_id
          and (
            v_search = ''
            or position(v_search in lower(coalesce(g0.grn_no, ''))) > 0
            or position(v_search in lower(coalesce(c0.contact_name, ''))) > 0
            or position(v_search in lower(coalesce(p0.po_no, ''))) > 0
          )
        order by g0.received_date desc, g0.id desc
        offset v_offset limit p_page_size
      ) g
      left join public.contacts c
        on c.id = g.supplier_id and c.company_id = v_company_id
          and not coalesce(c.is_deleted, false)
      left join public.purchases p
        on p.id = g.purchase_id and p.company_id = v_company_id
    ), '[]'::jsonb),
    'total_count', (
      select count(*)
      from public.grn g0
      left join public.contacts c0
        on c0.id = g0.supplier_id and c0.company_id = v_company_id
          and not coalesce(c0.is_deleted, false)
      left join public.purchases p0
        on p0.id = g0.purchase_id and p0.company_id = v_company_id
      where g0.company_id = v_company_id
        and (
          v_search = ''
          or position(v_search in lower(coalesce(g0.grn_no, ''))) > 0
          or position(v_search in lower(coalesce(c0.contact_name, ''))) > 0
          or position(v_search in lower(coalesce(p0.po_no, ''))) > 0
        )
    )
  ) into v_result;
  return v_result;
end;
$function$;

alter function public.rpc_grn_page_v1(uuid,text,integer,integer) owner to postgres;
revoke all on function public.rpc_grn_page_v1(uuid,text,integer,integer) from public, anon, service_role;
grant execute on function public.rpc_grn_page_v1(uuid,text,integer,integer) to authenticated;

-- Shipment workflows need bounded IDs/numbers, not unrestricted transaction rows.
create or replace function public.rpc_shipment_transaction_lookup_v1(
  p_company_id uuid,
  p_page_size integer default 200
) returns table(id uuid, trans_no text)
language plpgsql
stable
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
begin
  if auth.uid() is null or v_company_id is null
     or p_company_id is distinct from v_company_id then
    raise exception 'Shipment transaction lookup company scope mismatch' using errcode = '42501';
  end if;
  perform public.fn_assert_manual_permission(array['shipments']);
  if p_page_size is null or p_page_size < 1 or p_page_size > 200 then
    raise exception 'Shipment transaction lookup page size must be between 1 and 200' using errcode = '22023';
  end if;
  return query
    select t.id, t.trans_no
    from public.transactions t
    where t.company_id = v_company_id and t.is_posted = true
    order by t.created_at desc, t.id desc
    limit p_page_size;
end;
$function$;

alter function public.rpc_shipment_transaction_lookup_v1(uuid,integer) owner to postgres;
revoke all on function public.rpc_shipment_transaction_lookup_v1(uuid,integer) from public, anon, service_role;
grant execute on function public.rpc_shipment_transaction_lookup_v1(uuid,integer) to authenticated;

-- Shipment purchase selector exposes only the fields the UI needs and supports either
-- Purchases staff or Shipments staff without opening the purchases table.
create or replace function public.rpc_shipment_purchase_lookup_v1(
  p_company_id uuid,
  p_page_size integer default 200
) returns table(id uuid, po_no text)
language plpgsql
stable
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
begin
  if auth.uid() is null or v_company_id is null
     or p_company_id is distinct from v_company_id then
    raise exception 'Shipment Purchase lookup company scope mismatch' using errcode = '42501';
  end if;
  if not public.fn_has_manual_permission(array['purchases','shipments']::text[]) then
    raise exception 'Permission denied: purchases or shipments required' using errcode = '42501';
  end if;
  if p_page_size is null or p_page_size < 1 or p_page_size > 200 then
    raise exception 'Shipment Purchase lookup page size must be between 1 and 200' using errcode = '22023';
  end if;
  return query
    select p.id, p.po_no
    from public.purchases p
    where p.company_id = v_company_id and p.is_received = false
    order by p.created_at desc, p.id desc
    limit p_page_size;
end;
$function$;

alter function public.rpc_shipment_purchase_lookup_v1(uuid,integer) owner to postgres;
revoke all on function public.rpc_shipment_purchase_lookup_v1(uuid,integer) from public, anon, service_role;
grant execute on function public.rpc_shipment_purchase_lookup_v1(uuid,integer) to authenticated;

commit;
