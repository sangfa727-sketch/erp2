-- Bounded, tenant-scoped lookup for Purchase composer reference data.
-- SECURITY INVOKER retains table grants and RLS; UOM remains subject to its existing policies.
begin;

create index if not exists products_company_name_id_active_idx
  on public.products (company_id, name, id)
  where not coalesce(is_deleted, false);

create index if not exists contacts_company_type_name_id_active_idx
  on public.contacts (company_id, contact_type, contact_name, id)
  where not coalesce(is_deleted, false);

create index if not exists uom_name_lookup_idx on public.uom (name);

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
    if p_contact_type is null or length(btrim(p_contact_type)) = 0 or length(p_contact_type) > 40 then
      raise exception 'Supplier contact type is required' using errcode = '22023';
    end if;
    select jsonb_build_object(
      'items', coalesce((
        select jsonb_agg(to_jsonb(rows_page) order by rows_page.contact_name, rows_page.id)
        from (
          select c.id, c.contact_name, c.current_balance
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

revoke all on function public.rpc_purchase_lookup_v1(uuid,text,text,text,integer,integer)
  from public, anon;
grant execute on function public.rpc_purchase_lookup_v1(uuid,text,text,text,integer,integer)
  to authenticated;

commit;
