-- Keep soft-deleted master records out of authenticated application reads.
-- Financial transaction rows remain intact for audit/history. Service-role and
-- SECURITY DEFINER maintenance paths must apply their own explicit filters.
-- PostgreSQL combines permissive SELECT policies with OR, so replace every
-- existing SELECT policy on these master tables before installing the canonical
-- tenant-scoped active-row policy.
do $$
declare
  v_policy record;
begin
  for v_policy in
    select schemaname, tablename, policyname
    from pg_policies
    where schemaname = 'public'
      and tablename in ('contacts', 'products', 'bank_accounts')
      and cmd = 'SELECT'
  loop
    execute format('drop policy %I on %I.%I',
      v_policy.policyname, v_policy.schemaname, v_policy.tablename);
  end loop;
end;
$$;

create policy contacts_select on public.contacts for select
using (company_id = public.get_my_company_id() and not coalesce(is_deleted, false));

create policy products_select on public.products for select
using (company_id = public.get_my_company_id() and not coalesce(is_deleted, false));

create policy bank_accounts_select on public.bank_accounts for select
using (company_id = public.get_my_company_id() and not coalesce(is_deleted, false));
