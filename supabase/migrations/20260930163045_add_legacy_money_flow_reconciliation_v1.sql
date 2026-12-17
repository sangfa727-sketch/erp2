create or replace function public.rpc_reconcile_company_money_flow()
returns jsonb
language plpgsql
security definer
set search_path=public
as $function$
declare v_company uuid:=public.current_company_id(); r jsonb;
begin
 if v_company is null then raise exception 'No company context'; end if;
 select jsonb_build_object(
  'posted_sales_without_ledger',coalesce((select count(*) from transactions t where t.company_id=v_company and t.is_posted and t.ledger_entry_group_id is null),0),
  'sales_without_items',coalesce((select count(*) from transactions t where t.company_id=v_company and t.is_posted and not exists(select 1 from transaction_items ti where ti.transaction_id=t.id)),0),
  'sales_total_mismatch',coalesce((select count(*) from transactions t where t.company_id=v_company and t.is_posted and abs(t.total_amount-coalesce((select sum(ti.quantity*ti.unit_price) from transaction_items ti where ti.transaction_id=t.id),0))>.05),0),
  'sales_bank_payment_without_mapping',coalesce((select count(*) from transactions t where t.company_id=v_company and t.is_posted and lower(coalesce(t.payment_type,''))='bank' and t.bank_account_id is null),0),
  'transactions_ledger_link_missing_but_source_ledger_exists',coalesce((select count(*) from transactions t where t.company_id=v_company and t.is_posted and t.ledger_entry_group_id is null and exists(select 1 from ledger l where l.company_id=v_company and l.ref_id=t.id)),0),
  'purchases_received_without_ledger',coalesce((select count(*) from purchases p where p.company_id=v_company and p.is_received and p.ledger_entry_group_id is null),0),
  'purchases_total_mismatch',coalesce((select count(*) from purchases p where p.company_id=v_company and p.is_received and abs(p.grand_total-coalesce((select sum(pi.qty*pi.unit_price) from purchase_items pi where pi.purchase_id=p.id),0))>.05),0),
  'purchases_paid_over_total',coalesce((select count(*) from purchases p where p.company_id=v_company and coalesce(p.amount_paid,0)>coalesce(p.grand_total,0)),0),
  'purchases_ledger_link_missing_but_exact_single_group',coalesce((select count(*) from purchases p where p.company_id=v_company and p.is_received and p.ledger_entry_group_id is null and (select count(distinct l.entry_group_id) from ledger l where l.company_id=v_company and l.ref_id=p.id)=1 and exists(select 1 from ledger l where l.company_id=v_company and l.ref_id=p.id and l.account_code='1200' and abs(l.debit-p.grand_total)<=.01) and exists(select 1 from ledger l where l.company_id=v_company and l.ref_id=p.id and l.account_code='2100' and abs(l.credit-(p.grand_total-coalesce(p.amount_paid,0)))<=.01) and exists(select 1 from ledger l where l.company_id=v_company and l.ref_id=p.id and l.account_code='1001' and abs(l.credit-coalesce(p.amount_paid,0))<=.01)),0),
  'purchases_ledger_link_missing_but_source_ledger_exists',coalesce((select count(*) from purchases p where p.company_id=v_company and p.is_received and p.ledger_entry_group_id is null and exists(select 1 from ledger l where l.company_id=v_company and l.ref_id=p.id)),0),
  'ar_payment_without_bank_mapping',coalesce((select count(*) from ar_payments a where a.company_id=v_company and lower(a.payment_method)='bank' and a.bank_account_id is null),0),
  'ap_payment_without_bank_mapping',coalesce((select count(*) from ap_payments a where a.company_id=v_company and lower(a.payment_method)='bank' and a.bank_account_id is null),0),
  'bank_expense_without_mapping',coalesce((select count(*) from expenses e where e.company_id=v_company and lower(e.paid_by)='bank' and e.bank_account_id is null and not e.is_voided),0),
  'sales_return_without_ledger',coalesce((select count(*) from sales_returns s where s.company_id=v_company and not s.is_voided and s.ledger_entry_group_id is null),0),
  'bank_balance_mismatch',coalesce((select count(*) from bank_accounts b where b.company_id=v_company and not b.is_deleted and abs(coalesce(b.current_balance,0)-(coalesce(b.opening_balance,0)+coalesce((select sum(l.debit-l.credit) from ledger l where l.company_id=v_company and l.bank_account_id=b.id),0)))>.01),0),
  'unbalanced_ledger_groups',coalesce((select count(*) from (select entry_group_id from ledger where company_id=v_company and coalesce(description,'') not like 'REVERSAL:%' group by entry_group_id having abs(sum(debit)-sum(credit))>.01)x),0)
 ) into r;
 return r;
end $function$;