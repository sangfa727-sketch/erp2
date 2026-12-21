-- Inventory read model: bounded product pages with exact company-wide stock alerts.
-- SECURITY INVOKER deliberately preserves products table grants and RLS policies.
begin;

create index if not exists products_company_name_prefix_active_idx
  on public.products (company_id, lower(name) text_pattern_ops, id)
  where not coalesce(is_deleted, false);

create index if not exists products_company_sku_prefix_active_idx
  on public.products (company_id, lower(sku) text_pattern_ops, id)
  where not coalesce(is_deleted, false);

create or replace function public.rpc_inventory_products_page(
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
    raise exception 'Inventory company scope mismatch' using errcode = '42501';
  end if;

  if p_page is null or p_page < 1 or p_page > 10000 then
    raise exception 'Inventory page is outside the supported range' using errcode = '22023';
  end if;

  if p_page_size is null or p_page_size < 1 or p_page_size > 100 then
    raise exception 'Inventory page size must be between 1 and 100' using errcode = '22023';
  end if;

  if length(v_search) > 100 then
    raise exception 'Inventory search must not exceed 100 characters' using errcode = '22023';
  end if;

  v_offset := (p_page::bigint - 1) * p_page_size::bigint;

  select jsonb_build_object(
    'products',
    coalesce((
      select jsonb_agg(to_jsonb(page_rows) order by page_rows.name, page_rows.id)
      from (
        select p.id, p.name, p.sku, p.stock_qty, p.reorder_level,
               p.selling_price, p.base_cost, p.landing_cost
        from public.products p
        where p.company_id = p_company_id
          and not coalesce(p.is_deleted, false)
          and (
            v_search = ''
            or lower(p.name) like v_search || '%'
            or lower(p.sku) like v_search || '%'
          )
        order by p.name, p.id
        offset v_offset
        limit p_page_size
      ) page_rows
    ), '[]'::jsonb),
    'total_count',
    (
      select count(*)
      from public.products p
      where p.company_id = p_company_id
        and not coalesce(p.is_deleted, false)
        and (
          v_search = ''
          or lower(p.name) like v_search || '%'
          or lower(p.sku) like v_search || '%'
        )
    ),
    'low_stock_count',
    (
      select count(*)
      from public.products p
      where p.company_id = p_company_id
        and not coalesce(p.is_deleted, false)
        and coalesce(p.stock_qty, 0) <= coalesce(p.reorder_level, 0)
    ),
    'low_stock_preview',
    coalesce((
      select jsonb_agg(to_jsonb(low_rows) order by low_rows.name, low_rows.id)
      from (
        select p.id, p.name, p.sku, p.stock_qty, p.reorder_level
        from public.products p
        where p.company_id = p_company_id
          and not coalesce(p.is_deleted, false)
          and coalesce(p.stock_qty, 0) <= coalesce(p.reorder_level, 0)
        order by p.name, p.id
        limit 10
      ) low_rows
    ), '[]'::jsonb)
  ) into v_result;

  return v_result;
end;
$function$;

revoke all on function public.rpc_inventory_products_page(uuid, text, integer, integer)
  from public, anon;
grant execute on function public.rpc_inventory_products_page(uuid, text, integer, integer)
  to authenticated;

commit;
