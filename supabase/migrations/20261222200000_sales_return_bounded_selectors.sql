begin;

-- Bounded, tenant-scoped Sales Return history reference selectors.
create schema if not exists extensions;
create extension if not exists pg_trgm with schema extensions;

create index if not exists sales_return_banks_name_trgm_idx
  on public.bank_accounts using gin (lower(coalesce(account_name, '')) extensions.gin_trgm_ops);
create index if not exists sales_return_customers_lookup_idx
  on public.contacts (company_id, lower(contact_name), id)
  where contact_type in ('Customer', 'Both') and not coalesce(is_deleted, false);
create index if not exists sales_return_bank_accounts_lookup_idx
  on public.bank_accounts (company_id, lower(account_name), id)
  where is_active = true and not coalesce(is_deleted, false);

create or replace function public.rpc_sales_return_lookup_v1(
  p_company_id uuid,
  p_lookup_kind text,
  p_search text default '',
  p_page integer default 1,
  p_page_size integer default 50,
  p_selected_id uuid default null
)
returns jsonb
language plpgsql
stable
security invoker
set search_path = pg_catalog, public
as $function$
declare
  v_search text := lower(btrim(coalesce(p_search, '')));
  v_search_pattern text;
  v_offset bigint;
  v_result jsonb;
begin
  perform public.fn_assert_manual_permission(array['sales_return']);
  if p_company_id is null or p_company_id is distinct from public.get_my_company_id() then
    raise exception 'Sales Return lookup company scope mismatch' using errcode = '42501';
  end if;
  if p_lookup_kind is null or p_lookup_kind not in ('customers', 'banks') then
    raise exception 'Unsupported Sales Return lookup kind' using errcode = '22023';
  end if;
  if p_page is null or p_page < 1 or p_page > 10000 then
    raise exception 'Sales Return lookup page is outside the supported range' using errcode = '22023';
  end if;
  if p_page_size is null or p_page_size < 1 or p_page_size > 100 then
    raise exception 'Sales Return lookup page size must be between 1 and 100' using errcode = '22023';
  end if;
  if length(v_search) > 100 then
    raise exception 'Sales Return lookup search must not exceed 100 characters' using errcode = '22023';
  end if;

  -- Preserve literal substring matching for %, _ and backslash input.
  v_search_pattern := '%' || replace(replace(replace(v_search, E'\\', E'\\\\'), '%', E'\\%'), '_', E'\\_') || '%';
  v_offset := (p_page::bigint - 1) * p_page_size::bigint;
  if p_lookup_kind = 'customers' then
    select jsonb_build_object(
      'items', coalesce((
        select jsonb_agg(to_jsonb(rows_page) order by lower(rows_page.contact_name), rows_page.id)
        from (
          select c.id, c.contact_name
          from public.contacts c
          where c.company_id = p_company_id
            and c.contact_type in ('Customer', 'Both')
            and not coalesce(c.is_deleted, false)
            and (v_search = '' or lower(coalesce(c.contact_name, '')) like v_search_pattern escape E'\\')
          order by lower(c.contact_name), c.id
          offset v_offset limit p_page_size
        ) rows_page
      ), '[]'::jsonb),
      'total_count', (
        select count(*) from public.contacts c
        where c.company_id = p_company_id
          and c.contact_type in ('Customer', 'Both')
          and not coalesce(c.is_deleted, false)
          and (v_search = '' or lower(coalesce(c.contact_name, '')) like v_search_pattern escape E'\\')
      ),
      'selected_item', (
        select jsonb_build_object('id', c.id, 'contact_name', c.contact_name)
        from public.contacts c
        where c.id = p_selected_id and c.company_id = p_company_id
          and c.contact_type in ('Customer', 'Both') and not coalesce(c.is_deleted, false)
      )
    ) into v_result;
  else
    select jsonb_build_object(
      'items', coalesce((
        select jsonb_agg(to_jsonb(rows_page) order by lower(rows_page.account_name), rows_page.id)
        from (
          select b.id, b.account_name
          from public.bank_accounts b
          where b.company_id = p_company_id
            and b.is_active = true and not coalesce(b.is_deleted, false)
            and (v_search = '' or lower(coalesce(b.account_name, '')) like v_search_pattern escape E'\\')
          order by lower(b.account_name), b.id
          offset v_offset limit p_page_size
        ) rows_page
      ), '[]'::jsonb),
      'total_count', (
        select count(*) from public.bank_accounts b
        where b.company_id = p_company_id
          and b.is_active = true and not coalesce(b.is_deleted, false)
          and (v_search = '' or lower(coalesce(b.account_name, '')) like v_search_pattern escape E'\\')
      ),
      'selected_item', (
        select jsonb_build_object('id', b.id, 'account_name', b.account_name)
        from public.bank_accounts b
        where b.id = p_selected_id and b.company_id = p_company_id
          and b.is_active = true and not coalesce(b.is_deleted, false)
      )
    ) into v_result;
  end if;
  return v_result;
end;
$function$;

revoke all on function public.rpc_sales_return_lookup_v1(uuid,text,text,integer,integer,uuid)
  from public, anon;
grant execute on function public.rpc_sales_return_lookup_v1(uuid,text,text,integer,integer,uuid)
  to authenticated;

commit;
