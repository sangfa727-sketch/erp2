do $ar_detail_runtime$
declare
  v_company uuid := '11111111-1111-4111-8111-111111111111';
  v_other uuid := '22222222-2222-4222-8222-222222222222';
  v_user uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  v_customer uuid := '33333333-3333-4333-8333-333333333351';
  v_tx uuid := '44444444-4444-4444-8444-444444444461';
  v_payment uuid := '55555555-5555-4555-8555-555555555561';
  v_return uuid := '66666666-6666-4666-8666-666666666671';
  v_tx_cash uuid := '44444444-4444-4444-8444-444444444462';
  v_tx_missing uuid := '44444444-4444-4444-8444-444444444463';
  v_tx_mismatch uuid := '44444444-4444-4444-8444-444444444464';
  v_return_cash uuid := '66666666-6666-4666-8666-666666666672';
  v_return_bad uuid := '66666666-6666-4666-8666-666666666673';
  v_data jsonb;
  v_failed boolean := false;
begin
  perform set_config('test.company_id',v_company::text,false);
  perform set_config('test.user_id',v_user::text,false);
  perform set_config('test.permissions','ar',false);
  insert into public.contacts(id,company_id,contact_name,contact_type,current_balance)
  values(v_customer,v_company,'Detail Customer','customer',80000);
  insert into public.transactions(id,company_id,customer_id,trans_no,total_amount,amount_received,is_posted,is_reversed,ledger_entry_group_id)
  values(v_tx,v_company,v_customer,'DETAIL-001',100000,40000,true,false,'78777777-7777-4777-8777-777777777771');
  insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description)
  values
    (v_company,'1100',80000,0,'78777777-7777-4777-8777-777777777771',v_tx,'source AR'),
    (v_company,'4000',0,80000,'78777777-7777-4777-8777-777777777771',v_tx,'sales revenue');
  insert into public.ar_payments(id,company_id,contact_id,transaction_id,payment_date,amount,payment_method,created_at)
  values(v_payment,v_company,v_customer,v_tx,current_date,20000,'cash',now());
  insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description)
  values
    (v_company,'1001',20000,0,'98999999-9999-4999-8999-999999999991',v_payment,'cash received'),
    (v_company,'1100',0,20000,'98999999-9999-4999-8999-999999999991',v_payment,'AR settled');
  insert into public.sales_returns(id,company_id,original_transaction_id,customer_id,refund_method,total_amount,is_voided,ledger_entry_group_id)
  values(v_return,v_company,v_tx,v_customer,'credit',5000,false,'bbbbbbbb-0000-4000-8000-000000000001');
  insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description)
  values(v_company,'1100',0,5000,'bbbbbbbb-0000-4000-8000-000000000001',v_return,'credit return AR');

  v_data:=public.rpc_ar_transaction_source_detail_v1(v_tx);
  if v_data->'transaction'->>'trans_no'<>'DETAIL-001'
     or v_data->'integrity'->>'status'<>'verified'
     or (v_data->'integrity'->>'expected_source_ar')::numeric<>80000
     or (v_data->'integrity'->>'verified_outstanding')::numeric<>55000
     or (v_data->'customer_reconciliation'->>'verified_invoice_balance')::numeric<>55000
     or (v_data->'customer_reconciliation'->>'balance_variance')::numeric<>25000
     or jsonb_array_length(v_data->'source_ledger')<>2
     or jsonb_array_length(v_data->'payments')<>1
     or jsonb_array_length(v_data->'payments'->0->'ledger')<>2
     or jsonb_array_length(v_data->'returns')<>1
     or jsonb_array_length(v_data->'returns'->0->'ledger')<>1 then
    raise exception 'AR DETAIL RUNTIME: transaction/payment/return lineage did not match expected detail';
  end if;

  insert into public.transactions(id,company_id,customer_id,trans_no,total_amount,amount_received,is_posted,is_reversed)
  values
    (v_tx_cash,v_company,v_customer,'DETAIL-CASH-RETURN',100000,20000,true,false),
    (v_tx_missing,v_company,v_customer,'DETAIL-MISSING-LEDGER',50000,0,true,false),
    (v_tx_mismatch,v_company,v_customer,'DETAIL-RETURN-MISMATCH',100000,0,true,false);
  insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description)
  values
    (v_company,'1100',80000,0,'78777777-7777-4777-8777-777777777772',v_tx_cash,'cash-return sale AR'),
    (v_company,'1100',100000,0,'78777777-7777-4777-8777-777777777773',v_tx_mismatch,'return-mismatch sale AR');
  insert into public.sales_returns(id,company_id,original_transaction_id,customer_id,refund_method,total_amount,is_voided,ledger_entry_group_id)
  values
    (v_return_cash,v_company,v_tx_cash,v_customer,'cash',20000,false,'bbbbbbbb-0000-4000-8000-000000000002'),
    (v_return_bad,v_company,v_tx_mismatch,v_customer,'credit',5000,false,'bbbbbbbb-0000-4000-8000-000000000003');
  insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description)
  values(v_company,'1001',20000,0,'bbbbbbbb-0000-4000-8000-000000000002',v_return_cash,'cash refund'),
        (v_company,'1100',0,3000,'bbbbbbbb-0000-4000-8000-000000000003',v_return_bad,'incorrect credit return AR');

  v_data:=public.rpc_ar_transaction_source_detail_v1(v_tx_cash);
  if v_data->'integrity'->>'status'<>'verified'
     or (v_data->'integrity'->>'verified_outstanding')::numeric<>80000
     or jsonb_array_length(v_data->'returns')<>1 then
    raise exception 'AR DETAIL RUNTIME: cash refund incorrectly reduced receivable';
  end if;

  v_data:=public.rpc_ar_transaction_source_detail_v1(v_tx_missing);
  if v_data->'integrity'->>'status'<>'missing_source_ledger' then
    raise exception 'AR DETAIL RUNTIME: missing source ledger was not flagged';
  end if;

  v_data:=public.rpc_ar_transaction_source_detail_v1(v_tx_mismatch);
  if v_data->'integrity'->>'status'<>'return_ledger_mismatch' then
    raise exception 'AR DETAIL RUNTIME: mismatched credit return was not flagged';
  end if;

  perform set_config('test.company_id',v_other::text,false);
  v_failed:=false;
  begin
    perform public.rpc_ar_transaction_source_detail_v1(v_tx);
  exception when insufficient_privilege or no_data_found then
    v_failed:=true;
  end;
  if not v_failed then raise exception 'AR DETAIL RUNTIME: cross-tenant transaction access was not denied'; end if;

  perform set_config('test.company_id',v_company::text,false);
  perform set_config('test.permissions','',false);
  v_failed:=false;
  begin
    perform public.rpc_ar_transaction_source_detail_v1(v_tx);
  exception when insufficient_privilege then
    v_failed:=true;
  end;
  if not v_failed then raise exception 'AR DETAIL RUNTIME: missing AR permission was not denied'; end if;
end
$ar_detail_runtime$;
