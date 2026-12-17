
create or replace function public.fn_purchase_master_logic()
returns trigger language plpgsql security definer set search_path=public as $$
declare
 v_land_share numeric(18,4); v_debt numeric(18,2); v_gid uuid:=uuid_generate_v4();
 v_item_total numeric(18,2); v_paid numeric(18,2):=coalesce(new.amount_paid,0);
begin
 if new.is_received and not old.is_received then
   if new.company_id is null then raise exception 'Purchase company is required'; end if;
   if new.supplier_id is null then raise exception 'Supplier is required'; end if;
   select coalesce(sum(qty*unit_price),0) into v_item_total from purchase_items where purchase_id=new.id;
   if v_item_total <= 0 then raise exception 'Purchase must contain items before receiving'; end if;
   if abs(v_item_total-coalesce(new.grand_total,0))>.05 then
     raise exception 'Purchase total mismatch: items %, grand total %',v_item_total,new.grand_total;
   end if;
   if v_paid<0 or v_paid>coalesce(new.grand_total,0) then
     raise exception 'Purchase amount_paid is invalid';
   end if;
   perform 1 from contacts where id=new.supplier_id and company_id=new.company_id and is_deleted=false for update;
   if not found then raise exception 'Supplier not found for company'; end if;

   v_land_share:=coalesce(new.transport_fee,0)/nullif((select sum(qty) from purchase_items where purchase_id=new.id),0);
   update products p
   set stock_qty=p.stock_qty+pi.qty,
       base_cost=pi.unit_price,
       landing_cost=pi.unit_price+coalesce(v_land_share,0)
   from purchase_items pi
   where pi.purchase_id=new.id and p.id=pi.product_id and p.company_id=new.company_id and p.is_deleted=false;

   if exists (
     select 1 from purchase_items pi
     where pi.purchase_id=new.id and not exists(
       select 1 from products p where p.id=pi.product_id and p.company_id=new.company_id and p.is_deleted=false
     )
   ) then raise exception 'Purchase contains product outside company or deleted product'; end if;

   v_debt:=coalesce(new.grand_total,0)-v_paid;
   update contacts set current_balance=coalesce(current_balance,0)+v_debt
   where id=new.supplier_id and company_id=new.company_id;

   insert into ledger(company_id,account_code,debit,credit,ref_id,entry_group_id,description)
   values
   (new.company_id,'1200',new.grand_total,0,new.id,v_gid,'Inventory Inbound'),
   (new.company_id,'2100',0,v_debt,new.id,v_gid,'A/P for Supplier'),
   (new.company_id,'1001',0,v_paid,new.id,v_gid,'Cash Payment');

   update purchases set ledger_entry_group_id=v_gid where id=new.id;
 end if;
 return new;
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
  'purchases_received_without_ledger',coalesce((select count(*) from purchases p where p.company_id=v_company and p.is_received and p.ledger_entry_group_id is null),0),
  'purchases_total_mismatch',coalesce((select count(*) from purchases p where p.company_id=v_company and p.is_received and abs(p.grand_total-coalesce((select sum(pi.qty*pi.unit_price) from purchase_items pi where pi.purchase_id=p.id),0))>.05),0),
  'purchases_paid_over_total',coalesce((select count(*) from purchases p where p.company_id=v_company and coalesce(p.amount_paid,0)>coalesce(p.grand_total,0)),0),
  'ar_payment_without_bank_mapping',coalesce((select count(*) from ar_payments a where a.company_id=v_company and lower(a.payment_method)='bank' and a.bank_account_id is null),0),
  'ap_payment_without_bank_mapping',coalesce((select count(*) from ap_payments a where a.company_id=v_company and lower(a.payment_method)='bank' and a.bank_account_id is null),0),
  'bank_expense_without_mapping',coalesce((select count(*) from expenses e where e.company_id=v_company and lower(e.paid_by)='bank' and e.bank_account_id is null and not e.is_voided),0),
  'sales_return_without_ledger',coalesce((select count(*) from sales_returns s where s.company_id=v_company and not s.is_voided and s.ledger_entry_group_id is null),0),
  'unbalanced_ledger_groups',coalesce((select count(*) from (select entry_group_id from ledger where company_id=v_company and coalesce(description,'') not like 'REVERSAL:%' group by entry_group_id having abs(sum(debit)-sum(credit))>.01)x),0)
 ) into r from transactions t where t.company_id=v_company;
 return r;
end $$;
