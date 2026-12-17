
insert into public.company_chart_of_accounts(company_id,code,name,account_type,is_active)
select c.id,'5200','Operating Expenses','Expense',true
from public.companies c
where not exists (
  select 1 from public.company_chart_of_accounts a
  where a.company_id=c.id and a.code='5200'
);
