-- Keep soft-deleted contacts out of authenticated application reads.
-- Historical financial rows remain intact; SECURITY DEFINER accounting functions
-- and service-role maintenance retain their explicitly scoped behavior.
drop policy if exists contacts_select on public.contacts;

create policy contacts_select
on public.contacts
for select
using (
  company_id = public.get_my_company_id()
  and not coalesce(is_deleted, false)
);
