\set ON_ERROR_STOP on

set role authenticated;
select set_config('app.company_id', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', false);

do $tests$
declare
  v jsonb;
begin
  v := public.rpc_contacts_page_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Supplier', '', false, 1, 50);
  if jsonb_array_length(v->'contacts') <> 50 then
    raise exception 'Supplier first page expected 50 rows';
  end if;
  if (v->>'total_count')::integer <> 63 then
    raise exception 'Supplier total_count expected 63, got %', v->>'total_count';
  end if;
  if (v->>'total_with_debt')::integer <> 21 then
    raise exception 'Supplier company-wide debt count expected 21';
  end if;
  if (v->>'total_balance')::numeric <> 1680 then
    raise exception 'Supplier company-wide balance expected 1680, got %', v->>'total_balance';
  end if;
  if v->'contacts'->0->>'contact_name' <> 'Supplier 0001'
     or v->'contacts'->49->>'contact_name' <> 'Supplier 0050' then
    raise exception 'Supplier deterministic ordering failed';
  end if;

  v := public.rpc_contacts_page_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Supplier', '', false, 2, 50);
  if jsonb_array_length(v->'contacts') <> 13
     or v->'contacts'->0->>'contact_name' <> 'Supplier 0051' then
    raise exception 'Supplier second page boundary failed';
  end if;

  v := public.rpc_contacts_page_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Supplier', 'phone-0007', false, 1, 50);
  if (v->>'total_count')::integer <> 1
     or v->'contacts'->0->>'phone' <> 'PHONE-0007' then
    raise exception 'Case-insensitive phone search failed';
  end if;

  v := public.rpc_contacts_page_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Supplier', '', true, 1, 50);
  if (v->>'total_count')::integer <> 12 then
    raise exception 'Supplier blacklist filter expected 12 records';
  end if;

  v := public.rpc_contacts_page_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Customer', '', false, 1, 50);
  if (v->>'total_count')::integer <> 63
     or jsonb_array_length(v->'contacts') <> 50
     or (v->>'total_with_debt')::integer <> 21 then
    raise exception 'Customer pagination or summary failed';
  end if;

  begin
    perform public.rpc_contacts_page_v1('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'Supplier', '', false, 1, 50);
    raise exception 'Cross-tenant company scope was accepted';
  exception when insufficient_privilege then null;
  end;

  begin
    perform public.rpc_contacts_page_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Supplier', '', false, 1, 101);
    raise exception 'Oversized page size was accepted';
  exception when invalid_parameter_value then null;
  end;

  begin
    perform public.rpc_contacts_page_v1('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Employee', '', false, 1, 50);
    raise exception 'Unsupported contact type was accepted';
  exception when invalid_parameter_value then null;
  end;
end
$tests$;

reset role;

do $privileges$
begin
  if has_function_privilege('anon',
    'public.rpc_contacts_page_v1(uuid,text,text,boolean,integer,integer)', 'EXECUTE') then
    raise exception 'Anonymous role must not execute contacts read RPC';
  end if;
end
$privileges$;

select 'contacts server pagination runtime: passed' as result;
