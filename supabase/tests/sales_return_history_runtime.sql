\set ON_ERROR_STOP on
select set_config('app.company_id','11111111-1111-1111-1111-111111111111',false);
select set_config('app.permissions','sales_return',false);
set role authenticated;
do $test$
declare v jsonb; v_denied boolean:=false; v_bad_args boolean:=false;
begin
 v:=public.rpc_sales_returns_page_v1(public.get_my_company_id(),' ',1,50);
 if jsonb_array_length(v->'returns')<>50 or (v->>'total_count')::int<>63 then raise exception 'Sales Return page 1/count mismatch'; end if;
 if v#>>'{returns,0,id}'<>'90000000-0000-0000-0000-000000000063' or v#>>'{returns,0,customer_name}'<>'Customer Alpha' or v#>>'{returns,0,bank_account_name}'<>'Main Cash' then raise exception 'Sales Return display fields or ordering missing'; end if;
 v:=public.rpc_sales_returns_page_v1(public.get_my_company_id(),' ',2,50);
 if jsonb_array_length(v->'returns')<>13 or (v->>'total_count')::int<>63 then raise exception 'Sales Return page 2 boundary mismatch'; end if;
 v:=public.rpc_sales_returns_page_v1(public.get_my_company_id(),'customer alpha',1,50);
 if (v->>'total_count')::int<>63 then raise exception 'Sales Return customer search mismatch'; end if;
 v:=public.rpc_sales_returns_page_v1(public.get_my_company_id(),'80000000-0000-0000-0000-000000000063',1,50);
 if (v->>'total_count')::int<>1 then raise exception 'Sales Return original voucher search mismatch'; end if;
 begin perform public.rpc_sales_returns_page_v1('22222222-2222-2222-2222-222222222222','',1,50);
 exception when insufficient_privilege then v_denied:=true; end;
 if not v_denied then raise exception 'Cross-tenant Sales Return scope accepted'; end if;
 begin perform public.rpc_sales_returns_page_v1(public.get_my_company_id(),'',1,101);
 exception when invalid_parameter_value then v_bad_args:=true; end;
 if not v_bad_args then raise exception 'Oversized Sales Return page accepted'; end if;
 v:=public.rpc_sales_return_lookup_v1(public.get_my_company_id(),'customers','',1,50,null);
 if jsonb_array_length(v->'items')<>50 or (v->>'total_count')::int<>56 then raise exception 'Sales Return customer lookup first page boundary mismatch'; end if;
 v:=public.rpc_sales_return_lookup_v1(public.get_my_company_id(),'customers','',2,50,null);
 if jsonb_array_length(v->'items')<>6 or (v->>'total_count')::int<>56 then raise exception 'Sales Return customer lookup second page boundary mismatch'; end if;
 v:=public.rpc_sales_return_lookup_v1(public.get_my_company_id(),'customers','alpha',1,50,null);
 if jsonb_array_length(v->'items')<>1 or (v->>'total_count')::int<>1 then raise exception 'Sales Return customer lookup search/page mismatch'; end if;
 if v#>>'{items,0,contact_name}'<>'Customer Alpha' then raise exception 'Sales Return customer lookup label mismatch'; end if;
 v:=public.rpc_sales_return_lookup_v1(public.get_my_company_id(),'customers','no match',1,50,'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa');
 if jsonb_array_length(v->'items')<>0 or v#>>'{selected_item,contact_name}'<>'Customer Alpha' then raise exception 'Sales Return selected customer retention mismatch'; end if;
 v:=public.rpc_sales_return_lookup_v1(public.get_my_company_id(),'banks','',1,50,null);
 if jsonb_array_length(v->'items')<>50 or (v->>'total_count')::int<>56 then raise exception 'Sales Return bank lookup first page boundary mismatch'; end if;
 v:=public.rpc_sales_return_lookup_v1(public.get_my_company_id(),'banks','',2,50,null);
 if jsonb_array_length(v->'items')<>6 or (v->>'total_count')::int<>56 then raise exception 'Sales Return bank lookup second page boundary mismatch'; end if;
 v:=public.rpc_sales_return_lookup_v1(public.get_my_company_id(),'banks','main',1,50,null);
 if (v->>'total_count')::int<>1 or v#>>'{items,0,account_name}'<>'Main Cash' then raise exception 'Sales Return bank lookup mismatch'; end if;
 v:=public.rpc_sales_return_lookup_v1(public.get_my_company_id(),'banks','tenant b',1,50,null);
 if (v->>'total_count')::int<>0 then raise exception 'Cross-tenant bank lookup leaked data'; end if;
 v_denied:=false;
 begin perform public.rpc_sales_return_lookup_v1('22222222-2222-2222-2222-222222222222','customers','',1,50,null);
 exception when insufficient_privilege then v_denied:=true; end;
 if not v_denied then raise exception 'Cross-tenant Sales Return lookup scope accepted'; end if;
 v_bad_args:=false;
 begin perform public.rpc_sales_return_lookup_v1(public.get_my_company_id(),'customers','',1,101,null);
 exception when invalid_parameter_value then v_bad_args:=true; end;
 if not v_bad_args then raise exception 'Oversized Sales Return lookup page accepted'; end if;
end $test$;
reset role;
do $priv$
begin
 if has_function_privilege('anon','public.rpc_sales_returns_page_v1(uuid,text,integer,integer)','EXECUTE') or has_function_privilege('anon','public.rpc_sales_return_lookup_v1(uuid,text,text,integer,integer,uuid)','EXECUTE') then raise exception 'Anonymous execute grant exists'; end if;
 if to_regclass('public.sales_returns_company_created_id_idx') is null then raise exception 'Sales Return history index missing'; end if;
 if not has_function_privilege('authenticated','public.rpc_sales_returns_page_v1(uuid,text,integer,integer)','EXECUTE') or not has_function_privilege('authenticated','public.rpc_sales_return_lookup_v1(uuid,text,text,integer,integer,uuid)','EXECUTE') then raise exception 'Authenticated execute grant missing'; end if;
end $priv$;
