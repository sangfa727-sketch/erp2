-- Bounded supplier/customer directory read model with company-wide matching summaries.
-- SECURITY INVOKER preserves contacts table grants and existing RLS policies.
begin;

create index if not exists contacts_company_type_name_id_active_idx
  on public.contacts (company_id, contact_type, contact_name, id)
  where not coalesce(is_deleted, false);

create or replace function public.rpc_contacts_page_v1(
  p_company_id uuid,
  p_contact_type text,
  p_search text default '',
  p_blacklist_only boolean default false,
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
    raise exception 'Contacts company scope mismatch' using errcode = '42501';
  end if;

  if p_contact_type is null or p_contact_type not in ('Supplier', 'Customer') then
    raise exception 'Unsupported contact type' using errcode = '22023';
  end if;

  if p_page is null or p_page < 1 or p_page > 10000 then
    raise exception 'Contacts page is outside the supported range' using errcode = '22023';
  end if;

  if p_page_size is null or p_page_size < 1 or p_page_size > 100 then
    raise exception 'Contacts page size must be between 1 and 100' using errcode = '22023';
  end if;

  if length(v_search) > 100 then
    raise exception 'Contacts search must not exceed 100 characters' using errcode = '22023';
  end if;

  v_offset := (p_page::bigint - 1) * p_page_size::bigint;

  select jsonb_build_object(
    'contacts',
    coalesce((
      select jsonb_agg(to_jsonb(page_rows) order by page_rows.contact_name, page_rows.id)
      from (
        select c.id, c.contact_name, c.contact_type, c.phone, c.address,
               c.current_balance, c.credit_limit, c.credit_days,
               c.internal_remarks, c.is_blacklisted
        from public.contacts c
        where c.company_id = p_company_id
          and c.contact_type = p_contact_type
          and not coalesce(c.is_deleted, false)
          and (not coalesce(p_blacklist_only, false) or coalesce(c.is_blacklisted, false))
          and (
            v_search = ''
            or position(v_search in lower(c.contact_name)) > 0
            or position(v_search in lower(coalesce(c.phone, ''))) > 0
          )
        order by c.contact_name, c.id
        offset v_offset
        limit p_page_size
      ) page_rows
    ), '[]'::jsonb),
    'total_count',
    (
      select count(*)
      from public.contacts c
      where c.company_id = p_company_id
        and c.contact_type = p_contact_type
        and not coalesce(c.is_deleted, false)
        and (not coalesce(p_blacklist_only, false) or coalesce(c.is_blacklisted, false))
        and (
          v_search = ''
          or position(v_search in lower(c.contact_name)) > 0
          or position(v_search in lower(coalesce(c.phone, ''))) > 0
        )
    ),
    'total_balance',
    coalesce((
      select sum(coalesce(c.current_balance, 0))
      from public.contacts c
      where c.company_id = p_company_id
        and c.contact_type = p_contact_type
        and not coalesce(c.is_deleted, false)
        and (not coalesce(p_blacklist_only, false) or coalesce(c.is_blacklisted, false))
        and (
          v_search = ''
          or position(v_search in lower(c.contact_name)) > 0
          or position(v_search in lower(coalesce(c.phone, ''))) > 0
        )
    ), 0),
    'total_with_debt',
    (
      select count(*)
      from public.contacts c
      where c.company_id = p_company_id
        and c.contact_type = p_contact_type
        and not coalesce(c.is_deleted, false)
        and (not coalesce(p_blacklist_only, false) or coalesce(c.is_blacklisted, false))
        and coalesce(c.current_balance, 0) > 0
        and (
          v_search = ''
          or position(v_search in lower(c.contact_name)) > 0
          or position(v_search in lower(coalesce(c.phone, ''))) > 0
        )
    )
  ) into v_result;

  return v_result;
end;
$function$;

revoke all on function public.rpc_contacts_page_v1(uuid, text, text, boolean, integer, integer)
  from public, anon;
grant execute on function public.rpc_contacts_page_v1(uuid, text, text, boolean, integer, integer)
  to authenticated;

commit;
