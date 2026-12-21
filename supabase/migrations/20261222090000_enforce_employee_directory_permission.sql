-- Restrict employee directory reads to explicitly authorized company members.
-- Existing employees permission is the current HR access grant; granular
-- profile/salary grants will be introduced with the dedicated HR data model.
begin;

drop policy if exists employees_select on public.employees;

create policy employees_select on public.employees
for select to authenticated
using (
  company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['employees']::text[])
);

commit;
