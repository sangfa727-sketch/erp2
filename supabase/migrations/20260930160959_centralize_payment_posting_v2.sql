
create or replace function public.rpc_record_ar_payment_v2(
  p_contact_id uuid,
  p_amount numeric,
  p_payment_method text default 'cash',
  p_transaction_id uuid default null,
  p_bank_account_id uuid default null,
  p_payment_date date default null,
  p_notes text default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_company_id uuid := public.current_company_id();
  v_payment_id uuid := uuid_generate_v4();
  v_entry_group uuid := uuid_generate_v4();
  v_date date := coalesce(p_payment_date,current_date);
  v_balance numeric;
  v_name text;
  v_tx_total numeric;
  v_tx_received numeric;
begin
  if v_company_id is null then raise exception 'No company context'; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'amount must be positive'; end if;
  if lower(coalesce(p_payment_method,'cash')) not in ('cash','bank') then raise exception 'payment_method must be cash or bank'; end if;

  select current_balance, contact_name into v_balance,v_name
  from contacts
  where id=p_contact_id and company_id=v_company_id and lower(contact_type) in ('customer','both') and is_deleted=false
  for update;
  if not found then raise exception 'Customer not found'; end if;
  if coalesce(v_balance,0) <= 0 then raise exception 'Customer has no outstanding balance'; end if;
  if p_amount > v_balance then raise exception 'Payment exceeds customer balance'; end if;

  if p_transaction_id is not null then
    select total_amount,amount_received into v_tx_total,v_tx_received
    from transactions where id=p_transaction_id and company_id=v_company_id and customer_id=p_contact_id
    for update;
    if not found then raise exception 'Transaction not found for customer'; end if;
    if p_amount > greatest(0,coalesce(v_tx_total,0)-coalesce(v_tx_received,0)) then
      raise exception 'Payment exceeds transaction outstanding balance';
    end if;
  end if;

  if lower(coalesce(p_payment_method,'cash'))='bank' then
    if p_bank_account_id is null then raise exception 'Bank account is required'; end if;
    perform 1 from bank_accounts where id=p_bank_account_id and company_id=v_company_id and is_active=true and is_deleted=false for update;
    if not found then raise exception 'Bank account not found or inactive'; end if;
  elsif p_bank_account_id is not null then
    raise exception 'Cash payment cannot include bank account';
  end if;

  insert into ar_payments(id,company_id,contact_id,transaction_id,payment_date,amount,bank_account_id,payment_method,notes,created_at)
  values(v_payment_id,v_company_id,p_contact_id,p_transaction_id,v_date,p_amount,p_bank_account_id,lower(coalesce(p_payment_method,'cash')),p_notes,now());

  if p_transaction_id is not null then
    update transactions set amount_received=coalesce(amount_received,0)+p_amount where id=p_transaction_id and company_id=v_company_id;
  end if;

  update contacts set current_balance=coalesce(current_balance,0)-p_amount
  where id=p_contact_id and company_id=v_company_id;

  if p_bank_account_id is not null then
    update bank_accounts set current_balance=coalesce(current_balance,0)+p_amount
    where id=p_bank_account_id and company_id=v_company_id;
  end if;

  insert into ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at,bank_account_id)
  values
    (v_company_id,'1001',p_amount,0,v_entry_group,v_payment_id,'AR Payment - '||v_name,now(),p_bank_account_id),
    (v_company_id,'1100',0,p_amount,v_entry_group,v_payment_id,'AR Payment - '||v_name,now(),null);

  return jsonb_build_object('success',true,'payment_id',v_payment_id,'ledger_entry_group_id',v_entry_group);
end;
$$;

create or replace function public.rpc_record_ap_payment_v2(
  p_contact_id uuid,
  p_amount numeric,
  p_payment_method text default 'cash',
  p_purchase_id uuid default null,
  p_bank_account_id uuid default null,
  p_payment_date date default null,
  p_notes text default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_company_id uuid := public.current_company_id();
  v_payment_id uuid := uuid_generate_v4();
  v_entry_group uuid := uuid_generate_v4();
  v_date date := coalesce(p_payment_date,current_date);
  v_balance numeric;
  v_name text;
  v_total numeric;
  v_paid numeric;
begin
  if v_company_id is null then raise exception 'No company context'; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'amount must be positive'; end if;
  if lower(coalesce(p_payment_method,'cash')) not in ('cash','bank') then raise exception 'payment_method must be cash or bank'; end if;

  select current_balance,contact_name into v_balance,v_name
  from contacts
  where id=p_contact_id and company_id=v_company_id and lower(contact_type) in ('supplier','both') and is_deleted=false
  for update;
  if not found then raise exception 'Supplier not found'; end if;
  if coalesce(v_balance,0) <= 0 then raise exception 'Supplier has no outstanding balance'; end if;
  if p_amount > v_balance then raise exception 'Payment exceeds supplier balance'; end if;

  if p_purchase_id is not null then
    select coalesce(grand_total,items_total,0),coalesce(amount_paid,0) into v_total,v_paid
    from purchases where id=p_purchase_id and company_id=v_company_id and supplier_id=p_contact_id
    for update;
    if not found then raise exception 'Purchase not found for supplier'; end if;
    if p_amount > greatest(0,v_total-v_paid) then raise exception 'Payment exceeds purchase outstanding balance'; end if;
  end if;

  if lower(coalesce(p_payment_method,'cash'))='bank' then
    if p_bank_account_id is null then raise exception 'Bank account is required'; end if;
    perform 1 from bank_accounts where id=p_bank_account_id and company_id=v_company_id and is_active=true and is_deleted=false for update;
    if not found then raise exception 'Bank account not found or inactive'; end if;
  elsif p_bank_account_id is not null then
    raise exception 'Cash payment cannot include bank account';
  end if;

  insert into ap_payments(id,company_id,contact_id,purchase_id,payment_date,amount,bank_account_id,payment_method,notes,created_at)
  values(v_payment_id,v_company_id,p_contact_id,p_purchase_id,v_date,p_amount,p_bank_account_id,lower(coalesce(p_payment_method,'cash')),p_notes,now());

  if p_purchase_id is not null then
    update purchases set amount_paid=coalesce(amount_paid,0)+p_amount where id=p_purchase_id and company_id=v_company_id;
  end if;

  update contacts set current_balance=coalesce(current_balance,0)-p_amount
  where id=p_contact_id and company_id=v_company_id;

  if p_bank_account_id is not null then
    update bank_accounts set current_balance=coalesce(current_balance,0)-p_amount
    where id=p_bank_account_id and company_id=v_company_id;
  end if;

  insert into ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at,bank_account_id)
  values
    (v_company_id,'2100',p_amount,0,v_entry_group,v_payment_id,'AP Payment - '||v_name,now(),null),
    (v_company_id,'1001',0,p_amount,v_entry_group,v_payment_id,'AP Payment - '||v_name,now(),p_bank_account_id);

  return jsonb_build_object('success',true,'payment_id',v_payment_id,'ledger_entry_group_id',v_entry_group);
end;
$$;

create or replace function public.rpc_post_pos_sale_from_draft_v2(
  p_request_id uuid,
  p_idempotency_key text,
  p_draft jsonb
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_company_id uuid := public.current_company_id();
  v_result jsonb;
  v_tx uuid;
  v_bank uuid;
  v_payment_type text := lower(coalesce(p_draft #>> '{payment,payment_type}','cash'));
  v_paid numeric := coalesce((p_draft #>> '{totals,amount_paid}')::numeric,0);
begin
  if v_company_id is null then raise exception 'No company context'; end if;
  v_result := public.rpc_post_pos_sale_from_draft(p_request_id,p_idempotency_key,p_draft);
  if coalesce(v_result->>'status','') <> 'POSTED' then return v_result; end if;
  v_tx := (v_result->>'transaction_id')::uuid;
  v_bank := nullif(p_draft #>> '{payment,bank_account_id}','')::uuid;

  if v_payment_type='bank' then
    if v_bank is null then raise exception 'Bank account is required'; end if;
    perform 1 from bank_accounts where id=v_bank and company_id=v_company_id and is_active=true and is_deleted=false for update;
    if not found then raise exception 'Bank account not found or inactive'; end if;
    update transactions set bank_account_id=v_bank,payment_type='bank' where id=v_tx and company_id=v_company_id;
    update ledger set bank_account_id=v_bank
      where company_id=v_company_id and ref_id=v_tx and account_code='1001' and debit > 0;
    update bank_accounts set current_balance=coalesce(current_balance,0)+v_paid
      where id=v_bank and company_id=v_company_id;
  else
    update transactions set payment_type=v_payment_type, bank_account_id=null where id=v_tx and company_id=v_company_id;
  end if;

  return v_result;
end;
$$;
