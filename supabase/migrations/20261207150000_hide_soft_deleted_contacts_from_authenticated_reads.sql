-- Keep soft-deleted master records out of authenticated application reads.
-- Financial transaction rows remain intact for audit/history. Service-role and
-- SECURITY DEFINER maintenance paths must apply their own explicit filters.
drop policy if exists contacts_select on public.contacts;
create policy contacts_select on public.contacts for select
using (company_id = public.get_my_company_id() and not coalesce(is_deleted, false));

drop policy if exists products_select on public.products;
create policy products_select on public.products for select
using (company_id = public.get_my_company_id() and not coalesce(is_deleted, false));

drop policy if exists bank_accounts_select on public.bank_accounts;
create policy bank_accounts_select on public.bank_accounts for select
using (company_id = public.get_my_company_id() and not coalesce(is_deleted, false));
