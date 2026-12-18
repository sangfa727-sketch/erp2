-- Runtime regression tests; all data is synthetic and isolated to the CI database.
\set ON_ERROR_STOP on
BEGIN;

do $history_backfill$
begin
  if not exists (
    select 1 from public.ledger_reversal_claims
    where company_id='10000000-0000-4000-8000-000000000001'
      and original_entry_group_id='e0000000-0000-4000-8000-000000000001'
      and reversal_entry_group_id='f0000000-0000-4000-8000-000000000002'
  ) then
    raise exception 'Historical reversal claim was not backfilled';
  end if;
end;
$history_backfill$;

-- Normal postings, including company-specific accounts, are accepted.
insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,description)
values
 ('10000000-0000-4000-8000-000000000001','1001',125,0,'20000000-0000-4000-8000-000000000001','cash'),
 ('10000000-0000-4000-8000-000000000001','4000',0,125,'20000000-0000-4000-8000-000000000001','revenue'),
 ('10000000-0000-4000-8000-000000000001','X001',50,0,'20000000-0000-4000-8000-000000000002','custom account');

-- Invalid normal postings fail closed.
do $test$
begin
  begin
    insert into public.ledger(company_id,account_code,debit,credit)
    values ('10000000-0000-4000-8000-000000000001','X002',10,0);
    raise exception 'Expected inactive account posting to fail';
  exception when check_violation then null;
  end;
  begin
    insert into public.ledger(company_id,account_code,debit,credit)
    values ('10000000-0000-4000-8000-000000000001','X003',10,0);
    raise exception 'Expected global account type mismatch to fail';
  exception when check_violation then null;
  end;
  begin
    insert into public.ledger(company_id,account_code,debit,credit)
    values ('10000000-0000-4000-8000-000000000001','1001',10,10);
    raise exception 'Expected two-sided line to fail';
  exception when check_violation then null;
  end;
end;
$test$;

-- Original journal for a GRN: duplicate inventory lines exercise multiset matching.
insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,bank_account_id)
values
 ('10000000-0000-4000-8000-000000000001','1200',100,0,'30000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000001','inventory received A',null),
 ('10000000-0000-4000-8000-000000000001','1200',100,0,'30000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000001','inventory received B',null),
 ('10000000-0000-4000-8000-000000000001','2100',0,200,'30000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000001','supplier payable',null);
insert into public.grn(id,company_id,ledger_entry_group_id,grn_no)
values ('40000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001','GRN-CI-001');

-- A valid reversal can differ in description/ref/bank metadata and still pass.
update public.company_chart_of_accounts set is_active=false
where company_id='10000000-0000-4000-8000-000000000001' and code='1200';
insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,
                          description,reversal_of_entry_group_id,reversal_reason,bank_account_id)
values
 ('10000000-0000-4000-8000-000000000001','1200',0,100,'50000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000001','Reversal: inventory A', '30000000-0000-4000-8000-000000000001','GRN cancelled',null),
 ('10000000-0000-4000-8000-000000000001','1200',0,100,'50000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000001','Reversal: inventory B', '30000000-0000-4000-8000-000000000001','GRN cancelled',null),
 ('10000000-0000-4000-8000-000000000001','2100',200,0,'50000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000001','Reversal: payable', '30000000-0000-4000-8000-000000000001','GRN cancelled',null);
set constraints all immediate;

-- Once reversed, the original group is immutable against additional inserts.
do $test$
begin
  begin
    insert into public.ledger(company_id,account_code,debit,credit,entry_group_id)
    values ('10000000-0000-4000-8000-000000000001','1200',1,0,
      '30000000-0000-4000-8000-000000000001');
    raise exception 'Expected append to reversed original group to fail';
  exception when unique_violation then null;
  end;
end;
$test$;

-- GRN delete is allowed only after the complete reversal group exists.
delete from public.grn where id='40000000-0000-4000-8000-000000000001';

-- A GRN with a journal but no reversal cannot be deleted, including an empty
-- or missing original group edge case.
insert into public.grn(id,company_id,ledger_entry_group_id,grn_no)
values ('40000000-0000-4000-8000-000000000002','10000000-0000-4000-8000-000000000001','60000000-0000-4000-8000-000000000001','GRN-CI-002');
do $test$
begin
  begin
    delete from public.grn where id='40000000-0000-4000-8000-000000000002';
    raise exception 'Expected GRN deletion without a journal reversal to fail';
  exception when check_violation then null;
  end;
end;
$test$;

-- Separate unreversed source group for the incomplete-reversal test.
insert into public.ledger(company_id,account_code,debit,credit,entry_group_id)
values
 ('10000000-0000-4000-8000-000000000001','1001',50,0,'d0000000-0000-4000-8000-000000000001'),
 ('10000000-0000-4000-8000-000000000001','4000',0,50,'d0000000-0000-4000-8000-000000000001');

-- An incorrect swapped amount is rejected by the deferred duplicate-aware
-- multiset check at transaction constraint evaluation.
set constraints all deferred;
do $test$
begin
  begin
    insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,
      reversal_of_entry_group_id,reversal_reason)
    values ('10000000-0000-4000-8000-000000000001','1001',0,49,
      '70000000-0000-4000-8000-000000000001',
      'd0000000-0000-4000-8000-000000000001','bad reversal');
    set constraints all immediate;
    raise exception 'Expected mismatched reversal rows to fail';
  exception when check_violation then null;
  end;
end;
$test$;
set constraints all deferred;

-- A second reversal target is rejected by the BEFORE INSERT lock/check.
do $test$
begin
  begin
    insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,
      reversal_of_entry_group_id,reversal_reason)
    values ('10000000-0000-4000-8000-000000000001','1200',0,200,
      '80000000-0000-4000-8000-000000000001',
      '30000000-0000-4000-8000-000000000001','duplicate reversal');
    raise exception 'Expected duplicate reversal to fail';
  exception when unique_violation then null;
  end;
end;
$test$;

-- Empty/missing original ledger group is rejected at GRN delete time.
insert into public.grn(id,company_id,ledger_entry_group_id,grn_no)
values ('40000000-0000-4000-8000-000000000003','10000000-0000-4000-8000-000000000001','90000000-0000-4000-8000-000000000001','GRN-CI-003');
do $test$
begin
  begin
    delete from public.grn where id='40000000-0000-4000-8000-000000000003';
    raise exception 'Expected empty original journal deletion to fail';
  exception when check_violation then null;
  end;
end;
$test$;

-- A missing GRN ledger-group pointer must not bypass the delete guard.
insert into public.grn(id,company_id,ledger_entry_group_id,grn_no)
values ('40000000-0000-4000-8000-000000000004','10000000-0000-4000-8000-000000000001',null,'GRN-CI-004');
insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id)
values ('10000000-0000-4000-8000-000000000001','1001',1,0,
        'a1000000-0000-4000-8000-000000000001',
        '40000000-0000-4000-8000-000000000004');
do $test$
begin
  begin
    delete from public.grn where id='40000000-0000-4000-8000-000000000004';
    raise exception 'Expected GRN with ledger rows but missing group pointer to fail deletion';
  exception when check_violation then null;
  end;
end;
$test$;

do $contract$
begin
  if not (select relrowsecurity from pg_class where oid='public.ledger_reversal_claims'::regclass) then
    raise exception 'Reversal claim table must have RLS enabled';
  end if;
  if has_table_privilege('anon','public.ledger_reversal_claims','SELECT')
     or has_table_privilege('authenticated','public.ledger_reversal_claims','SELECT')
     or has_table_privilege('service_role','public.ledger_reversal_claims','SELECT') then
    raise exception 'API roles must not directly read the private reversal claim table';
  end if;
  if has_function_privilege('anon','public.fn_guard_ledger_insert_integrity()'::regprocedure,'EXECUTE')
     or has_function_privilege('authenticated','public.fn_validate_ledger_reversal_group()'::regprocedure,'EXECUTE')
     or has_function_privilege('service_role','public.fn_guard_grn_ledger_reversal_before_delete()'::regprocedure,'EXECUTE') then
    raise exception 'Trigger-only integrity functions must not be directly executable by API roles';
  end if;
end;
$contract$;

select 'LEDGER INSERT / REVERSAL / GRN DELETE REGRESSION TESTS PASSED' as result;
COMMIT;
