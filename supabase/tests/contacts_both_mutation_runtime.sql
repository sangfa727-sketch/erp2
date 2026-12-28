\set ON_ERROR_STOP on
begin;
select set_config('app.user_id','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',true);
select set_config('app.company_id','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',true);
set local role authenticated;

-- Customer-only users may read shared contacts for customer workflows,
-- but cannot mutate, delete, or reclassify a shared Both row.
select set_config('app.permissions','pos,customers,products',true);
do $customer_only$
declare n integer;
begin
  select count(*) into n from public.contacts where contact_type='Both';
  if n <> 2 then
    raise exception 'Customer-side read of tenant Both contacts failed or crossed tenant boundary: %', n;
  end if;

  update public.contacts set contact_name='Unauthorized Customer Edit'
  where id='10000000-0000-0000-0000-000000000005';
  get diagnostics n = row_count;
  if n <> 0 then raise exception 'Customer-only user updated a Both contact'; end if;

  delete from public.contacts where id='10000000-0000-0000-0000-000000000006';
  get diagnostics n = row_count;
  if n <> 0 then raise exception 'Customer-only user deleted a Both contact'; end if;

  begin
    update public.contacts set contact_type='Both'
    where id='10000000-0000-0000-0000-000000000001';
    raise exception 'Customer-only user reclassified Customer to Both';
  exception when insufficient_privilege then null;
  end;

  begin
    insert into public.contacts(id,company_id,contact_name,contact_type)
    values ('10000000-0000-0000-0000-000000000007',public.get_my_company_id(),'Unauthorized Both Insert','Both');
    raise exception 'Customer-only user inserted a Both contact';
  exception when insufficient_privilege then null;
  end;
end
$customer_only$;

-- Supplier-only users retain shared-contact reads for AP/GRN workflows,
-- but cannot mutate or delete a shared Both row.
select set_config('app.permissions','suppliers',true);
do $supplier_only$
declare n integer;
begin
  select count(*) into n from public.contacts where contact_type='Both';
  if n <> 2 then raise exception 'Supplier-side Both read failed: %', n; end if;

  update public.contacts set contact_name='Unauthorized Supplier Edit'
  where id='10000000-0000-0000-0000-000000000005';
  get diagnostics n = row_count;
  if n <> 0 then raise exception 'Supplier-only user updated a Both contact'; end if;

  delete from public.contacts where id='10000000-0000-0000-0000-000000000006';
  get diagnostics n = row_count;
  if n <> 0 then raise exception 'Supplier-only user deleted a Both contact'; end if;
end
$supplier_only$;

-- AR/AP readers retain shared-contact visibility but cannot mutate the shared master record alone.
select set_config('app.permissions','ar',true);
do $ar_only$
declare n integer;
begin
  select count(*) into n from public.contacts where contact_type='Both';
  if n <> 2 then raise exception 'AR-only Both contact read failed: %', n; end if;
  update public.contacts set contact_name='Unauthorized AR Edit'
  where id='10000000-0000-0000-0000-000000000005';
  get diagnostics n = row_count;
  if n <> 0 then raise exception 'AR-only user updated a Both contact'; end if;
end
$ar_only$;

select set_config('app.permissions','ap',true);
do $ap_only$
declare n integer;
begin
  select count(*) into n from public.contacts where contact_type='Both';
  if n <> 2 then raise exception 'AP-only Both contact read failed: %', n; end if;
  update public.contacts set contact_name='Unauthorized AP Edit'
  where id='10000000-0000-0000-0000-000000000005';
  get diagnostics n = row_count;
  if n <> 0 then raise exception 'AP-only user updated a Both contact'; end if;
end
$ap_only$;

-- Both capabilities are required and sufficient for shared-contact writes.
select set_config('app.permissions','customers,suppliers',true);
do $dual_grant$
declare n integer;
begin
  update public.contacts set contact_name='Authorized Dual-Grant Edit'
  where id='10000000-0000-0000-0000-000000000005';
  get diagnostics n = row_count;
  if n <> 1 then raise exception 'Dual-granted user could not update a Both contact: %', n; end if;

  update public.contacts set contact_type='Both'
  where id='10000000-0000-0000-0000-000000000001';
  get diagnostics n = row_count;
  if n <> 1 then raise exception 'Dual-granted user could not reclassify Customer to Both: %', n; end if;

  insert into public.contacts(id,company_id,contact_name,contact_type)
  values ('10000000-0000-0000-0000-000000000007',public.get_my_company_id(),'Authorized Both Insert','Both');

  delete from public.contacts where id='10000000-0000-0000-0000-000000000006';
  get diagnostics n = row_count;
  if n <> 1 then raise exception 'Dual-granted user could not delete a Both contact: %', n; end if;
end
$dual_grant$;

-- Owner authority remains intact through the existing permission helper.
select set_config('app.permissions','all',true);
do $owner$
declare n integer;
begin
  update public.contacts set contact_name='Authorized Owner Edit'
  where id='10000000-0000-0000-0000-000000000007';
  get diagnostics n = row_count;
  if n <> 1 then raise exception 'Owner could not update a Both contact: %', n; end if;
end
$owner$;

-- Confirm the authorization contract is explicit in the deployed policy definitions.
reset role;
do $policy_contract$
declare v_update text; v_update_check text; v_delete text; v_insert text;
begin
  select qual, with_check into v_update, v_update_check
  from pg_policies where schemaname='public' and tablename='contacts' and policyname='contacts_update';
  select qual into v_delete
  from pg_policies where schemaname='public' and tablename='contacts' and policyname='contacts_delete';
  select with_check into v_insert
  from pg_policies where schemaname='public' and tablename='contacts' and policyname='contacts_insert';

  if v_update is null or v_update_check is null or v_delete is null or v_insert is null
     or v_update not ilike '%customers%' or v_update not ilike '%suppliers%' or v_update not ilike '%AND%'
     or v_update_check not ilike '%customers%' or v_update_check not ilike '%suppliers%' or v_update_check not ilike '%AND%'
     or v_delete not ilike '%customers%' or v_delete not ilike '%suppliers%' or v_delete not ilike '%AND%'
     or v_insert not ilike '%customers%' or v_insert not ilike '%suppliers%' or v_insert not ilike '%AND%' then
    raise exception 'Both-contact dual-capability policy contract missing';
  end if;
end
$policy_contract$;
rollback;
select 'Both-contact mutation permission PostgreSQL 17 runtime: passed' as result;
