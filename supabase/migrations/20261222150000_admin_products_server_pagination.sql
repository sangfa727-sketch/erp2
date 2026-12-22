-- Bounded tenant-scoped product directory with matching-result summaries.
-- SECURITY INVOKER preserves existing products RLS and grants.
begin;
create index if not exists products_company_name_id_active_idx
  on public.products (company_id, name, id)
  where not coalesce(is_deleted, false);

create or replace function public.rpc_admin_products_page_v1(
  p_company_id uuid,
  p_search text default '',
  p_page integer default 1,
  p_page_size integer default 50
)
returns jsonb
language plpgsql stable security invoker
set search_path = pg_catalog, public
as $function$
declare
  v_search text := lower(btrim(coalesce(p_search, '')));
  v_offset bigint;
  v_result jsonb;
begin
  if p_company_id is null or p_company_id is distinct from public.get_my_company_id() then
    raise exception 'Products company scope mismatch' using errcode = '42501';
  end if;
  if p_page is null or p_page < 1 or p_page > 10000 then
    raise exception 'Products page is outside the supported range' using errcode = '22023';
  end if;
  if p_page_size is null or p_page_size < 1 or p_page_size > 100 then
    raise exception 'Products page size must be between 1 and 100' using errcode = '22023';
  end if;
  if length(v_search) > 100 then
    raise exception 'Products search must not exceed 100 characters' using errcode = '22023';
  end if;
  v_offset := (p_page::bigint - 1) * p_page_size::bigint;

  select jsonb_build_object(
    'products', coalesce((
      select jsonb_agg(to_jsonb(rows_page) order by rows_page.name, rows_page.id)
      from (
        select p.id,p.name,p.sku,p.stock_qty,p.reorder_level,p.selling_price,
               p.base_cost,p.landing_cost,p.category_id,p.unit
        from public.products p
        where p.company_id=p_company_id
          and not coalesce(p.is_deleted,false)
          and (v_search='' or position(v_search in lower(p.name))>0
            or position(v_search in lower(coalesce(p.sku,'')))>0)
        order by p.name,p.id offset v_offset limit p_page_size
      ) rows_page
    ),'[]'::jsonb),
    'total_count',(
      select count(*) from public.products p
      where p.company_id=p_company_id and not coalesce(p.is_deleted,false)
        and (v_search='' or position(v_search in lower(p.name))>0
          or position(v_search in lower(coalesce(p.sku,'')))>0)
    ),
    'total_stock',coalesce((
      select sum(coalesce(p.stock_qty,0)) from public.products p
      where p.company_id=p_company_id and not coalesce(p.is_deleted,false)
        and (v_search='' or position(v_search in lower(p.name))>0
          or position(v_search in lower(coalesce(p.sku,'')))>0)
    ),0),
    'stock_value',coalesce((
      select sum(coalesce(p.stock_qty,0)*coalesce(p.landing_cost,0))
      from public.products p
      where p.company_id=p_company_id and not coalesce(p.is_deleted,false)
        and (v_search='' or position(v_search in lower(p.name))>0
          or position(v_search in lower(coalesce(p.sku,'')))>0)
    ),0),
    'missing_landed_cost_count',(
      select count(*) from public.products p
      where p.company_id=p_company_id and not coalesce(p.is_deleted,false)
        and coalesce(p.stock_qty,0)>0 and (p.landing_cost is null or p.landing_cost<=0)
        and (v_search='' or position(v_search in lower(p.name))>0
          or position(v_search in lower(coalesce(p.sku,'')))>0)
    ),
    'low_stock_count',(
      select count(*) from public.products p
      where p.company_id=p_company_id and not coalesce(p.is_deleted,false)
        and coalesce(p.stock_qty,0)<=coalesce(p.reorder_level,0)
        and (v_search='' or position(v_search in lower(p.name))>0
          or position(v_search in lower(coalesce(p.sku,'')))>0)
    )
  ) into v_result;
  return v_result;
end;
$function$;

revoke all on function public.rpc_admin_products_page_v1(uuid,text,integer,integer) from public, anon;
grant execute on function public.rpc_admin_products_page_v1(uuid,text,integer,integer) to authenticated;
commit;
