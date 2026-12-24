-- Run after annotation fixture, foundation migration, permission migration,
-- and purchase_reconciliation_annotation_runtime.sql in a disposable database only.
set search_path=public,pg_temp;

-- Missing permission must fail closed.
select set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false);
select set_config('request.jwt.claim.sub','90000000-0000-4000-8000-000000000001',false);
select set_config('test.permissions','',false);
set role authenticated;
do $no_permission$
begin
  begin
    perform public.rpc_list_purchase_reconciliations_v1();
    raise exception 'Unauthorized reconciliation read unexpectedly succeeded';
  exception when sqlstate '42501' then null;
  end;
end
$no_permission$;
reset role;

-- Preparer may read company A history, including independent review attribution.
select set_config('test.permissions','purchase_reconciliation_prepare',false);
set role authenticated;
do $read_company_a$
declare v_result jsonb; v_item jsonb;
begin
  v_result := public.rpc_list_purchase_reconciliations_v1(1,25,null,null);
  if (v_result->>'total_count')::integer <> 2 then
    raise exception 'Company-scoped read returned unexpected total';
  end if;
  select value into v_item
  from jsonb_array_elements(v_result->'items')
  where value->'review' <> 'null'::jsonb
  limit 1;
  if v_item is null then raise exception 'Reviewed annotation was not returned'; end if;
  if v_item->>'preparer_name' <> 'Preparer One' then
    raise exception 'Preparer attribution was not returned';
  end if;
  if v_item->'review'->>'reviewer_name' <> 'Reviewer Two' then
    raise exception 'Independent reviewer attribution was not returned';
  end if;
  if v_item->'review'->>'accounting_net_effect_decision' <> 'approved'
     or v_item->'review'->>'source_group_linkage_decision' <> 'rejected' then
    raise exception 'Independent review decisions were not preserved';
  end if;
  v_result := public.rpc_list_purchase_reconciliations_v1(1,1,'30000000-0000-4000-8000-000000000001',null);
  if (v_result->>'total_count')::integer <> 2
     or jsonb_array_length(v_result->'items') <> 1 then
    raise exception 'Filtered Purchase read returned an incorrect result';
  end if;
  v_result := public.rpc_list_purchase_reconciliations_v1(2,1,null,null);
  if jsonb_array_length(v_result->'items') <> 1 then
    raise exception 'Pagination did not return the expected second page';
  end if;
  begin
    perform public.rpc_list_purchase_reconciliations_v1(1,101,null,null);
    raise exception 'Page size upper bound was not enforced';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform public.rpc_list_purchase_reconciliations_v1(2147483647,100,null,null);
    if false then raise exception 'unreachable'; end if;
  exception when numeric_value_out_of_range then
    raise exception 'Large page arithmetic overflowed';
  end;
end
$read_company_a$;
reset role;

-- A user in company B cannot enumerate company A annotations by broad or exact filter.
select set_config('test.company_a_annotation_id',(
  select id::text
  from public.purchase_reconciliation_annotations
  where company_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
  order by prepared_at, id
  limit 1
),false);
select set_config('test.company_id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',false);
select set_config('request.jwt.claim.sub','90000000-0000-4000-8000-000000000003',false);
select set_config('test.permissions','purchase_reconciliation_review',false);
set role authenticated;
do $tenant$
declare
  v_result jsonb;
  v_annotation_id uuid;
begin
  v_annotation_id := current_setting('test.company_a_annotation_id')::uuid;
  if v_annotation_id is null then
    raise exception 'Company A fixture annotation is missing';
  end if;

  v_result := public.rpc_list_purchase_reconciliations_v1(1,100,null,null);
  if (v_result->>'total_count')::integer <> 0
     or jsonb_array_length(v_result->'items') <> 0 then
    raise exception 'Cross-tenant annotation was returned';
  end if;
  v_result := public.rpc_list_purchase_reconciliations_v1(
    1,100,null,v_annotation_id
  );
  if (v_result->>'total_count')::integer <> 0 then
    raise exception 'Cross-tenant annotation filter leaked a record';
  end if;
end
$tenant$;
reset role;

-- Reviewer-only permission permits read access for an independent reviewer.
select set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false);
select set_config('request.jwt.claim.sub','90000000-0000-4000-8000-000000000002',false);
select set_config('test.permissions','purchase_reconciliation_review',false);
set role authenticated;
do $reviewer_only$
declare v_result jsonb;
begin
  v_result := public.rpc_list_purchase_reconciliations_v1(1,25,null,null);
  if (v_result->>'total_count')::integer <> 2
     or jsonb_array_length(v_result->'items') <> 2 then
    raise exception 'Reviewer-only permission did not allow company-scoped read';
  end if;
end
$reviewer_only$;
reset role;

-- Source tables remain unchanged by the read-only RPC.

-- A read must not append audit/history rows or alter source reconciliation records.
select set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false);
select set_config('request.jwt.claim.sub','90000000-0000-4000-8000-000000000002',false);
select set_config('test.permissions','purchase_reconciliation_review',false);
select set_config('test.annotation_count_before',(
  select count(*)::text from public.purchase_reconciliation_annotations
  where company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
),false);
select set_config('test.review_count_before',(
  select count(*)::text from public.purchase_reconciliation_reviews
  where company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
),false);
select set_config('test.audit_count_before',(
  select count(*)::text from public.audit_events
  where company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
),false);
set role authenticated;
do $read_has_no_side_effects$
begin
  perform public.rpc_list_purchase_reconciliations_v1(1,25,null,null);
end
$read_has_no_side_effects$;
reset role;
do $assert_read_is_pure$
begin
  if (select count(*) from public.purchase_reconciliation_annotations
      where company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa')
      <> current_setting('test.annotation_count_before')::bigint then
    raise exception 'Read RPC changed annotation history';
  end if;
  if (select count(*) from public.purchase_reconciliation_reviews
      where company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa')
      <> current_setting('test.review_count_before')::bigint then
    raise exception 'Read RPC changed review history';
  end if;
  if (select count(*) from public.audit_events
      where company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa')
      <> current_setting('test.audit_count_before')::bigint then
    raise exception 'Read RPC appended an audit event';
  end if;
end
$assert_read_is_pure$;
