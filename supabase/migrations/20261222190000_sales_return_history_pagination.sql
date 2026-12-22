begin;

-- Bounded, tenant-scoped Sales Return history read model.
-- Trigram indexes support literal substring searches without scanning every
-- contact row when the search term is selective.
create schema if not exists extensions;
create extension if not exists pg_trgm with schema extensions;

create index if not exists sales_return_contacts_name_trgm_idx
  on public.contacts using gin (lower(coalesce(contact_name, '')) extensions.gin_trgm_ops);
create index if not exists sales_returns_company_id_text_idx
  on public.sales_returns (company_id, (id::text) text_pattern_ops);
create index if not exists sales_returns_company_original_id_text_idx
  on public.sales_returns (company_id, (coalesce(original_transaction_id::text, '')) text_pattern_ops);
create index if not exists sales_returns_company_customer_idx
  on public.sales_returns (company_id, customer_id);
create index if not exists sales_returns_company_created_id_idx
  on public.sales_returns (company_id, created_at desc, id desc);

create or replace function public.rpc_sales_returns_page_v1(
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
  v_company_id uuid := public.get_my_company_id();
  v_search text := lower(btrim(coalesce(p_search, '')));
  v_search_pattern text;
  v_search_prefix text;
  v_offset bigint;
  v_result jsonb;
begin
  perform public.fn_assert_manual_permission(array['sales_return']);

  if p_company_id is null or p_company_id is distinct from v_company_id then
    raise exception 'Sales Return company scope mismatch' using errcode = '42501';
  end if;
  if p_page is null or p_page < 1 or p_page > 10000 then
    raise exception 'Sales Return page is outside the supported range' using errcode = '22023';
  end if;
  if p_page_size is null or p_page_size < 1 or p_page_size > 100 then
    raise exception 'Sales Return page size must be between 1 and 100' using errcode = '22023';
  end if;
  if length(v_search) > 100 then
    raise exception 'Sales Return search must not exceed 100 characters' using errcode = '22023';
  end if;

  -- Escape LIKE metacharacters so user input retains literal substring semantics.
  v_search_pattern := '%' || replace(replace(replace(v_search, E'\\', E'\\\\'), '%', E'\\%'), '_', E'\\_') || '%';
  v_search_prefix := replace(replace(replace(v_search, E'\\', E'\\\\'), '%', E'\\%'), '_', E'\\_') || '%';
  v_offset := (p_page::bigint - 1) * p_page_size::bigint;

  if v_search = '' then
    select jsonb_build_object(
      'returns', coalesce((
        select jsonb_agg(to_jsonb(page_rows) order by page_rows.created_at desc, page_rows.id desc)
        from (
          select
            r.id,
            r.original_transaction_id,
            r.total_amount,
            r.refund_method,
            r.created_at,
            c.contact_name as customer_name,
            b.account_name as bank_account_name
          from public.sales_returns r
          left join public.contacts c
            on c.id = r.customer_id and c.company_id = r.company_id
          left join public.bank_accounts b
            on b.id = r.bank_account_id and b.company_id = r.company_id
          where r.company_id = p_company_id
          order by r.created_at desc, r.id desc
          offset v_offset
          limit p_page_size
        ) page_rows
      ), '[]'::jsonb),
      'total_count', (
        select count(*) from public.sales_returns r
        where r.company_id = p_company_id
      )
    ) into v_result;
  else
    with matching_ids as materialized (
      select r.id
      from public.sales_returns r
      where r.company_id = p_company_id
        and r.id::text like v_search_prefix escape E'\\'

      union

      select r.id
      from public.sales_returns r
      where r.company_id = p_company_id
        and coalesce(r.original_transaction_id::text, '') like v_search_prefix escape E'\\'

      union

      select r.id
      from public.contacts c
      join public.sales_returns r
        on r.customer_id = c.id and r.company_id = c.company_id
      where c.company_id = p_company_id
        and lower(coalesce(c.contact_name, '')) like v_search_pattern escape E'\\'
    )
    select jsonb_build_object(
      'returns', coalesce((
        select jsonb_agg(to_jsonb(page_rows) order by page_rows.created_at desc, page_rows.id desc)
        from (
          select
            r.id,
            r.original_transaction_id,
            r.total_amount,
            r.refund_method,
            r.created_at,
            c.contact_name as customer_name,
            b.account_name as bank_account_name
          from matching_ids m
          join public.sales_returns r
            on r.id = m.id and r.company_id = p_company_id
          left join public.contacts c
            on c.id = r.customer_id and c.company_id = r.company_id
          left join public.bank_accounts b
            on b.id = r.bank_account_id and b.company_id = r.company_id
          order by r.created_at desc, r.id desc
          offset v_offset
          limit p_page_size
        ) page_rows
      ), '[]'::jsonb),
      'total_count', (select count(*) from matching_ids)
    ) into v_result;
  end if;

  return v_result;
end;
$function$;

revoke all on function public.rpc_sales_returns_page_v1(uuid,text,integer,integer)
  from public, anon;
grant execute on function public.rpc_sales_returns_page_v1(uuid,text,integer,integer)
  to authenticated;

commit;
