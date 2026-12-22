\set ON_ERROR_STOP on
select set_config('app.company_id','11111111-1111-1111-1111-111111111111',false);
set role authenticated;
do $test$
declare
 v jsonb; v_detail jsonb; v_denied boolean:=false; v_bad_args boolean:=false; v_detail_denied boolean:=false;
begin
 v:=public.rpc_grn_page_v1(public.get_my_company_id(),' ',1,50);
 if jsonb_array_length(v->'grns')<>50 or (v->>'total_count')::int<>63 then raise exception 'GRN page 1/count mismatch'; end if;
 if v#>>'{grns,0,items,0,qty_good}'<>'3' or v#>>'{grns,0,items,0,qty_damaged}'<>'1'
   or v#>>'{grns,0,items,0,batch_no}' not like 'BATCH-%'
   or v#>>'{grns,0,items,0,product,name}'<>'Goods A'
   or v#>>'{grns,0,supplier,contact_name}'<>'Supplier Alpha'
   then raise exception 'GRN nested receipt detail missing'; end if;
 v:=public.rpc_grn_page_v1(public.get_my_company_id(),' ',2,50);
 if jsonb_array_length(v->'grns')<>13 or (v->>'total_count')::int<>63 then raise exception 'GRN page 2 boundary mismatch'; end if;
 v:=public.rpc_grn_page_v1(public.get_my_company_id(),'grn-0063',1,50);
 if jsonb_array_length(v->'grns')<>1 or v#>>'{grns,0,grn_no}'<>'GRN-0063' then raise exception 'GRN search mismatch'; end if;
 v:=public.rpc_grn_page_v1(public.get_my_company_id(),'supplier alpha',1,50);
 if (v->>'total_count')::int<>63 then raise exception 'GRN supplier search mismatch'; end if;

 v:=public.rpc_grn_pending_purchases_v1(public.get_my_company_id(),' ',1,50);
 if jsonb_array_length(v->'purchases')<>50 or (v->>'total_count')::int<>63 then raise exception 'Pending PO page 1/count mismatch'; end if;
 v:=public.rpc_grn_pending_purchases_v1(public.get_my_company_id(),' ',2,50);
 if jsonb_array_length(v->'purchases')<>13 then raise exception 'Pending PO page 2 boundary mismatch'; end if;
 v:=public.rpc_grn_pending_purchases_v1(public.get_my_company_id(),'po-0063',1,50);
 if (v->>'total_count')::int<>1 then raise exception 'Pending PO search mismatch'; end if;
 v_detail:=public.rpc_grn_purchase_detail_v1(public.get_my_company_id(),'30000000-0000-0000-0000-000000000063');
 if jsonb_array_length(v_detail->'items')<>1
   or v_detail#>>'{items,0,qty}'<>'10'
   or v_detail#>>'{items,0,received_qty}'<>'2'
   or v_detail#>>'{items,0,product,name}'<>'Goods A'
   then raise exception 'Selected PO detail or partial received quantity missing'; end if;

 begin
   perform public.rpc_grn_page_v1('22222222-2222-2222-2222-222222222222','',1,50);
 exception when insufficient_privilege then v_denied:=true; end;
 if not v_denied then raise exception 'Cross-tenant GRN scope accepted'; end if;
 begin
   perform public.rpc_grn_purchase_detail_v1(public.get_my_company_id(),'40000000-0000-0000-0000-000000000002');
 exception when no_data_found then v_detail_denied:=true; end;
 if not v_detail_denied then raise exception 'Cross-tenant selected Purchase detail accepted'; end if;
 begin
   perform public.rpc_grn_pending_purchases_v1(public.get_my_company_id(),'',1,101);
 exception when invalid_parameter_value then v_bad_args:=true; end;
 if not v_bad_args then raise exception 'Oversized pending PO page accepted'; end if;
end
$test$;
reset role;
do $priv$
begin
 if has_function_privilege('anon','public.rpc_grn_page_v1(uuid,text,integer,integer)','EXECUTE')
  or has_function_privilege('anon','public.rpc_grn_pending_purchases_v1(uuid,text,integer,integer)','EXECUTE')
  or has_function_privilege('anon','public.rpc_grn_purchase_detail_v1(uuid,uuid)','EXECUTE')
 then raise exception 'Anonymous role can execute GRN read RPC'; end if;
end
$priv$;
