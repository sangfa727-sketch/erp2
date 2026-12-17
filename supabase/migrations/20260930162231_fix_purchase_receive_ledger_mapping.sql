
create or replace function public.fn_purchase_master_logic()
returns trigger
language plpgsql
security definer
set search_path=public
as $function$
declare
 v_land_share numeric(18,4);
 v_debt numeric(18,2);
 v_gid uuid:=uuid_generate_v4();
begin
 if new.is_received and not old.is_received then
   v_land_share:=coalesce(new.transport_fee,0)/nullif((select sum(qty) from purchase_items where purchase_id=new.id),0);
   update products p
   set stock_qty=p.stock_qty+pi.qty,
       base_cost=pi.unit_price,
       landing_cost=pi.unit_price+coalesce(v_land_share,0)
   from purchase_items pi
   where pi.purchase_id=new.id and p.id=pi.product_id and p.company_id=new.company_id;

   v_debt:=new.grand_total-coalesce(new.amount_paid,0);

   update contacts
   set current_balance=coalesce(current_balance,0)+v_debt
   where id=new.supplier_id and company_id=new.company_id;

   insert into ledger(company_id,account_code,debit,credit,ref_id,entry_group_id,description)
   values
   (new.company_id,'1200',new.grand_total,0,new.id,v_gid,'Inventory Inbound'),
   (new.company_id,'2100',0,v_debt,new.id,v_gid,'A/P for Supplier'),
   (new.company_id,'1001',0,coalesce(new.amount_paid,0),new.id,v_gid,'Cash Payment');

   update purchases set ledger_entry_group_id=v_gid where id=new.id;
 end if;
 return new;
end;
$function$;

alter table public.purchases add column if not exists ledger_entry_group_id uuid;
create index if not exists idx_purchases_ledger_group on public.purchases(ledger_entry_group_id);
