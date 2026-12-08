-- Close obsolete financial RPC overloads that predate module-permission guards.
-- The application uses the idempotent signatures with explicit AR/Expenses
-- permission checks. These legacy overloads remain in Production and are
-- directly executable by authenticated users, bypassing page-level RBAC.
--
-- Use conditional revokes so fresh environments without the legacy overloads
-- can safely apply this forward-only migration.

do $migration$
begin
  if to_regprocedure('public.rpc_record_ar_payment_v2(uuid,numeric,text,uuid,uuid,date,text)') is not null then
    execute 'revoke all on function public.rpc_record_ar_payment_v2(uuid,numeric,text,uuid,uuid,date,text) from public, anon, authenticated';
  end if;

  if to_regprocedure('public.rpc_record_expense_v2(date,text,text,numeric,text,uuid,text,uuid)') is not null then
    execute 'revoke all on function public.rpc_record_expense_v2(date,text,text,numeric,text,uuid,text,uuid) from public, anon, authenticated';
  end if;
end
$migration$;
