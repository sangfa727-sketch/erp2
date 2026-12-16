do $ap_runtime$
declare
  v_company uuid := '11111111-1111-4111-8111-111111111111';
  v_other_company uuid := '22222222-2222-4222-8222-222222222222';
  v_supplier uuid := '33333333-3333-4333-8333-333333333333';
  v_supplier_unlinked uuid := 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
  v_supplier_zero uuid := '12121212-1212-4212-8212-121212121212';
  v_supplier_partial uuid := '14141414-1414-4414-8414-141414141414';
  v_supplier_reversed_grn uuid := '19191919-1919-4919-8919-191919191919';
  v_supplier_missing_grn uuid := '25252525-2525-4525-8525-252525252525';
  v_verified uuid := '44444444-4444-4444-8444-444444444444';
  v_unresolved uuid := '55555555-5555-4555-8555-555555555555';
  v_open uuid := '66666666-6666-4666-8666-666666666666';
  v_reversed uuid := '77777777-7777-4777-8777-777777777777';
  v_unlinked_purchase uuid := 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
  v_unlinked_payment uuid := 'ffffffff-ffff-4fff-8fff-ffffffffffff';
  v_zero_balance_purchase uuid := '13131313-1313-4313-8313-131313131313';
  v_partial_purchase uuid := '15151515-1515-4515-8515-151515151515';
  v_partial_grn uuid := '16161616-1616-4616-8616-161616161616';
  v_partial_group uuid := '17171717-1717-4717-8717-171717171717';
  v_reversed_grn_purchase uuid := '20202020-2020-4020-8020-202020202020';
  v_reversed_grn uuid := '21212121-2121-4121-8121-212121212121';
  v_reversed_grn_group uuid := '22222222-2222-4222-8222-222222222222';
  v_reversed_grn_reversal_group uuid := '23232323-2323-4323-8323-232323232323';
  v_missing_grn_purchase uuid := '26262626-2626-4626-8626-262626262626';
  v_missing_grn uuid := '27272727-2727-4727-8727-272727272727';
  v_missing_grn_group uuid := '28282828-2828-4828-8828-282828282828';
  v_group uuid := '88888888-8888-4888-8888-888888888888';
  v_payment uuid := '99999999-9999-4999-8999-999999999999';
  v_data jsonb;
  v_row jsonb;
  v_result jsonb;
  v_failed boolean;
begin
  perform set_config('test.company_id',v_company::text,false);
  perform set_config('test.user_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false);
  perform set_config('test.permissions','ap',false);
  insert into public.contacts(id,company_id,contact_name,contact_type,current_balance)
  values
    (v_supplier,v_company,'Supplier A','supplier',100000),
    (v_supplier_unlinked,v_company,'Supplier B','supplier',15000),
    (v_supplier_zero,v_company,'Supplier C','supplier',0),
    (v_supplier_partial,v_company,'Supplier D','supplier',15000),
    (v_supplier_reversed_grn,v_company,'Supplier E','supplier',1000),
    (v_supplier_missing_grn,v_company,'Supplier F','supplier',10000);
  insert into public.purchases(id,company_id,supplier_id,po_no,items_total,grand_total,amount_paid,prepaid_amount,transport_fee,is_received,ledger_entry_group_id)
  values
    (v_verified,v_company,v_supplier,'PO-V',100000,100000,25000,0,0,true,v_group),
    (v_unresolved,v_company,v_supplier,'PO-U',50000,50000,0,0,0,true,null),
    (v_open,v_company,v_supplier,'PO-O',80000,80000,20000,20000,0,false,null),
    (v_reversed,v_company,v_supplier,'PO-R',225000,225000,0,0,0,true,null),
    (v_unlinked_purchase,v_company,v_supplier_unlinked,'PO-UP',20000,20000,0,0,0,true,null),
    (v_zero_balance_purchase,v_company,v_supplier_zero,'PO-Z',10000,10000,0,0,0,true,null),
    (v_partial_purchase,v_company,v_supplier_partial,'PO-P',30000,30000,0,0,0,false,v_partial_group),
    (v_reversed_grn_purchase,v_company,v_supplier_reversed_grn,'PO-GR',15000,15000,0,0,0,false,v_reversed_grn_group),
    (v_missing_grn_purchase,v_company,v_supplier_missing_grn,'PO-GM',20000,20000,0,0,0,false,v_missing_grn_group);
  insert into public.grn(id,company_id,purchase_id,ledger_entry_group_id)
  values
    (v_partial_grn,v_company,v_partial_purchase,v_partial_group),
    (v_reversed_grn,v_company,v_reversed_grn_purchase,v_reversed_grn_group),
    (v_missing_grn,v_company,v_missing_grn_purchase,v_missing_grn_group);
  insert into public.purchase_items(id,purchase_id,qty,received_qty,unit_price)
  values
    ('18181818-1818-4818-8818-181818181818',v_partial_purchase,3,1,10000),
    ('24242424-2424-4424-8424-242424242424',v_reversed_grn_purchase,1,1,15000),
    ('29292929-2929-4929-8929-292929292929',v_missing_grn_purchase,2,1,10000);
  insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description)
  values
    (v_company,'1200',15000,0,v_partial_group,v_partial_grn,'Partial GRN inventory'),
    (v_company,'2100',0,15000,v_partial_group,v_partial_grn,'Partial GRN AP'),
    (v_company,'1200',15000,0,v_reversed_grn_group,v_reversed_grn,'Reversed GRN inventory'),
    (v_company,'2100',0,15000,v_reversed_grn_group,v_reversed_grn,'Reversed GRN AP'),
    (v_company,'1200',0,15000,v_reversed_grn_reversal_group,v_reversed_grn,'GRN inventory reversal'),
    (v_company,'2100',15000,0,v_reversed_grn_reversal_group,v_reversed_grn,'GRN AP reversal'),
    (v_company,'1200',100000,0,v_group,v_verified,'Purchase inventory'),
    (v_company,'2100',0,100000,v_group,v_verified,'Purchase AP'),
    (v_company,'2100',25000,0,'aaaaaaaa-0000-4000-8000-000000000001',v_payment,'AP payment');
  insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,reversal_of_entry_group_id,ref_id,description)
  values
    (v_company,'1200',0,15000,v_reversed_grn_reversal_group,v_reversed_grn_group,v_reversed_grn,'Reversed GRN inventory'),
    (v_company,'2100',15000,0,v_reversed_grn_reversal_group,v_reversed_grn_group,v_reversed_grn,'Reversed GRN AP');
  insert into public.ap_payments(id,company_id,contact_id,purchase_id,payment_date,amount,payment_method,created_at,idempotency_key,request_hash)
  values
    (v_payment,v_company,v_supplier,v_verified,current_date,25000,'cash',now(),'fixture-pay','fixture-hash'),
    (v_unlinked_payment,v_company,v_supplier_unlinked,null,current_date,5000,'cash',now(),'unlinked-pay','unlinked-hash');
  insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,reversal_of_entry_group_id,ref_id,description)
  values
    (v_company,'2100',0,225000,'bbbbbbbb-0000-4000-8000-000000000001',null,v_reversed,'Duplicate PO'),
    (v_company,'2100',225000,0,'cccccccc-0000-4000-8000-000000000001',null,v_reversed,'Reversal of duplicate PO'),
    (v_company,'1200',20000,0,'dddddddd-0000-4000-8000-000000000001',null,v_unlinked_purchase,'Purchase inventory'),
    (v_company,'2100',0,20000,'dddddddd-0000-4000-8000-000000000001',null,v_unlinked_purchase,'Purchase AP'),
    (v_company,'2100',5000,0,'eeeeeeee-0000-4000-8000-000000000001',null,v_unlinked_payment,'Unlinked supplier payment'),
    (v_company,'1200',10000,0,'12121212-0000-4000-8000-000000000001',null,v_zero_balance_purchase,'Purchase inventory'),
    (v_company,'2100',0,10000,'12121212-0000-4000-8000-000000000001',null,v_zero_balance_purchase,'Purchase AP');

  v_data := public.rpc_ap_reconciliation_v1(2,0);
  if jsonb_array_length(v_data->'purchases') <> 2 or (v_data->>'has_more')::boolean is not true then
    raise exception 'AP RUNTIME: paginated reconciliation first page/has_more contract failed';
  end if;
  v_data := public.rpc_ap_reconciliation_v1(2,5);
  if jsonb_array_length(v_data->'purchases') <> 2 or (v_data->>'has_more')::boolean is not false then
    raise exception 'AP RUNTIME: paginated reconciliation final page contract failed';
  end if;
  v_data := public.rpc_ap_reconciliation_v1();
  select value into v_row from jsonb_array_elements(v_data->'purchases') value where value->>'id'=v_verified::text;
  if v_row->>'source_status' <> 'verified_legacy'
     or (v_row->>'payable_amount')::numeric <> 75000
     or (v_row->>'payment_enabled')::boolean is not true then
    raise exception 'AP RUNTIME: verified legacy purchase balance must be 75,000';
  end if;
  select value into v_row from jsonb_array_elements(v_data->'purchases') value where value->>'id'=v_unresolved::text;
  if v_row->>'source_status' <> 'unresolved_legacy'
     or (v_row->>'unresolved_candidate_balance')::numeric <> 50000
     or (v_row->>'payment_enabled')::boolean is not false then
    raise exception 'AP RUNTIME: missing ledger purchase must remain unresolved and unpayable';
  end if;
  select value into v_row from jsonb_array_elements(v_data->'purchases') value where value->>'id'=v_open::text;
  if v_row->>'source_status' <> 'open_commitment'
     or (v_row->>'open_commitment_balance')::numeric <> 60000
     or (v_row->>'advance_amount')::numeric <> 20000 then
    raise exception 'AP RUNTIME: unreceived PO must be a commitment with advance, not AP';
  end if;
  if exists (
    select 1 from jsonb_array_elements(v_data->'purchases') value
    where value->>'id'=v_reversed::text
  ) then
    raise exception 'AP RUNTIME: reversed zero-balance purchase must be excluded from AP worklist';
  end if;
  if exists (
    select 1 from jsonb_array_elements(v_data->'purchases') value
    where value->>'id'=v_reversed_grn_purchase::text
  ) then
    raise exception 'AP RUNTIME: reversed GRN journal must net to zero and be excluded from AP worklist';
  end if;
  select value into v_row from jsonb_array_elements(v_data->'purchases') value where value->>'id'=v_missing_grn_purchase::text;
  if v_row->>'source_status' <> 'payment_integrity_review'
     or v_row->>'review_reason' <> 'grn_without_ledger'
     or (v_row->>'payable_amount')::numeric <> 0
     or (v_row->>'open_commitment_balance')::numeric <> 10000
     or (v_row->>'payment_enabled')::boolean is not false then
    raise exception 'AP RUNTIME: GRN without ledger must be reviewed, not payable, while retaining remaining commitment';
  end if;
  v_failed := false;
  begin
    perform public.rpc_record_ap_payment_v2(
      'ap-runtime-missing-grn-01',v_supplier_missing_grn,1000,'cash',v_missing_grn_purchase,null,current_date,'GRN without ledger'
    );
  exception when others then v_failed := true;
  end;
  if not v_failed then raise exception 'AP RUNTIME: payment accepted for GRN without receipt ledger'; end if;
  v_failed := false;
  begin
    perform public.rpc_record_ap_payment_v2(
      'ap-runtime-reversed-grn-01',v_supplier_reversed_grn,1000,'cash',v_reversed_grn_purchase,null,current_date,'reversed GRN'
    );
  exception when others then v_failed := true;
  end;
  if not v_failed then raise exception 'AP RUNTIME: reversed GRN AP balance accepted payment'; end if;
  select value into v_row from jsonb_array_elements(v_data->'purchases') value where value->>'id'=v_unlinked_purchase::text;
  if v_row->>'source_status' <> 'payment_integrity_review'
     or v_row->>'review_reason' <> 'unallocated_supplier_payment'
     or (v_row->>'payable_amount')::numeric <> 0
     or (v_row->>'unlinked_supplier_payment_total')::numeric <> 5000
     or (v_row->>'payment_enabled')::boolean is not false then
    raise exception 'AP RUNTIME: unallocated supplier payment must block per-purchase settlement until reviewed';
  end if;
  v_failed := false;
  begin
    perform public.rpc_record_ap_payment_v2(
      'ap-runtime-unlinked-01',v_supplier_unlinked,1000,'cash',v_unlinked_purchase,null,current_date,'unallocated supplier payment'
    );
  exception when others then v_failed := true;
  end;
  if not v_failed then raise exception 'AP RUNTIME: purchase-level payment bypassed unallocated supplier payment quarantine'; end if;
  select value into v_row from jsonb_array_elements(v_data->'purchases') value where value->>'id'=v_zero_balance_purchase::text;
  if v_row->>'source_status' <> 'verified_legacy'
     or (v_row->>'payable_amount')::numeric <> 10000
     or (v_row->>'payment_enabled')::boolean is not false then
    raise exception 'AP RUNTIME: verified payable must remain visible but payment disabled when supplier balance is zero';
  end if;
  select value into v_row from jsonb_array_elements(v_data->'purchases') value where value->>'id'=v_partial_purchase::text;
  if v_row->>'source_status' <> 'verified_grn'
     or (v_row->>'payable_amount')::numeric <> 15000
     or (v_row->>'open_commitment_balance')::numeric <> 20000
     or (v_row->>'remaining_goods_total')::numeric <> 20000
     or (v_row->>'payment_enabled')::boolean is not true then
    raise exception 'AP RUNTIME: partial GRN must create payable AP before the full PO is received';
  end if;

  v_result := public.rpc_record_ap_payment_v2(
    'ap-runtime-partial-0001',v_supplier_partial,10000,'cash',v_partial_purchase,null,current_date,'partial GRN payment'
  );
  if coalesce((v_result->>'success')::boolean,false) is not true then
    raise exception 'AP RUNTIME: partial GRN AP payment failed before PO completion';
  end if;
  v_data := public.rpc_ap_reconciliation_v1();
  select value into v_row from jsonb_array_elements(v_data->'purchases') value where value->>'id'=v_partial_purchase::text;
  if (v_row->>'payable_amount')::numeric <> 5000 then
    raise exception 'AP RUNTIME: partial GRN remaining AP must be 5,000';
  end if;

  v_result := public.rpc_record_ap_payment_v2(
    'ap-runtime-payment-0001',v_supplier,50000,'cash',v_verified,null,current_date,'verified partial payment'
  );
  if coalesce((v_result->>'success')::boolean,false) is not true then
    raise exception 'AP RUNTIME: valid verified AP payment failed';
  end if;
  v_data := public.rpc_ap_reconciliation_v1();
  select value into v_row from jsonb_array_elements(v_data->'purchases') value where value->>'id'=v_verified::text;
  if (v_row->>'payable_amount')::numeric <> 25000 then
    raise exception 'AP RUNTIME: post-payment AP balance must be 25,000';
  end if;

  v_failed := false;
  begin
    perform public.rpc_record_ap_payment_v2(
      'ap-runtime-overpay-0001',v_supplier,30000,'cash',v_verified,null,current_date,'must exceed verified remainder'
    );
  exception when others then v_failed := true;
  end;
  if not v_failed then raise exception 'AP RUNTIME: overpayment above verified AP was accepted'; end if;

  -- PostgreSQL numeric accepts NaN and Infinity; reject both at the RPC boundary.
  v_failed := false;
  begin
    perform public.rpc_record_ap_payment_v2(
      'ap-runtime-nan-0001',v_supplier, 'NaN'::numeric,'cash',v_verified,null,current_date,'non-finite amount'
    );
  exception when sqlstate '22023' then v_failed := true;
  end;
  if not v_failed then raise exception 'AP RUNTIME: NaN payment amount was accepted'; end if;

  v_failed := false;
  begin
    perform public.rpc_record_ap_payment_v2(
      'ap-runtime-infinity-01',v_supplier, 'Infinity'::numeric,'cash',v_verified,null,current_date,'non-finite amount'
    );
  exception when sqlstate '22023' then v_failed := true;
  end;
  if not v_failed then raise exception 'AP RUNTIME: Infinity payment amount was accepted'; end if;

  v_failed := false;
  begin
    perform public.rpc_record_ap_payment_v2(
      'ap-runtime-unresolved-01',v_supplier,1000,'cash',v_unresolved,null,current_date,'unresolved purchase'
    );
  exception when others then v_failed := true;
  end;
  if not v_failed then raise exception 'AP RUNTIME: unresolved legacy purchase accepted payment'; end if;

  v_failed := false;
  begin
    perform public.rpc_record_ap_payment_v2(
      'ap-runtime-open-000001',v_supplier,1000,'cash',v_open,null,current_date,'open PO'
    );
  exception when others then v_failed := true;
  end;
  if not v_failed then raise exception 'AP RUNTIME: unreceived purchase accepted payment'; end if;

  perform set_config('test.company_id',v_other_company::text,false);
  v_data := public.rpc_ap_reconciliation_v1();
  if jsonb_array_length(v_data->'purchases') <> 0 then
    raise exception 'AP RUNTIME: cross-company reconciliation leaked purchase rows';
  end if;
  perform set_config('test.company_id',v_company::text,false);
  perform set_config('test.permissions','money_flow',false);
  v_failed := false;
  begin
    perform public.rpc_ap_reconciliation_v1();
  exception when insufficient_privilege then v_failed := true;
  end;
  if not v_failed then raise exception 'AP RUNTIME: non-AP permission could read AP reconciliation'; end if;
end
$ap_runtime$;
