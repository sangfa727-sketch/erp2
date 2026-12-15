do $ar_contract$
declare
  v_reconcile oid := 'public.rpc_ar_reconciliation_v1(integer,integer)'::regprocedure;
  v_payment oid := 'public.rpc_record_ar_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text)'::regprocedure;
  v_reconcile_def text := lower(pg_get_functiondef(v_reconcile));
  v_payment_def text := lower(pg_get_functiondef(v_payment));
  v_config text[];
  v_transaction_lock_position integer;
  v_customer_lock_position integer;
  v_unallocated_guard_position integer;
begin
  select proconfig into v_config from pg_proc where oid=v_reconcile;
  if not (select prosecdef from pg_proc where oid=v_reconcile) then
    raise exception 'AR CONTRACT: reconciliation RPC must be SECURITY DEFINER';
  end if;
  if coalesce(array_to_string(v_config,','),'') not like '%search_path=pg_catalog, extensions, public, pg_temp%' then
    raise exception 'AR CONTRACT: reconciliation RPC must pin its search_path';
  end if;
  if v_reconcile_def not like '%fn_assert_manual_permission(array[''ar''])%'
     or v_reconcile_def not like '%current_company_id()%'
 then
    raise exception 'AR CONTRACT: reconciliation RPC must enforce AR permission and authenticated tenant context';
  end if;
  if pg_get_function_identity_arguments(v_reconcile) ilike '%company_id%' then
    raise exception 'AR CONTRACT: caller must not provide company_id to reconciliation RPC';
  end if;
  if not has_function_privilege('authenticated',v_reconcile,'EXECUTE')
     or has_function_privilege('anon',v_reconcile,'EXECUTE')
 then
    raise exception 'AR CONTRACT: reconciliation RPC grants must be authenticated-only';
  end if;

  select proconfig into v_config from pg_proc where oid=v_payment;
  if not (select prosecdef from pg_proc where oid=v_payment) then
    raise exception 'AR CONTRACT: AR payment RPC must remain SECURITY DEFINER';
  end if;
  if coalesce(array_to_string(v_config,','),'') not like '%search_path=pg_catalog, extensions, public, pg_temp%' then
    raise exception 'AR CONTRACT: AR payment RPC must pin its search_path';
  end if;
  if v_payment_def not like '%fn_assert_manual_permission(array[''ar''])%'
     or v_payment_def not like '%current_company_id()%'
     or v_payment_def not like '%unallocated customer-level ar payments%'
     or v_payment_def not like '%credit sales return ledger does not reconcile%'
     or v_payment_def not like '%transaction ar source ledger does not match%' then
    raise exception 'AR CONTRACT: invoice settlement must enforce tenant, permission, source, payment, and return integrity';
  end if;
  v_transaction_lock_position:=position('from public.transactions' in v_payment_def);
  v_customer_lock_position:=position('from public.contacts' in v_payment_def);
  v_unallocated_guard_position:=position('unallocated customer-level ar payments must be reconciled' in v_payment_def);
  if v_transaction_lock_position=0 or v_customer_lock_position<=v_transaction_lock_position
     or v_unallocated_guard_position<=v_customer_lock_position then
    raise exception 'AR CONTRACT: invoice payment must lock transaction then customer before checking unallocated payments';
  end if;
  if v_payment_def not like '%amount must be positive and finite%' then
    raise exception 'AR CONTRACT: AR payment amount must reject non-finite numeric values';
  end if;
  if not has_function_privilege('authenticated',v_payment,'EXECUTE')
     or has_function_privilege('anon',v_payment,'EXECUTE')
 then
    raise exception 'AR CONTRACT: AR payment RPC grants must be authenticated-only';
  end if;

  if to_regclass('public.idx_ar_payments_company_transaction') is null
     or to_regclass('public.idx_ar_payments_company_unlinked_contact') is null
     or to_regclass('public.idx_sales_returns_company_original_credit') is null then
    raise exception 'AR CONTRACT: AR reconciliation lookup indexes are missing';
  end if;

  if v_reconcile_def not like '%unassigned_customer%'
     or v_reconcile_def not like '%deleted_customer%'
     or v_reconcile_def not like '%source_ledger_mismatch%'
     or v_reconcile_def not like '%payment_ledger_mismatch%'
     or v_reconcile_def not like '%return_ledger_mismatch%'
     or v_reconcile_def not like '%unallocated_customer_payment%'
     or v_reconcile_def not like '%customer_reconciliation%'
     or v_reconcile_def not like '%balance_variance%'
     or v_reconcile_def not like '%v_offset::bigint%' then
    raise exception 'AR CONTRACT: all unsafe receivable source states must be quarantined';
  end if;
end
$ar_contract$;
