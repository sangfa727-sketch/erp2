\set ON_ERROR_STOP on
set role authenticated;
select set_config('app.company_id','11111111-1111-1111-1111-111111111111',false);
do $tests$
declare v jsonb;
begin
 v:=public.rpc_purchases_page_v1('11111111-1111-1111-1111-111111111111','',1,50);
 if jsonb_array_length(v->'purchases')<>50 or (v->>'total_count')::int<>63 then raise exception 'Purchase first page/count mismatch'; end if;
 if v->'purchases'->0->>'po_no'<>'PO-0063' then raise exception 'Purchase ordering mismatch'; end if;
 v:=public.rpc_purchases_page_v1('11111111-1111-1111-1111-111111111111','PO-0005',1,50);
 if (v->>'total_count')::int<>1 or v->'purchases'->0->>'po_no'<>'PO-0005' then raise exception 'PO search mismatch'; end if;
 v:=public.rpc_purchases_page_v1('11111111-1111-1111-1111-111111111111','supplier alpha',1,50);
 if (v->>'total_count')::int<>63 then raise exception 'Supplier search mismatch'; end if;
 v:=public.rpc_purchases_page_v1('11111111-1111-1111-1111-111111111111','',2,50);
 if jsonb_array_length(v->'purchases')<>13 then raise exception 'Purchase page 2 boundary mismatch'; end if;
 if v->'purchases'->0->>'po_no'<>'PO-0013' then raise exception 'Purchase page 2 order mismatch'; end if;
 v:=public.rpc_purchases_page_v1('11111111-1111-1111-1111-111111111111','',1,1);
 if v->'purchases'->0->'items'->0->'product'->>'name'<>'Goods A' then raise exception 'Purchase item product detail missing'; end if;
 if v->'purchases'->0->'items'->0->'receipt_lines'->0->>'qty_good'<>'3' then raise exception 'GRN good receipt detail missing'; end if;
 if v->'purchases'->0->'items'->0->'receipt_lines'->0->>'qty_damaged'<>'1' then raise exception 'GRN damaged receipt detail missing'; end if;
 begin perform public.rpc_purchases_page_v1('22222222-2222-2222-2222-222222222222','',1,50); raise exception 'Cross tenant company accepted';
 exception when insufficient_privilege then null; end;
 begin perform public.rpc_purchases_page_v1('11111111-1111-1111-1111-111111111111','',1,101); raise exception 'Oversized page accepted';
 exception when invalid_parameter_value then null; end;
end $tests$;
reset role;
do $priv$
begin
 if has_function_privilege('anon','public.rpc_purchases_page_v1(uuid,text,integer,integer)','EXECUTE') then raise exception 'anon execute unexpectedly granted'; end if;
end $priv$;
select 'purchases pagination runtime: passed' as result;
