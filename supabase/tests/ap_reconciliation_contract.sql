do $ap_contract$
declare
  v_read text := lower(pg_get_functiondef('public.rpc_ap_reconciliation_v1(integer,integer)'::regprocedure));
  v_payment text := lower(pg_get_functiondef('public.rpc_record_ap_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text)'::regprocedure));
  v_purchase_from integer;
  v_purchase_lock integer;
  v_supplier_from integer;
  v_supplier_lock integer;
begin
  if position('fn_assert_manual_permission' in v_read)=0 or position('''ap''' in v_read)=0
     or position('current_company_id()' in v_read)=0
     or position('security definer' in v_read)=0
     or position('search_path' in v_read)=0 or position('pg_temp' in v_read)=0 then
    raise exception 'AP SECURITY: reconciliation must be tenant scoped and AP permission gated';
  end if;
  if position('unresolved_legacy' in v_read)=0
     or position('open_commitment' in v_read)=0
     or position('verified_grn' in v_read)=0
     or position('verified_legacy' in v_read)=0
     or position('payment_integrity_review' in v_read)=0
     or position('payment_enabled' in v_read)=0
     or position('unlinked_supplier_payment_total' in v_read)=0
     or position('unlinked_payment_total' in v_read)=0
     or position('review_reason' in v_read)=0
     or position('2100' in v_read)=0 then
    raise exception 'AP INTEGRITY: reconciliation must classify all purchase source states and verify AP ledger';
  end if;
  if position('amount must be positive and finite' in v_payment)=0
     or position('p_amount::text in (''nan'', ''infinity'', ''-infinity'')' in v_payment)=0 then
    raise exception 'AP PAYMENT: amount must be positive and finite';
  end if;

  -- GRN receipt locks Purchase before it updates the Supplier balance.
  -- AP payment must take both row locks in the same order.
  v_purchase_from := position('from public.purchases' in v_payment);
  v_supplier_from := position('from public.contacts' in v_payment);
  v_purchase_lock := case when v_purchase_from=0 then 0
    else position('for update' in substring(v_payment from v_purchase_from)) end;
  v_supplier_lock := case when v_supplier_from=0 then 0
    else position('for update' in substring(v_payment from v_supplier_from)) end;
  if v_purchase_from=0 or v_supplier_from=0
     or v_purchase_lock=0 or v_supplier_lock=0
     or v_purchase_from>=v_supplier_from
     or v_purchase_from+v_purchase_lock>=v_supplier_from+v_supplier_lock then
    raise exception 'AP CONCURRENCY: Purchase row must be locked before Supplier row';
  end if;
  if position('purchase has no verified receipt ledger' in v_payment)=0
     or position('purchase ap payment ledger does not reconcile' in v_payment)=0
     or position('verified purchase ap balance' in v_payment)=0
     or position('remaining purchase amount after recorded payments' in v_payment)=0
     or position('unallocated supplier-level ap payments must be reconciled' in v_payment)=0
     or position('v_purchase_received' in v_payment)=0
     or position('cardinality(v_grn_ids)=0' in v_payment)=0
     or position('purchase has no received grn' in v_payment)=0
     or position('remaining_goods_total' in v_read)=0
     or position('reversal_of_entry_group_id' in v_read)=0
     or position('reversal_of_entry_group_id' in v_payment)=0
     or position('allocated_prepaid' in v_read)=0
     or position('damaged_stock_supplier_returns' in v_read)=0
     or position('source_grn_id' in v_read)=0
     or position('damaged_stock_supplier_returns' in v_payment)=0
     or position('source_grn_id' in v_payment)=0 then
    raise exception 'AP PAYMENT: only received, ledger-verified purchase AP may be paid';
  end if;
  if has_function_privilege('anon','public.rpc_ap_reconciliation_v1(integer,integer)','EXECUTE')
     or not has_function_privilege('authenticated','public.rpc_ap_reconciliation_v1(integer,integer)','EXECUTE')
     or has_function_privilege('anon','public.rpc_record_ap_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text)','EXECUTE')
     or not has_function_privilege('authenticated','public.rpc_record_ap_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text)','EXECUTE') then
    raise exception 'AP SECURITY: RPC grants are incorrect';
  end if;
  if to_regclass('public.idx_ledger_company_ref_account') is null
     or to_regclass('public.idx_ledger_company_reversal_group') is null
     or to_regclass('public.idx_ap_payments_company_purchase') is null
     or to_regclass('public.idx_ap_payments_company_unlinked_supplier') is null then
    raise exception 'AP PERFORMANCE: reconciliation lookup indexes are missing';
  end if;
end
$ap_contract$;
