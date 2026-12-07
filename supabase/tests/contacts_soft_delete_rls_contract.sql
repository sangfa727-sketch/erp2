insert into public.contacts(id,company_id,is_deleted) values
 ('91000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false),
 ('91000000-0000-4000-8000-000000000002','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
insert into public.products(id,company_id,is_deleted) values
 ('92000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false),
 ('92000000-0000-4000-8000-000000000002','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
insert into public.bank_accounts(id,company_id,is_deleted) values
 ('93000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false),
 ('93000000-0000-4000-8000-000000000002','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);

set role authenticated;
select set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false);

do $$
declare
  v_table text;
  v_count integer;
begin
  foreach v_table in array array['contacts','products','bank_accounts'] loop
    execute format('select count(*) from public.%I', v_table) into v_count;
    if v_count <> 1 then
      raise exception 'RLS expected one active row in %, got %', v_table, v_count;
    end if;
  end loop;
end;
$$;

reset role;
