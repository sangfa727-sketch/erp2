-- Enforce module permissions on bounded Purchase and GRN read RPCs.
-- Keep SECURITY INVOKER, company scope, query shape, pagination and grants unchanged.
begin;
create or replace function public.rpc_purchases_page_v1(
  p_company_id uuid,
  p_search text default '',
  p_page integer default 1,
  p_page_size integer default 50
)
returns jsonb
language plpgsql
stable
security invoker
set search_path = pg_catalog, public
as $function$
declare
  v_search text := lower(btrim(coalesce(p_search, '')));
  v_offset bigint;
  v_result jsonb;
begin
  if p_company_id is null or p_company_id is distinct from public.get_my_company_id() then
    raise exception 'Purchases company scope mismatch' using errcode = '42501';
  end if;
  perform public.fn_assert_manual_permission(array['purchases']);
  if p_page is null or p_page < 1 or p_page > 10000 then
    raise exception 'Purchases page is outside the supported range' using errcode = '22023';
  end if;
  if p_page_size is null or p_page_size < 1 or p_page_size > 100 then
    raise exception 'Purchases page size must be between 1 and 100' using errcode = '22023';
  end if;
  if length(v_search) > 100 then
    raise exception 'Purchases search must not exceed 100 characters' using errcode = '22023';
  end if;
  v_offset := (p_page::bigint - 1) * p_page_size::bigint;

  select jsonb_build_object(
    'purchases', coalesce((
      select jsonb_agg(
        to_jsonb(p) || jsonb_build_object(
          'supplier', case when c.id is null then null
            else jsonb_build_object('contact_name', c.contact_name) end,
          'items', coalesce((
            select jsonb_agg(
              to_jsonb(pi) || jsonb_build_object(
                'product', case when pr.id is null then null
                  else jsonb_build_object('name', pr.name, 'unit', pr.unit) end,
                'receipt_lines', coalesce((
                  select jsonb_agg(
                    jsonb_build_object(
                      'qty_received', gri.qty_received,
                      'qty_good', gri.qty_good,
                      'qty_damaged', gri.qty_damaged
                    ) order by gri.id
                  )
                  from public.grn_items gri
                  where gri.purchase_item_id = pi.id
                ), '[]'::jsonb)
              ) order by pi.id
            )
            from public.purchase_items pi
            left join public.products pr on pr.id = pi.product_id and pr.company_id = p_company_id
            where pi.purchase_id = p.id
          ), '[]'::jsonb)
        ) order by p.created_at desc, p.id desc
      )
      from (
        select p0.*
        from public.purchases p0
        left join public.contacts c0 on c0.id = p0.supplier_id and c0.company_id = p_company_id
        where p0.company_id = p_company_id
          and (
            v_search = ''
            or position(v_search in lower(coalesce(p0.po_no, ''))) > 0
            or position(v_search in lower(coalesce(c0.contact_name, ''))) > 0
          )
        order by p0.created_at desc, p0.id desc
        offset v_offset limit p_page_size
      ) p
      left join public.contacts c on c.id = p.supplier_id and c.company_id = p_company_id
    ), '[]'::jsonb),
    'total_count', (
      select count(*)
      from public.purchases p0
      left join public.contacts c0 on c0.id = p0.supplier_id and c0.company_id = p_company_id
      where p0.company_id = p_company_id
        and (
          v_search = ''
          or position(v_search in lower(coalesce(p0.po_no, ''))) > 0
          or position(v_search in lower(coalesce(c0.contact_name, ''))) > 0
        )
    )
  ) into v_result;
  return v_result;
end;
$function$;

create or replace function public.rpc_grn_page_v1(
  p_company_id uuid,
  p_search text default '',
  p_page integer default 1,
  p_page_size integer default 50
) returns jsonb
language plpgsql stable security invoker
set search_path = pg_catalog, public
as $function$
declare
  v_search text := lower(btrim(coalesce(p_search, '')));
  v_offset bigint;
  v_result jsonb;
begin
  if p_company_id is null or p_company_id is distinct from public.get_my_company_id() then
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
            left join public.products pr on pr.id = gi.product_id and pr.company_id = p_company_id
            where gi.grn_id = g.id
          ), '[]'::jsonb)
        ) order by g.received_date desc, g.id desc
      )
      from (
        select g0.*
        from public.grn g0
        left join public.contacts c0 on c0.id = g0.supplier_id and c0.company_id = p_company_id
        left join public.purchases p0 on p0.id = g0.purchase_id and p0.company_id = p_company_id
        where g0.company_id = p_company_id
          and (
            v_search = ''
            or position(v_search in lower(coalesce(g0.grn_no, ''))) > 0
            or position(v_search in lower(coalesce(c0.contact_name, ''))) > 0
            or position(v_search in lower(coalesce(p0.po_no, ''))) > 0
          )
        order by g0.received_date desc, g0.id desc
        offset v_offset limit p_page_size
      ) g
      left join public.contacts c on c.id = g.supplier_id and c.company_id = p_company_id
      left join public.purchases p on p.id = g.purchase_id and p.company_id = p_company_id
    ), '[]'::jsonb),
    'total_count', (
      select count(*)
      from public.grn g0
      left join public.contacts c0 on c0.id = g0.supplier_id and c0.company_id = p_company_id
      left join public.purchases p0 on p0.id = g0.purchase_id and p0.company_id = p_company_id
      where g0.company_id = p_company_id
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

create or replace function public.rpc_grn_pending_purchases_v1(
  p_company_id uuid,
  p_search text default '',
  p_page integer default 1,
  p_page_size integer default 50
) returns jsonb
language plpgsql stable security invoker
set search_path = pg_catalog, public
as $function$
declare
  v_search text := lower(btrim(coalesce(p_search, '')));
  v_offset bigint;
  v_result jsonb;
begin
  if p_company_id is null or p_company_id is distinct from public.get_my_company_id() then
    raise exception 'GRN Purchase company scope mismatch' using errcode = '42501';
  end if;
  perform public.fn_assert_manual_permission(array['grn']);
  perform public.fn_assert_manual_permission(array['purchases']);
  if p_page is null or p_page < 1 or p_page > 10000 then
    raise exception 'GRN Purchase page is outside the supported range' using errcode = '22023';
  end if;
  if p_page_size is null or p_page_size < 1 or p_page_size > 100 then
    raise exception 'GRN Purchase page size must be between 1 and 100' using errcode = '22023';
  end if;
  if length(v_search) > 100 then
    raise exception 'GRN Purchase search must not exceed 100 characters' using errcode = '22023';
  end if;
  v_offset := (p_page::bigint - 1) * p_page_size::bigint;

  select jsonb_build_object(
    'purchases', coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'id', p.id, 'po_no', p.po_no, 'supplier_id', p.supplier_id,
          'purchase_currency_code', to_jsonb(p)->>'purchase_currency_code', 'is_received', p.is_received,
          'supplier', case when c.id is null then null else jsonb_build_object('contact_name', c.contact_name) end
        ) order by p.created_at desc, p.id desc
      )
      from (
        select p0.*
        from public.purchases p0
        left join public.contacts c0 on c0.id = p0.supplier_id and c0.company_id = p_company_id
        where p0.company_id = p_company_id
          and p0.is_received = false
          and to_jsonb(p0)->>'purchase_currency_code' = 'MMK'
          and p0.supplier_id is not null
          and exists (
            select 1 from public.purchase_items pi
            where pi.purchase_id = p0.id and pi.qty > coalesce(pi.received_qty, 0)
          )
          and (
            v_search = ''
            or position(v_search in lower(coalesce(p0.po_no, ''))) > 0
            or position(v_search in lower(coalesce(c0.contact_name, ''))) > 0
          )
        order by p0.created_at desc, p0.id desc
        offset v_offset limit p_page_size
      ) p
      left join public.contacts c on c.id = p.supplier_id and c.company_id = p_company_id
    ), '[]'::jsonb),
    'total_count', (
      select count(*)
      from public.purchases p0
      left join public.contacts c0 on c0.id = p0.supplier_id and c0.company_id = p_company_id
      where p0.company_id = p_company_id
        and p0.is_received = false
        and to_jsonb(p0)->>'purchase_currency_code' = 'MMK'
        and p0.supplier_id is not null
        and exists (
          select 1 from public.purchase_items pi
          where pi.purchase_id = p0.id and pi.qty > coalesce(pi.received_qty, 0)
        )
        and (
          v_search = ''
          or position(v_search in lower(coalesce(p0.po_no, ''))) > 0
          or position(v_search in lower(coalesce(c0.contact_name, ''))) > 0
        )
    )
  ) into v_result;
  return v_result;
end;
$function$;

create or replace function public.rpc_grn_purchase_detail_v1(
  p_company_id uuid,
  p_purchase_id uuid
) returns jsonb
language plpgsql stable security invoker
set search_path = pg_catalog, public
as $function$
declare
  v_result jsonb;
begin
  if p_company_id is null or p_company_id is distinct from public.get_my_company_id() then
    raise exception 'GRN Purchase company scope mismatch' using errcode = '42501';
  end if;
  perform public.fn_assert_manual_permission(array['grn']);
  perform public.fn_assert_manual_permission(array['purchases']);
  if p_purchase_id is null then
    raise exception 'Purchase id is required' using errcode = '22023';
  end if;

  select to_jsonb(p) || jsonb_build_object(
    'supplier', case when c.id is null then null else jsonb_build_object('contact_name', c.contact_name) end,
    'items', coalesce((
      select jsonb_agg(
        to_jsonb(pi) || jsonb_build_object(
          'product', case when pr.id is null then null else jsonb_build_object('name', pr.name, 'unit', pr.unit) end
        ) order by pi.id
      )
      from public.purchase_items pi
      left join public.products pr on pr.id = pi.product_id and pr.company_id = p_company_id
      where pi.purchase_id = p.id and pi.qty > coalesce(pi.received_qty, 0)
    ), '[]'::jsonb)
  ) into v_result
  from public.purchases p
  left join public.contacts c on c.id = p.supplier_id and c.company_id = p_company_id
  where p.id = p_purchase_id and p.company_id = p_company_id
    and p.is_received = false and to_jsonb(p)->>'purchase_currency_code' = 'MMK' and p.supplier_id is not null
    and exists (
      select 1 from public.purchase_items pi
      where pi.purchase_id = p.id and pi.qty > coalesce(pi.received_qty, 0)
    );
  if v_result is null then
    raise exception 'Pending eligible Purchase Order not found' using errcode = 'P0002';
  end if;
  return v_result;
end;
$function$;
create or replace function public.rpc_purchase_lookup_v1(
  p_company_id uuid,
  p_lookup_kind text,
  p_contact_type text default null,
  p_search text default '',
  p_page integer default 1,
  p_page_size integer default 50
)
returns jsonb
language plpgsql
stable
security invoker
set search_path = pg_catalog, public
as $function$
declare
  v_search text := lower(btrim(coalesce(p_search, '')));
  v_offset bigint;
  v_result jsonb;
begin
  if p_company_id is null or p_company_id is distinct from public.get_my_company_id() then
    raise exception 'Purchase lookup company scope mismatch' using errcode = '42501';
  end if;
  perform public.fn_assert_manual_permission(array['purchases']);
  if p_lookup_kind is null or p_lookup_kind not in ('products', 'suppliers', 'uoms') then
    raise exception 'Unsupported Purchase lookup kind' using errcode = '22023';
  end if;
  if p_page is null or p_page < 1 or p_page > 10000 then
    raise exception 'Purchase lookup page is outside the supported range' using errcode = '22023';
  end if;
  if p_page_size is null or p_page_size < 1 or p_page_size > 100 then
    raise exception 'Purchase lookup page size must be between 1 and 100' using errcode = '22023';
  end if;
  if length(v_search) > 100 then
    raise exception 'Purchase lookup search must not exceed 100 characters' using errcode = '22023';
  end if;

  v_offset := (p_page::bigint - 1) * p_page_size::bigint;

  if p_lookup_kind = 'products' then
    select jsonb_build_object(
      'items', coalesce((
        select jsonb_agg(to_jsonb(rows_page) order by rows_page.name, rows_page.id)
        from (
          select p.id, p.name, p.selling_price, p.base_cost, p.stock_qty, p.unit
          from public.products p
          where p.company_id = p_company_id
            and not coalesce(p.is_deleted, false)
            and (v_search = '' or position(v_search in lower(p.name)) > 0)
          order by p.name, p.id
          offset v_offset limit p_page_size
        ) rows_page
      ), '[]'::jsonb),
      'total_count', (
        select count(*) from public.products p
        where p.company_id = p_company_id
          and not coalesce(p.is_deleted, false)
          and (v_search = '' or position(v_search in lower(p.name)) > 0)
      )
    ) into v_result;
  elsif p_lookup_kind = 'suppliers' then
    if p_contact_type is distinct from 'Supplier' then
      raise exception 'Purchase supplier lookup only accepts Supplier contacts' using errcode = '22023';
    end if;
    select jsonb_build_object(
      'items', coalesce((
        select jsonb_agg(to_jsonb(rows_page) order by rows_page.contact_name, rows_page.id)
        from (
          select c.id, c.contact_name
          from public.contacts c
          where c.company_id = p_company_id
            and c.contact_type = p_contact_type
            and not coalesce(c.is_deleted, false)
            and (
              v_search = ''
              or position(v_search in lower(c.contact_name)) > 0
              or position(v_search in lower(coalesce(c.phone, ''))) > 0
            )
          order by c.contact_name, c.id
          offset v_offset limit p_page_size
        ) rows_page
      ), '[]'::jsonb),
      'total_count', (
        select count(*) from public.contacts c
        where c.company_id = p_company_id
          and c.contact_type = p_contact_type
          and not coalesce(c.is_deleted, false)
          and (
            v_search = ''
            or position(v_search in lower(c.contact_name)) > 0
            or position(v_search in lower(coalesce(c.phone, ''))) > 0
          )
      )
    ) into v_result;
  else
    select jsonb_build_object(
      'items', coalesce((
        select jsonb_agg(to_jsonb(rows_page) order by rows_page.name)
        from (
          select u.name
          from public.uom u
          where v_search = '' or position(v_search in lower(u.name)) > 0
          order by u.name
          offset v_offset limit p_page_size
        ) rows_page
      ), '[]'::jsonb),
      'total_count', (
        select count(*) from public.uom u
        where v_search = '' or position(v_search in lower(u.name)) > 0
      )
    ) into v_result;
  end if;

  return v_result;
end;
$function$;
create or replace function public.rpc_shipment_purchase_lookup_v1(
  p_company_id uuid,
  p_page_size integer default 200
)
returns table(id uuid, po_no text)
language plpgsql
stable
security invoker
set search_path = pg_catalog, public
as $function$
begin
  if p_company_id is null or p_company_id is distinct from public.get_my_company_id() then
    raise exception 'Shipment Purchase lookup company scope mismatch' using errcode = '42501';
  end if;
  perform public.fn_assert_manual_permission(array['purchases']);
  if p_page_size is null or p_page_size < 1 or p_page_size > 200 then
    raise exception 'Shipment Purchase lookup page size must be between 1 and 200' using errcode = '22023';
  end if;
  return query
    select p.id, p.po_no
    from public.purchases p
    where p.company_id = p_company_id and p.is_received = false
    order by p.created_at desc, p.id desc
    limit p_page_size;
end;
$function$;

revoke all on function public.rpc_purchases_page_v1(uuid,text,integer,integer) from public, anon;
grant execute on function public.rpc_purchases_page_v1(uuid,text,integer,integer) to authenticated;
revoke all on function public.rpc_purchase_lookup_v1(uuid,text,text,text,integer,integer) from public, anon;
grant execute on function public.rpc_purchase_lookup_v1(uuid,text,text,text,integer,integer) to authenticated;
revoke all on function public.rpc_grn_page_v1(uuid,text,integer,integer) from public, anon;
grant execute on function public.rpc_grn_page_v1(uuid,text,integer,integer) to authenticated;
revoke all on function public.rpc_grn_pending_purchases_v1(uuid,text,integer,integer) from public, anon;
grant execute on function public.rpc_grn_pending_purchases_v1(uuid,text,integer,integer) to authenticated;
revoke all on function public.rpc_grn_purchase_detail_v1(uuid,uuid) from public, anon;
grant execute on function public.rpc_grn_purchase_detail_v1(uuid,uuid) to authenticated;
revoke all on function public.rpc_shipment_purchase_lookup_v1(uuid,integer) from public, anon;
grant execute on function public.rpc_shipment_purchase_lookup_v1(uuid,integer) to authenticated;
commit;
