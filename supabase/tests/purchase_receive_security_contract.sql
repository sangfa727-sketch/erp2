-- Regression contract: Owner PIN gate must preserve the GRN and module
-- permission boundary on the legacy Purchase Receive RPC.
do $purchase_receive_security_contract$
declare
  v_definition text := lower(pg_get_functiondef(
    'public.rpc_receive_purchase(uuid,uuid,text)'::regprocedure
  ));
  v_required text;
begin
  foreach v_required in array array[
    'fn_assert_manual_permission(array[''grn''])',
    'fn_assert_manual_permission(array[''purchases''])',
    'current_company_id()',
    'company_id = p_company_id',
    'received_qty < pi.qty',
    'receive all ordered quantities through grn before finalizing this purchase',
    'for update',
    '''items_total''',
    '''transport_fee''',
    '''grand_total''',
    '''amount_paid'''
  ] loop
    if position(lower(v_required) in v_definition) = 0 then
      raise exception 'PURCHASE RECEIVE SECURITY: missing guard: %', v_required;
    end if;
  end loop;

  if has_function_privilege('anon',
       'public.rpc_receive_purchase(uuid,uuid,text)'::regprocedure, 'EXECUTE')
     or has_function_privilege('service_role',
       'public.rpc_receive_purchase(uuid,uuid,text)'::regprocedure, 'EXECUTE')
     or not has_function_privilege('authenticated',
       'public.rpc_receive_purchase(uuid,uuid,text)'::regprocedure, 'EXECUTE') then
    raise exception 'PURCHASE RECEIVE SECURITY: RPC execution grants are incorrect';
  end if;
end;
$purchase_receive_security_contract$;
