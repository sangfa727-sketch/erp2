-- Legacy financial overloads must not be callable by API roles.
-- The idempotent, permission-guarded overloads remain available to authenticated
-- staff and must remain unavailable to anon.

do $$
begin
  if to_regprocedure('public.rpc_record_ar_payment_v2(uuid,numeric,text,uuid,uuid,date,text)') is null
     or to_regprocedure('public.rpc_record_expense_v2(date,text,text,numeric,text,uuid,text,uuid)') is null then
    raise exception 'SECURITY: expected legacy financial RPC overloads were not present in the test fixture';
  end if;

  if has_function_privilege('authenticated',
       'public.rpc_record_ar_payment_v2(uuid,numeric,text,uuid,uuid,date,text)', 'EXECUTE')
     or has_function_privilege('anon',
       'public.rpc_record_ar_payment_v2(uuid,numeric,text,uuid,uuid,date,text)', 'EXECUTE')
     or has_function_privilege('authenticated',
       'public.rpc_record_expense_v2(date,text,text,numeric,text,uuid,text,uuid)', 'EXECUTE')
     or has_function_privilege('anon',
       'public.rpc_record_expense_v2(date,text,text,numeric,text,uuid,text,uuid)', 'EXECUTE') then
    raise exception 'SECURITY: legacy AR/Expense RPC overload remains callable by an API role';
  end if;

  if not has_function_privilege('authenticated',
       'public.rpc_record_ar_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text)', 'EXECUTE')
     or has_function_privilege('anon',
       'public.rpc_record_ar_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text)', 'EXECUTE')
     or not has_function_privilege('authenticated',
       'public.rpc_record_expense_v2(text,date,text,text,numeric,text,uuid,text,uuid)', 'EXECUTE')
     or has_function_privilege('anon',
       'public.rpc_record_expense_v2(text,date,text,text,numeric,text,uuid,text,uuid)', 'EXECUTE') then
    raise exception 'SECURITY: idempotent permission-guarded financial RPC grants changed unexpectedly';
  end if;
end;
$$;
