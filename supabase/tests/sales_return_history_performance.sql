\set ON_ERROR_STOP on
-- Large synthetic data set used only in the isolated PostgreSQL 17 CI service.
insert into public.contacts(id,company_id,contact_name,contact_type,is_deleted)
select ('a1000000-0000-0000-0000-'||lpad(i::text,12,'0'))::uuid,
       '11111111-1111-1111-1111-111111111111',
       case when i % 1000 = 0 then 'Rare-Term Customer '||i else 'Ordinary Customer '||i end,
       'Customer',false
from generate_series(1,100000) g(i);
insert into public.bank_accounts(id,company_id,account_name,is_active,is_deleted)
select ('a2000000-0000-0000-0000-'||lpad(i::text,12,'0'))::uuid,
       '11111111-1111-1111-1111-111111111111',
       case when i % 1000 = 0 then 'Rare-Term Bank '||i else 'Ordinary Bank '||i end,
       true,false
from generate_series(1,100000) g(i);
insert into public.sales_returns(id,company_id,original_transaction_id,customer_id,bank_account_id,total_amount,refund_method,created_at)
select ('a3000000-0000-0000-0000-'||lpad(i::text,12,'0'))::uuid,
       '11111111-1111-1111-1111-111111111111',
       ('b2000000-0000-0000-0000-'||lpad(i::text,12,'0'))::uuid,
       ('a1000000-0000-0000-0000-'||lpad(i::text,12,'0'))::uuid,
       null,1,'cash',now()-i*interval '1 second'
from generate_series(1,100000) g(i);
analyze public.contacts;
analyze public.bank_accounts;
analyze public.sales_returns;

do $performance$
declare
  v_plan json;
  v_plan_text text;
begin
  execute $q$
    explain (analyze, buffers, format json)
    select id from public.sales_returns
    where company_id='11111111-1111-1111-1111-111111111111'
      and id::text like 'a3000000-0000-0000-0000-000000000001%'
  $q$ into v_plan;
  v_plan_text := v_plan::text;
  if position('sales_returns_company_id_text_idx' in v_plan_text)=0 then
    raise exception 'Selective Sales Return ID search did not use its B-tree index: %', v_plan_text;
  end if;

  execute $q$
    explain (analyze, buffers, format json)
    select id from public.sales_returns
    where company_id='11111111-1111-1111-1111-111111111111'
      and coalesce(original_transaction_id::text,'') like 'b2000000-0000-0000-0000-000000000001%'
  $q$ into v_plan;
  v_plan_text := v_plan::text;
  if position('sales_returns_company_original_id_text_idx' in v_plan_text)=0 then
    raise exception 'Selective original voucher search did not use its B-tree index: %', v_plan_text;
  end if;

  execute $q$
    explain (analyze, buffers, format json)
    select id from public.contacts
    where company_id='11111111-1111-1111-1111-111111111111'
      and lower(coalesce(contact_name,'')) like '%rare-term%'
  $q$ into v_plan;
  v_plan_text := v_plan::text;
  if position('sales_return_contacts_name_trgm_idx' in v_plan_text)=0 then
    raise exception 'Selective customer substring search did not use its GIN trigram index: %', v_plan_text;
  end if;

  execute $q$
    explain (analyze, buffers, format json)
    select id from public.bank_accounts
    where company_id='11111111-1111-1111-1111-111111111111'
      and lower(coalesce(account_name,'')) like '%rare-term%'
  $q$ into v_plan;
  v_plan_text := v_plan::text;
  if position('sales_return_banks_name_trgm_idx' in v_plan_text)=0 then
    raise exception 'Selective bank substring search did not use its GIN trigram index: %', v_plan_text;
  end if;
end
$performance$;
