\set ON_ERROR_STOP on
set role authenticated;
select set_config('app.company_id','11111111-1111-1111-1111-111111111111',false);
do $tests$
declare v jsonb;
begin
 v:=public.rpc_purchase_lookup_v1('11111111-1111-1111-1111-111111111111','products',null,'goods a',1,50);
 if (v->>'total_count')::int<>1 or jsonb_array_length(v->'items')<>1 then
   raise exception 'Product name search/count mismatch';
 end if;
 if v->'items'->0->>'base_cost'<>'10' or v->'items'->0->>'unit'<>'ခု' then
   raise exception 'Product purchase pricing/unit fields missing';
 end if;
 v:=public.rpc_purchase_lookup_v1('11111111-1111-1111-1111-111111111111','products',null,'',1,50);
 if (v->>'total_count')::int<>61 or jsonb_array_length(v->'items')<>50 then
   raise exception 'Product bounded first page/count mismatch';
 end if;
 v:=public.rpc_purchase_lookup_v1('11111111-1111-1111-1111-111111111111','products',null,'',2,50);
 if jsonb_array_length(v->'items')<>11 or (v->>'total_count')::int<>61 then
   raise exception 'Product second page boundary mismatch';
 end if;

 v:=public.rpc_purchase_lookup_v1('11111111-1111-1111-1111-111111111111','suppliers','Supplier','091234',1,50);
 if (v->>'total_count')::int<>1 or v->'items'->0->>'contact_name'<>'Supplier Alpha' then
   raise exception 'Supplier phone search mismatch';
 end if;
 if (v->'items'->0) ? 'current_balance' then
   raise exception 'Supplier balance must not be exposed in Purchase lookup';
 end if;
 v:=public.rpc_purchase_lookup_v1('11111111-1111-1111-1111-111111111111','suppliers','Supplier','',1,50);
 if (v->>'total_count')::int<>56 or jsonb_array_length(v->'items')<>50 then
   raise exception 'Supplier bounded first page/count mismatch';
 end if;
 v:=public.rpc_purchase_lookup_v1('11111111-1111-1111-1111-111111111111','suppliers','Supplier','',2,50);
 if jsonb_array_length(v->'items')<>6 or (v->>'total_count')::int<>56 then
   raise exception 'Supplier second page boundary mismatch';
 end if;

 v:=public.rpc_purchase_lookup_v1('11111111-1111-1111-1111-111111111111','uoms',null,'ကီ',1,50);
 if (v->>'total_count')::int<>1 or v->'items'->0->>'name'<>'ကီလို' then
   raise exception 'UOM search mismatch';
 end if;
 v:=public.rpc_purchase_lookup_v1('11111111-1111-1111-1111-111111111111','uoms',null,'',1,2);
 if jsonb_array_length(v->'items')<>2 or (v->>'total_count')::int<>3 then
   raise exception 'UOM bounded page/count mismatch';
 end if;

 begin
   perform public.rpc_purchase_lookup_v1('22222222-2222-2222-2222-222222222222','products',null,'',1,50);
   raise exception 'Cross-tenant lookup accepted';
 exception when insufficient_privilege then null; end;
 begin
   perform public.rpc_purchase_lookup_v1('11111111-1111-1111-1111-111111111111','suppliers','Customer','',1,50);
   raise exception 'Customer contact type accepted by supplier lookup';
 exception when invalid_parameter_value then null; end;
 begin
   perform public.rpc_purchase_lookup_v1('11111111-1111-1111-1111-111111111111','products',null,'',1,101);
   raise exception 'Oversized lookup page accepted';
 exception when invalid_parameter_value then null; end;
 begin
   perform public.rpc_purchase_lookup_v1('11111111-1111-1111-1111-111111111111','unknown',null,'',1,50);
   raise exception 'Unknown lookup kind accepted';
 exception when invalid_parameter_value then null; end;
end
$tests$;
reset role;
do $priv$
begin
 if has_function_privilege('anon','public.rpc_purchase_lookup_v1(uuid,text,text,text,integer,integer)','EXECUTE') then
   raise exception 'anon execute unexpectedly granted';
 end if;
end
$priv$;
select 'purchase bounded lookup runtime: passed' as result;
