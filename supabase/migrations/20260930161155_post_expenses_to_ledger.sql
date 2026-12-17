
alter table public.expenses
  add column if not exists ledger_entry_group_id uuid,
  add column if not exists is_voided boolean not null default false;

create index if not exists idx_expenses_ledger_group on public.expenses(ledger_entry_group_id);

create or replace function public.rpc_record_expense_v2(
  p_expense_date date,
  p_category text,
  p_description text,
  p_amount numeric,
  p_paid_by text default 'cash',
  p_bank_account_id uuid default null,
  p_ref_type text default 'general',
  p_ref_id uuid default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_company_id uuid := public.current_company_id();
  v_expense_id uuid := uuid_generate_v4();
  v_group uuid := uuid_generate_v4();
begin
  if v_company_id is null then raise exception 'No company context'; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'amount must be positive'; end if;
  if lower(coalesce(p_paid_by,'cash')) not in ('cash','bank') then raise exception 'paid_by must be cash or bank'; end if;

  if lower(coalesce(p_paid_by,'cash'))='bank' then
    if p_bank_account_id is null then raise exception 'Bank account is required'; end if;
    perform 1 from bank_accounts where id=p_bank_account_id and company_id=v_company_id and is_active=true and is_deleted=false for update;
    if not found then raise exception 'Bank account not found or inactive'; end if;
  elsif p_bank_account_id is not null then
    raise exception 'Cash expense cannot include bank account';
  end if;

  insert into expenses(
    id,company_id,expense_date,category,description,amount,paid_by,bank_account_id,ref_type,ref_id,ledger_entry_group_id,is_voided,created_at
  ) values (
    v_expense_id,v_company_id,coalesce(p_expense_date,current_date),coalesce(p_category,'Other'),p_description,p_amount,
    lower(coalesce(p_paid_by,'cash')),p_bank_account_id,p_ref_type,p_ref_id,v_group,false,now()
  );

  if p_bank_account_id is not null then
    update bank_accounts set current_balance=coalesce(current_balance,0)-p_amount
    where id=p_bank_account_id and company_id=v_company_id;
  end if;

  insert into ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at,bank_account_id)
  values
    (v_company_id,'5200',p_amount,0,v_group,v_expense_id,'Expense - '||coalesce(p_category,'Other'),now(),null),
    (v_company_id,'1001',0,p_amount,v_group,v_expense_id,'Expense payment - '||coalesce(p_category,'Other'),now(),p_bank_account_id);

  return jsonb_build_object('success',true,'expense_id',v_expense_id,'ledger_entry_group_id',v_group);
end;
$$;
