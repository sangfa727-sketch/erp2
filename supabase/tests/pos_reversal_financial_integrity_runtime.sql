-- Disposable PostgreSQL runtime fixture for POS reversal integrity.
-- Apply the PR migration first, then this file. Never run against Production.

create table public.transactions (
 id uuid primary key, company_id uuid not null, ledger_entry_group_id uuid,
 total_amount numeric(18,2), amount_received numeric(18,2), customer_id uuid,
 is_posted boolean, is_reversed boolean default false, payment_type text, bank_account_id uuid
);
create table public.sales_returns (
 id uuid primary key, company_id uuid, original_transaction_id uuid, is_voided boolean default false
);
create table public.transaction_items (
 id uuid primary key, transaction_id uuid, product_id uuid, quantity numeric(18,2), unit_price numeric(18,2)
);
create table public.products (
 id uuid primary key, company_id uuid, stock_qty numeric(18,2) default 0
);
create table public.damaged_stock (
 id uuid primary key, company_id uuid, product_id uuid, qty numeric(18,2), qty_remaining numeric(18,2), disposition text
);
create table public.damaged_stock_dispositions (
 id uuid primary key, company_id uuid, damaged_stock_id uuid, transaction_id uuid, action text
);
create table public.contacts (
 id uuid primary key, company_id uuid, current_balance numeric(18,2) default 0
);
create table public.bank_accounts (
 id uuid primary key, company_id uuid, current_balance numeric(18,2) default 0
);
create table public.ledger (
 id bigint generated always as identity primary key, company_id uuid, account_code text,
 debit numeric(18,2), credit numeric(18,2), entry_group_id uuid, ref_id uuid,
 description text, reversal_of_entry_group_id uuid, reversal_reason text, bank_account_id uuid
);
create table public.companies (
 id uuid primary key, admin_permission_ceiling text[] not null
);
create table public.profiles (
 id uuid primary key, auth_user_id text, company_id uuid, role text,
 permissions text[], is_active boolean, is_deleted boolean, created_at timestamptz
);
create table public.audit_events (
 id bigint generated always as identity primary key, company_id uuid, user_id uuid, request_id uuid,
 event_name text, payload_json jsonb
);

-- Mirror the Production profile-backed identity helpers using a session-local JWT subject.
create or replace function auth.uid()
returns uuid language sql stable as $helper$
  select nullif(current_setting('test.user_id',true),'')::uuid
$helper$;
create or replace function public.current_company_id()
returns uuid language sql stable security definer set search_path=pg_catalog,public,pg_temp as $helper$
  select p.company_id from public.profiles p
  where p.auth_user_id=auth.uid()::text
    and coalesce(p.is_deleted,false)=false and coalesce(p.is_active,true)=true
  order by p.created_at nulls last,p.id limit 1
$helper$;
create or replace function public.current_user_role()
returns text language sql stable security definer set search_path=pg_catalog,public,pg_temp as $helper$
  select p.role from public.profiles p
  where p.auth_user_id=auth.uid()::text
    and coalesce(p.is_deleted,false)=false and coalesce(p.is_active,true)=true
  order by p.created_at nulls last,p.id limit 1
$helper$;
create or replace function public.is_admin()
returns boolean language sql stable set search_path=pg_catalog,public,pg_temp as $helper$
  select public.current_user_role()='Admin'
$helper$;
create or replace function public.fn_has_manual_permission(p_required_permissions text[])
returns boolean language plpgsql stable security definer
set search_path=pg_catalog,public,pg_temp as $helper$
declare v_role text; v_company uuid;
begin
  select lower(btrim(p.role)),p.company_id into v_role,v_company
  from public.profiles p
  where p.auth_user_id=auth.uid()::text
    and coalesce(p.is_active,true) and not coalesce(p.is_deleted,false)
  order by p.created_at nulls last,p.id limit 1;
  if v_role='owner' then return true; end if;
  if v_role<>'admin' or p_required_permissions is null then return false; end if;
  return exists (
    select 1
    from public.profiles p
    join public.companies c on c.id=p.company_id
    cross join lateral unnest(coalesce(p.permissions,array[]::text[])) granted(permission)
    cross join lateral unnest(c.admin_permission_ceiling) ceiling(permission)
    cross join lateral unnest(p_required_permissions) required(permission)
    where p.auth_user_id=auth.uid()::text
      and coalesce(p.is_active,true) and not coalesce(p.is_deleted,false)
      and lower(granted.permission)=lower(ceiling.permission)
      and lower(granted.permission)=lower(required.permission)
  );
end
$helper$;

insert into public.companies(id,admin_permission_ceiling) values
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',array['pos']::text[]),
 ('ffffffff-ffff-4fff-8fff-ffffffffffff',array['pos']::text[]);
insert into public.profiles(id,auth_user_id,company_id,role,permissions,is_active,is_deleted,created_at)
values
 ('cccccccc-cccc-4ccc-8ccc-cccccccccccc','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Admin',array['pos']::text[],true,false,now()),
 ('cccccccc-cccc-4ccc-8ccc-cccccccccccd','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Staff',array['pos']::text[],true,false,now()),
 ('cccccccc-cccc-4ccc-8ccc-ccccccccccce','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2','ffffffff-ffff-4fff-8fff-ffffffffffff','Admin',array['pos']::text[],true,false,now()),
 ('cccccccc-cccc-4ccc-8ccc-cccccccccccf','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbc','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Owner',array['all']::text[],true,false,now());

select set_config('test.user_id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',false);

do $test$
declare
  c uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  bank1 uuid := 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
  bank2 uuid := 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
  t_cash uuid := '10000000-0000-4000-8000-000000000001';
  t_bank uuid := '10000000-0000-4000-8000-000000000002';
  t_split uuid := '10000000-0000-4000-8000-000000000003';
  t_credit uuid := '10000000-0000-4000-8000-000000000004';
  t_missing uuid := '10000000-0000-4000-8000-000000000005';
  t_damaged uuid := '10000000-0000-4000-8000-000000000007';
  t_return uuid := '10000000-0000-4000-8000-000000000008';
  t_no_ledger uuid := '10000000-0000-4000-8000-000000000009';
  t_unbalanced uuid := '10000000-0000-4000-8000-000000000010';
  t_no_items uuid := '10000000-0000-4000-8000-000000000011';
  t_no_customer uuid := '10000000-0000-4000-8000-000000000012';
  t_invalid_items uuid := '10000000-0000-4000-8000-000000000013';
  t_owner uuid := '10000000-0000-4000-8000-000000000014';
  p_cash uuid := '20000000-0000-4000-8000-000000000001';
  p_bank uuid := '20000000-0000-4000-8000-000000000002';
  p_split uuid := '20000000-0000-4000-8000-000000000003';
  p_credit uuid := '20000000-0000-4000-8000-000000000004';
  p_missing uuid := '20000000-0000-4000-8000-000000000005';
  p_damaged uuid := '20000000-0000-4000-8000-000000000007';
  p_return uuid := '20000000-0000-4000-8000-000000000008';
  p_no_ledger uuid := '20000000-0000-4000-8000-000000000009';
  p_unbalanced uuid := '20000000-0000-4000-8000-000000000010';
  p_no_items uuid := '20000000-0000-4000-8000-000000000011';
  p_no_customer uuid := '20000000-0000-4000-8000-000000000012';
  p_invalid_items uuid := '20000000-0000-4000-8000-000000000013';
  p_owner uuid := '20000000-0000-4000-8000-000000000014';
  ds_damaged uuid := '70000000-0000-4000-8000-000000000007';
  cust_split uuid := '30000000-0000-4000-8000-000000000003';
  cust_credit uuid := '30000000-0000-4000-8000-000000000004';
  g_cash uuid := '40000000-0000-4000-8000-000000000001';
  g_bank uuid := '40000000-0000-4000-8000-000000000002';
  g_split uuid := '40000000-0000-4000-8000-000000000003';
  g_credit uuid := '40000000-0000-4000-8000-000000000004';
  g_missing uuid := '40000000-0000-4000-8000-000000000005';
  g_damaged uuid := '40000000-0000-4000-8000-000000000007';
  g_return uuid := '40000000-0000-4000-8000-000000000008';
  g_no_ledger uuid := '40000000-0000-4000-8000-000000000009';
  g_unbalanced uuid := '40000000-0000-4000-8000-000000000010';
  g_no_items uuid := '40000000-0000-4000-8000-000000000011';
  g_no_customer uuid := '40000000-0000-4000-8000-000000000012';
  g_invalid_items uuid := '40000000-0000-4000-8000-000000000013';
  g_owner uuid := '40000000-0000-4000-8000-000000000014';
begin
  insert into public.bank_accounts(id,company_id,current_balance)
  values(bank1,c,500),(bank2,c,500);
  insert into public.contacts(id,company_id,current_balance)
  values(cust_split,c,60),(cust_credit,c,100);
  insert into public.products(id,company_id,stock_qty)
  values(p_cash,c,5),(p_bank,c,5),(p_split,c,5),(p_credit,c,5),(p_missing,c,5),(p_damaged,c,0),(p_return,c,5),
        (p_no_ledger,c,5),(p_unbalanced,c,5),(p_no_items,c,5),(p_no_customer,c,5),(p_invalid_items,c,5),(p_owner,c,5);

  insert into public.transactions(id,company_id,ledger_entry_group_id,total_amount,amount_received,customer_id,is_posted,is_reversed,payment_type,bank_account_id) values
  (t_cash,c,g_cash,100,100,null,true,false,'cash',null),
  (t_bank,c,g_bank,100,100,null,true,false,'bank',bank1),
  (t_split,c,g_split,100,40,cust_split,true,false,'split',bank2),
  (t_credit,c,g_credit,100,0,cust_credit,true,false,'credit',null),
  (t_missing,c,g_missing,100,100,null,true,false,'bank','ffffffff-ffff-4fff-8fff-ffffffffffff'),
  (t_damaged,c,g_damaged,100,100,null,true,false,'cash',null),
  (t_return,c,g_return,100,100,null,true,false,'cash',null),
  (t_no_ledger,c,g_no_ledger,100,100,null,true,false,'cash',null),
  (t_unbalanced,c,g_unbalanced,100,100,null,true,false,'cash',null),
  (t_no_items,c,g_no_items,100,100,null,true,false,'cash',null),
  (t_no_customer,c,g_no_customer,100,50,'30000000-0000-4000-8000-000000000005',true,false,'cash',null),
  (t_invalid_items,c,g_invalid_items,100,100,null,true,false,'cash',null),
  (t_owner,c,g_owner,10,10,null,true,false,'cash',null);

  insert into public.transaction_items(id,transaction_id,product_id,quantity,unit_price) values
  ('50000000-0000-4000-8000-000000000001',t_cash,p_cash,1,100),
  ('50000000-0000-4000-8000-000000000002',t_bank,p_bank,1,100),
  ('50000000-0000-4000-8000-000000000003',t_split,p_split,1,100),
  ('50000000-0000-4000-8000-000000000004',t_credit,p_credit,1,100),
  ('50000000-0000-4000-8000-000000000005',t_missing,p_missing,1,100),
  ('50000000-0000-4000-8000-000000000007',t_damaged,p_damaged,3,100),
  ('50000000-0000-4000-8000-000000000008',t_return,p_return,1,100),
  ('50000000-0000-4000-8000-000000000009',t_no_ledger,p_no_ledger,1,100),
  ('50000000-0000-4000-8000-000000000010',t_unbalanced,p_unbalanced,1,100),
  ('50000000-0000-4000-8000-000000000012',t_no_customer,p_no_customer,1,100),
  ('50000000-0000-4000-8000-000000000013',t_invalid_items,p_invalid_items,0,100);
  insert into public.transaction_items(id,transaction_id,product_id,quantity,unit_price)
  values('50000000-0000-4000-8000-000000000014',t_owner,p_owner,1,10);

  insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,bank_account_id) values
  (c,'1000',100,0,g_cash,t_cash,'cash sale',null),(c,'4000',0,100,g_cash,t_cash,'cash sale',null),
  (c,'1001',100,0,g_bank,t_bank,'bank sale',bank1),(c,'4000',0,100,g_bank,t_bank,'bank sale',null),
  (c,'1001',40,0,g_split,t_split,'split bank part',bank2),(c,'1100',60,0,g_split,t_split,'split AR part',null),(c,'4000',0,100,g_split,t_split,'split sale',null),
  (c,'1100',100,0,g_credit,t_credit,'credit AR',null),(c,'4000',0,100,g_credit,t_credit,'credit sale',null),
  (c,'1001',100,0,g_missing,t_missing,'missing bank sale','ffffffff-ffff-4fff-8fff-ffffffffffff'),(c,'4000',0,100,g_missing,t_missing,'missing bank sale',null),
  (c,'1000',100,0,g_damaged,t_damaged,'damaged stock sale',null),(c,'4000',0,100,g_damaged,t_damaged,'damaged stock sale',null),
  (c,'1000',100,0,g_return,t_return,'sale with active return',null),(c,'4000',0,100,g_return,t_return,'sale with active return',null),
  (c,'1000',100,0,g_unbalanced,t_unbalanced,'unbalanced source sale',null),(c,'4000',0,90,g_unbalanced,t_unbalanced,'unbalanced source sale',null),
  (c,'1000',100,0,g_no_items,t_no_items,'sale missing items',null),(c,'4000',0,100,g_no_items,t_no_items,'sale missing items',null),
  (c,'1000',50,0,g_no_customer,t_no_customer,'sale missing customer',null),(c,'4000',0,50,g_no_customer,t_no_customer,'sale missing customer',null),
  (c,'1000',100,0,g_invalid_items,t_invalid_items,'sale with invalid items',null),(c,'4000',0,100,g_invalid_items,t_invalid_items,'sale with invalid items',null);
  insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,bank_account_id)
  values(c,'1000',10,0,g_owner,t_owner,'owner sale',null),(c,'4000',0,10,g_owner,t_owner,'owner sale',null);

  insert into public.damaged_stock(id,company_id,product_id,qty,qty_remaining,disposition)
  values(ds_damaged,c,p_damaged,5,2,'partially_disposed');
  insert into public.damaged_stock_dispositions(id,company_id,damaged_stock_id,transaction_id,action)
  values('80000000-0000-4000-8000-000000000007',c,ds_damaged,t_damaged,'discounted_resale');
  insert into public.sales_returns(id,company_id,original_transaction_id,is_voided)
  values('90000000-0000-4000-8000-000000000008',c,t_return,false);

  -- An Admin without an explicit POS grant must be rejected before any mutation.
  update public.profiles set permissions=array[]::text[]
  where auth_user_id='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
  begin
    perform public.rpc_reverse_pos_sale(gen_random_uuid(),t_cash,'no POS permission');
    raise exception 'test failure: Admin without POS permission reversed a sale';
  exception when sqlstate '42501' then
    if sqlerrm <> 'Admin lacks POS permission' then raise; end if;
  end;
  if (select is_reversed from public.transactions where id=t_cash)
     or (select stock_qty from public.products where id=p_cash)<>5
     or exists(select 1 from public.ledger where reversal_of_entry_group_id=g_cash) then
    raise exception 'Admin without POS permission caused partial reversal side effects';
  end if;
  update public.profiles set permissions=array['pos']::text[]
  where auth_user_id='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';

  perform public.rpc_reverse_pos_sale(gen_random_uuid(),t_cash,'test cash');
  if (select stock_qty from public.products where id=p_cash)<>6 then raise exception 'cash stock restoration failed'; end if;

  perform public.rpc_reverse_pos_sale(gen_random_uuid(),t_bank,'test bank');
  if (select current_balance from public.bank_accounts where id=bank1)<>400 then raise exception 'bank balance reversal failed'; end if;
  if not exists(select 1 from public.ledger where reversal_of_entry_group_id=g_bank and bank_account_id=bank1 and debit=0 and credit=100) then raise exception 'bank dimension missing on reversal ledger'; end if;

  perform public.rpc_reverse_pos_sale(gen_random_uuid(),t_split,'test split');
  if (select current_balance from public.bank_accounts where id=bank2)<>460 then raise exception 'split bank net reversal failed'; end if;
  if (select current_balance from public.contacts where id=cust_split)<>0 then raise exception 'split AR reversal failed'; end if;

  perform public.rpc_reverse_pos_sale(gen_random_uuid(),t_credit,'test credit');
  if (select current_balance from public.contacts where id=cust_credit)<>0 then raise exception 'credit AR reversal failed'; end if;

  perform public.rpc_reverse_pos_sale(gen_random_uuid(),t_damaged,'test damaged stock');
  if (select qty_remaining from public.damaged_stock where id=ds_damaged)<>5 then raise exception 'damaged-stock quarantine quantity was not restored'; end if;
  if (select disposition from public.damaged_stock where id=ds_damaged)<>'quarantine' then raise exception 'damaged-stock disposition was not restored to quarantine'; end if;
  if (select stock_qty from public.products where id=p_damaged)<>0 then raise exception 'damaged-stock reversal incorrectly increased normal stock'; end if;

  -- Owner retains the highest authority and does not need an individual Admin POS grant.
  perform set_config('test.user_id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbc',true);
  perform public.rpc_reverse_pos_sale(gen_random_uuid(),t_owner,'Owner override');
  if (select stock_qty from public.products where id=p_owner)<>6
     or not (select is_reversed from public.transactions where id=t_owner) then
    raise exception 'Owner could not reverse POS sale without an Admin permission grant';
  end if;
  perform set_config('test.user_id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',true);

  begin
    perform public.rpc_reverse_pos_sale(gen_random_uuid(),t_return,'sale with active return');
    raise exception 'test failure: sale with active return was reversed';
  exception when others then
    if sqlerrm <> 'POS sale with an active sales return cannot be reversed; reverse the return first' then raise; end if;
  end;
  if (select is_reversed from public.transactions where id=t_return) then raise exception 'active-return rejection marked sale reversed'; end if;
  if (select stock_qty from public.products where id=p_return)<>5 then raise exception 'active-return rejection changed product stock'; end if;
  if exists(select 1 from public.ledger where reversal_of_entry_group_id=g_return) then raise exception 'active-return rejection wrote reversal ledger'; end if;

  begin
    perform public.rpc_reverse_pos_sale(gen_random_uuid(),t_bank,'repeat');
    raise exception 'test failure: duplicate reversal was accepted';
  exception when others then
    if sqlerrm='test failure: duplicate reversal was accepted' then raise; end if;
  end;
  if (select current_balance from public.bank_accounts where id=bank1)<>400 then raise exception 'duplicate reversal changed bank balance'; end if;

  begin
    perform public.rpc_reverse_pos_sale(gen_random_uuid(),t_missing,'missing bank');
    raise exception 'test failure: missing bank mapping was accepted';
  exception when others then
    if sqlerrm='test failure: missing bank mapping was accepted' then raise; end if;
  end;
  if (select stock_qty from public.products where id=p_missing)<>5 then raise exception 'missing-bank failure did not roll back stock'; end if;
  if (select is_reversed from public.transactions where id=t_missing) then raise exception 'missing-bank failure marked transaction reversed'; end if;
  if exists(select 1 from public.ledger where reversal_of_entry_group_id=g_missing) then raise exception 'missing-bank failure left reversal ledger rows'; end if;


  -- A transaction link without source ledger rows must not create a reversal.
  begin
    perform public.rpc_reverse_pos_sale(gen_random_uuid(),t_no_ledger,'missing source ledger');
    raise exception 'test failure: missing source ledger was accepted';
  exception when others then
    if sqlerrm <> 'Original POS ledger group is missing; reconcile before reversal' then raise; end if;
  end;
  if (select stock_qty from public.products where id=p_no_ledger)<>5
     or (select is_reversed from public.transactions where id=t_no_ledger)
     or exists(select 1 from public.ledger where reversal_of_entry_group_id=g_no_ledger) then
    raise exception 'missing source ledger rejection was not atomic';
  end if;

  -- An unbalanced source journal must be rejected before stock or ledger changes.
  begin
    perform public.rpc_reverse_pos_sale(gen_random_uuid(),t_unbalanced,'unbalanced source ledger');
    raise exception 'test failure: unbalanced source ledger was accepted';
  exception when others then
    if sqlerrm <> 'Original POS ledger group is unbalanced; reconcile before reversal' then raise; end if;
  end;
  if (select stock_qty from public.products where id=p_unbalanced)<>5
     or (select is_reversed from public.transactions where id=t_unbalanced)
     or exists(select 1 from public.ledger where reversal_of_entry_group_id=g_unbalanced) then
    raise exception 'unbalanced source ledger rejection was not atomic';
  end if;

  -- A posted sale without item rows cannot safely restore stock.
  begin
    perform public.rpc_reverse_pos_sale(gen_random_uuid(),t_no_items,'missing transaction items');
    raise exception 'test failure: missing transaction items were accepted';
  exception when others then
    if sqlerrm <> 'POS sale has no transaction items; stock cannot be restored safely' then raise; end if;
  end;
  if (select is_reversed from public.transactions where id=t_no_items)
     or exists(select 1 from public.ledger where reversal_of_entry_group_id=g_no_items) then
    raise exception 'missing transaction items rejection was not atomic';
  end if;

  -- Zero/negative/null stock quantities must not be used to mutate inventory.
  begin
    perform public.rpc_reverse_pos_sale(gen_random_uuid(),t_invalid_items,'invalid item quantity');
    raise exception 'test failure: invalid transaction item quantity was accepted';
  exception when others then
    if sqlerrm <> 'POS sale contains invalid stock item rows; reconcile before reversal' then raise; end if;
  end;
  if (select stock_qty from public.products where id=p_invalid_items)<>5
     or (select is_reversed from public.transactions where id=t_invalid_items)
     or exists(select 1 from public.ledger where reversal_of_entry_group_id=g_invalid_items) then
    raise exception 'invalid transaction item rejection was not atomic';
  end if;

  -- A missing AR customer must abort the complete reversal, including stock.
  begin
    perform public.rpc_reverse_pos_sale(gen_random_uuid(),t_no_customer,'missing customer');
    raise exception 'test failure: missing customer was accepted';
  exception when others then
    if sqlerrm <> 'POS reversal customer not found in active company' then raise; end if;
  end;
  if (select stock_qty from public.products where id=p_no_customer)<>5
     or (select is_reversed from public.transactions where id=t_no_customer)
     or exists(select 1 from public.ledger where reversal_of_entry_group_id=g_no_customer) then
    raise exception 'missing customer rejection was not atomic';
  end if;

  -- Authorization guard: a real profile role other than Admin cannot reverse a sale.
  perform set_config('test.user_id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1',true);
  begin
    perform public.rpc_reverse_pos_sale(gen_random_uuid(),t_bank,'non-admin attempt');
    raise exception 'test failure: non-admin reversal was accepted';
  exception when others then
    if sqlerrm <> 'Admin only reversal' then raise; end if;
  end;
  perform set_config('test.user_id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',true);

  -- A different authenticated company profile cannot reverse another company's sale.
  perform set_config('test.user_id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2',true);
  begin
    perform public.rpc_reverse_pos_sale(gen_random_uuid(),t_bank,'cross-company attempt');
    raise exception 'test failure: cross-company reversal was accepted';
  exception when others then
    if sqlerrm <> 'Transaction not found or missing ledger group' then raise; end if;
  end;
  perform set_config('test.user_id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',true);

  raise notice 'PASS: cash, bank, split, credit, damaged-stock, active-return, duplicate, rollback, non-admin and cross-company guards';
end;
$test$;

-- Seed one extra bank sale for a two-session row-lock/idempotency test.
insert into public.bank_accounts(id,company_id,current_balance)
values ('dddddddd-dddd-4ddd-8ddd-ddddddddddde','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',500);
insert into public.products(id,company_id,stock_qty)
values ('20000000-0000-4000-8000-000000000006','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',5);
insert into public.transactions(id,company_id,ledger_entry_group_id,total_amount,amount_received,customer_id,is_posted,is_reversed,payment_type,bank_account_id)
values ('10000000-0000-4000-8000-000000000006','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','40000000-0000-4000-8000-000000000006',100,100,null,true,false,'bank','dddddddd-dddd-4ddd-8ddd-ddddddddddde');
insert into public.transaction_items(id,transaction_id,product_id,quantity,unit_price)
values ('50000000-0000-4000-8000-000000000006','10000000-0000-4000-8000-000000000006','20000000-0000-4000-8000-000000000006',1,100);
insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,bank_account_id)
values
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','1001',100,0,'40000000-0000-4000-8000-000000000006','10000000-0000-4000-8000-000000000006','concurrent bank sale','dddddddd-dddd-4ddd-8ddd-ddddddddddde'),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','4000',0,100,'40000000-0000-4000-8000-000000000006','10000000-0000-4000-8000-000000000006','concurrent bank sale',null);

create or replace function public.test_delay_pos_reversal_update()
returns trigger language plpgsql as $trigger$
begin
  if new.is_reversed is true and old.is_reversed is false then
    perform pg_sleep(3);
  end if;
  return new;
end;
$trigger$;

create trigger test_delay_pos_reversal_update
before update of is_reversed on public.transactions
for each row execute function public.test_delay_pos_reversal_update();
