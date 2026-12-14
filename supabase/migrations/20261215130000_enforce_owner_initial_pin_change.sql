-- Enforce mandatory first PIN change for newly provisioned Owner accounts.
-- The same set_staff_pin RPC is reused; no parallel PIN system is introduced.
begin;

create or replace function public.current_company_id()
returns uuid
language sql
stable
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
  select case
    when auth.jwt() ->> 'role' = 'service_role'
      then nullif(current_setting('app.current_company_id', true), '')::uuid
    else (
      select case when coalesce(p.pin_change_required,false) then null else p.company_id end
      from public.profiles p
      where p.auth_user_id = auth.uid()::text
        and coalesce(p.is_deleted, false) = false
        and coalesce(p.is_active, true) = true
      order by p.created_at nulls last, p.id
      limit 1
    )
  end;
$function$;

create or replace function public.current_user_role()
returns text
language sql
stable
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
  select case when coalesce(p.pin_change_required,false) then null else p.role end
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and coalesce(p.is_deleted, false) = false
    and coalesce(p.is_active, true) = true
  order by p.created_at nulls last, p.id
  limit 1;
$function$;

create or replace function public.fn_is_initial_owner_pin_change_required()
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
  select coalesce((
    select p.pin_change_required
    from public.profiles p
    where p.auth_user_id = auth.uid()::text
      and coalesce(p.is_deleted,false) = false
      and coalesce(p.is_active,true) = true
    order by p.created_at nulls last, p.id
    limit 1
  ), false);
$function$;

-- Existing Staff PIN management remains the single PIN update mechanism.
-- A flagged Owner may use it only for their own profile; hash + gate clear
-- are committed atomically by this one SECURITY DEFINER transaction.
create or replace function public.set_staff_pin(p_profile_id uuid, p_pin text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_role text;
  v_target_role text;
  v_target_auth_user_id text;
  v_target_pin text;
  v_target_requires_change boolean;
  v_updated_rows integer;
  v_self_profile_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  if p_pin is null or p_pin !~ '^[0-9]{4}$' then
    raise exception 'PIN must contain exactly four digits' using errcode = '22023';
  end if;

  -- First-login Owner path: never accept an arbitrary target profile ID.
  select p.id, lower(btrim(coalesce(p.role,''))), p.pin_change_required
    into v_self_profile_id, v_role, v_target_requires_change
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and coalesce(p.is_deleted,false) = false
    and coalesce(p.is_active,true) = true
  order by p.created_at nulls last, p.id
  limit 1
  for update;

  if v_self_profile_id is null then
    raise exception 'Active profile not found' using errcode = '42501';
  end if;

  if coalesce(v_target_requires_change,false) then
    if v_role <> 'owner' or p_profile_id is distinct from v_self_profile_id then
      raise exception 'Initial PIN change is restricted to the signed-in Owner profile' using errcode = '42501';
    end if;
    if p_pin = '0000' then
      raise exception 'Choose a PIN different from the temporary initial PIN' using errcode = '22023';
    end if;

    update public.profiles
    set login_pin = extensions.crypt(p_pin, extensions.gen_salt('bf')),
        pin_change_required = false
    where id = v_self_profile_id
      and auth_user_id = auth.uid()::text
      and coalesce(is_active,true) = true
      and coalesce(is_deleted,false) = false
      and pin_change_required = true;
    get diagnostics v_updated_rows = row_count;
    if v_updated_rows <> 1 then
      raise exception 'Initial PIN change did not update exactly one profile' using errcode = '55000';
    end if;
    return jsonb_build_object('success',true,'profile_id',v_self_profile_id,'pin_change_required',false);
  end if;

  if v_company_id is null then
    raise exception 'Active company profile not found' using errcode = '42501';
  end if;
  if v_role not in ('admin','owner') then
    raise exception 'Only an active company Admin or Owner can change Staff PINs' using errcode = '42501';
  end if;
  if v_role = 'admin' and not public.fn_has_manual_permission(array['employees']::text[]) then
    raise exception 'Admin requires employees permission to change Staff PINs' using errcode = '42501';
  end if;

  select lower(btrim(coalesce(p.role,''))), p.auth_user_id, p.login_pin
    into v_target_role, v_target_auth_user_id, v_target_pin
  from public.profiles p
  where p.id = p_profile_id
    and p.company_id = v_company_id
    and coalesce(p.is_deleted,false) = false
    and coalesce(p.is_active,true) = true
  for update;

  if not found then
    raise exception 'Staff profile not found in your company' using errcode = '42501';
  end if;
  if v_target_role in ('admin','owner') and v_role <> 'owner'
     and (v_target_role = 'owner' or v_target_auth_user_id is distinct from auth.uid()::text or v_target_pin is not null) then
    raise exception 'Only the company Owner may change an Admin or Owner PIN' using errcode = '42501';
  end if;

  update public.profiles
  set login_pin = extensions.crypt(p_pin, extensions.gen_salt('bf'))
  where id = p_profile_id and company_id = v_company_id;
  get diagnostics v_updated_rows = row_count;
  if v_updated_rows <> 1 then
    raise exception 'Staff PIN update did not affect exactly one profile' using errcode = '55000';
  end if;

  return jsonb_build_object('success',true,'profile_id',p_profile_id);
end;
$function$;

-- Reassert the canonical GRN and module-permission boundary in this same transaction.
-- This replaces the interim body above before any session can observe the committed migration.
create or replace function public.rpc_receive_purchase(
  p_company_id uuid,
  p_purchase_id uuid,
  p_received_by text default null
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_purchase public.purchases%rowtype;
  v_my_company_id uuid;
  v_received_by text;
  v_now timestamptz := now();
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;

  perform public.fn_assert_manual_permission(array['grn']);
  perform public.fn_assert_manual_permission(array['purchases']);

  v_my_company_id := public.current_company_id();
  if v_my_company_id is null or p_company_id is null or v_my_company_id <> p_company_id then
    raise exception 'Forbidden: company context does not match authenticated user' using errcode = '42501';
  end if;
  if p_purchase_id is null then
    raise exception 'purchase_id is required';
  end if;

  select * into v_purchase
  from public.purchases
  where id = p_purchase_id and company_id = p_company_id
  for update;
  if not found then
    raise exception 'Purchase not found in active company' using errcode = '42501';
  end if;
  if v_purchase.is_received then
    raise exception 'Purchase is already fully received';
  end if;

  if exists (
    select 1 from public.purchase_items pi
    where pi.purchase_id = p_purchase_id and pi.received_qty < pi.qty
  ) or not exists (
    select 1 from public.purchase_items pi where pi.purchase_id = p_purchase_id
  ) then
    raise exception 'Receive all ordered quantities through GRN before finalizing this Purchase';
  end if;

  select coalesce(nullif(trim(p.full_name), ''), 'Staff') into v_received_by
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and p.company_id = v_my_company_id
    and not coalesce(p.is_deleted, false)
    and coalesce(p.is_active, true)
  order by p.created_at nulls last, p.id
  limit 1;

  update public.purchases
  set is_received = true, received_at = v_now, received_by = v_received_by
  where id = p_purchase_id and company_id = p_company_id;

  return jsonb_build_object(
    'success', true,
    'purchase_id', p_purchase_id,
    'po_no', v_purchase.po_no,
    'received_at', v_now,
    'received_by', v_received_by,
    'grand_total', v_purchase.grand_total,
    'ledger_entry_group_id', (
      select ledger_entry_group_id
      from public.purchases
      where id = p_purchase_id and company_id = p_company_id
    ),
    'note', 'GRN posts stock; Purchase finalization posts the financial batch once'
  );
end;
$function$;

-- Purchase receiving historically resolved tenant ownership by reading
-- profiles directly. Rebind it to current_company_id() so the initial PIN gate
-- also blocks this SECURITY DEFINER write path.
create or replace function public.rpc_receive_purchase(
  p_company_id uuid,
  p_purchase_id uuid,
  p_received_by text default null
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_purchase record;
  v_now timestamptz := now();
  v_my_company_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;

  v_my_company_id := public.current_company_id();
  if v_my_company_id is null or p_company_id is null or v_my_company_id <> p_company_id then
    raise exception 'Forbidden: company context does not match authenticated user' using errcode = '42501';
  end if;

  if p_purchase_id is null then
    raise exception 'purchase_id is required' using errcode = '22023';
  end if;

  select * into v_purchase
  from public.purchases
  where id = p_purchase_id and company_id = p_company_id
  for update;

  if not found then
    raise exception 'Purchase not found: id=% company=%', p_purchase_id, p_company_id;
  end if;
  if coalesce(v_purchase.is_received, false) then
    raise exception 'Purchase % already received (po_no=%, received_at=%)',
      p_purchase_id, v_purchase.po_no, v_purchase.received_at;
  end if;

  update public.purchases
  set is_received = true, received_at = v_now, received_by = p_received_by
  where id = p_purchase_id and company_id = p_company_id;

  return jsonb_build_object(
    'success', true, 'purchase_id', p_purchase_id, 'po_no', v_purchase.po_no,
    'received_at', v_now, 'received_by', p_received_by,
    'items_total', v_purchase.items_total, 'transport_fee', coalesce(v_purchase.transport_fee, 0),
    'grand_total', v_purchase.grand_total,
    'amount_paid', v_purchase.amount_paid,
    'ledger_entry_group_id', (
      select entry_group_id from public.ledger
      where ref_id = p_purchase_id and company_id = p_company_id
      order by created_at desc limit 1
    ),
    'note', 'Stock + ledger + supplier balance က trg_purchase_master trigger က handle'
  );
end;
$function$;

revoke all on function public.fn_is_initial_owner_pin_change_required() from public, anon;
grant execute on function public.fn_is_initial_owner_pin_change_required() to authenticated;
revoke all on function public.current_company_id() from public, anon;
grant execute on function public.current_company_id() to authenticated, service_role;
revoke all on function public.current_user_role() from public, anon;
grant execute on function public.current_user_role() to authenticated, service_role;
revoke all on function public.set_staff_pin(uuid,text) from public, anon;
revoke all on function public.rpc_receive_purchase(uuid,uuid,text) from public, anon;
grant execute on function public.rpc_receive_purchase(uuid,uuid,text) to authenticated;
grant execute on function public.set_staff_pin(uuid,text) to authenticated, service_role;

commit;
