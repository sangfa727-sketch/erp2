
alter table public.transactions
  add constraint transactions_amount_received_nonnegative check (amount_received is null or amount_received >= 0) not valid;

alter table public.expenses
  add constraint expenses_amount_positive check (amount > 0) not valid;

alter table public.ar_payments
  add constraint ar_payments_amount_positive check (amount > 0) not valid;

alter table public.ap_payments
  add constraint ap_payments_amount_positive check (amount > 0) not valid;

alter table public.sales_returns
  add constraint sales_returns_amount_positive check (total_amount > 0) not valid;

create or replace function public.rpc_reconcile_company_money_flow()
returns jsonb
language plpgsql
security definer
set search_path=public
as $$
declare
 v_company uuid:=public.current_company_id();
 v_result jsonb;
begin
 if v_company is null then raise exception 'No company context'; end if;
 select jsonb_build_object(
   'posted_sales_without_ledger', (select count(*) from transactions where company_id=v_company and is_posted=true and ledger_entry_group_id is null),
   'sales_without_items', (select count(*) from transactions t where t.company_id=v_company and t.is_posted=true and not exists(select 1 from transaction_items i where i.transaction_id=t.id)),
   'sales_total_mismatch', (select count(*) from transactions t where t.company_id=v_company and t.is_posted=true and abs(t.total_amount-coalesce((select sum(i.quantity*i.unit_price) from transaction_items i where i.transaction_id=t.id),0))>0.01),
   'ar_payment_without_bank_mapping', (select count(*) from ar_payments p where p.company_id=v_company and lower(coalesce(p.payment_method,'cash'))='bank' and p.bank_account_id is null),
   'ap_payment_without_bank_mapping', (select count(*) from ap_payments p where p.company_id=v_company and lower(coalesce(p.payment_method,'cash'))='bank' and p.bank_account_id is null),
   'bank_expense_without_mapping', (select count(*) from expenses e where e.company_id=v_company and lower(coalesce(e.paid_by,'cash'))='bank' and e.bank_account_id is null),
   'unbalanced_ledger_groups', (select count(*) from (select entry_group_id from ledger where company_id=v_company group by entry_group_id having abs(sum(debit)-sum(credit))>0.005) q)
 ) into v_result;
 return v_result;
end;
$$;
