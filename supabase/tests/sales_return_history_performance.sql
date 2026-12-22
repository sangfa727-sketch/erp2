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

  execute $q$
    explain (analyze, buffers, format json)
    with matching_ids as materialized (
      select r.id from public.sales_returns r
      where r.company_id='11111111-1111-1111-1111-111111111111'
        and r.id::text like 'a3000000-0000-0000-0000-000000000001%'
      union
      select r.id from public.sales_returns r
      where r.company_id='11111111-1111-1111-1111-111111111111'
        and coalesce(r.original_transaction_id::text,'') like 'b2000000-0000-0000-0000-000000000001%'
      union
      select r.id from public.contacts c
      join public.sales_returns r on r.customer_id=c.id and r.company_id=c.company_id
      where c.company_id='11111111-1111-1111-1111-111111111111'
        and lower(coalesce(c.contact_name,'')) like '%rare-term%'
    )
    select r.id from matching_ids m
    join public.sales_returns r on r.id=m.id and r.company_id='11111111-1111-1111-1111-111111111111'
  $q$ into v_plan;
  v_plan_text := v_plan::text;
  foreach v_plan_text in array array[
    'sales_returns_company_id_text_idx',
    'sales_returns_company_original_id_text_idx',
    'sales_return_contacts_name_trgm_idx',
    'sales_returns_company_customer_idx'
  ] loop
    if position(v_plan_text in v_plan::text)=0 then
      raise exception 'Combined Sales Return search plan missed index %: %', v_plan_text, v_plan::text;
    end if;
  end loop;
end
$performance$;

select set_config('app.company_id','11111111-1111-1111-1111-111111111111',false);
select set_config('app.permissions','sales_return',false);
set role authenticated;
do $history$
declare v jsonb;
begin
  v := public.rpc_sales_returns_page_v1(public.get_my_company_id(),'rare-term',1,50);
  if (v->>'total_count')::int <> 100 or jsonb_array_length(v->'returns') <> 50 then
    raise exception 'Large Sales Return customer search result/count mismatch';
  end if;
  v := public.rpc_sales_returns_page_v1(public.get_my_company_id(),'a3000000-0000-0000-0000-000000000001',1,50);
  if (v->>'total_count')::int <> 1 then raise exception 'Large Sales Return ID search mismatch'; end if;
  v := public.rpc_sales_returns_page_v1(public.get_my_company_id(),'b2000000-0000-0000-0000-000000000001',1,50);
  if (v->>'total_count')::int <> 1 then raise exception 'Large Sales Return voucher search mismatch'; end if;
end
$history$;
reset role;
