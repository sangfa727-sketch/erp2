do $ar_detail_contract$
declare
  v_rpc oid := 'public.rpc_ar_transaction_source_detail_v1(uuid)'::regprocedure;
  v_def text := lower(pg_get_functiondef(v_rpc));
  v_config text[];
begin
  select proconfig into v_config from pg_proc where oid=v_rpc;
  if not (select prosecdef from pg_proc where oid=v_rpc)
     or coalesce(array_to_string(v_config,','),'') not like '%search_path=pg_catalog, extensions, public, pg_temp%'
     or v_def not like '%fn_assert_manual_permission(array[''ar''])%'
     or v_def not like '%current_company_id()%'
     or v_def not like '%p_transaction_id%'
     or v_def not like '%rpc_ar_reconciliation_v1(1, 0)%'
  then raise exception 'AR DETAIL CONTRACT: RPC must be SECURITY DEFINER, pinned, tenant-scoped and AR-gated'; end if;
  if not has_function_privilege('authenticated',v_rpc,'EXECUTE')
     or has_function_privilege('anon',v_rpc,'EXECUTE')
     or has_function_privilege('service_role',v_rpc,'EXECUTE') then
    raise exception 'AR DETAIL CONTRACT: RPC must be authenticated-only';
  end if;
  if v_def like '%insert into public.ledger%' or v_def like '%update public.ledger%'
     or v_def like '%delete from public.ledger%' then
    raise exception 'AR DETAIL CONTRACT: source detail RPC must remain read-only';
  end if;
end
$ar_detail_contract$;
