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
  v_actor_role text := lower(btrim(coalesce(public.current_user_role(),'')));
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
  v_original_ledger_rows bigint;
  v_original_debit numeric(18,2);
  v_original_credit numeric(18,2);
  v_transaction_item_rows bigint;
  v_invalid_item_rows bigint;
  v_reversal_rows bigint;
begin
  if v_company_id is null then raise exception 'No company context'; end if;
  if p_request_id is null then raise exception 'request_id is required'; end if;
  if p_transaction_id is null then raise exception 'transaction_id is required'; end if;
  if v_actor_role not in ('admin','owner') then
    raise exception 'Admin only reversal' using errcode='42501';
  end if;
  if v_actor_role = 'admin'
     and not public.fn_has_manual_permission(array['pos']::text[]) then
    raise exception 'Admin lacks POS permission' using errcode='42501';
  end if;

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


  -- Validate the complete source journal and stock lines before making any
  -- reversal-side changes. A linked group ID alone is not proof of a journal.
  select count(*),
         coalesce(sum(coalesce(debit,0)),0),
         coalesce(sum(coalesce(credit,0)),0)
  into v_original_ledger_rows,v_original_debit,v_original_credit
  from public.ledger
  where company_id=v_company_id and entry_group_id=v_entry_group_id;

  if v_original_ledger_rows=0 then
    raise exception 'Original POS ledger group is missing; reconcile before reversal';
  end if;
  if abs(v_original_debit-v_original_credit)>0.01 then
    raise exception 'Original POS ledger group is unbalanced; reconcile before reversal';
  end if;

  select count(*),
         count(*) filter (where product_id is null or quantity is null or quantity<=0)
  into v_transaction_item_rows,v_invalid_item_rows
  from public.transaction_items
  where transaction_id=p_transaction_id;

  if v_transaction_item_rows=0 then
    raise exception 'POS sale has no transaction items; stock cannot be restored safely';
  end if;
  if v_invalid_item_rows>0 then
    raise exception 'POS sale contains invalid stock item rows; reconcile before reversal';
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

  get diagnostics v_reversal_rows = row_count;
  if v_reversal_rows<>v_original_ledger_rows then
    raise exception 'POS reversal journal row count does not match the original ledger group';
  end if;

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


-- Reconciliation must test every journal group, including groups labelled REVERSAL.
-- A reversal description is not evidence that the journal balances.
create or replace function public.rpc_reconcile_company_money_flow()
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company uuid := public.current_company_id();
  r jsonb;
begin
  if lower(coalesce(public.current_user_role(), '')) not in ('admin', 'owner') then
    raise exception 'Only a company admin can reconcile financial data' using errcode = '42501';
  end if;
  if v_company is null then raise exception 'No company context'; end if;

  select jsonb_build_object(
    'posted_sales_without_ledger',coalesce((select count(*) from public.transactions t where t.company_id=v_company and t.is_posted and t.ledger_entry_group_id is null),0),
    'sales_without_items',coalesce((select count(*) from public.transactions t where t.company_id=v_company and t.is_posted and not exists(select 1 from public.transaction_items ti where ti.transaction_id=t.id)),0),
    'sales_total_mismatch',coalesce((select count(*) from public.transactions t where t.company_id=v_company and t.is_posted and abs(t.total_amount-coalesce((select sum(ti.quantity*ti.unit_price) from public.transaction_items ti where ti.transaction_id=t.id),0))>.05),0),
    'sales_bank_payment_without_mapping',coalesce((select count(*) from public.transactions t where t.company_id=v_company and t.is_posted and lower(coalesce(t.payment_type,''))='bank' and t.bank_account_id is null),0),
    'transactions_ledger_link_missing_but_source_ledger_exists',coalesce((select count(*) from public.transactions t where t.company_id=v_company and t.is_posted and t.ledger_entry_group_id is null and exists(select 1 from public.ledger l where l.company_id=v_company and l.ref_id=t.id)),0),
    'purchases_received_without_ledger',coalesce((select count(*) from public.purchases p where p.company_id=v_company and p.is_received and p.ledger_entry_group_id is null),0),
    'purchases_total_mismatch',coalesce((select count(*) from public.purchases p where p.company_id=v_company and p.is_received and abs(p.grand_total-coalesce((select sum(pi.qty*pi.unit_price) from public.purchase_items pi where pi.purchase_id=p.id),0))>.05),0),
    'purchases_paid_over_total',coalesce((select count(*) from public.purchases p where p.company_id=v_company and coalesce(p.amount_paid,0)>coalesce(p.grand_total,0)),0),
    'purchases_ledger_link_missing_but_exact_single_group',coalesce((select count(*) from public.purchases p where p.company_id=v_company and p.is_received and p.ledger_entry_group_id is null and (select count(distinct l.entry_group_id) from public.ledger l where l.company_id=v_company and l.ref_id=p.id)=1 and exists(select 1 from public.ledger l where l.company_id=v_company and l.ref_id=p.id and l.account_code='1200' and abs(l.debit-p.grand_total)<=.01) and exists(select 1 from public.ledger l where l.company_id=v_company and l.ref_id=p.id and l.account_code='2100' and abs(l.credit-(p.grand_total-coalesce(p.amount_paid,0)))<=.01) and exists(select 1 from public.ledger l where l.company_id=v_company and l.ref_id=p.id and l.account_code='1001' and abs(l.credit-coalesce(p.amount_paid,0))<=.01)),0),
    'purchases_ledger_link_missing_but_source_ledger_exists',coalesce((select count(*) from public.purchases p where p.company_id=v_company and p.is_received and p.ledger_entry_group_id is null and exists(select 1 from public.ledger l where l.company_id=v_company and l.ref_id=p.id)),0),
    'ar_payment_without_bank_mapping',coalesce((select count(*) from public.ar_payments a where a.company_id=v_company and lower(a.payment_method)='bank' and a.bank_account_id is null),0),
    'ap_payment_without_bank_mapping',coalesce((select count(*) from public.ap_payments a where a.company_id=v_company and lower(a.payment_method)='bank' and a.bank_account_id is null),0),
    'bank_expense_without_mapping',coalesce((select count(*) from public.expenses e where e.company_id=v_company and lower(e.paid_by)='bank' and e.bank_account_id is null and not e.is_voided),0),
    'sales_return_without_ledger',coalesce((select count(*) from public.sales_returns s where s.company_id=v_company and not s.is_voided and s.ledger_entry_group_id is null),0),
    'bank_balance_mismatch',coalesce((select count(*) from public.bank_accounts b where b.company_id=v_company and not b.is_deleted and abs(coalesce(b.current_balance,0)-(coalesce(b.opening_balance,0)+coalesce((select sum(l.debit-l.credit) from public.ledger l where l.company_id=v_company and l.bank_account_id=b.id),0)))>.01),0),
    'unbalanced_ledger_groups',coalesce((select count(*) from (select entry_group_id from public.ledger where company_id=v_company group by entry_group_id having abs(sum(coalesce(debit,0))-sum(coalesce(credit,0)))>.01)x),0)
  ) into r;
  return r;
end;
$function$;

revoke all on function public.rpc_reconcile_company_money_flow() from public,anon;
grant execute on function public.rpc_reconcile_company_money_flow() to authenticated;
