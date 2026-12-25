\set ON_ERROR_STOP on
set role authenticated;
select set_config('app.company_id','11111111-1111-1111-1111-111111111111',false);
select set_config('test.permissions','',false);
do $shipment_denied$
begin
 begin
  perform * from public.rpc_shipment_purchase_lookup_v1(public.get_my_company_id(),200);
  raise exception 'Shipment Purchase lookup accepted missing permission';
 exception when insufficient_privilege then null; end;
end $shipment_denied$;
do $denied$
begin
 begin
  perform public.rpc_purchases_page_v1(public.get_my_company_id(),' ',1,10);
  raise exception 'Purchase page accepted missing permission';
 exception when insufficient_privilege then null; end;
 begin
  perform public.rpc_purchase_lookup_v1(public.get_my_company_id(),'products',null,'',1,10);
  raise exception 'Purchase lookup accepted missing permission';
 exception when insufficient_privilege then null; end;
 begin
  perform public.rpc_grn_page_v1(public.get_my_company_id(),' ',1,10);
  raise exception 'GRN page accepted missing permission';
 exception when insufficient_privilege then null; end;
 begin
  perform public.rpc_grn_pending_purchases_v1(public.get_my_company_id(),' ',1,10);
  raise exception 'Pending Purchase accepted missing permissions';
 exception when insufficient_privilege then null; end;
 begin
  perform public.rpc_grn_purchase_detail_v1(public.get_my_company_id(),'30000000-0000-0000-0000-000000000063');
  raise exception 'Purchase detail accepted missing permissions';
 exception when insufficient_privilege then null; end;
end $denied$;
select set_config('test.permissions','purchases',false);
do $shipment_authorized$
declare v_count integer;
begin
 select count(*) into v_count from public.rpc_shipment_purchase_lookup_v1(public.get_my_company_id(),200);
 if v_count <> 63 then raise exception 'Shipment Purchase lookup authorized result mismatch: %', v_count; end if;
end $shipment_authorized$;
do $shipment_scope_and_acl$
begin
 begin
  perform * from public.rpc_shipment_purchase_lookup_v1('22222222-2222-2222-2222-222222222222',200);
  raise exception 'Shipment Purchase lookup accepted cross-company scope';
 exception when insufficient_privilege then null; end;
 begin
  perform * from public.rpc_shipment_purchase_lookup_v1(public.get_my_company_id(),201);
  raise exception 'Shipment Purchase lookup accepted oversized page';
 exception when invalid_parameter_value then null; end;
 if has_function_privilege('anon','public.rpc_shipment_purchase_lookup_v1(uuid,integer)','EXECUTE') then
  raise exception 'Anonymous role can execute Shipment Purchase lookup';
 end if;
 if not has_function_privilege('authenticated','public.rpc_shipment_purchase_lookup_v1(uuid,integer)','EXECUTE') then
  raise exception 'Authenticated role cannot execute Shipment Purchase lookup';
 end if;
end $shipment_scope_and_acl$;
do $purchase_only$
begin
 perform public.rpc_purchases_page_v1(public.get_my_company_id(),' ',1,10);
 perform public.rpc_purchase_lookup_v1(public.get_my_company_id(),'products',null,'',1,10);
 begin
  perform public.rpc_grn_pending_purchases_v1(public.get_my_company_id(),' ',1,10);
  raise exception 'Pending Purchase accepted without GRN permission';
 exception when insufficient_privilege then null; end;
end $purchase_only$;
select set_config('test.permissions','grn',false);
do $grn_only$
begin
 perform public.rpc_grn_page_v1(public.get_my_company_id(),' ',1,10);
 begin
  perform public.rpc_grn_purchase_detail_v1(public.get_my_company_id(),'30000000-0000-0000-0000-000000000063');
  raise exception 'Purchase detail accepted without Purchase permission';
 exception when insufficient_privilege then null; end;
end $grn_only$;
select set_config('test.permissions','grn,purchases',false);
do $authorized$
begin
 perform public.rpc_grn_page_v1(public.get_my_company_id(),' ',1,10);
 perform public.rpc_grn_pending_purchases_v1(public.get_my_company_id(),' ',1,10);
 perform public.rpc_grn_purchase_detail_v1(public.get_my_company_id(),'30000000-0000-0000-0000-000000000063');
end $authorized$;
reset role;
select 'Purchase and GRN read permission runtime: passed' as result;
