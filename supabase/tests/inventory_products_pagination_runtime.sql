\set ON_ERROR_STOP on

set role authenticated;
select set_config('app.company_id', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', false);

do $tests$
declare
  v jsonb;
begin
  v := public.rpc_inventory_products_page(
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '', 1, 50
  );
  if jsonb_array_length(v->'products') <> 50 then
    raise exception 'Expected 50 rows on first page, got %', jsonb_array_length(v->'products');
  end if;
  if (v->>'total_count')::integer <> 63 then
    raise exception 'Expected company total 63, got %', v->>'total_count';
  end if;
  if (v->>'low_stock_count')::integer <> 2 then
    raise exception 'Expected company-wide low stock count 2, got %', v->>'low_stock_count';
  end if;
  if jsonb_array_length(v->'low_stock_preview') <> 2 then
    raise exception 'Expected 2 low-stock preview rows';
  end if;
  if v->'products'->0->>'name' <> 'Product 0001'
     or v->'products'->49->>'name' <> 'Product 0050' then
    raise exception 'First page ordering is not deterministic';
  end if;

  v := public.rpc_inventory_products_page(
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '', 2, 50
  );
  if jsonb_array_length(v->'products') <> 13
     or v->'products'->0->>'name' <> 'Product 0051'
     or v->'products'->12->>'name' <> 'Product 0063' then
    raise exception 'Second page boundary is incorrect';
  end if;

  v := public.rpc_inventory_products_page(
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'ku-0005', 1, 50
  );
  if (v->>'total_count')::integer <> 1
     or v->'products'->0->>'sku' <> 'SKU-0005' then
    raise exception 'Case-insensitive SKU substring search failed';
  end if;

  v := public.rpc_inventory_products_page(
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'duct 0006', 1, 50
  );
  if (v->>'total_count')::integer <> 1 then
    raise exception 'Product name substring search failed';
  end if;

  begin
    perform public.rpc_inventory_products_page(
      'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '', 1, 50
    );
    raise exception 'Cross-tenant company scope was accepted';
  exception when insufficient_privilege then
    null;
  end;

  begin
    perform public.rpc_inventory_products_page(
      'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '', 1, 101
    );
    raise exception 'Oversized page size was accepted';
  exception when invalid_parameter_value then
    null;
  end;
end
$tests$;

reset role;

do $privileges$
begin
  if has_function_privilege('anon',
    'public.rpc_inventory_products_page(uuid,text,integer,integer)', 'EXECUTE') then
    raise exception 'Anonymous role must not execute inventory read RPC';
  end if;
end
$privileges$;

select 'inventory server pagination runtime: passed' as result;
