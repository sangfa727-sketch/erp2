-- Bounded tenant-scoped Shipment directory with company-wide status and currency summaries.
-- SECURITY INVOKER preserves existing shipments table grants and RLS policies.
begin;

create index if not exists shipments_company_date_id_desc_idx
  on public.shipments (company_id, shipment_date desc, id desc);

create or replace function public.rpc_shipments_page_v1(
  p_company_id uuid,
  p_search text default '',
  p_status text default null,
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
  v_status text := nullif(btrim(coalesce(p_status, '')), '');
  v_offset bigint;
  v_result jsonb;
begin
  if p_company_id is null or p_company_id is distinct from public.get_my_company_id() then
    raise exception 'Shipments company scope mismatch' using errcode = '42501';
  end if;
  if p_page is null or p_page < 1 or p_page > 10000 then
    raise exception 'Shipments page is outside the supported range' using errcode = '22023';
  end if;
  if p_page_size is null or p_page_size < 1 or p_page_size > 100 then
    raise exception 'Shipments page size must be between 1 and 100' using errcode = '22023';
  end if;
  if length(v_search) > 100 then
    raise exception 'Shipments search must not exceed 100 characters' using errcode = '22023';
  end if;
  if v_status is not null and v_status not in ('pending','in_transit','delivered','cancelled') then
    raise exception 'Unsupported Shipment status' using errcode = '22023';
  end if;
  v_offset := (p_page::bigint - 1) * p_page_size::bigint;

  select jsonb_build_object(
    'shipments', coalesce((
      select jsonb_agg(to_jsonb(page_rows) order by page_rows.shipment_date desc, page_rows.id desc)
      from (
        select s.*
        from public.shipments s
        where s.company_id = p_company_id
          and (v_status is null or s.status = v_status)
          and (
            v_search = ''
            or position(v_search in lower(coalesce(s.carrier_name,''))) > 0
            or position(v_search in lower(coalesce(s.destination,''))) > 0
            or position(v_search in lower(coalesce(s.tracking_number,''))) > 0
          )
        order by s.shipment_date desc, s.id desc
        offset v_offset limit p_page_size
      ) page_rows
    ), '[]'::jsonb),
    'total_count', (
      select count(*) from public.shipments s
      where s.company_id=p_company_id
        and (v_status is null or s.status=v_status)
        and (v_search='' or position(v_search in lower(coalesce(s.carrier_name,'')))>0
          or position(v_search in lower(coalesce(s.destination,'')))>0
          or position(v_search in lower(coalesce(s.tracking_number,'')))>0)
    ),
    'status_counts', (
      select jsonb_build_object(
        'pending', count(*) filter (where s.status='pending'),
        'in_transit', count(*) filter (where s.status='in_transit'),
        'delivered', count(*) filter (where s.status='delivered'),
        'cancelled', count(*) filter (where s.status='cancelled')
      ) from public.shipments s where s.company_id=p_company_id
    ),
    'currency_totals', coalesce((
      select jsonb_object_agg(t.currency_key, t.amount)
      from (
        select coalesce(s.currency_code,'Unclassified') as currency_key,
          sum(coalesce(s.total_charge,0)) as amount
        from public.shipments s
        where s.company_id=p_company_id
          and (v_status is null or s.status=v_status)
          and (v_search='' or position(v_search in lower(coalesce(s.carrier_name,'')))>0
            or position(v_search in lower(coalesce(s.destination,'')))>0
            or position(v_search in lower(coalesce(s.tracking_number,'')))>0)
        group by coalesce(s.currency_code,'Unclassified')
      ) t
    ), '{}'::jsonb)
  ) into v_result;
  return v_result;
end;
$function$;

revoke all on function public.rpc_shipments_page_v1(uuid,text,text,integer,integer) from public, anon;
grant execute on function public.rpc_shipments_page_v1(uuid,text,text,integer,integer) to authenticated;

commit;
