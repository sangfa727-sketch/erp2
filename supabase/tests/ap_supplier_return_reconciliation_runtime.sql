-- Supplier Return Credit Notes must reduce the originating Purchase/GRN AP source.
DO $ap_supplier_return_runtime$
DECLARE
  v_company uuid := '11111111-1111-4111-8111-111111111111';
  v_supplier uuid := '14141414-1414-4414-8414-141414141414';
  v_purchase uuid := '15151515-1515-4515-8515-151515151515';
  v_grn uuid := '16161616-1616-4616-8616-161616161616';
  v_disposition uuid := '30303030-3030-4030-8030-303030303030';
  v_group uuid := '31313131-3131-4131-8131-313131313131';
  v_data jsonb;
  v_row jsonb;
  v_result jsonb;
  v_failed boolean := false;
BEGIN
  PERFORM set_config('test.company_id',v_company::text,false);
  PERFORM set_config('test.user_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false);
  PERFORM set_config('test.permissions','ap',false);

  INSERT INTO public.damaged_stock_supplier_returns(
    id,company_id,disposition_id,source_grn_id,credit_note_amount
  ) VALUES (v_disposition,v_company,v_disposition,v_grn,4000);

  INSERT INTO public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description)
  VALUES
    (v_company,'2100',4000,0,v_group,v_disposition,'Supplier Return confirmed Credit Note'),
    (v_company,'5100',1000,0,v_group,v_disposition,'Supplier Return damage loss'),
    (v_company,'5200',500,0,v_group,v_disposition,'Supplier Return freight loss'),
    (v_company,'1200',0,5500,v_group,v_disposition,'Supplier Return inventory reduction');

  UPDATE public.contacts
  SET current_balance=current_balance-4000
  WHERE id=v_supplier AND company_id=v_company;

  v_data := public.rpc_ap_reconciliation_v1();
  SELECT value INTO v_row
  FROM jsonb_array_elements(v_data->'purchases') value
  WHERE value->>'id'=v_purchase::text;

  IF v_row IS NULL
     OR (v_row->>'source_ap')::numeric <> 11000
     OR (v_row->>'payable_amount')::numeric <> 1000
     OR (v_row->>'payment_enabled')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 'AP Supplier Return: confirmed Credit Note must reduce originating GRN AP from 15,000 to 11,000 and remaining payable to 1,000';
  END IF;

  v_result := public.rpc_record_ap_payment_v2(
    'ap-supplier-return-settle-0001',v_supplier,1000,'cash',v_purchase,NULL,current_date,'settle remaining AP after Credit Note'
  );
  IF coalesce((v_result->>'success')::boolean,false) IS NOT TRUE THEN
    RAISE EXCEPTION 'AP Supplier Return: payment of net payable after Credit Note failed';
  END IF;

  v_data := public.rpc_ap_reconciliation_v1();
  SELECT value INTO v_row
  FROM jsonb_array_elements(v_data->'purchases') value
  WHERE value->>'id'=v_purchase::text;

  IF v_row IS NULL OR (v_row->>'payable_amount')::numeric <> 0 THEN
    RAISE EXCEPTION 'AP Supplier Return: net payable should be zero after settlement';
  END IF;

  v_failed := false;
  BEGIN
    PERFORM public.rpc_record_ap_payment_v2(
      'ap-supplier-return-overpay-0001',v_supplier,1,'cash',v_purchase,NULL,current_date,'must not exceed net AP'
    );
  EXCEPTION WHEN OTHERS THEN v_failed := true;
  END;
  IF NOT v_failed THEN
    RAISE EXCEPTION 'AP Supplier Return: payment beyond Credit Note-adjusted AP was accepted';
  END IF;

  IF (SELECT current_balance FROM public.contacts WHERE id=v_supplier AND company_id=v_company) <> 0 THEN
    RAISE EXCEPTION 'AP Supplier Return: supplier balance did not reconcile to zero';
  END IF;
END
$ap_supplier_return_runtime$;
