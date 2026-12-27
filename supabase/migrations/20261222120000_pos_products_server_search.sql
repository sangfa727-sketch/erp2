-- Bounded POS product search read model. Preserve existing products grants and RLS.
begin;
create or replace function public.rpc_pos_products_search_v1(
  p_company_id uuid, p_search text default '', p_page integer default 1,
  p_page_size integer default 50, p_exact_match boolean default false
)
returns jsonb language plpgsql stable security invoker
set search_path = pg_catalog, public
as $function$
declare
  v_search text := lower(btrim(coalesce(p_search, '')));
  v_offset bigint;
  v_result jsonb;
begin
  if p_company_id is null or p_company_id is distinct from public.get_my_company_id() then
    raise exception 'POS company scope mismatch' using errcode = '42501';
  end if;
  perform public.fn_assert_manual_permission(array['pos']);
  if p_page is null or p_page < 1 or p_page > 10000 then
    raise exception 'POS page is outside the supported range' using errcode = '22023';
  end if;
  if p_page_size is null or p_page_size < 1 or p_page_size > 100 then
    raise exception 'POS page size must be between 1 and 100' using errcode = '22023';
  end if;
  if length(v_search) > 100 then
    raise exception 'POS search must not exceed 100 characters' using errcode = '22023';
  end if;
  v_offset := (p_page::bigint - 1) * p_page_size::bigint;
  select jsonb_build_object(
    'products', coalesce((
      select jsonb_agg(to_jsonb(rows) order by rows.name, rows.id)
      from (
        select p.id, p.name, p.stock_qty, p.selling_price, p.base_cost, p.sku
        from public.products p
        where p.company_id = p_company_id
          and not coalesce(p.is_deleted, false)
          and (
            v_search = ''
            or (p_exact_match and (lower(coalesce(p.sku, '')) = v_search or lower(p.name) = v_search))
            or (not p_exact_match and (
              position(v_search in lower(p.name)) > 0
              or position(v_search in lower(coalesce(p.sku, ''))) > 0
            ))
          )
        order by p.name, p.id offset v_offset limit p_page_size
      ) rows
    ), '[]'::jsonb),
    'total_count', (
      select count(*) from public.products p
      where p.company_id = p_company_id
        and not coalesce(p.is_deleted, false)
        and (
          v_search = ''
          or (p_exact_match and (lower(coalesce(p.sku, '')) = v_search or lower(p.name) = v_search))
          or (not p_exact_match and (
            position(v_search in lower(p.name)) > 0
            or position(v_search in lower(coalesce(p.sku, ''))) > 0
          ))
        )
    )
  ) into v_result;
  return v_result;
end;
$function$;
revoke all on function public.rpc_pos_products_search_v1(uuid, text, integer, integer, boolean) from public, anon;
grant execute on function public.rpc_pos_products_search_v1(uuid, text, integer, integer, boolean) to authenticated;
commit;
