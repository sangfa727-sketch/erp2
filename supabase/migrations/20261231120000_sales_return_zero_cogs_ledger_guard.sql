-- Zero-COGS Sales Returns must not emit zero-value ledger rows.
-- The global ledger integrity trigger correctly rejects rows with both
-- debit and credit equal to zero; skip inventory/COGS rows when cost is zero.
-- Correct Sales Return quantity/COGS calculations when POS contains
-- multiple transaction_items rows for the same product.
CREATE OR REPLACE FUNCTION public.rpc_record_sales_return_v2(p_idempotency_key text, p_original_transaction_id uuid, p_customer_id uuid, p_items jsonb, p_total_amount numeric, p_refund_method text DEFAULT 'credit'::text, p_bank_account_id uuid DEFAULT NULL::uuid, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'extensions', 'public', 'pg_temp'
AS $function$
declare
 v_company uuid := public.current_company_id();
 v_return uuid := uuid_generate_v4();
 v_group uuid := uuid_generate_v4();
 v_tx record;
 v_line jsonb;
 v_product uuid;
 v_qty numeric;
 v_price numeric;
 v_input_price numeric;
 v_original_qty numeric;
 v_already_returned numeric;
 v_source_price_count bigint;
 v_source_cost_count bigint;
 v_cost numeric;
 v_cogs numeric := 0;
 v_calc_total numeric := 0;
 v_method text := lower(coalesce(p_refund_method,'credit'));
 v_request_hash text;
 v_existing_id uuid;
 v_existing_hash text;
 v_existing_group uuid;
 v_damaged_stock_id uuid;
 v_damaged_qty numeric;
 v_damaged_remaining numeric;
 v_damaged_new_remaining numeric;
begin
 perform public.fn_assert_manual_permission(array['sales_return']);
 if v_company is null then raise exception 'No company context'; end if;
 if p_idempotency_key is null or length(trim(p_idempotency_key)) < 8
    or length(p_idempotency_key) > 128 then
   raise exception 'A valid idempotency key is required' using errcode='22023';
 end if;
 if p_items is null or jsonb_typeof(p_items) <> 'array'
    or jsonb_array_length(p_items)=0 or jsonb_array_length(p_items)>200 then
   raise exception 'Return must contain between 1 and 200 items' using errcode='22023';
 end if;
 v_request_hash := encode(digest(jsonb_build_object(
   'original_transaction_id',p_original_transaction_id,'customer_id',p_customer_id,
   'items',p_items,'total_amount',p_total_amount,'refund_method',v_method,
   'bank_account_id',case when v_method='cash' then p_bank_account_id else null end,
   'note',p_note
 )::text,'sha256'),'hex');
 perform pg_advisory_xact_lock(hashtextextended(v_company::text||':sales_return:'||trim(p_idempotency_key),0));
 select sr.id,sr.request_hash,sr.ledger_entry_group_id
 into v_existing_id,v_existing_hash,v_existing_group
 from public.sales_returns sr
 where sr.company_id=v_company and sr.idempotency_key=trim(p_idempotency_key);
 if found then
   if v_existing_hash is distinct from v_request_hash then
     raise exception 'Idempotency key was already used for a different sales return' using errcode='22023';
   end if;
   return jsonb_build_object('success',true,'sales_return_id',v_existing_id,
     'ledger_entry_group_id',v_existing_group,'idempotent_replay',true);
 end if;

 if p_original_transaction_id is null then raise exception 'Original transaction is required'; end if;
 if p_total_amount is null or p_total_amount<=0
    or p_total_amount::text in ('NaN','Infinity','-Infinity') then
   raise exception 'Return amount must be positive and finite' using errcode='22023';
 end if;
 if v_method not in ('credit','cash') then raise exception 'refund_method must be credit or cash'; end if;
 if v_method='credit' and p_customer_id is null then
   raise exception 'Customer is required for credit refund' using errcode='22023';
 end if;
 if exists (
   select 1 from (
     select nullif(item->>'product_id','')::uuid as product_id
     from jsonb_array_elements(p_items) as x(item)
     group by nullif(item->>'product_id','')::uuid
     having count(*)>1
   ) duplicates
 ) then
   raise exception 'Duplicate product lines are not allowed in a sales return' using errcode='22023';
 end if;

 select t.* into v_tx
 from public.transactions t
 where t.id=p_original_transaction_id and t.company_id=v_company and t.is_posted=true
 for update;
 if not found then raise exception 'Original posted transaction not found'; end if;
 if coalesce(v_tx.is_reversed,false) then
   raise exception 'Reversed sale cannot receive another sales return' using errcode='22023';
 end if;
 if v_tx.customer_id is distinct from p_customer_id then
   raise exception 'Return customer does not match original sale';
 end if;

 if p_customer_id is not null then
   perform 1 from public.contacts c
   where c.id=p_customer_id and c.company_id=v_company
     and c.is_deleted=false
   for update;
   if not found then raise exception 'Customer not found'; end if;
 end if;

 if v_method='cash' then
   if p_bank_account_id is null then raise exception 'Bank/cash account is required for cash refund'; end if;
   perform 1 from public.bank_accounts
   where id=p_bank_account_id and company_id=v_company and is_active=true and is_deleted=false
   for update;
   if not found then raise exception 'Bank account not found or inactive'; end if;
 elsif p_bank_account_id is not null then
   raise exception 'Credit refund cannot include bank account';
 end if;

 for v_line in select * from jsonb_array_elements(p_items) loop
   v_product:=nullif(v_line->>'product_id','')::uuid;
   v_qty:=coalesce(nullif(v_line->>'return_qty','')::numeric,0);
   v_input_price:=coalesce(nullif(v_line->>'unit_price','')::numeric,0);
   if v_product is null or v_qty<=0
      or v_qty::text in ('NaN','Infinity','-Infinity')
      or round(v_qty,2)<>v_qty then
     raise exception 'Invalid return item quantity';
   end if;

   -- POS permits repeated product lines. Aggregate all source rows so a
   -- return limit and COGS snapshot are based on the complete original sale.
   select coalesce(sum(ti.quantity),0),
          min(ti.unit_price),
          min(coalesce(ti.cost_at_sale,0)),
          count(distinct ti.unit_price),
          count(distinct coalesce(ti.cost_at_sale,0))
   into v_original_qty,v_price,v_cost,
        v_source_price_count,v_source_cost_count
   from public.transaction_items ti
   where ti.transaction_id=p_original_transaction_id and ti.product_id=v_product;

   if v_original_qty is null or v_original_qty<=0 then
     raise exception 'Product was not sold on original transaction';
   end if;
   if v_source_price_count<>1 or v_source_cost_count<>1 then
     raise exception 'Original sale has inconsistent price or cost snapshots for product %',v_product
       using errcode='22023';
   end if;
   if v_input_price::text in ('NaN','Infinity','-Infinity')
      or round(v_input_price,2)<>v_input_price
      or abs(v_input_price-v_price)>0.01 then
     raise exception 'Return unit price does not match original sale';
   end if;

   select coalesce(sum((sr_item->>'return_qty')::numeric),0)
   into v_already_returned
   from public.sales_returns sr
   cross join lateral jsonb_array_elements(sr.items) sr_item
   where sr.original_transaction_id=p_original_transaction_id
     and sr.is_voided=false
     and nullif(sr_item->>'product_id','')::uuid=v_product;
   if v_qty>(v_original_qty-coalesce(v_already_returned,0)) then
     raise exception 'Return quantity exceeds sold quantity for product %',v_product;
   end if;

   v_damaged_stock_id := null;
   select ds.id,ds.qty,ds.qty_remaining
   into v_damaged_stock_id,v_damaged_qty,v_damaged_remaining
   from public.damaged_stock_dispositions d
   join public.damaged_stock ds
     on ds.id=d.damaged_stock_id and ds.company_id=d.company_id
   where d.company_id=v_company
     and d.transaction_id=p_original_transaction_id
     and d.action='discounted_resale'
     and ds.product_id=v_product
   for update of ds;

   if v_damaged_stock_id is not null then
     v_damaged_new_remaining:=coalesce(v_damaged_remaining,0)+v_qty;
     if v_damaged_new_remaining>v_damaged_qty then
       raise exception 'Damaged-stock return exceeds original quarantine quantity';
     end if;
     update public.damaged_stock
     set qty_remaining=v_damaged_new_remaining,
         disposition=case when v_damaged_new_remaining>=v_damaged_qty
           then 'quarantine' else 'partially_disposed' end
     where id=v_damaged_stock_id and company_id=v_company;
   else
     perform 1 from public.products
     where id=v_product and company_id=v_company and is_deleted=false
     for update;
     if not found then raise exception 'Product not found'; end if;
     update public.products
     set stock_qty=coalesce(stock_qty,0)+v_qty
     where id=v_product and company_id=v_company;
   end if;

   v_calc_total:=v_calc_total+(v_qty*v_price);
   v_cogs:=v_cogs+(v_qty*coalesce(v_cost,0));
 end loop;

 if abs(v_calc_total-p_total_amount)>0.01 then
   raise exception 'Return total does not match item totals';
 end if;

 insert into public.sales_returns(
   id,company_id,original_transaction_id,customer_id,items,total_amount,
   refund_method,bank_account_id,note,ledger_entry_group_id,is_voided,
   created_at,idempotency_key,request_hash
 ) values (
   v_return,v_company,p_original_transaction_id,p_customer_id,p_items,p_total_amount,
   v_method,case when v_method='cash' then p_bank_account_id end,p_note,
   v_group,false,now(),trim(p_idempotency_key),v_request_hash
 );

 -- The ledger integrity guard rejects zero-value rows. Always post the
 -- revenue reversal, but omit inventory/COGS rows when the source cost is zero.
 insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at,bank_account_id)
 values (v_company,'4000',p_total_amount,0,v_group,v_return,'Sales Return - Revenue reversal',now(),null);

 if v_cogs > 0 then
   insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at,bank_account_id)
   values
   (v_company,'1200',v_cogs,0,v_group,v_return,'Sales Return - Inventory restored',now(),null),
   (v_company,'5000',0,v_cogs,v_group,v_return,'Sales Return - COGS reversal',now(),null);
 end if;

 if v_method='credit' then
   update public.contacts set current_balance=coalesce(current_balance,0)-p_total_amount
   where id=p_customer_id and company_id=v_company;
   insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at)
   values(v_company,'1100',0,p_total_amount,v_group,v_return,'Sales Return - Customer credit',now());
 else
   update public.bank_accounts set current_balance=coalesce(current_balance,0)-p_total_amount
   where id=p_bank_account_id and company_id=v_company;
   insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at,bank_account_id)
   values(v_company,'1001',0,p_total_amount,v_group,v_return,'Sales Return - Refund',now(),p_bank_account_id);
 end if;

 return jsonb_build_object('success',true,'sales_return_id',v_return,
   'ledger_entry_group_id',v_group,'cogs_reversed',v_cogs);
end;
$function$

