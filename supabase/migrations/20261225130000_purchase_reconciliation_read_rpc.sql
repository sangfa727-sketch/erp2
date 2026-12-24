-- Read-only, company-scoped access to immutable Purchase reconciliation history.
-- No Ledger, Purchase, stock, payment, or balance records are modified.

begin;

create or replace function public.rpc_list_purchase_reconciliations_v1(
  p_page integer default 1,
  p_page_size integer default 25,
  p_purchase_id uuid default null,
  p_annotation_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_items jsonb;
  v_total bigint;
begin
  if auth.uid() is null or v_company_id is null then
    raise exception 'Authenticated active company context required'
      using errcode = '42501';
  end if;

  if not (
    public.fn_has_manual_permission(array['purchase_reconciliation_prepare']::text[])
    or public.fn_has_manual_permission(array['purchase_reconciliation_review']::text[])
  ) then
    raise exception 'Purchase reconciliation access permission required'
      using errcode = '42501';
  end if;

  if p_page is null or p_page < 1
     or p_page_size is null or p_page_size < 1 or p_page_size > 100 then
    raise exception 'Invalid reconciliation pagination'
      using errcode = '22023';
  end if;

  select count(*) into v_total
  from public.purchase_reconciliation_annotations a
  where a.company_id = v_company_id
    and (p_purchase_id is null or a.source_purchase_id = p_purchase_id)
    and (p_annotation_id is null or a.id = p_annotation_id);

  select coalesce(jsonb_agg(to_jsonb(result_row) order by result_row.prepared_at desc, result_row.id), '[]'::jsonb)
    into v_items
  from (
    select
      a.id,
      a.source_purchase_id as purchase_id,
      a.source_po_no as po_no,
      a.case_key,
      a.revision_no,
      a.supersedes_annotation_id,
      a.source_ledger_entry_ids,
      a.source_ledger_group_ids,
      a.evidence,
      a.accounting_net_effect_conclusion,
      a.source_group_linkage_conclusion,
      a.rationale,
      a.limitations,
      a.preparer_profile_id,
      coalesce(nullif(btrim(preparer.full_name), ''), 'Actor not captured') as preparer_name,
      a.prepared_at,
      a.schema_version,
      case when r.id is null then null else jsonb_build_object(
        'id', r.id,
        'reviewer_profile_id', r.reviewer_profile_id,
        'reviewer_name', coalesce(nullif(btrim(reviewer.full_name), ''), 'Actor not captured'),
        'accounting_net_effect_decision', r.accounting_net_effect_decision,
        'source_group_linkage_decision', r.source_group_linkage_decision,
        'review_note', r.review_note,
        'reviewed_at', r.reviewed_at
      ) end as review
    from public.purchase_reconciliation_annotations a
    left join public.profiles preparer
      on preparer.id = a.preparer_profile_id
     and preparer.company_id = a.company_id
    left join public.purchase_reconciliation_reviews r
      on r.annotation_id = a.id
     and r.company_id = a.company_id
    left join public.profiles reviewer
      on reviewer.id = r.reviewer_profile_id
     and reviewer.company_id = r.company_id
    where a.company_id = v_company_id
      and (p_purchase_id is null or a.source_purchase_id = p_purchase_id)
      and (p_annotation_id is null or a.id = p_annotation_id)
    order by a.prepared_at desc, a.id
    limit p_page_size
    offset ((p_page::bigint - 1) * p_page_size)
  ) result_row;

  return jsonb_build_object(
    'items', v_items,
    'total_count', v_total,
    'page', p_page,
    'page_size', p_page_size
  );
end;
$function$;

revoke all on function public.rpc_list_purchase_reconciliations_v1(integer, integer, uuid, uuid) from public, anon, service_role;
grant execute on function public.rpc_list_purchase_reconciliations_v1(integer, integer, uuid, uuid) to authenticated;

commit;
