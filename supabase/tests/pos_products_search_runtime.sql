\set ON_ERROR_STOP on
set role authenticated;
select set_config('app.company_id', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', false);
select set_config('app.permissions', 'pos', false);
do $tests$
declare v jsonb;
begin
  v := public.rpc_pos_products_search_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '', 1, 50, false);
  if jsonb_array_length(v->'products') <> 50 or (v->>'total_count')::integer <> 63 then
    raise exception 'POS first page or exact total is incorrect';
  end if;
  v := public.rpc_pos_products_search_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'sku-0005', 1, 50, false);
  if (v->>'total_count')::integer <> 1 or v->'products'->0->>'sku' <> 'SKU-0005' then
    raise exception 'Substring search failed';
  end if;
  v := public.rpc_pos_products_search_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'SKU-0005', 1, 100, true);
  if (v->>'total_count')::integer <> 1 or v->'products'->0->>'sku' <> 'SKU-0005' then
    raise exception 'Exact SKU lookup failed';
  end if;
  begin
    perform public.rpc_pos_products_search_v1('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '', 1, 50, false);
    raise exception 'Cross-tenant company scope was accepted';
  exception when insufficient_privilege then null;
  end;
  perform set_config('app.permissions', 'customers', true);
  begin
    perform public.rpc_pos_products_search_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '', 1, 50, false);
    raise exception 'Missing POS permission was accepted';
  exception when insufficient_privilege then null;
  end;
  perform set_config('app.permissions', 'pos', true);
  begin
    perform public.rpc_pos_products_search_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '', 1, 101, false);
    raise exception 'Oversized page size was accepted';
  exception when invalid_parameter_value then null;
  end;
end
$tests$;
reset role;
do $privileges$
begin
  if has_function_privilege('anon', 'public.rpc_pos_products_search_v1(uuid,text,integer,integer,boolean)', 'EXECUTE') then
    raise exception 'Anonymous role must not execute POS product search RPC';
  end if;
end
$privileges$;
select 'POS product search runtime: passed' as result;
