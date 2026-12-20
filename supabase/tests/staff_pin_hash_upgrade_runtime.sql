-- Isolated PostgreSQL 17 runtime test for legacy staff PIN migration.
-- The CI job supplies a synthetic profiles table and service_role only.

begin;

insert into public.profiles (id, company_id, login_pin, is_active, is_deleted)
values
  ('10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001', '1234', true, false),
  ('10000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000001', extensions.crypt('5678', extensions.gen_salt('bf')), true, false),
  ('10000000-0000-4000-8000-000000000003', '20000000-0000-4000-8000-000000000001', '9999', false, false);

set local role service_role;

do $test$
declare
  v_result jsonb;
  v_pin text;
begin
  if has_function_privilege('anon', 'public.rpc_upgrade_staff_pin_hash(uuid,uuid,text)', 'EXECUTE')
     or has_function_privilege('authenticated', 'public.rpc_upgrade_staff_pin_hash(uuid,uuid,text)', 'EXECUTE')
     or not has_function_privilege('service_role', 'public.rpc_upgrade_staff_pin_hash(uuid,uuid,text)', 'EXECUTE') then
    raise exception 'SECURITY: PIN hash upgrade RPC grants must be service_role only';
  end if;

  if position('FOR UPDATE' in upper(pg_get_functiondef(
       'public.rpc_upgrade_staff_pin_hash(uuid,uuid,text)'::regprocedure
     ))) = 0
     or position('extensions.crypt' in pg_get_functiondef(
       'public.rpc_upgrade_staff_pin_hash(uuid,uuid,text)'::regprocedure
     )) = 0
     or position('extensions.gen_salt' in pg_get_functiondef(
       'public.rpc_upgrade_staff_pin_hash(uuid,uuid,text)'::regprocedure
     )) = 0 then
    raise exception 'SECURITY: PIN upgrade must lock the profile and hash with bcrypt';
  end if;

  v_result := public.rpc_upgrade_staff_pin_hash(
    '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001', '1234'
  );
  if coalesce((v_result->>'success')::boolean, false) is not true
     or coalesce((v_result->>'upgraded')::boolean, false) is not true then
    raise exception 'FUNCTIONAL: valid legacy PIN was not upgraded';
  end if;

  select login_pin into v_pin from public.profiles
  where id = '10000000-0000-4000-8000-000000000001';
  if v_pin = '1234' or v_pin not like '$2%' or extensions.crypt('1234', v_pin) <> v_pin then
    raise exception 'SECURITY: legacy PIN was not replaced by a valid bcrypt hash';
  end if;

  v_result := public.rpc_upgrade_staff_pin_hash(
    '10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001', '0000'
  );
  if coalesce((v_result->>'success')::boolean, false) is not false then
    raise exception 'SECURITY: incorrect PIN was accepted by hash upgrade RPC';
  end if;

  v_result := public.rpc_upgrade_staff_pin_hash(
    '10000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000002', '5678'
  );
  if coalesce((v_result->>'success')::boolean, false) is not false then
    raise exception 'SECURITY: PIN upgrade accepted a mismatched company context';
  end if;

  v_result := public.rpc_upgrade_staff_pin_hash(
    '10000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000001', '5678'
  );
  if coalesce((v_result->>'success')::boolean, false) is not true
     or coalesce((v_result->>'upgraded')::boolean, true) is not false then
    raise exception 'FUNCTIONAL: existing bcrypt PIN was not verified idempotently';
  end if;

  v_result := public.rpc_upgrade_staff_pin_hash(
    '10000000-0000-4000-8000-000000000003', '20000000-0000-4000-8000-000000000001', '9999'
  );
  if coalesce((v_result->>'success')::boolean, false) is not false then
    raise exception 'SECURITY: inactive profile PIN must not be upgraded';
  end if;
end;
$test$;

rollback;
