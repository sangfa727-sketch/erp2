
alter table public.sales_returns
  add column if not exists ledger_entry_group_id uuid,
  add column if not exists is_voided boolean not null default false;
create index if not exists idx_sales_returns_ledger_group on public.sales_returns(ledger_entry_group_id);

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
set search_path = public
as $$
declare
  v_company_id uuid := public.current_company_id();
  v_return_id uuid := uuid_generate_v4();
  v_group uuid := uuid_generate_v4();
  v_name text;
begin
  if v_company_id is null then raise exception 'No company context'; end if;
  if p_total_amount is null or p_total_amount <= 0 then raise exception 'return amount must be positive'; end if;
  if lower(coalesce(p_refund_method,'credit')) not in ('credit','cash') then raise exception 'refund_method must be credit or cash'; end if;

  select contact_name into v_name from contacts
  where id=p_customer_id and company_id=v_company_id and is_deleted=false
  for update;
  if not found then raise exception 'Customer not found'; end if;

  if p_original_transaction_id is not null then
    perform 1 from transactions where id=p_original_transaction_id and company_id=v_company_id for update;
    if not found then raise exception 'Original transaction not found'; end if;
  end if;

  if lower(coalesce(p_refund_method,'credit'))='cash' and p_bank_account_id is not null then
    perform 1 from bank_accounts where id=p_bank_account_id and company_id=v_company_id and is_active=true and is_deleted=false for update;
    if not found then raise exception 'Bank account not found or inactive'; end if;
  elsif lower(coalesce(p_refund_method,'credit'))='credit' and p_bank_account_id is not null then
    raise exception 'Credit refund cannot include bank account';
  end if;

  insert into sales_returns(
    id,company_id,original_transaction_id,customer_id,items,total_amount,refund_method,bank_account_id,note,ledger_entry_group_id,is_voided,created_at
  ) values (
    v_return_id,v_company_id,p_original_transaction_id,p_customer_id,p_items,p_total_amount,
    lower(coalesce(p_refund_method,'credit')),case when lower(coalesce(p_refund_method,'credit'))='cash' then p_bank_account_id else null end,
    p_note,v_group,false,now()
  );

  if lower(coalesce(p_refund_method,'credit'))='credit' then
    update contacts set current_balance=coalesce(current_balance,0)+p_total_amount
    where id=p_customer_id and company_id=v_company_id;
    insert into ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at,bank_account_id)
    values
      (v_company_id,'4000',p_total_amount,v_group,v_return_id,'Sales Return - '||coalesce(v_name,''),now(),null),
      (v_company_id,'1100',0,p_total_amount,v_group,v_return_id,'Customer credit - '||coalesce(v_name,''),now(),null);
  else
    if p_bank_account_id is not null then
      update bank_accounts set current_balance=coalesce(current_balance,0)-p_total_amount
      where id=p_bank_account_id and company_id=v_company_id;
    end if;
    insert into ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at,bank_account_id)
    values
      (v_company_id,'4000',p_total_amount,v_group,v_return_id,'Sales Return - '||coalesce(v_name,''),now(),null),
      (v_company_id,'1001',0,p_total_amount,v_group,v_return_id,'Refund - '||coalesce(v_name,''),now(),p_bank_account_id);
  end if;

  return jsonb_build_object('success',true,'sales_return_id',v_return_id,'ledger_entry_group_id',v_group);
end;
$$;
