-- Verify the forward migration changes the intended Purchase permission
-- guard while preserving SECURITY DEFINER and the restricted search_path.
do $$
declare
  v_definition text;
  v_security_definer boolean;
  v_config text[];
begin
  select pg_get_functiondef(p.oid), p.prosecdef, p.proconfig
    into v_definition, v_security_definer, v_config
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public'
    and p.proname = 'rpc_save_purchase_draft_v2'
    and pg_get_function_identity_arguments(p.oid) = 'p_purchase_id uuid, p_supplier_id uuid, p_items jsonb, p_amount_paid numeric';

  if v_definition is null then
    raise exception 'Purchase save RPC was not installed by the forward migration';
  end if;
  if position('fn_assert_manual_permission(ARRAY[''products''::text, ''purchases''::text])' in v_definition) = 0
     and position('fn_assert_manual_permission(array[''products'',''purchases''])' in v_definition) = 0 then
    raise exception 'Purchase-created Product permission guard does not include purchases';
  end if;
  if v_security_definer is distinct from true then
    raise exception 'Purchase save RPC must remain SECURITY DEFINER';
  end if;
  if not coalesce(array_to_string(v_config, ','), '') like '%search_path=pg_catalog, extensions, public, pg_temp%' then
    raise exception 'Purchase save RPC search_path was not preserved';
  end if;
end;
$$;
