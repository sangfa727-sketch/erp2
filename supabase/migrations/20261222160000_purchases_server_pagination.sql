-- Bounded tenant-scoped Purchase directory. Purchase item and GRN receipt detail
-- remains complete for each returned Purchase; only the parent Purchase set is paginated.
begin;

create index if not exists purchases_company_created_id_desc_idx
  on public.purchases (company_id, created_at desc, id desc);

create index if not exists contacts_company_supplier_name_idx
  on public.contacts (company_id, contact_name, id)
  where not coalesce(is_deleted, false);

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
            left join public.products pr on pr.id = pi.product_id
            where pi.purchase_id = p.id
          ), '[]'::jsonb)
        ) order by p.created_at desc, p.id desc
      )
      from (
        select p0.*
        from public.purchases p0
        left join public.contacts c0 on c0.id = p0.supplier_id
        where p0.company_id = p_company_id
          and (
            v_search = ''
            or position(v_search in lower(coalesce(p0.po_no, ''))) > 0
            or position(v_search in lower(coalesce(c0.contact_name, ''))) > 0
          )
        order by p0.created_at desc, p0.id desc
        offset v_offset limit p_page_size
      ) p
      left join public.contacts c on c.id = p.supplier_id
    ), '[]'::jsonb),
    'total_count', (
      select count(*)
      from public.purchases p0
      left join public.contacts c0 on c0.id = p0.supplier_id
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

revoke all on function public.rpc_purchases_page_v1(uuid,text,integer,integer) from public, anon;
grant execute on function public.rpc_purchases_page_v1(uuid,text,integer,integer) to authenticated;
commit;
