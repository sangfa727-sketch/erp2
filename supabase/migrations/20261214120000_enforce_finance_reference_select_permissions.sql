-- Enforce module authorization on finance reference reads.
-- Keep legitimate payment workflows working while preventing direct PostgREST
-- reads by users who only share the same company tenant.
do $$
declare
  v_policy record;
begin
  for v_policy in
    select schemaname, tablename, policyname
    from pg_policies
    where schemaname = 'public'
      and tablename in ('bank_accounts', 'bank_account_types', 'ledger')
      and cmd = 'SELECT'
  loop
    execute format('drop policy %I on %I.%I',
      v_policy.policyname, v_policy.schemaname, v_policy.tablename);
  end loop;
end;
$$;

-- Bank account references are used by POS, AR/AP, expenses, sales returns,
-- purchases and Money Flow as well as the dedicated Bank Accounts module.
-- Permission checks are OR-based: a user needs at least one relevant module.
create policy bank_accounts_select on public.bank_accounts
for select to authenticated
using (
  company_id = public.get_my_company_id()
  and not coalesce(is_deleted, false)
  and public.fn_has_manual_permission(array[
    'bank_accounts', 'money_flow', 'pos', 'ar', 'ap',
    'expenses', 'sales_return', 'purchases'
  ]::text[])
);

-- Account types are embedded in bank-account lookups from POS, AR/AP, expenses,
-- returns and purchases. Mirror the same module gate so nested relation reads work.
create policy bank_account_types_select on public.bank_account_types
for select to authenticated
using (
  (company_id is null or company_id = public.get_my_company_id())
  and public.fn_has_manual_permission(array[
    'bank_accounts', 'money_flow', 'pos', 'ar', 'ap',
    'expenses', 'sales_return', 'purchases'
  ]::text[])
);

-- Ledger is an accounting audit surface and must be restricted to Money Flow.
create policy ledger_select on public.ledger
for select to authenticated
using (
  company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['money_flow']::text[])
);
