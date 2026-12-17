
create or replace function public.rpc_record_sales_return_v2(
 p_original_transaction_id uuid,
 p_customer_id uuid,
 p_items jsonb,
 p_total_amount numeric,
 p_refund_method text default 'credit',
 p_bank_account_id uuid default null,
 p_note text default null
) returns jsonb
language plpgsql
security definer
set search_path=public
as $$
declare
 v_company uuid:=public.current_company_id();
 v_return uuid:=uuid_generate_v4();
 v_group uuid:=uuid_generate_v4();
 v_name text;
 v_tx record;
 v_line jsonb;
 v_product uuid;
 v_qty numeric;
 v_price numeric;
 v_original_qty numeric;
 v_already_returned numeric;
 v_cost numeric;
 v_cogs numeric:=0;
 v_calc_total numeric:=0;
 v_method text:=lower(coalesce(p_refund_method,'credit'));
begin
 if v_company is null then raise exception 'No company context'; end if;
 if p_original_transaction_id is null then raise exception 'Original transaction is required'; end if;
 if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items)=0 then raise exception 'Return items are required'; end if;
 if p_total_amount is null or p_total_amount<=0 then raise exception 'return amount must be positive'; end if;
 if v_method not in ('credit','cash') then raise exception 'refund_method must be credit or cash'; end if;

 select t.* into v_tx
 from transactions t
 where t.id=p_original_transaction_id and t.company_id=v_company and t.is_posted=true
 for update;
 if not found then raise exception 'Original posted transaction not found'; end if;
 if v_tx.customer_id is distinct from p_customer_id then raise exception 'Return customer does not match original sale'; end if;

 select contact_name into v_name from contacts
 where id=p_customer_id and company_id=v_company and is_deleted=false for update;
 if not found then raise exception 'Customer not found'; end if;

 if v_method='cash' then
   if p_bank_account_id is null then raise exception 'Bank/cash account is required for cash refund'; end if;
   perform 1 from bank_accounts where id=p_bank_account_id and company_id=v_company and is_active=true and is_deleted=false for update;
   if not found then raise exception 'Bank account not found or inactive'; end if;
 elsif p_bank_account_id is not null then
   raise exception 'Credit refund cannot include bank account';
 end if;

 for v_line in select * from jsonb_array_elements(p_items) loop
   v_product:=nullif(v_line->>'product_id','')::uuid;
   v_qty:=coalesce(nullif(v_line->>'return_qty','')::numeric,0);
   v_price:=coalesce(nullif(v_line->>'unit_price','')::numeric,0);
   if v_product is null or v_qty<=0 then raise exception 'Invalid return item'; end if;

   select ti.quantity,ti.unit_price,ti.cost_at_sale into v_original_qty,v_price,v_cost
   from transaction_items ti
   where ti.transaction_id=p_original_transaction_id and ti.product_id=v_product
   for update;
   if not found then raise exception 'Product was not sold on original transaction'; end if;

   select coalesce(sum((sr_item->>'return_qty')::numeric),0) into v_already_returned
   from sales_returns sr
   cross join lateral jsonb_array_elements(sr.items) sr_item
   where sr.original_transaction_id=p_original_transaction_id
     and sr.is_voided=false
     and nullif(sr_item->>'product_id','')::uuid=v_product;

   if v_qty > (v_original_qty-coalesce(v_already_returned,0)) then
     raise exception 'Return quantity exceeds sold quantity for product %',v_product;
   end if;

   perform 1 from products where id=v_product and company_id=v_company and is_deleted=false for update;
   if not found then raise exception 'Product not found'; end if;

   update products set stock_qty=stock_qty+v_qty where id=v_product and company_id=v_company;
   v_calc_total:=v_calc_total+(v_qty*v_price);
   v_cogs:=v_cogs+(v_qty*coalesce(v_cost,0));
 end loop;

 if abs(v_calc_total-p_total_amount)>0.01 then raise exception 'Return total does not match item totals'; end if;

 insert into sales_returns(id,company_id,original_transaction_id,customer_id,items,total_amount,refund_method,bank_account_id,note,ledger_entry_group_id,is_voided,created_at)
 values(v_return,v_company,p_original_transaction_id,p_customer_id,p_items,p_total_amount,v_method,
 case when v_method='cash' then p_bank_account_id end,p_note,v_group,false,now());

 insert into ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at,bank_account_id)
 values
 (v_company,'4000',p_total_amount,0,v_group,v_return,'Sales Return - Revenue reversal',now(),null),
 (v_company,'1200',v_cogs,0,v_group,v_return,'Sales Return - Inventory restored',now(),null),
 (v_company,'5000',0,v_cogs,v_group,v_return,'Sales Return - COGS reversal',now(),null);

 if v_method='credit' then
   update contacts set current_balance=coalesce(current_balance,0)-p_total_amount
   where id=p_customer_id and company_id=v_company;
   insert into ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at)
   values(v_company,'1100',0,p_total_amount,v_group,v_return,'Sales Return - Customer credit',now());
 else
   update bank_accounts set current_balance=coalesce(current_balance,0)-p_total_amount
   where id=p_bank_account_id and company_id=v_company;
   insert into ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at,bank_account_id)
   values(v_company,'1001',0,p_total_amount,v_group,v_return,'Sales Return - Refund',now(),p_bank_account_id);
 end if;

 return jsonb_build_object('success',true,'sales_return_id',v_return,'ledger_entry_group_id',v_group,'cogs_reversed',v_cogs);
end;
$$;
