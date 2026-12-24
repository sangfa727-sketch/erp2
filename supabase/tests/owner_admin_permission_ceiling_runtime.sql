-- Runtime regression contract for Owner/Admin permission separation.
-- Seed the extra negative-test identity through the same trusted role used
-- by server-side Auth/profile provisioning. This is fixture-only privilege.
-- Simulate the trusted Owner-authorized provisioning context for this fixture.
select set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000001',false);
select set_config('test.company_id','10000000-0000-4000-8000-000000000001',false);
set role service_role;
insert into public.profiles(id,company_id,auth_user_id,full_name,role,permissions,login_pin)
values (
  '20000000-0000-4000-8000-000000000008',
  '10000000-0000-4000-8000-000000000001',
  '30000000-0000-4000-8000-000000000008',
  'Admin without POS','Admin',array['damaged_stock']::text[],'8888'
 );
reset role;

-- Simulate an Admin target whose PIN has not yet been initialized. The Owner
-- restores the known fixture PIN after proving the Admin caller is denied.
select set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000001',false);
update public.profiles set login_pin = null
where id='20000000-0000-4000-8000-000000000008';
select set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000002',false);
do $admin_cannot_initialize_admin_pin$
begin
  begin
    perform public.set_staff_pin('20000000-0000-4000-8000-000000000008','7777');
    raise exception 'RBAC: Admin initialized another Admin PIN while the target PIN was NULL';
  exception when sqlstate '42501' then
    null;
  end;
end;
$admin_cannot_initialize_admin_pin$;
select set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000001',false);
select public.set_staff_pin('20000000-0000-4000-8000-000000000008','8888');

set role authenticated;

-- Admin has POS, employees and settings; it does not have products or money_flow.
select set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000002',false);

do $admin_contract$
declare
  v_result jsonb;
  v_count bigint;
  v_inactive_permissions text[];
begin
  begin
    perform public.rpc_owner_set_admin_permissions(
      '20000000-0000-4000-8000-000000000008',array['pos']::text[]
    );
    raise exception 'RBAC: Admin invoked Owner-only Admin permission RPC';
  exception when sqlstate '42501' then
    null;
  end;

  select permissions into v_inactive_permissions
  from public.profiles where id='20000000-0000-4000-8000-000000000004';
  if cardinality(coalesce(v_inactive_permissions,array[]::text[])) <> 0 then
    raise exception 'RBAC: inactive Admin was backfilled with active module grants';
  end if;

  if not public.fn_has_manual_permission(array['pos']::text[]) then
    raise exception 'RBAC: Admin lost an explicitly granted POS permission';
  end if;
  if public.fn_has_manual_permission(array['products']::text[]) then
    raise exception 'RBAC: Admin received products permission outside Owner ceiling';
  end if;

  v_result := public.verify_staff_pin(
    '20000000-0000-4000-8000-000000000002',
    '2222'
  );
  if v_result->'permissions' <> to_jsonb(array[
    'employees','pos','settings','support_chat','support_orders','support_tickets'
  ]::text[]) then
    raise exception 'RBAC: Admin PIN verification did not return explicit module permissions: %',v_result;
  end if;

  -- Authorization is checked before transaction lookup; this fixture focuses
  -- on the guard and does not model a complete financial posting.

-- An active Admin with no individual POS grant must be denied by the RPC itself.
perform set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000008',false);
begin
  begin
    perform public.rpc_reverse_pos_sale(
      '80000000-0000-4000-8000-000000000002',
      '90000000-0000-4000-8000-000000000002',
      'no POS grant'
    );
    raise exception 'RBAC: Admin without POS permission reversed a sale';
  exception when sqlstate '42501' then
    if sqlerrm <> 'Admin lacks POS permission' then raise; end if;
  end;
end;

-- Owner remains the highest authority and does not need an individual grant.
perform set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000001',false);
begin
  begin
    perform public.rpc_reverse_pos_sale(
      '80000000-0000-4000-8000-000000000003',
      '90000000-0000-4000-8000-000000000003',
      'Owner override'
    );
    raise exception 'RBAC: Owner unexpectedly passed missing-transaction fixture';
  exception when others then
    if sqlerrm <> 'Transaction not found or missing ledger group' then raise; end if;
  end;
end;

perform set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000002',false);

  begin
    perform public.rpc_reconcile_company_money_flow();
    raise exception 'RBAC: Admin without money_flow permission reconciled finance';
  exception when sqlstate '42501' then
    if sqlerrm <> 'Permission denied' then raise; end if;
  end;

  begin
    update public.profiles
    set permissions = array['inventory']::text[]
    where id = '20000000-0000-4000-8000-000000000003';
    raise exception 'RBAC: Admin granted Staff permission outside the shared company ceiling';
  exception when sqlstate '42501' then
    null;
  end;

  begin
    update public.companies set admin_permission_ceiling = array['products']::text[]
    where id = '10000000-0000-4000-8000-000000000001';
    raise exception 'RBAC: Admin changed the Owner-managed shared company ceiling';
  exception when sqlstate '42501' then
    null;
  end;

  begin
    insert into public.roles(id,company_id,name,permissions)
    values ('a0000000-0000-4000-8000-000000000001',
      '10000000-0000-4000-8000-000000000001','Over-ceiling',
      '["products"]'::jsonb);
    raise exception 'RBAC: Admin created role outside own ceiling';
  exception when sqlstate '42501' then
    null;
  end;

  insert into public.roles(id,company_id,name,permissions)
  values ('a0000000-0000-4000-8000-000000000002',
    '10000000-0000-4000-8000-000000000001','Within-admin-grants',
    '["pos"]'::jsonb);
  if not exists (
    select 1 from public.roles
    where id = 'a0000000-0000-4000-8000-000000000002'
      and permissions = '["pos"]'::jsonb
  ) then
    raise exception 'RBAC: Admin could not create a Staff role within individual grants and company ceiling';
  end if;

  begin
    update public.companies set allow_price_edit = true
    where id = '10000000-0000-4000-8000-000000000001';
    raise exception 'RBAC: Admin changed Owner-only critical company control';
  exception when sqlstate '42501' then
    null;
  end;

  -- The Admin has employees permission and may set a Staff PIN.
  v_result := public.set_staff_pin(
    '20000000-0000-4000-8000-000000000003','4444'
  );
  if v_result->>'success' <> 'true' then
    raise exception 'RBAC: Admin with employees permission could not set Staff PIN';
  end if;

  -- Admin cannot promote Staff into an Admin account; only the Owner may do so.
  begin
    update public.profiles
    set role = 'Admin', role_id = null, permissions = array[]::text[]
    where id = '20000000-0000-4000-8000-000000000003';
    raise exception 'RBAC: Admin promoted Staff into an Admin account';
  exception when sqlstate '42501' then
    null;
  end;

  begin
    perform public.set_staff_pin(
      '20000000-0000-4000-8000-000000000002','7777'
    );
    raise exception 'RBAC: Admin changed an existing Admin PIN';
  exception when sqlstate '42501' then
    null;
  end;

  begin
    update public.profiles set permissions = array['products']::text[]
    where id = '20000000-0000-4000-8000-000000000002';
    if found then
      raise exception 'RBAC: Admin changed an Admin individual permission grant';
    end if;
  exception when sqlstate '42501' then
    null;
  end;

  begin
    delete from public.profiles where id='20000000-0000-4000-8000-000000000008';
    if found then
      raise exception 'RBAC: Admin deleted another Admin through profiles_delete RLS';
    end if;
  exception when sqlstate '42501' then
    null;
  end;

  begin
    insert into public.profiles(id,company_id,full_name,role,role_id,permissions)
    values ('20000000-0000-4000-8000-000000000005',
      '10000000-0000-4000-8000-000000000001','Forbidden Owner','Owner',null,array['all']);
    raise exception 'RBAC: Admin created an Owner profile';
  exception when sqlstate '42501' then
    null;
  end;

end;
$admin_contract$;

-- A remaining Staff user with POS only cannot read Support tickets.
select set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000006',false);
do $staff_contract$
declare v_count bigint;
begin
  if not public.fn_has_manual_permission(array['pos']::text[])
     or public.fn_has_manual_permission(array['support_tickets']::text[])
     or not public.fn_has_manual_permission(array['products']::text[]) then
    raise exception 'RBAC: existing Staff grants were not preserved inside the seeded shared company ceiling';
  end if;
  select count(*) into v_count from public.support_tickets;
  if v_count <> 0 then
    raise exception 'RBAC: POS-only Staff read Support ticket rows';
  end if;
end;
$staff_contract$;

-- A company with no Admin must retain existing Staff permissions after ceiling seeding.
select set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000007',false);
do $no_admin_company_contract$
begin
  if not public.fn_has_manual_permission(array['pos','products']::text[]) then
    raise exception 'RBAC: company without an Admin lost existing Staff module permissions during ceiling backfill';
  end if;
  if public.fn_has_manual_permission(array['support_tickets']::text[]) then
    raise exception 'RBAC: no-Admin company received an ungranted module permission';
  end if;
end;
$no_admin_company_contract$;

-- Owner-less Admins must not inherit Owner authority or retain legacy wildcard access.
select set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000009',false);
do $ownerless_admin_contract$
declare
  v_result jsonb;
  v_role text;
  v_ceiling text[];
begin
  if public.fn_has_manual_permission(array['pos']::text[])
     or public.fn_has_manual_permission(array['employees']::text[]) then
    raise exception 'RBAC: Owner-less Admin retained module access after fail-closed backfill';
  end if;

  select admin_permission_ceiling into v_ceiling
  from public.companies
  where id='10000000-0000-4000-8000-000000000003';
  if coalesce(cardinality(v_ceiling),0) <> 0 then
    raise exception 'RBAC: Owner-less Admin tenant received an inferred company permission ceiling';
  end if;

  v_result := public.verify_staff_pin(
    '20000000-0000-4000-8000-000000000009','9999'
  );
  if v_result->>'success' <> 'true'
     or coalesce(jsonb_array_length(v_result->'permissions'),-1) <> 0 then
    raise exception 'RBAC: Owner-less Admin PIN unlock did not remain dashboard-only: %',v_result;
  end if;

  update public.profiles
  set role='Owner', permissions=array['all']::text[]
  where id='20000000-0000-4000-8000-000000000009';
  if found then
    raise exception 'RBAC: Owner-less Admin self-promoted to Owner';
  end if;

  select role into v_role from public.profiles
  where id='20000000-0000-4000-8000-000000000009';
  if lower(v_role) <> 'admin' then
    raise exception 'RBAC: Owner-less Admin role changed unexpectedly: %',v_role;
  end if;
end;
$ownerless_admin_contract$;

-- Owner has full access and can change critical company controls and Admin grants.
select set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000001',false);
do $owner_contract$
declare
  v_result jsonb;
  v_owner_role text;
begin
  -- The sole active Owner must not accidentally demote, deactivate, or delete
  -- their own profile and strand the company without an Owner.
  begin
    update public.profiles set role='Admin', permissions=array[]::text[]
    where id='20000000-0000-4000-8000-000000000001';
    raise exception 'RBAC: sole Owner demoted their own account';
  exception when sqlstate '42501' then
    null;
  end;
  begin
    update public.profiles set is_active=false
    where id='20000000-0000-4000-8000-000000000001';
    raise exception 'RBAC: sole Owner deactivated their own account';
  exception when sqlstate '42501' then
    null;
  end;
  begin
    delete from public.profiles
    where id='20000000-0000-4000-8000-000000000001';
    raise exception 'RBAC: sole Owner deleted their own profile';
  exception when sqlstate '42501' then
    null;
  end;
  select role into v_owner_role from public.profiles
  where id='20000000-0000-4000-8000-000000000001';
  if lower(v_owner_role) <> 'owner' then
    raise exception 'RBAC: company lost its sole active Owner after rejected self-removal';
  end if;

  if not public.fn_has_manual_permission(array['products','money_flow','employees']::text[]) then
    raise exception 'RBAC: Owner does not have implicit full module access';
  end if;
  update public.companies set allow_price_edit = true
  where id = '10000000-0000-4000-8000-000000000001';

  -- Owner appoints the Staff account as an Admin and explicitly narrows both
  -- Admin accounts before reducing the company ceiling.
  update public.profiles
  set role = 'Admin', role_id = null, permissions = array['pos']::text[],
      admin_permission_template = 'operations'
  where id = '20000000-0000-4000-8000-000000000003';
  if not found then raise exception 'RBAC: Owner Staff to Admin promotion did not persist'; end if;
  v_result := public.set_staff_pin('20000000-0000-4000-8000-000000000003','6666');
  if v_result->>'success' <> 'true' then
    raise exception 'RBAC: Owner could not set the initial PIN for a newly appointed Admin';
  end if;
  update public.profiles set permissions = array['pos']::text[],
      admin_permission_template = 'custom'
  where id = '20000000-0000-4000-8000-000000000002';

  -- A newly granted permission must not activate a dormant peer Admin grant.
  v_result := public.rpc_owner_set_admin_permissions(
    '20000000-0000-4000-8000-000000000002',
    array['pos','damaged_stock']::text[]
  );
  if v_result->>'success' <> 'true'
     or not public.fn_has_manual_permission(array['damaged_stock']::text[]) then
    raise exception 'RBAC: Owner could not grant a new module to one Admin';
  end if;
  perform set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000008',false);
  if public.fn_has_manual_permission(array['damaged_stock']::text[])
     or cardinality((select permissions from public.profiles where id='20000000-0000-4000-8000-000000000008')) <> 0 then
    raise exception 'RBAC: dormant peer Admin permission became active';
  end if;
  perform set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000003',false);
  if not public.fn_has_manual_permission(array['pos']::text[])
     or public.fn_has_manual_permission(array['damaged_stock']::text[]) then
    raise exception 'RBAC: Admin permission leaked to peer Admin';
  end if;
  perform set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000001',false);
  v_result := public.rpc_owner_set_admin_permissions(
    '20000000-0000-4000-8000-000000000002',
    array['pos']::text[]
  );
  if v_result->>'success' <> 'true'
     or (select admin_permission_ceiling from public.companies
         where id='10000000-0000-4000-8000-000000000001') <> array['pos','products']::text[] then
    raise exception 'RBAC: Owner could not revoke one Admin grant without affecting peer Admins';
  end if;

  -- Shared ceiling cannot be reduced below permissions already granted to Staff.
  begin
    update public.companies set admin_permission_ceiling = array['products']::text[]
    where id = '10000000-0000-4000-8000-000000000001';
    raise exception 'RBAC: Owner reduced the shared ceiling below an existing Staff grant';
  exception when sqlstate '42501' then
    null;
  end;

  -- Owner may grant a Staff user a system permission outside the shared Admin ceiling.
  update public.profiles set permissions = array['products']::text[]
  where id = '20000000-0000-4000-8000-000000000006';
  if not found or (select permissions from public.profiles
      where id='20000000-0000-4000-8000-000000000006') <> array['products']::text[] then
    raise exception 'RBAC: Owner could not grant Staff a permission outside the Admin ceiling';
  end if;

  -- Staff must be able to use an Owner grant even when it is outside Admin ceiling.
  perform set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000006',false);
  if not public.fn_has_manual_permission(array['products']::text[]) then
    raise exception 'RBAC: Staff permission evaluator incorrectly applied the Admin ceiling';
  end if;
  perform set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000001',false);

  -- Owner first aligns the legacy over-ceiling Staff grant, then can safely lower the ceiling.
  update public.profiles set permissions = array['pos']::text[]
  where id = '20000000-0000-4000-8000-000000000006';

  update public.companies set admin_permission_ceiling = array['pos']::text[]
  where id = '10000000-0000-4000-8000-000000000001';
  if (select admin_permission_ceiling from public.companies
      where id = '10000000-0000-4000-8000-000000000001') <> array['pos']::text[] then
    raise exception 'RBAC: Owner shared ceiling update did not persist';
  end if;

  begin
    update public.profiles set permissions = array['products']::text[]
    where id = '20000000-0000-4000-8000-000000000002';
    raise exception 'RBAC: Owner granted an Admin permission outside the company ceiling';
  exception when sqlstate '42501' then
    null;
  end;
  update public.profiles set permissions = array['pos']::text[]
  where id = '20000000-0000-4000-8000-000000000002';

  v_result := public.verify_staff_pin('20000000-0000-4000-8000-000000000002','2222');
  if v_result->'permissions' <> to_jsonb(array['pos']::text[]) then
    raise exception 'RBAC: PIN unlock returned stale per-profile Admin permissions: %',v_result;
  end if;
  v_result := public.verify_staff_pin('20000000-0000-4000-8000-000000000003','6666');
  if v_result->>'success' <> 'true'
     or v_result->'permissions' <> to_jsonb(array['pos']::text[]) then
    raise exception 'RBAC: newly appointed Admin PIN unlock ignored individual grants or ceiling: %',v_result;
  end if;
  if not public.fn_has_manual_permission(array['pos']::text[]) then
    raise exception 'RBAC: Owner lost implicit full module access after ceiling update';
  end if;
end;
$owner_contract$;

-- Admin loses employee-management rights immediately after Owner reduces the ceiling.
select set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000002',false);
do $reduced_admin_contract$
begin
  if public.fn_has_manual_permission(array['employees']::text[]) then
    raise exception 'RBAC: Admin retained employees access after Owner removed it from the shared company ceiling';
  end if;
  begin
    perform public.set_staff_pin(
      '20000000-0000-4000-8000-000000000003','5555'
    );
    raise exception 'RBAC: Admin changed Staff PIN after employees permission was revoked';
  exception when sqlstate '42501' then
    null;
  end;
end;
$reduced_admin_contract$;

-- Owner remains able to reconcile and retains the highest authority.
select set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000001',false);
do $owner_finance_contract$
begin
  perform public.rpc_reconcile_company_money_flow();
end;
$owner_finance_contract$;

reset role;

-- Trusted recovery promotes only the confirmed Auth identity in an Owner-less company.
insert into auth.users(id,email,email_confirmed_at)
values (
  '30000000-0000-4000-8000-000000000009',
  'ownerless@example.test',
  now()
);

set role service_role;
do $trusted_recovery_contract$
declare
  v_result jsonb;
  v_role text;
  v_permissions text[];
  v_audit_count integer;
begin
  v_result := public.rpc_recover_company_owner(
    '10000000-0000-4000-8000-000000000003',
    '30000000-0000-4000-8000-000000000009',
    'ownerless@example.test'
  );
  if v_result->>'success' <> 'true' then
    raise exception 'Owner recovery did not return success: %', v_result;
  end if;

  select role, permissions into v_role, v_permissions
  from public.profiles
  where id='20000000-0000-4000-8000-000000000009';
  if lower(v_role) <> 'owner' or v_permissions <> array['all']::text[] then
    raise exception 'Owner recovery did not persist full Owner role and permissions';
  end if;

  select count(*)::integer into v_audit_count
  from public.audit_events
  where company_id='10000000-0000-4000-8000-000000000003'
    and event_name='company.owner_recovered'
    and user_id is null
    and payload_json->>'verified_email'='ownerless@example.test';
  if v_audit_count <> 1 then
    raise exception 'Owner recovery audit event missing or misattributed';
  end if;

  begin
    perform public.rpc_recover_company_owner(
      '10000000-0000-4000-8000-000000000003',
      '30000000-0000-4000-8000-000000000009',
      'wrong@example.test'
    );
    raise exception 'Owner recovery accepted an email mismatch or an already-owned company';
  exception when sqlstate '42501' then
    null;
  end;
end;
$trusted_recovery_contract$;
reset role;

-- Client roles must not be able to execute the trusted recovery function.
do $recovery_privilege_contract$
begin
  if has_function_privilege('authenticated',
    'public.rpc_recover_company_owner(uuid,uuid,text)', 'EXECUTE') then
    raise exception 'Authenticated role can execute trusted Owner recovery';
  end if;
  if has_function_privilege('anon',
    'public.rpc_recover_company_owner(uuid,uuid,text)', 'EXECUTE') then
    raise exception 'Anon role can execute trusted Owner recovery';
  end if;
end;
$recovery_privilege_contract$;


-- Trigger-level defense: bypass RLS as the test database owner, but keep the
-- authenticated Admin JWT. The canonical profile trigger must still reject it.
reset role;
select set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000002',false);
do $admin_appointment_trigger_guard$
declare
  v_rows integer;
begin
  begin
    update public.profiles
    set role='Admin', role_id=null, permissions=null
    where id='20000000-0000-4000-8000-000000000006';
    get diagnostics v_rows = row_count;
    if v_rows <> 1 then
      raise exception 'RBAC TEST SETUP: expected one Staff row for trigger-level escalation test';
    end if;
    raise exception 'RBAC: Admin promoted Staff to Admin after bypassing RLS';
  exception when sqlstate '42501' then
    null;
  end;

  begin
    update public.profiles set full_name='Unauthorized Admin edit'
    where id='20000000-0000-4000-8000-000000000008';
    raise exception 'RBAC: Admin modified another Admin after bypassing RLS';
  exception when sqlstate '42501' then
    null;
  end;

  begin
    delete from public.profiles
    where id='20000000-0000-4000-8000-000000000008';
    raise exception 'RBAC: Admin deleted another Admin after bypassing RLS';
  exception when sqlstate '42501' then
    null;
  end;
end;
$admin_appointment_trigger_guard$;

-- RLS-level defense: temporarily disable table triggers in this isolated test
-- database, then verify restrictive policies independently as authenticated.
reset role;
alter table public.profiles disable trigger user;
set role authenticated;
do $admin_appointment_escalation$
declare
  v_rows integer;
begin
  if current_user <> 'authenticated'
     or auth.uid() is distinct from '30000000-0000-4000-8000-000000000002'::uuid
     or lower(btrim(coalesce(public.current_user_role(),''))) <> 'admin' then
    raise exception 'RBAC TEST SETUP: expected the authenticated Admin actor';
  end if;

  begin
    update public.profiles
    set role='Admin', role_id=null, permissions=null
    where id='20000000-0000-4000-8000-000000000006';
    get diagnostics v_rows = row_count;
    if v_rows > 0 then
      raise exception 'RBAC: Admin promoted Staff to Admin using NULL permissions';
    end if;
  exception when sqlstate '42501' then
    null;
  end;

  begin
    insert into public.profiles(
      id,company_id,auth_user_id,full_name,role,role_id,permissions
    ) values (
      '20000000-0000-4000-8000-000000000010',
      '10000000-0000-4000-8000-000000000001',
      null,'Admin created by Admin','Admin',null,null
    );
    raise exception 'RBAC: Admin created another Admin profile';
  exception when sqlstate '42501' then
    null;
  end;
end;
$admin_appointment_escalation$;
reset role;
alter table public.profiles enable trigger user;

do $admin_appointment_no_side_effect$
begin
  if (select lower(role) from public.profiles
      where id='20000000-0000-4000-8000-000000000006') <> 'sales' then
    raise exception 'RBAC: failed Admin appointment changed the Staff role';
  end if;
  if exists (select 1 from public.profiles
      where id='20000000-0000-4000-8000-000000000010') then
    raise exception 'RBAC: Admin-created profile persisted despite denial';
  end if;
end;
$admin_appointment_no_side_effect$;


-- Admin permission-ceiling RPC must preserve Owner-only Staff grants and
-- strip dormant peer Admin grants before the shared ceiling expands.
select set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000001',false);
set role service_role;
update public.profiles
set permissions=array['ar']::text[]
where id='20000000-0000-4000-8000-000000000008';
update public.profiles
set permissions=array['products','ar']::text[]
where id='20000000-0000-4000-8000-000000000006';
reset role;
set role authenticated;
do $admin_rpc_staff_ceiling_contract$
declare
  v_result jsonb;
  v_ceiling text[];
begin
  if has_function_privilege('authenticated',
       'public.fn_recompute_admin_permission_ceiling(uuid,uuid,text[])','EXECUTE')
     or has_function_privilege('anon',
       'public.fn_recompute_admin_permission_ceiling(uuid,uuid,text[])','EXECUTE') then
    raise exception 'RBAC: API role can directly execute the internal Admin ceiling recomputation helper';
  end if;

  v_result := public.rpc_owner_set_admin_permissions(
    '20000000-0000-4000-8000-000000000002',array['pos','purchase_currency_classify']::text[]
  );
  if v_result->>'success' <> 'true' then
    raise exception 'RBAC: Owner Admin grant update failed with an independent Staff grant: %',v_result;
  end if;
  select admin_permission_ceiling into v_ceiling
  from public.companies where id='10000000-0000-4000-8000-000000000001';
  if not ('products'=any(v_ceiling)) or not ('pos'=any(v_ceiling)) or not ('ar'=any(v_ceiling))
     or not ('purchase_currency_classify'=any(v_ceiling)) then
    raise exception 'RBAC: Admin grant update discarded an Owner-only Staff permission or new special action: %',v_ceiling;
  end if;

  perform set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000002',false);
  if public.fn_has_manual_permission(array['products']::text[]) then
    raise exception 'RBAC: Admin inherited a permission granted only to Staff';
  end if;
  perform set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000008',false);
  if public.fn_has_manual_permission(array['ar']::text[])
     or cardinality((select permissions from public.profiles where id='20000000-0000-4000-8000-000000000008')) <> 0 then
    raise exception 'RBAC: dormant peer Admin grant was reactivated by an Owner-only Staff grant';
  end if;
end;
$admin_rpc_staff_ceiling_contract$;
reset role;

-- A separate legacy dormant grant is seeded after the RPC test. The lifecycle
-- trigger must strip it before a Staff grant expands the ceiling.
select set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000001',false);
set role service_role;
update public.profiles
set permissions=array['money_flow']::text[]
where id='20000000-0000-4000-8000-000000000008';
update public.profiles
set permissions=array['products','ar','money_flow']::text[]
where id='20000000-0000-4000-8000-000000000006';
reset role;
set role authenticated;
do $admin_lifecycle_ceiling_contract$
declare
  v_ceiling text[];
begin
  update public.profiles
  set role='Sales',role_id=null,permissions=array['damaged_stock']::text[]
  where id='20000000-0000-4000-8000-000000000002';
  if not found then
    raise exception 'RBAC: Owner could not demote the Admin profile';
  end if;

  select admin_permission_ceiling into v_ceiling
  from public.companies where id='10000000-0000-4000-8000-000000000001';
  if not ('damaged_stock'=any(v_ceiling))
     or not ('products'=any(v_ceiling))
     or not ('ar'=any(v_ceiling))
     or not ('money_flow'=any(v_ceiling))
     or not ('pos'=any(v_ceiling)) then
    raise exception 'RBAC: Admin demotion did not preserve remaining Admin, Staff, and Role Template grants: %',v_ceiling;
  end if;

  perform set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000002',false);
  if not public.fn_has_manual_permission(array['damaged_stock']::text[]) then
    raise exception 'RBAC: Demoted Admin did not retain its explicitly assigned Staff permission';
  end if;
  perform set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000008',false);
  if public.fn_has_manual_permission(array['money_flow']::text[])
     or cardinality((select permissions from public.profiles where id='20000000-0000-4000-8000-000000000008')) <> 0 then
    raise exception 'RBAC: Admin lifecycle recomputation reactivated a dormant peer permission';
  end if;
  perform set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000001',false);

  update public.roles
  set permissions='[]'::jsonb
  where id='a0000000-0000-4000-8000-000000000002';

  update public.profiles
  set is_active=false
  where id='20000000-0000-4000-8000-000000000003';
  if not found then
    raise exception 'RBAC: Owner could not deactivate the remaining Admin profile';
  end if;

  select admin_permission_ceiling into v_ceiling
  from public.companies where id='10000000-0000-4000-8000-000000000001';
  if v_ceiling <> array['ar','damaged_stock','money_flow','products']::text[] then
    raise exception 'RBAC: Admin deactivation did not recompute the exact remaining Staff permission ceiling: %',v_ceiling;
  end if;

  perform set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000006',false);
  if not public.fn_has_manual_permission(array['products']::text[]) then
    raise exception 'RBAC: Staff lost an Owner-only module grant after Admin deactivation';
  end if;
  perform set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000002',false);
  if not public.fn_has_manual_permission(array['damaged_stock']::text[]) then
    raise exception 'RBAC: Demoted Staff lost its direct module grant after Admin deactivation';
  end if;
  perform set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000008',false);
  if public.fn_has_manual_permission(array['pos','products','damaged_stock','money_flow']::text[]) then
    raise exception 'RBAC: Remaining Admin inherited grants belonging to Staff or inactive Admin';
  end if;
end;
$admin_lifecycle_ceiling_contract$;
reset role;
