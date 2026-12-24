-- Run after the fixture and migration in a disposable database only.
set search_path=public,pg_temp;

create or replace function public.test_fail_reconciliation_audit()
returns trigger language plpgsql
as $$
begin
  if current_setting('test.fail_audit',true)='true'
     and new.event_name like 'purchase_reconciliation_%' then
    raise exception 'injected audit failure';
  end if;
  return new;
end
$$;
create trigger test_fail_reconciliation_audit
before insert on public.audit_events
for each row execute function public.test_fail_reconciliation_audit();

-- Unauthorized preparation is rejected.
select set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false);
select set_config('request.jwt.claim.sub','90000000-0000-4000-8000-000000000001',false);
select set_config('test.permissions','',false);
set role authenticated;
do $unauthorized$
begin
  begin
    perform public.rpc_prepare_purchase_reconciliation_v1(
      'PO-000012','60000000-0000-4000-8000-000000000001',
      '30000000-0000-4000-8000-000000000001',
      array['40000000-0000-4000-8000-000000000001'::uuid],
      array['50000000-0000-4000-8000-000000000001'::uuid],
      '[{"kind":"source","source":"fixture","reference":"evidence-rollback","captured_at":"2026-12-25T00:00:00Z","description":"Rollback test evidence"}]'::jsonb,
      'unresolved','unresolved','Initial investigation');
    raise exception 'Unauthorized preparation unexpectedly succeeded';
  exception when sqlstate '42501' then null;
  end;
end
$unauthorized$;
select set_config('test.permissions','purchase_reconciliation_prepare',false);
reset role;

-- Audit failure must roll back the annotation row atomically.
do $audit_rollback$
begin
  perform set_config('test.fail_audit','true',true);
  begin
    perform public.rpc_prepare_purchase_reconciliation_v1(
      'PO-000012','60000000-0000-4000-8000-000000000009',
      '30000000-0000-4000-8000-000000000001',
      array['40000000-0000-4000-8000-000000000001'::uuid,'40000000-0000-4000-8000-000000000002'::uuid],
      array['50000000-0000-4000-8000-000000000001'::uuid],
      '[{"kind":"source","source":"fixture","reference":"evidence-rollback","captured_at":"2026-12-25T00:00:00Z","description":"Rollback test evidence"}]'::jsonb,
      'unresolved','unresolved','Audit rollback test');
    raise exception 'Injected audit failure did not occur';
  exception when others then
    if sqlerrm<>'injected audit failure' then raise; end if;
  end;
  perform set_config('test.fail_audit','false',true);
  if exists(select 1 from public.purchase_reconciliation_annotations where request_id='60000000-0000-4000-8000-000000000009') then
    raise exception 'Annotation survived audit failure';
  end if;
end
$audit_rollback$;

-- Ungrouped Ledger rows cannot be represented as a complete source-group set.
do $ungrouped$
begin
  begin
    perform public.rpc_prepare_purchase_reconciliation_v1(
      'PO-000012','60000000-0000-4000-8000-000000000008',
      '30000000-0000-4000-8000-000000000001',
      array['40000000-0000-4000-8000-000000000008'::uuid],
      array['50000000-0000-4000-8000-000000000001'::uuid],
      '[{"kind":"source","source":"fixture","reference":"ungrouped","captured_at":"2026-12-25T00:00:00Z","description":"Ungrouped ledger row"}]'::jsonb,
      'unresolved','unresolved','Ungrouped source test');
    raise exception 'Ungrouped Ledger entry was accepted';
  exception when sqlstate '22023' then null;
  end;
end
$ungrouped$;

-- Prepare the annotation as actor 1.
set role authenticated;
select public.rpc_prepare_purchase_reconciliation_v1(
  'PO-000012','60000000-0000-4000-8000-000000000001',
  '30000000-0000-4000-8000-000000000001',
  array[
    '40000000-0000-4000-8000-000000000001'::uuid,
    '40000000-0000-4000-8000-000000000002'::uuid,
    '40000000-0000-4000-8000-000000000003'::uuid,
    '40000000-0000-4000-8000-000000000004'::uuid,
    '40000000-0000-4000-8000-000000000005'::uuid,
    '40000000-0000-4000-8000-000000000006'::uuid,
    '40000000-0000-4000-8000-000000000007'::uuid
  ],
  array[
    '50000000-0000-4000-8000-000000000001'::uuid,
    '50000000-0000-4000-8000-000000000002'::uuid,
    '50000000-0000-4000-8000-000000000003'::uuid,
    '50000000-0000-4000-8000-000000000004'::uuid
  ],
  '[{"kind":"historical-ledger","source":"fixture-ledger","reference":"evidence-001","captured_at":"2026-12-25T00:00:00Z","description":"Historical ledger extract","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}]'::jsonb,
  'unresolved','unresolved','Aggregate arithmetic is known; source linkage remains unresolved.',
  'Do not infer target group from amount, time, or description.'
);

-- Switch to the fixture owner for direct assertions; the application role has no table SELECT.
reset role;
select set_config('test.annotation_id',(select id::text from public.purchase_reconciliation_annotations where request_id='60000000-0000-4000-8000-000000000001'),false);

-- Same request and payload returns the original row; changed payload is rejected.
do $idempotency$
declare v_count integer;
begin
  perform public.rpc_prepare_purchase_reconciliation_v1(
    'PO-000012','60000000-0000-4000-8000-000000000001',
    '30000000-0000-4000-8000-000000000001',
    array[
      '40000000-0000-4000-8000-000000000001'::uuid,
      '40000000-0000-4000-8000-000000000002'::uuid,
      '40000000-0000-4000-8000-000000000003'::uuid,
      '40000000-0000-4000-8000-000000000004'::uuid,
      '40000000-0000-4000-8000-000000000005'::uuid,
      '40000000-0000-4000-8000-000000000006'::uuid,
      '40000000-0000-4000-8000-000000000007'::uuid
    ],
    array[
      '50000000-0000-4000-8000-000000000001'::uuid,
      '50000000-0000-4000-8000-000000000002'::uuid,
      '50000000-0000-4000-8000-000000000003'::uuid,
      '50000000-0000-4000-8000-000000000004'::uuid
    ],
    '[{"kind":"historical-ledger","source":"fixture-ledger","reference":"evidence-001","captured_at":"2026-12-25T00:00:00Z","description":"Historical ledger extract","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}]'::jsonb,
    'unresolved','unresolved','Aggregate arithmetic is known; source linkage remains unresolved.',
    'Do not infer target group from amount, time, or description.');
  select count(*) into v_count from public.purchase_reconciliation_annotations;
  if v_count<>1 then raise exception 'Idempotent replay created a duplicate annotation'; end if;
  perform set_config('request.jwt.claim.sub','90000000-0000-4000-8000-000000000002',true);
  begin
    perform public.rpc_prepare_purchase_reconciliation_v1(
      'PO-000012','60000000-0000-4000-8000-000000000001',
      '30000000-0000-4000-8000-000000000001',
      array[
        '40000000-0000-4000-8000-000000000001'::uuid,
        '40000000-0000-4000-8000-000000000002'::uuid,
        '40000000-0000-4000-8000-000000000003'::uuid,
        '40000000-0000-4000-8000-000000000004'::uuid,
        '40000000-0000-4000-8000-000000000005'::uuid,
        '40000000-0000-4000-8000-000000000006'::uuid,
        '40000000-0000-4000-8000-000000000007'::uuid
      ],
      array[
        '50000000-0000-4000-8000-000000000001'::uuid,
        '50000000-0000-4000-8000-000000000002'::uuid,
        '50000000-0000-4000-8000-000000000003'::uuid,
        '50000000-0000-4000-8000-000000000004'::uuid
      ],
      '[{"kind":"historical-ledger","source":"fixture-ledger","reference":"evidence-001","captured_at":"2026-12-25T00:00:00Z","description":"Historical ledger extract","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}]'::jsonb,
      'unresolved','unresolved','Aggregate arithmetic is known; source linkage remains unresolved.',
      'Do not infer target group from amount, time, or description.');
    raise exception 'Different actor replayed another preparer request';
  exception when sqlstate '22023' then null;
  end;
  perform set_config('request.jwt.claim.sub','90000000-0000-4000-8000-000000000001',true);
  begin
    perform public.rpc_prepare_purchase_reconciliation_v1(
      'PO-000012','60000000-0000-4000-8000-000000000001',
      '30000000-0000-4000-8000-000000000001',
      array['40000000-0000-4000-8000-000000000001'::uuid],
      array['50000000-0000-4000-8000-000000000001'::uuid],
      '[{"kind":"source","source":"fixture","reference":"different","captured_at":"2026-12-25T00:00:00Z","description":"Different payload"}]'::jsonb,
      'unresolved','unresolved','Changed payload');
    raise exception 'Changed payload reused the same request ID';
  exception when sqlstate '22023' then null;
  end;
end
$idempotency$;

-- Preparer cannot self-review.
select set_config('test.permissions','purchase_reconciliation_review',false);
set role authenticated;
do $self_review$
declare v_id uuid;
begin
  v_id := current_setting('test.annotation_id')::uuid;
  begin
    perform public.rpc_review_purchase_reconciliation_v1(v_id,'70000000-0000-4000-8000-000000000001','approved','approved','Self approval attempt');
    raise exception 'Preparer self-review unexpectedly succeeded';
  exception when sqlstate '42501' then null;
  end;
end
$self_review$;
reset role;

-- Independent actor in same company can review; review is append-only.
select set_config('request.jwt.claim.sub','90000000-0000-4000-8000-000000000002',false);
set role authenticated;
do $independent_review$
declare v_id uuid; v_count integer;
begin
  v_id := current_setting('test.annotation_id')::uuid;
  perform public.rpc_review_purchase_reconciliation_v1(v_id,'70000000-0000-4000-8000-000000000002','approved','rejected','Independent review confirms net arithmetic only; source linkage remains unresolved.');
  begin
    perform public.rpc_review_purchase_reconciliation_v1(v_id,'70000000-0000-4000-8000-000000000003','rejected','rejected','Duplicate review attempt');
    raise exception 'Second review unexpectedly succeeded';
  exception when unique_violation then null;
  end;
end
$independent_review$;
reset role;
do $review_assert$
begin
  if (select count(*) from public.purchase_reconciliation_reviews where annotation_id=current_setting('test.annotation_id')::uuid)<>1 then
    raise exception 'Independent review was not recorded exactly once';
  end if;
  if not exists(select 1 from public.purchase_reconciliation_reviews
                where annotation_id=current_setting('test.annotation_id')::uuid
                  and accounting_net_effect_decision='approved'
                  and source_group_linkage_decision='rejected') then
    raise exception 'Independent review did not preserve separate conclusion decisions';
  end if;
end
$review_assert$;

-- A correction creates a new revision and preserves the reviewed original.
select set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false);
select set_config('request.jwt.claim.sub','90000000-0000-4000-8000-000000000001',false);
select set_config('test.permissions','purchase_reconciliation_prepare',false);
set role authenticated;
select public.rpc_prepare_purchase_reconciliation_v1(
  'PO-000012','60000000-0000-4000-8000-000000000005',
  '30000000-0000-4000-8000-000000000001',
  array[
    '40000000-0000-4000-8000-000000000001'::uuid,
    '40000000-0000-4000-8000-000000000002'::uuid,
    '40000000-0000-4000-8000-000000000003'::uuid,
    '40000000-0000-4000-8000-000000000004'::uuid,
    '40000000-0000-4000-8000-000000000005'::uuid,
    '40000000-0000-4000-8000-000000000006'::uuid,
    '40000000-0000-4000-8000-000000000007'::uuid
  ],
  array[
    '50000000-0000-4000-8000-000000000001'::uuid,
    '50000000-0000-4000-8000-000000000002'::uuid,
    '50000000-0000-4000-8000-000000000003'::uuid,
    '50000000-0000-4000-8000-000000000004'::uuid
  ],
  '[{"kind":"historical-ledger","source":"fixture-ledger","reference":"evidence-002","captured_at":"2026-12-25T00:00:00Z","description":"Supplemental historical evidence"}]'::jsonb,
  'unresolved','unresolved','Supplemental evidence added; conclusion remains unresolved.',
  'No inferred source-group mapping.',
  current_setting('test.annotation_id')::uuid
);
reset role;
do $revision$
begin
  if (select count(*) from public.purchase_reconciliation_annotations)<>2
     or not exists(select 1 from public.purchase_reconciliation_annotations
                   where supersedes_annotation_id=current_setting('test.annotation_id')::uuid and revision_no=2)
     or not exists(select 1 from public.purchase_reconciliation_annotations
                   where id=current_setting('test.annotation_id')::uuid and revision_no=1) then
    raise exception 'Superseding annotation did not preserve append-only revision history';
  end if;
end
$revision$;

-- Cross-tenant review must not disclose or approve the other company's case.
select set_config('test.permissions','purchase_reconciliation_prepare,purchase_reconciliation_review',false);
select set_config('test.company_id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',false);
select set_config('request.jwt.claim.sub','90000000-0000-4000-8000-000000000003',false);
set role authenticated;
do $tenant$
begin
  begin
    perform public.rpc_review_purchase_reconciliation_v1(
      current_setting('test.annotation_id')::uuid,
      '70000000-0000-4000-8000-000000000004','approved','approved','Cross tenant attempt');
    raise exception 'Cross-tenant review unexpectedly succeeded';
  exception when sqlstate '42501' then null;
  end;
  begin
    perform public.rpc_prepare_purchase_reconciliation_v1(
      'PO-OTHER','60000000-0000-4000-8000-000000000003',
      '30000000-0000-4000-8000-000000000001',
      array['40000000-0000-4000-8000-000000000001'::uuid],
      array['50000000-0000-4000-8000-000000000001'::uuid],
      '[{"kind":"source","source":"fixture","reference":"cross-tenant","captured_at":"2026-12-25T00:00:00Z","description":"Cross tenant"}]'::jsonb,
      'unresolved','unresolved','Cross tenant source attempt');
    raise exception 'Cross-tenant Purchase reference unexpectedly succeeded';
  exception when sqlstate '42501' then null;
  end;
end
$tenant$;
reset role;

-- Direct API table access is denied; owner-level mutation triggers reject changes.
do $permission_patch$
declare v_definition text;
begin
  v_definition := pg_get_functiondef('public.rpc_owner_set_admin_permissions(uuid,text[])'::regprocedure);
  if position('purchase_currency_classify' in v_definition)=0
     or position('purchase_reconciliation_prepare' in v_definition)=0
     or position('purchase_reconciliation_review' in v_definition)=0 then
    raise exception 'Owner Admin permission allow-list was not extended with all special actions';
  end if;
end
$permission_patch$;

do $immutability$
declare v_id uuid;
begin
  if has_table_privilege('authenticated','public.purchase_reconciliation_annotations','select')
     or has_table_privilege('authenticated','public.purchase_reconciliation_annotations','insert')
     or has_table_privilege('anon','public.purchase_reconciliation_annotations','select')
     or has_table_privilege('anon','public.purchase_reconciliation_reviews','insert')
     or has_table_privilege('service_role','public.purchase_reconciliation_reviews','select') then
    raise exception 'Direct API table privileges must remain revoked';
  end if;
  select id into v_id from public.purchase_reconciliation_annotations limit 1;
  begin
    update public.purchase_reconciliation_annotations set rationale='tampered' where id=v_id;
    raise exception 'Annotation UPDATE unexpectedly succeeded';
  exception when sqlstate '55000' then null;
  end;
  begin
    delete from public.purchase_reconciliation_annotations where id=v_id;
    raise exception 'Annotation DELETE unexpectedly succeeded';
  exception when sqlstate '55000' then null;
  end;
  begin
    truncate table public.purchase_reconciliation_reviews;
    raise exception 'Review TRUNCATE unexpectedly succeeded';
  exception when sqlstate '55000' then null;
  end;
  if (select count(*) from public.ledger)<>8 then
    raise exception 'Ledger source rows were changed';
  end if;
  if (select count(*) from public.audit_events where event_name like 'purchase_reconciliation_%')<>3 then
    raise exception 'Expected prepare, review, and superseding-annotation audit events';
  end if;
end
$immutability$;

do $acl$
begin
  if not has_function_privilege('authenticated','public.rpc_prepare_purchase_reconciliation_v1(text,uuid,uuid,uuid[],uuid[],jsonb,text,text,text,text,uuid)','EXECUTE')
     or not has_function_privilege('authenticated','public.rpc_review_purchase_reconciliation_v1(uuid,uuid,text,text,text)','EXECUTE') then
    raise exception 'Authenticated must execute the controlled RPCs';
  end if;
  if has_function_privilege('anon','public.rpc_prepare_purchase_reconciliation_v1(text,uuid,uuid,uuid[],uuid[],jsonb,text,text,text,text,uuid)','EXECUTE')
     or has_function_privilege('service_role','public.rpc_review_purchase_reconciliation_v1(uuid,uuid,text,text,text)','EXECUTE')
     or has_function_privilege('service_role','public.rpc_prepare_purchase_reconciliation_v1(text,uuid,uuid,uuid[],uuid[],jsonb,text,text,text,text,uuid)','EXECUTE')
     or has_function_privilege('anon','public.rpc_review_purchase_reconciliation_v1(uuid,uuid,text,text,text)','EXECUTE') then
    raise exception 'anon and service_role must not execute the controlled RPCs';
  end if;
end
$acl$;
