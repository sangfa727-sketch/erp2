
create or replace function public.rpc_post_pos_sale_from_draft_v2(
 p_request_id uuid,p_idempotency_key text,p_draft jsonb
) returns jsonb language plpgsql security definer set search_path=public as $$
declare
 v_company uuid:=public.current_company_id(); v_result jsonb; v_tx uuid;
 v_bank uuid; v_type text:=lower(coalesce(p_draft #>> '{payment,payment_type}','cash'));
 v_paid numeric:=coalesce(nullif(p_draft #>> '{totals,amount_paid}','')::numeric,0);
 v_total numeric:=coalesce(nullif(p_draft #>> '{totals,grand_total}','')::numeric,0);
begin
 if v_company is null then raise exception 'No company context'; end if;
 if v_type not in ('cash','bank') then raise exception 'payment_type must be cash or bank'; end if;
 if v_paid<0 or v_paid>v_total then raise exception 'Invalid payment amount'; end if;

 if v_type='bank' then
   v_bank:=nullif(p_draft #>> '{payment,bank_account_id}','')::uuid;
   if v_bank is null then raise exception 'Bank account is required'; end if;
   perform 1 from bank_accounts where id=v_bank and company_id=v_company and is_active=true and is_deleted=false for update;
   if not found then raise exception 'Bank account not found or inactive'; end if;
 end if;

 v_result:=public.rpc_post_pos_sale_from_draft(p_request_id,p_idempotency_key,p_draft);
 if coalesce(v_result->>'status','') <> 'POSTED' then return v_result; end if;
 v_tx:=(v_result->>'transaction_id')::uuid;

 if v_type='bank' then
   update transactions set bank_account_id=v_bank,payment_type='bank'
   where id=v_tx and company_id=v_company;
   update ledger set bank_account_id=v_bank
   where company_id=v_company and ref_id=v_tx and account_code='1001' and debit>0;
   update bank_accounts set current_balance=coalesce(current_balance,0)+v_paid
   where id=v_bank and company_id=v_company;
 else
   update transactions set payment_type='cash',bank_account_id=null
   where id=v_tx and company_id=v_company;
 end if;
 return v_result;
end $$;

create or replace function public.rpc_reconcile_company_money_flow()
returns jsonb language plpgsql security definer set search_path=public as $$
declare v_company uuid:=public.current_company_id(); r jsonb;
begin
 if v_company is null then raise exception 'No company context'; end if;
 select jsonb_build_object(
  'posted_sales_without_ledger',count(*) filter(where t.is_posted and t.ledger_entry_group_id is null),
  'sales_without_items',count(*) filter(where t.is_posted and not exists(select 1 from transaction_items ti where ti.transaction_id=t.id)),
  'sales_total_mismatch',count(*) filter(where t.is_posted and abs(t.total_amount-coalesce((select sum(ti.quantity*ti.unit_price) from transaction_items ti where ti.transaction_id=t.id),0))>.05),
  'sales_bank_payment_without_mapping',count(*) filter(where t.is_posted and lower(coalesce(t.payment_type,''))='bank' and t.bank_account_id is null),
  'ar_payment_without_bank_mapping',coalesce((select count(*) from ar_payments a where a.company_id=v_company and lower(a.payment_method)='bank' and a.bank_account_id is null),0),
  'ap_payment_without_bank_mapping',coalesce((select count(*) from ap_payments a where a.company_id=v_company and lower(a.payment_method)='bank' and a.bank_account_id is null),0),
  'bank_expense_without_mapping',coalesce((select count(*) from expenses e where e.company_id=v_company and lower(e.paid_by)='bank' and e.bank_account_id is null and not e.is_voided),0),
  'sales_return_without_ledger',coalesce((select count(*) from sales_returns s where s.company_id=v_company and not s.is_voided and s.ledger_entry_group_id is null),0),
  'unbalanced_ledger_groups',coalesce((select count(*) from (select entry_group_id from ledger where company_id=v_company and coalesce(description,'') not like 'REVERSAL:%' group by entry_group_id having abs(sum(debit)-sum(credit))>.01)x),0)
 ) into r
 from transactions t where t.company_id=v_company;
 return r;
end $$;
