-- Read-only, tenant-scoped Audit Trail Viewer.
create index if not exists audit_events_company_created_id_idx
  on public.audit_events(company_id, created_at desc, id desc);
create index if not exists audit_event_archive_company_created_id_idx
  on public.audit_event_archive(company_id, created_at desc, event_id desc);

-- Prevent direct authenticated table reads from bypassing the dedicated viewer permission.
drop policy if exists audit_events_select on public.audit_events;
create policy audit_events_select
  on public.audit_events
  for select
  to authenticated
  using (
    company_id = public.current_company_id()
    and public.fn_has_manual_permission(array['audit_trail']::text[])
  );

drop policy if exists audit_event_archive_company_read on public.audit_event_archive;
create policy audit_event_archive_company_read
  on public.audit_event_archive
  for select
  to authenticated
  using (
    company_id = public.current_company_id()
    and public.fn_has_manual_permission(array['audit_trail']::text[])
  );

-- The caller cannot choose a company_id; the active company is resolved from Auth.
create or replace function public.rpc_list_audit_trail(
  p_event_name text default null,
  p_search text default null,
  p_from date default null,
  p_to date default null,
  p_limit integer default 50,
  p_offset integer default 0
)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_timezone text;
  v_search text := nullif(btrim(p_search), '');
  v_event_name text := nullif(btrim(p_event_name), '');
  v_total bigint;
  v_archived bigint;
  v_events jsonb;
begin
  if auth.uid() is null or v_company_id is null then
    raise exception 'Authenticated company context required' using errcode = '42501';
  end if;

  if not public.fn_has_manual_permission(array['audit_trail']::text[]) then
    raise exception 'Permission denied' using errcode = '42501';
  end if;

  if p_limit is null or p_limit < 1 or p_limit > 100
     or p_offset is null or p_offset < 0 or p_offset > 10000 then
    raise exception 'Invalid audit pagination bounds' using errcode = '22023';
  end if;
  if (p_event_name is not null and length(v_event_name) > 120)
     or (p_search is not null and length(v_search) > 120) then
    raise exception 'Audit filter is too long' using errcode = '22023';
  end if;
  if p_from is not null and p_to is not null and p_to < p_from then
    raise exception 'Audit date range is invalid' using errcode = '22023';
  end if;

  select coalesce(nullif(c.accounting_timezone, ''), 'Asia/Yangon')
    into v_timezone
  from public.companies c
  where c.id = v_company_id;
  if v_timezone is null or not exists (select 1 from pg_timezone_names z where z.name = v_timezone) then
    raise exception 'Company timezone is unavailable' using errcode = '55000';
  end if;

  with source_events as (
    select e.id as event_id, e.company_id, e.user_id, e.request_id,
           e.event_name, e.payload_json, e.created_at,
           false as is_archived, null::timestamptz as archived_at,
           null::text as archive_reason
    from public.audit_events e
    where e.company_id = v_company_id
    union all
    select a.event_id, a.company_id, a.user_id, a.request_id,
           a.event_name, a.payload_json, a.created_at,
           true as is_archived, a.archived_at, a.archive_reason
    from public.audit_event_archive a
    where a.company_id = v_company_id
  ),
  filtered as (
    select e.*, actor.full_name as actor_name, actor.role as actor_role,
           coalesce(actor.auth_user_id, e.payload_json->>'actor_auth_user_id') as actor_auth_user_id
    from source_events e
    left join lateral (
      select p.full_name, p.role, p.auth_user_id
      from public.profiles p
      where p.company_id = v_company_id
        and (p.id = e.user_id or p.auth_user_id = e.payload_json->>'actor_auth_user_id')
      order by (p.id = e.user_id) desc
      limit 1
    ) actor on true
    where (v_event_name is null or e.event_name = v_event_name)
      and (p_from is null or e.created_at >= (p_from::timestamp at time zone v_timezone))
      and (p_to is null or e.created_at < ((p_to + 1)::timestamp at time zone v_timezone))
      and (
        v_search is null
        or e.event_name ilike '%' || v_search || '%'
        or coalesce(actor.full_name, '') ilike '%' || v_search || '%'
        or coalesce(e.payload_json::text, '') ilike '%' || v_search || '%'
        or coalesce(e.request_id::text, '') ilike '%' || v_search || '%'
        or e.event_id::text ilike '%' || v_search || '%'
      )
  ),
  total as (
    select count(*)::bigint as total_count,
           count(*) filter (where is_archived)::bigint as archived_count
    from filtered
  ),
  page_rows as (
    select * from filtered
    order by created_at desc, event_id desc
    limit p_limit offset p_offset
  )
  select total.total_count, total.archived_count,
         coalesce(
           jsonb_agg(
             jsonb_build_object(
               'event_id', f.event_id,
               'user_id', f.user_id,
               'actor_name', f.actor_name,
               'actor_role', f.actor_role,
               'actor_auth_user_id', f.actor_auth_user_id,
               'actor_attribution_status', case when f.actor_auth_user_id is not null or f.user_id is not null then 'recorded' else 'not_recorded' end,
               'request_id', f.request_id,
               'event_name', f.event_name,
               'payload_json', f.payload_json,
               'created_at', f.created_at,
               'is_archived', f.is_archived,
               'archived_at', f.archived_at,
               'archive_reason', f.archive_reason
             ) order by f.created_at desc, f.event_id desc
           ) filter (where f.event_id is not null),
           '[]'::jsonb
         )
    into v_total, v_archived, v_events
  from total
  left join page_rows f on true
  group by total.total_count, total.archived_count;

  return jsonb_build_object(
    'total_count', v_total,
    'archived_count', v_archived,
    'limit', p_limit,
    'offset', p_offset,
    'company_timezone', v_timezone,
    'events', v_events
  );
end;
$function$;

revoke all on function public.rpc_list_audit_trail(text,text,date,date,integer,integer)
  from public, anon, service_role;
grant execute on function public.rpc_list_audit_trail(text,text,date,date,integer,integer)
  to authenticated;
