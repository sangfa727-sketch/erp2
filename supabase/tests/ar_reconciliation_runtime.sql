do $ar_runtime$
declare
  v_company uuid := '11111111-1111-4111-8111-111111111111';
  v_other_company uuid := '22222222-2222-4222-8222-222222222222';
  v_user uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  v_c_verified uuid := '33333333-3333-4333-8333-333333333331';
  v_c_linked uuid := '33333333-3333-4333-8333-333333333332';
  v_c_return uuid := '33333333-3333-4333-8333-333333333333';
  v_c_unlinked uuid := '33333333-3333-4333-8333-333333333334';
  v_c_mismatch uuid := '33333333-3333-4333-8333-333333333335';
  v_c_deleted uuid := '33333333-3333-4333-8333-333333333336';
  v_c_cash_return uuid := '33333333-3333-4333-8333-333333333337';
  v_c_missing uuid := '33333333-3333-4333-8333-333333333338';
  v_c_return_mismatch uuid := '33333333-3333-4333-8333-333333333339';
  v_c_zero uuid := '33333333-3333-4333-8333-333333333340';
  v_c_unlinked_only uuid := '33333333-3333-4333-8333-333333333341';
  v_t_verified uuid := '44444444-4444-4444-8444-444444444441';
  v_t_linked uuid := '44444444-4444-4444-8444-444444444442';
  v_t_return uuid := '44444444-4444-4444-8444-444444444443';
  v_t_unlinked uuid := '44444444-4444-4444-8444-444444444444';
  v_t_mismatch uuid := '44444444-4444-4444-8444-444444444445';
  v_t_deleted uuid := '44444444-4444-4444-8444-444444444446';
  v_t_unassigned uuid := '44444444-4444-4444-8444-444444444447';
  v_t_cash_return uuid := '44444444-4444-4444-8444-444444444448';
  v_t_missing uuid := '44444444-4444-4444-8444-444444444449';
  v_t_return_mismatch uuid := '44444444-4444-4444-8444-444444444450';
  v_t_other uuid := '44444444-4444-4444-8444-444444444451';
  v_t_reversed uuid := '44444444-4444-4444-8444-444444444452';
  v_t_zero uuid := '44444444-4444-4444-8444-444444444453';
  v_payment_linked uuid := '55555555-5555-4555-8555-555555555551';
  v_payment_unlinked uuid := '55555555-5555-4555-8555-555555555552';
  v_payment_unlinked_only uuid := '55555555-5555-4555-8555-555555555553';
  v_return_credit uuid := '66666666-6666-4666-8666-666666666661';
  v_return_cash uuid := '66666666-6666-4666-8666-666666666662';
  v_return_bad uuid := '66666666-6666-4666-8666-666666666663';
  v_return_voided_ok uuid := '66666666-6666-4666-8666-666666666664';
  v_return_voided_bad uuid := '66666666-6666-4666-8666-666666666665';
  v_data jsonb;
  v_row jsonb;
  v_result jsonb;
  v_payment_id uuid;
  v_failed boolean;
begin
  perform set_config('test.company_id',v_company::text,false);
  perform set_config('test.user_id',v_user::text,false);
  perform set_config('test.permissions','ar',false);

  insert into public.contacts(id,company_id,contact_name,contact_type,current_balance,is_deleted)
  values
    (v_c_verified,v_company,'Verified Customer','customer',80000,false),
    (v_c_linked,v_company,'Linked Payment Customer','customer',60000,false),
    (v_c_return,v_company,'Credit Return Customer','customer',80000,false),
    (v_c_unlinked,v_company,'Unallocated Payment Customer','customer',20000,false),
    (v_c_mismatch,v_company,'Legacy Mismatch Customer','customer',10000,false),
    (v_c_deleted,v_company,'Deleted Customer','customer',10000,true),
    (v_c_cash_return,v_company,'Cash Return Customer','customer',100000,false),
    (v_c_missing,v_company,'Missing Ledger Customer','customer',5000,false),
    (v_c_return_mismatch,v_company,'Return Mismatch Customer','customer',15000,false),
    (v_c_zero,v_company,'Zero Balance Customer','customer',0,false),
    (v_c_unlinked_only,v_company,'Unlinked Only Customer','customer',15000,false);

  insert into public.transactions(id,company_id,customer_id,trans_no,total_amount,amount_received,is_posted,is_reversed,ledger_entry_group_id,created_at)
  values
    (v_t_verified,v_company,v_c_verified,'AR-VERIFIED',100000,20000,true,false,'77777777-7777-4777-8777-777777777771',now()-interval '9 days'),
    (v_t_linked,v_company,v_c_linked,'AR-LINKED',100000,40000,true,false,'77777777-7777-4777-8777-777777777772',now()-interval '8 days'),
    (v_t_return,v_company,v_c_return,'AR-RETURN',100000,0,true,false,'77777777-7777-4777-8777-777777777773',now()-interval '7 days'),
    (v_t_unlinked,v_company,v_c_unlinked,'AR-UNLINKED',30000,0,true,false,'77777777-7777-4777-8777-777777777774',now()-interval '6 days'),
    (v_t_mismatch,v_company,v_c_mismatch,'AR-MISMATCH',40000,30000,true,false,'77777777-7777-4777-8777-777777777775',now()-interval '5 days'),
    (v_t_deleted,v_company,v_c_deleted,'AR-DELETED',10000,0,true,false,'77777777-7777-4777-8777-777777777776',now()-interval '4 days'),
    (v_t_unassigned,v_company,null,'AR-UNASSIGNED',15000,0,true,false,'77777777-7777-4777-8777-777777777777',now()-interval '3 days'),
    (v_t_cash_return,v_company,v_c_cash_return,'AR-CASH-RETURN',100000,0,true,false,'77777777-7777-4777-8777-777777777778',now()-interval '2 days'),
    (v_t_missing,v_company,v_c_missing,'AR-MISSING',5000,0,true,false,'77777777-7777-4777-8777-777777777779',now()-interval '1 day'),
    (v_t_return_mismatch,v_company,v_c_return_mismatch,'AR-RETURN-MISMATCH',20000,0,true,false,'77777777-7777-4777-8777-777777777780',now()),
    (v_t_other,v_other_company,v_c_verified,'OTHER-TENANT',999999,0,true,false,'88888888-8888-4888-8888-888888888881',now()),
    (v_t_reversed,v_company,v_c_verified,'AR-REVERSED',50000,0,true,true,'77777777-7777-4777-8777-777777777782',now()),
    (v_t_zero,v_company,v_c_zero,'AR-ZERO-BALANCE',10000,0,true,false,'77777777-7777-4777-8777-777777777783',now());

  insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description)
  values
    (v_company,'1100',80000,0,'77777777-7777-4777-8777-777777777771',v_t_verified,'verified sale AR'),
    (v_company,'1100',80000,0,'77777777-7777-4777-8777-777777777772',v_t_linked,'linked sale AR'),
    (v_company,'1100',100000,0,'77777777-7777-4777-8777-777777777773',v_t_return,'credit return sale AR'),
    (v_company,'1100',30000,0,'77777777-7777-4777-8777-777777777774',v_t_unlinked,'unlinked payment sale AR'),
    (v_company,'1100',40000,0,'77777777-7777-4777-8777-777777777775',v_t_mismatch,'legacy source mismatch'),
    (v_company,'1100',10000,0,'77777777-7777-4777-8777-777777777776',v_t_deleted,'deleted customer AR'),
    (v_company,'1100',15000,0,'77777777-7777-4777-8777-777777777777',v_t_unassigned,'unassigned customer AR'),
    (v_company,'1100',100000,0,'77777777-7777-4777-8777-777777777778',v_t_cash_return,'cash return sale AR'),
    (v_company,'1100',20000,0,'77777777-7777-4777-8777-777777777780',v_t_return_mismatch,'return mismatch sale AR'),
    (v_company,'1100',50000,0,'77777777-7777-4777-8777-777777777782',v_t_reversed,'reversed sale AR'),
    (v_company,'1100',10000,0,'77777777-7777-4777-8777-777777777783',v_t_zero,'zero customer balance sale AR'),
    (v_other_company,'1100',999999,0,'88888888-8888-4888-8888-888888888881',v_t_other,'other tenant');

  insert into public.ar_payments(id,company_id,contact_id,transaction_id,payment_date,amount,payment_method,created_at,idempotency_key,request_hash)
  values
    (v_payment_linked,v_company,v_c_linked,v_t_linked,current_date,20000,'cash',now(),'linked-payment','linked-hash'),
    (v_payment_unlinked,v_company,v_c_unlinked,null,current_date,10000,'cash',now(),'unlinked-payment','unlinked-hash'),
    (v_payment_unlinked_only,v_company,v_c_unlinked_only,null,current_date,5000,'cash',now(),'unlinked-only-payment','unlinked-only-hash');

  insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description)
  values
    (v_company,'1001',20000,0,'99999999-9999-4999-8999-999999999991',v_payment_linked,'linked AR payment cash'),
    (v_company,'1100',0,20000,'99999999-9999-4999-8999-999999999991',v_payment_linked,'linked AR payment'),
    (v_company,'1001',10000,0,'99999999-9999-4999-8999-999999999992',v_payment_unlinked,'unlinked AR payment cash'),
    (v_company,'1100',0,10000,'99999999-9999-4999-8999-999999999992',v_payment_unlinked,'unlinked AR payment'),
    (v_company,'1001',5000,0,'99999999-9999-4999-8999-999999999993',v_payment_unlinked_only,'unlinked-only payment cash'),
    (v_company,'1100',0,5000,'99999999-9999-4999-8999-999999999993',v_payment_unlinked_only,'unlinked-only AR payment');

  insert into public.sales_returns(id,company_id,original_transaction_id,customer_id,refund_method,total_amount,is_voided,ledger_entry_group_id)
  values
    (v_return_credit,v_company,v_t_return,v_c_return,'credit',20000,false,'aaaaaaaa-0000-4000-8000-000000000001'),
    (v_return_cash,v_company,v_t_cash_return,v_c_cash_return,'cash',20000,false,'aaaaaaaa-0000-4000-8000-000000000002'),
    (v_return_bad,v_company,v_t_return_mismatch,v_c_return_mismatch,'credit',5000,false,'aaaaaaaa-0000-4000-8000-000000000003'),
    (v_return_voided_ok,v_company,v_t_return,v_c_return,'credit',5000,true,'aaaaaaaa-0000-4000-8000-000000000004'),
    (v_return_voided_bad,v_company,v_t_return_mismatch,v_c_return_mismatch,'credit',3000,true,'aaaaaaaa-0000-4000-8000-000000000005');

  insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,reversal_of_entry_group_id,ref_id,description)
  values
    (v_company,'1100',0,20000,'aaaaaaaa-0000-4000-8000-000000000001',null,v_return_credit,'credit sales return'),
    (v_company,'1100',0,5000,'aaaaaaaa-0000-4000-8000-000000000004',null,v_return_voided_ok,'voided credit return original'),
    (v_company,'1100',5000,0,'aaaaaaaa-0000-4000-8000-000000000006','aaaaaaaa-0000-4000-8000-000000000004',v_return_voided_ok,'voided credit return reversal'),
    (v_company,'1100',0,3000,'aaaaaaaa-0000-4000-8000-000000000005',null,v_return_voided_bad,'voided return without journal reversal');

  v_data:=public.rpc_ar_reconciliation_v1(100,0);

  select item into v_row from jsonb_array_elements(v_data->'rows') item where item->>'transaction_id'=v_t_verified::text;
  if v_row is null or v_row->>'status'<>'verified' or (v_row->>'outstanding_balance')::numeric<>80000
     or (v_row->>'payment_enabled')::boolean is not true then
    raise exception 'AR RUNTIME: verified invoice source did not expose its verified outstanding balance';
  end if;

  select item into v_row from jsonb_array_elements(v_data->'rows') item where item->>'transaction_id'=v_t_linked::text;
  if v_row is null or v_row->>'status'<>'verified' or (v_row->>'outstanding_balance')::numeric<>60000 then
    raise exception 'AR RUNTIME: linked payment was not netted against the invoice';
  end if;

  select item into v_row from jsonb_array_elements(v_data->'rows') item where item->>'transaction_id'=v_t_return::text;
  if v_row is null or v_row->>'status'<>'verified' or (v_row->>'outstanding_balance')::numeric<>80000 then
    raise exception 'AR RUNTIME: credit sales return was not netted against the invoice';
  end if;

  select item into v_row from jsonb_array_elements(v_data->'rows') item where item->>'transaction_id'=v_t_cash_return::text;
  if v_row is null or v_row->>'status'<>'verified' or (v_row->>'outstanding_balance')::numeric<>100000 then
    raise exception 'AR RUNTIME: cash refund incorrectly reduced receivable';
  end if;

  select item into v_row from jsonb_array_elements(v_data->'rows') item where item->>'transaction_id'=v_t_unlinked::text;
  if v_row is null or v_row->>'status'<>'unallocated_customer_payment' or (v_row->>'payment_enabled')::boolean is not false then
    raise exception 'AR RUNTIME: unallocated customer-level payment did not quarantine invoice settlement';
  end if;

  select item into v_row from jsonb_array_elements(v_data->'rows') item where item->>'transaction_id'=v_t_mismatch::text;
  if v_row is null or v_row->>'status'<>'source_ledger_mismatch' or (v_row->>'payment_enabled')::boolean is not false then
    raise exception 'AR RUNTIME: legacy source mismatch was treated as payable';
  end if;

  select item into v_row from jsonb_array_elements(v_data->'rows') item where item->>'transaction_id'=v_t_deleted::text;
  if v_row is null or v_row->>'status'<>'deleted_customer' then
    raise exception 'AR RUNTIME: receivable for deleted customer was not quarantined';
  end if;

  select item into v_row from jsonb_array_elements(v_data->'rows') item where item->>'transaction_id'=v_t_unassigned::text;
  if v_row is null or v_row->>'status'<>'unassigned_customer' then
    raise exception 'AR RUNTIME: receivable without a customer was not quarantined';
  end if;

  select item into v_row from jsonb_array_elements(v_data->'rows') item where item->>'transaction_id'=v_t_missing::text;
  if v_row is null or v_row->>'status'<>'missing_source_ledger' then
    raise exception 'AR RUNTIME: receivable without source ledger was not quarantined';
  end if;

  select item into v_row from jsonb_array_elements(v_data->'rows') item where item->>'transaction_id'=v_t_return_mismatch::text;
  if v_row is null or v_row->>'status'<>'return_ledger_mismatch' then
    raise exception 'AR RUNTIME: credit return without matching ledger was not quarantined';
  end if;

  select item into v_row from jsonb_array_elements(v_data->'rows') item where item->>'transaction_id'=v_t_zero::text;
  if v_row is null or v_row->>'status'<>'verified' or (v_row->>'payment_enabled')::boolean is not false
     or (v_row->>'payment_max')::numeric<>0 then
    raise exception 'AR RUNTIME: verified invoice with zero customer balance exposed a payment action';
  end if;

  select item into v_row from jsonb_array_elements(v_data->'customer_reconciliation') item where item->>'customer_id'=v_c_mismatch::text;
  if v_row is null or (v_row->>'balance_variance')::numeric<>-30000 then
    raise exception 'AR RUNTIME: customer balance variance did not expose the legacy source mismatch';
  end if;
  if (v_data->'summary'->>'customer_balance_variance_total')::numeric<>65000 then
    raise exception 'AR RUNTIME: aggregate customer balance variance is incorrect';
  end if;

  select item into v_row from jsonb_array_elements(v_data->'customer_reconciliation') item where item->>'customer_id'=v_c_unlinked_only::text;
  if v_row is null or (v_row->>'unallocated_payment_total')::numeric<>5000
     or (v_row->>'balance_variance')::numeric<>20000 then
    raise exception 'AR RUNTIME: unallocated payment for customer without invoice was omitted from customer balance control';
  end if;

  if exists(select 1 from jsonb_array_elements(v_data->'rows') item where item->>'transaction_id'=v_t_other::text)
     or exists(select 1 from jsonb_array_elements(v_data->'rows') item where item->>'transaction_id'=v_t_reversed::text) then
    raise exception 'AR RUNTIME: cross-tenant or reversed transaction leaked into AR reconciliation';
  end if;

  v_result:=public.rpc_record_ar_payment_v2(
    'ar-pay-key-0001',v_c_verified,30000,'cash',v_t_verified,null,current_date,'runtime test'
  );
  v_payment_id:=(v_result->>'payment_id')::uuid;
  if v_payment_id is null or coalesce((v_result->>'success')::boolean,false) is not true then
    raise exception 'AR RUNTIME: verified invoice payment failed';
  end if;

  v_result:=public.rpc_record_ar_payment_v2(
    'ar-pay-key-0001',v_c_verified,30000,'cash',v_t_verified,null,current_date,'runtime test'
  );
  if (v_result->>'payment_id')::uuid<>v_payment_id or coalesce((v_result->>'idempotent_replay')::boolean,false) is not true then
    raise exception 'AR RUNTIME: payment idempotency replay was not stable';
  end if;

  v_failed:=false;
  begin
    perform public.rpc_record_ar_payment_v2(
      'ar-pay-key-over-1',v_c_verified,60000,'cash',v_t_verified,null,current_date,'overpayment'
    );
  exception when others then
    v_failed:=true;
  end;
  if not v_failed then raise exception 'AR RUNTIME: payment above verified invoice balance was accepted'; end if;

  v_result:=public.rpc_record_ar_payment_v2(
    'ar-pay-key-unlinked-customer',v_c_unlinked,5000,'cash',null,null,current_date,'customer-level payment'
  );
  if coalesce((v_result->>'success')::boolean,false) is not true then
    raise exception 'AR RUNTIME: customer-level unallocated payment path failed';
  end if;

  v_failed:=false;
  begin
    perform public.rpc_record_ar_payment_v2(
      'ar-pay-key-unalloc',v_c_unlinked,5000,'cash',v_t_unlinked,null,current_date,'blocked unallocated'
    );
  exception when others then
    v_failed:=true;
  end;
  if not v_failed then raise exception 'AR RUNTIME: invoice payment bypassed unallocated customer payment quarantine'; end if;

  v_failed:=false;
  begin
    perform public.rpc_record_ar_payment_v2(
      'ar-pay-key-mismatch',v_c_mismatch,1000,'cash',v_t_mismatch,null,current_date,'blocked mismatch'
    );
  exception when others then
    v_failed:=true;
  end;
  if not v_failed then raise exception 'AR RUNTIME: payment on mismatched source ledger was accepted'; end if;

  v_failed:=false;
  begin
    perform public.rpc_record_ar_payment_v2(
      'ar-pay-key-nan',v_c_verified,'NaN'::numeric,'cash',v_t_verified,null,current_date,'invalid numeric'
    );
  exception when others then
    v_failed:=true;
  end;
  if not v_failed then raise exception 'AR RUNTIME: non-finite payment amount was accepted'; end if;

  v_failed:=false;
  begin
    perform public.rpc_record_ar_payment_v2(
      'ar-pay-key-zero-balance',v_c_zero,1000,'cash',v_t_zero,null,current_date,'zero balance'
    );
  exception when others then
    v_failed:=true;
  end;
  if not v_failed then raise exception 'AR RUNTIME: invoice payment bypassed zero customer balance ceiling'; end if;

  v_result:=public.rpc_record_ar_payment_v2(
    'ar-pay-key-return',v_c_return,80000,'cash',v_t_return,null,current_date,'net of credit return'
  );
  if coalesce((v_result->>'success')::boolean,false) is not true then
    raise exception 'AR RUNTIME: payment net of verified credit return failed';
  end if;

  v_data:=public.rpc_ar_reconciliation_v1(2,0);
  if jsonb_array_length(v_data->'rows')<>2 or coalesce((v_data->>'has_more')::boolean,false) is not true then
    raise exception 'AR RUNTIME: reconciliation pagination is not stable';
  end if;

  perform set_config('test.permissions','',false);
  v_failed:=false;
  begin
    perform public.rpc_ar_reconciliation_v1(10,0);
  exception when insufficient_privilege then
    v_failed:=true;
  end;
  if not v_failed then raise exception 'AR RUNTIME: missing AR permission was accepted'; end if;
end
$ar_runtime$;
