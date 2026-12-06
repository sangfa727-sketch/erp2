-- Financial integrity: preserve bank linkage and reverse bank balances atomically
-- when an administrator reverses a posted POS sale.
create or replace function public.rpc_reverse_pos_sale(
  p_request_id uuid,
  p_transaction_id uuid,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_is_admin boolean := public.is_admin();
  v_entry_group_id uuid;
  v_rev_group_id uuid := uuid_generate_v4();
  v_total numeric(18,2);
  v_received numeric(18,2);
  v_ar numeric(18,2);
  v_customer_id uuid;
  v_is_posted boolean;
  v_is_reversed boolean;
  v_payment_type text;
  v_transaction_bank_id uuid;
  v_item record;
  v_bank_flow record;
  v_damaged_stock_id uuid;
  v_damaged_qty numeric(18,2);
  v_damaged_remaining numeric(18,2);
  v_damaged_new_remaining numeric(18,2);
begin
  if v_company_id is null then raise exception 'No company context'; end if;
  if p_request_id is null then raise exception 'request_id is required'; end if;
  if p_transaction_id is null then raise exception 'transaction_id is required'; end if;
  if not v_is_admin then raise exception 'Admin only reversal' using errcode='42501'; end if;

  select ledger_entry_group_id,total_amount,amount_received,customer_id,
         is_posted,coalesce(is_reversed,false),payment_type,bank_account_id
  into v_entry_group_id,v_total,v_received,v_customer_id,
       v_is_posted,v_is_reversed,v_payment_type,v_transaction_bank_id
  from public.transactions
  where id=p_transaction_id and company_id=v_company_id
  for update;
  if not found or v_entry_group_id is null then
    raise exception 'Transaction not found or missing ledger group';
  end if;
  if not coalesce(v_is_posted,false) then raise exception 'Only posted POS sales can be reversed'; end if;
  if v_is_reversed then raise exception 'POS sale has already been reversed'; end if;
  if exists (
    select 1 from public.sales_returns sr
    where sr.company_id=v_company_id and sr.original_transaction_id=p_transaction_id
      and not sr.is_voided
  ) then
    raise exception 'POS sale with an active sales return cannot be reversed; reverse the return first';
  end if;

  if lower(coalesce(v_payment_type,'')) = 'bank'
     and coalesce(v_received,0) > 0
     and v_transaction_bank_id is null then
    raise exception 'Bank-paid POS sale has no linked bank account; reconcile the original posting before reversal';
  end if;

  v_ar := coalesce(v_total,0)-coalesce(v_received,0);

  for v_item in
    select product_id,quantity
    from public.transaction_items
    where transaction_id=p_transaction_id
    order by product_id
  loop
    v_damaged_stock_id:=null;
    select ds.id,ds.qty,ds.qty_remaining
    into v_damaged_stock_id,v_damaged_qty,v_damaged_remaining
    from public.damaged_stock_dispositions d
    join public.damaged_stock ds
      on ds.id=d.damaged_stock_id and ds.company_id=d.company_id
    where d.company_id=v_company_id
      and d.transaction_id=p_transaction_id
      and d.action='discounted_resale'
      and ds.product_id=v_item.product_id
    for update of ds;

    if v_damaged_stock_id is not null then
      v_damaged_new_remaining:=coalesce(v_damaged_remaining,0)+v_item.quantity;
      if v_damaged_new_remaining>v_damaged_qty then
        raise exception 'Damaged-stock reversal exceeds original quarantine quantity';
      end if;
      update public.damaged_stock
      set qty_remaining=v_damaged_new_remaining,
          disposition=case when v_damaged_new_remaining>=v_damaged_qty
            then 'quarantine' else 'partially_disposed' end
      where id=v_damaged_stock_id and company_id=v_company_id;
    else
      update public.products
      set stock_qty=coalesce(stock_qty,0)+v_item.quantity
      where id=v_item.product_id and company_id=v_company_id;
      if not found then raise exception 'POS reversal product not found in active company'; end if;
    end if;
  end loop;

  if v_customer_id is not null and v_ar>0 then
    update public.contacts
    set current_balance=coalesce(current_balance,0)-v_ar
    where id=v_customer_id and company_id=v_company_id;
    if not found then raise exception 'POS reversal customer not found in active company'; end if;
  end if;

  -- Copy the bank dimension to the reversing journal. Older rows may have the
  -- bank ID on the transaction but not on the original cash/bank ledger line.
  insert into public.ledger(
    company_id,account_code,debit,credit,entry_group_id,ref_id,description,
    reversal_of_entry_group_id,reversal_reason,bank_account_id
  )
  select l.company_id,l.account_code,l.credit,l.debit,v_rev_group_id,p_transaction_id,
    'REVERSAL: '||coalesce(p_reason,'(no reason)'),v_entry_group_id,p_reason,
    coalesce(l.bank_account_id,
      case when l.account_code='1001' and l.debit>0
        and lower(coalesce(v_payment_type,'')) in ('bank','split')
        then v_transaction_bank_id end)
  from public.ledger l
  where l.company_id=v_company_id and l.entry_group_id=v_entry_group_id;

  -- Reverse the exact net amount originally posted to each bank account.
  -- The transaction row lock and deterministic account ordering serialize
  -- repeated/concurrent reversals; any missing bank account aborts the whole
  -- transaction, including stock, AR, ledger and reversal flag changes.
  for v_bank_flow in
    select coalesce(l.bank_account_id,
             case when l.account_code='1001' and l.debit>0
               and lower(coalesce(v_payment_type,'')) in ('bank','split')
               then v_transaction_bank_id end) as bank_id,
           sum(coalesce(l.debit,0)-coalesce(l.credit,0)) as net_amount
    from public.ledger l
    where l.company_id=v_company_id
      and l.entry_group_id=v_entry_group_id
      and coalesce(l.bank_account_id,
          case when l.account_code='1001' and l.debit>0
            and lower(coalesce(v_payment_type,'')) in ('bank','split')
            then v_transaction_bank_id end) is not null
    group by 1
    order by 1
  loop
    update public.bank_accounts
    set current_balance=coalesce(current_balance,0)-v_bank_flow.net_amount
    where id=v_bank_flow.bank_id and company_id=v_company_id;
    if not found then
      raise exception 'POS reversal bank account % is missing from active company', v_bank_flow.bank_id;
    end if;
  end loop;

  update public.transactions
  set is_reversed=true
  where id=p_transaction_id and company_id=v_company_id and not is_reversed;
  if not found then raise exception 'POS transaction reversal state changed concurrently'; end if;

  insert into public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  values(v_company_id,(
    select id from public.profiles
    where auth_user_id=auth.uid()::text and company_id=v_company_id
      and coalesce(is_active,true) and not coalesce(is_deleted,false)
    order by created_at nulls last,id limit 1
  ),p_request_id,'POS_SALE_REVERSED',jsonb_build_object(
    'transaction_id',p_transaction_id,'original_entry_group_id',v_entry_group_id,
    'reversal_entry_group_id',v_rev_group_id,'reason',p_reason,
    'payment_type',v_payment_type,'bank_account_id',v_transaction_bank_id
  ));

  return jsonb_build_object('status','REVERSED','transaction_id',p_transaction_id,
    'original_entry_group_id',v_entry_group_id,'reversal_entry_group_id',v_rev_group_id);
end;
$function$;

revoke all on function public.rpc_reverse_pos_sale(uuid,uuid,text) from public,anon;
grant execute on function public.rpc_reverse_pos_sale(uuid,uuid,text) to authenticated;
