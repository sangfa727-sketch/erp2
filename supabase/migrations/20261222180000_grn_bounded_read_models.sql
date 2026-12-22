-- Bounded tenant-scoped GRN history and pending Purchase Order read models.
-- Posting and reversal RPCs are intentionally untouched.
begin;

create index if not exists grn_company_received_id_desc_idx
  on public.grn (company_id, received_date desc, id desc);
create index if not exists purchases_company_created_id_desc_idx
  on public.purchases (company_id, created_at desc, id desc);
create index if not exists purchase_items_purchase_received_qty_idx
  on public.purchase_items (purchase_id, received_qty, qty);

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
          'purchase_currency_code', p.purchase_currency_code, 'is_received', p.is_received,
          'supplier', case when c.id is null then null else jsonb_build_object('contact_name', c.contact_name) end
        ) order by p.created_at desc, p.id desc
      )
      from (
        select p0.*
        from public.purchases p0
        left join public.contacts c0 on c0.id = p0.supplier_id and c0.company_id = p_company_id
        where p0.company_id = p_company_id
          and p0.is_received = false
          and p0.purchase_currency_code = 'MMK'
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
        and p0.purchase_currency_code = 'MMK'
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
    and p.is_received = false and p.purchase_currency_code = 'MMK' and p.supplier_id is not null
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

revoke all on function public.rpc_grn_page_v1(uuid,text,integer,integer) from public, anon;
revoke all on function public.rpc_grn_pending_purchases_v1(uuid,text,integer,integer) from public, anon;
revoke all on function public.rpc_grn_purchase_detail_v1(uuid,uuid) from public, anon;
grant execute on function public.rpc_grn_page_v1(uuid,text,integer,integer) to authenticated;
grant execute on function public.rpc_grn_pending_purchases_v1(uuid,text,integer,integer) to authenticated;
grant execute on function public.rpc_grn_purchase_detail_v1(uuid,uuid) to authenticated;
commit;
