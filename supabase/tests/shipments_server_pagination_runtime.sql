\set ON_ERROR_STOP on
set role authenticated;
select set_config('app.company_id','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',false);
do $tests$
declare v jsonb;
begin
 v:=public.rpc_shipments_page_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','',null,1,50);
 if jsonb_array_length(v->'shipments')<>50 or (v->>'total_count')::int<>63 then raise exception 'Shipment first page or full count failed'; end if;
 if v->'shipments'->0->>'carrier_name'<>'Carrier 63' then raise exception 'Shipment stable descending ordering failed'; end if;
 if (v->'status_counts'->>'pending')::int+(v->'status_counts'->>'in_transit')::int+(v->'status_counts'->>'delivered')::int+(v->'status_counts'->>'cancelled')::int<>63 then raise exception 'Company-wide status counts failed'; end if;
 if (v->'currency_totals'->>'MMK') is null or (v->'currency_totals'->>'USD') is null then raise exception 'Currency totals missing'; end if;
 v:=public.rpc_shipments_page_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','taunggyi',null,1,50);
 if (v->>'total_count')::int<>31 then raise exception 'Case-insensitive destination search failed'; end if;
 v:=public.rpc_shipments_page_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','', 'pending',1,50);
 if (v->>'total_count')::int<>15 then raise exception 'Status filter count failed'; end if;
 v:=public.rpc_shipments_page_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','',null,2,50);
 if jsonb_array_length(v->'shipments')<>13 then raise exception 'Second page boundary failed'; end if;
 begin
  perform public.rpc_shipments_page_v1('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','',null,1,50);
  raise exception 'Cross-tenant scope accepted';
 exception when insufficient_privilege then null; end;
 begin
  perform public.rpc_shipments_page_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','',null,1,101);
  raise exception 'Oversized page accepted';
 exception when invalid_parameter_value then null; end;
 begin
  perform public.rpc_shipments_page_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','', 'unknown',1,50);
  raise exception 'Unsupported status accepted';
 exception when invalid_parameter_value then null; end;
end
$tests$;
reset role;
do $priv$
begin
 if has_function_privilege('anon','public.rpc_shipments_page_v1(uuid,text,text,integer,integer)','EXECUTE') then raise exception 'anon must not execute shipment read RPC'; end if;
end
$priv$;
select 'shipments pagination runtime: passed' as result;
