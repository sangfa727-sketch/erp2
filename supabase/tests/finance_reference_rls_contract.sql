-- Contract test for finance reference-table SELECT authorization.
do $$
declare
  v_bank text;
  v_types text;
  v_ledger text;
begin
  select qual into v_bank from pg_policies
   where schemaname='public' and tablename='bank_accounts'
     and policyname='bank_accounts_select' and cmd='SELECT';
  select qual into v_types from pg_policies
   where schemaname='public' and tablename='bank_account_types'
     and policyname='bank_account_types_select' and cmd='SELECT';
  select qual into v_ledger from pg_policies
   where schemaname='public' and tablename='ledger'
     and policyname='ledger_select' and cmd='SELECT';

  if v_bank is null or position('get_my_company_id' in v_bank)=0
     or position('fn_has_manual_permission' in v_bank)=0
     or position('is_deleted' in v_bank)=0 then
    raise exception 'RLS: bank_accounts SELECT must enforce tenant, active-row and module scope';
  end if;
  foreach v_types in array array[
    'bank_accounts','money_flow','pos','ar','ap','expenses','sales_return','purchases',
    'get_my_company_id','fn_has_manual_permission'
  ] loop
    if position(v_types in coalesce((select qual from pg_policies
      where schemaname='public' and tablename='bank_account_types'
      and policyname='bank_account_types_select' and cmd='SELECT'),''))=0 then
      raise exception 'RLS: bank_account_types SELECT missing % scope',v_types;
    end if;
  end loop;
  if v_ledger is null or position('get_my_company_id' in v_ledger)=0
     or position('fn_has_manual_permission' in v_ledger)=0
     or position('money_flow' in v_ledger)=0 then
    raise exception 'RLS: ledger SELECT must enforce tenant and money_flow permission';
  end if;

  -- No second permissive SELECT policy may OR-bypass the guarded policies.
  if exists (
    select 1 from pg_policies
    where schemaname='public'
      and tablename in ('bank_accounts','bank_account_types','ledger')
      and cmd='SELECT'
      and policyname not in ('bank_accounts_select','bank_account_types_select','ledger_select')
  ) then
    raise exception 'RLS: an additional SELECT policy can bypass the finance module guards';
  end if;
end;
$$;
