\set ON_ERROR_STOP on
set role authenticated;
select set_config('app.company_id','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',false);
do $tests$
declare v jsonb;
begin
 v:=public.rpc_admin_products_page_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','',1,50);
 if jsonb_array_length(v->'products')<>50 or (v->>'total_count')::int<>63 then raise exception 'First page/count mismatch'; end if;
 if (v->>'total_stock')::numeric<>1222 then raise exception 'Matching stock aggregate mismatch: %',v->>'total_stock'; end if;
 if (v->>'stock_value')::numeric<>67210 then raise exception 'Matching stock value mismatch: %',v->>'stock_value'; end if;
 if (v->>'low_stock_count')::int<>2 then raise exception 'Matching low stock count mismatch'; end if;
 if v->'products'->0->>'name'<>'Product 0001' or v->'products'->49->>'name'<>'Product 0050' then raise exception 'Ordering mismatch'; end if;
 v:=public.rpc_admin_products_page_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','',2,50);
 if jsonb_array_length(v->'products')<>13 or v->'products'->0->>'name'<>'Product 0051' then raise exception 'Page 2 boundary mismatch'; end if;
 v:=public.rpc_admin_products_page_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','ku-0005',1,50);
 if (v->>'total_count')::int<>1 or v->'products'->0->>'sku'<>'SKU-0005' then raise exception 'SKU search mismatch'; end if;
 v:=public.rpc_admin_products_page_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','duct 0006',1,50);
 if (v->>'total_count')::int<>1 then raise exception 'Name search mismatch'; end if;
 begin perform public.rpc_admin_products_page_v1('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','',1,50); raise exception 'Cross tenant allowed';
 exception when insufficient_privilege then null; end;
 begin perform public.rpc_admin_products_page_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','',1,101); raise exception 'Page size allowed';
 exception when invalid_parameter_value then null; end;
end $tests$;
reset role;
do $priv$
begin
 if has_function_privilege('anon','public.rpc_admin_products_page_v1(uuid,text,integer,integer)','EXECUTE') then raise exception 'anon execute unexpectedly granted'; end if;
end $priv$;
select 'admin products pagination runtime: passed' as result;
