-- Individual Admin grants bounded by the company-wide Owner ceiling.
-- This migration changes schema/code only; it is not applied to Production here.
begin;

alter table public.profiles
  add column if not exists admin_permission_template text not null default 'custom';

do $constraint$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.profiles'::regclass
      and conname = 'profiles_admin_permission_template_check'
  ) then
    alter table public.profiles
      add constraint profiles_admin_permission_template_check
      check (admin_permission_template in (
        'operations','hr','finance','support','custom'
      ));
  end if;
end;
$constraint$;

-- Existing Admin grants are narrowed to the intersection during rollout so
-- every legacy Admin remains editable and no permission is widened. The prior
-- guard requires an end-user JWT, so disable only that trigger during this
-- trusted schema backfill; transaction rollback restores it on failure.
alter table public.profiles disable trigger trg_profiles_guard_owner_role;
update public.profiles p
set permissions = coalesce((
      select array_agg(distinct lower(btrim(granted.permission)) order by lower(btrim(granted.permission)))
      from unnest(coalesce(p.permissions,array[]::text[])) granted(permission)
      join public.companies c on c.id = p.company_id
      cross join lateral unnest(c.admin_permission_ceiling) allowed(permission)
      where lower(btrim(granted.permission)) = lower(btrim(allowed.permission))
        and lower(btrim(granted.permission)) not in ('all','dashboard')
    ), array[]::text[]),
    admin_permission_template = coalesce(nullif(p.admin_permission_template,''),'custom')
where lower(btrim(coalesce(p.role,''))) = 'admin';
alter table public.profiles enable trigger trg_profiles_guard_owner_role;

-- Admin effective access is the intersection of the Owner's ceiling and the
-- explicit profile grants. An empty grant list means dashboard only.
create or replace function public.fn_has_manual_permission(p_required_permissions text[])
returns boolean
language plpgsql
stable
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_role text;
  v_company_id uuid;
  v_profile_permissions text[];
  v_role_permissions jsonb;
  v_admin_ceiling text[];
begin
  if auth.uid() is null or p_required_permissions is null
     or cardinality(p_required_permissions) = 0 then
    return false;
  end if;

  select p.company_id, lower(btrim(coalesce(p.role,''))),
         p.permissions, r.permissions
    into v_company_id, v_role, v_profile_permissions, v_role_permissions
  from public.profiles p
  left join public.roles r on r.id = p.role_id
    and (r.company_id = p.company_id or r.company_id is null)
  where p.auth_user_id = auth.uid()::text
    and coalesce(p.is_deleted,false) = false
    and coalesce(p.is_active,true) = true
  order by p.created_at nulls last, p.id
  limit 1;

  if v_company_id is null then return false; end if;
  if v_role = 'owner' then return true; end if;

  select c.admin_permission_ceiling into v_admin_ceiling
  from public.companies c where c.id = v_company_id;
  if v_admin_ceiling is null or 'all' = any(v_admin_ceiling) then return false; end if;

  if v_role = 'admin' then
    if v_profile_permissions is null or 'all' = any(v_profile_permissions) then
      return false;
    end if;
    return exists (
      select 1
      from unnest(v_profile_permissions) individual(permission)
      join unnest(v_admin_ceiling) ceiling(permission)
        on lower(individual.permission) = lower(ceiling.permission)
      join unnest(p_required_permissions) required(permission)
        on lower(individual.permission) = lower(required.permission)
    );
  end if;

  -- Existing Staff profile grants and role-template grants are intersected
  -- with the same company ceiling, including legacy grants already in the DB.
  if v_profile_permissions is not null then
    return exists (
      select 1
      from unnest(v_profile_permissions) granted(permission)
      join unnest(v_admin_ceiling) ceiling(permission)
        on lower(granted.permission) = lower(ceiling.permission)
      join unnest(p_required_permissions) required(permission)
        on lower(granted.permission) = lower(required.permission)
    );
  end if;

  if jsonb_typeof(v_role_permissions) = 'array' then
    return exists (
      select 1
      from jsonb_array_elements_text(v_role_permissions) granted(permission)
      join unnest(v_admin_ceiling) ceiling(permission)
        on lower(granted.permission) = lower(ceiling.permission)
      join unnest(p_required_permissions) required(permission)
        on lower(granted.permission) = lower(required.permission)
    );
  end if;

  return false;
end;
$function$;

-- POS reversal is an Admin-only operation, but Admin status alone is not
-- sufficient: the individual Admin must also hold the Owner-approved POS grant.
-- Owners retain their implicit highest authority. Rewrite only the known legacy
-- guard and fail the migration if the deployed RPC definition has drifted.
-- Recreate the canonical financial-integrity RPC with the individual Admin
-- POS permission check. Keeping the full body avoids brittle pg_get_functiondef
-- text rewriting across legacy function variants.
create or replace function public.rpc_reverse_pos_sale(
  p_request_id uuid,
  p_transaction_id uuid,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_actor_role text := lower(btrim(coalesce(public.current_user_role(),'')));
  v_entry_group_id uuid;
  v_rev_group_id uuid := uuid_generate_v4();
  v_total numeric(18,2);
  v_received numeric(18,2);
  v_ar numeric(18,2);
  v_customer_id uuid;
  v_is_posted boolean;
  v_is_reversed boolean;
  v_payment_type text;
  v_transaction_bank_id uuid;
  v_item record;
  v_bank_flow record;
  v_damaged_stock_id uuid;
  v_damaged_qty numeric(18,2);
  v_damaged_remaining numeric(18,2);
  v_damaged_new_remaining numeric(18,2);
  v_original_ledger_rows bigint;
  v_original_debit numeric(18,2);
  v_original_credit numeric(18,2);
  v_transaction_item_rows bigint;
  v_invalid_item_rows bigint;
  v_reversal_rows bigint;
begin
  if v_company_id is null then raise exception 'No company context'; end if;
  if p_request_id is null then raise exception 'request_id is required'; end if;
  if p_transaction_id is null then raise exception 'transaction_id is required'; end if;
  if v_actor_role not in ('admin','owner') then
    raise exception 'Admin only reversal' using errcode='42501';
  end if;
  if v_actor_role = 'admin'
     and not public.fn_has_manual_permission(array['pos']::text[]) then
    raise exception 'Admin lacks POS permission' using errcode='42501';
  end if;

  select ledger_entry_group_id,total_amount,amount_received,customer_id,
         is_posted,coalesce(is_reversed,false),payment_type,bank_account_id
  into v_entry_group_id,v_total,v_received,v_customer_id,
       v_is_posted,v_is_reversed,v_payment_type,v_transaction_bank_id
  from public.transactions
  where id=p_transaction_id and company_id=v_company_id
  for update;
  if not found or v_entry_group_id is null then
    raise exception 'Transaction not found or missing ledger group';
  end if;
  if not coalesce(v_is_posted,false) then raise exception 'Only posted POS sales can be reversed'; end if;
  if v_is_reversed then raise exception 'POS sale has already been reversed'; end if;
  if exists (
    select 1 from public.sales_returns sr
    where sr.company_id=v_company_id and sr.original_transaction_id=p_transaction_id
      and not sr.is_voided
  ) then
    raise exception 'POS sale with an active sales return cannot be reversed; reverse the return first';
  end if;

  if lower(coalesce(v_payment_type,'')) = 'bank'
     and coalesce(v_received,0) > 0
     and v_transaction_bank_id is null then
    raise exception 'Bank-paid POS sale has no linked bank account; reconcile the original posting before reversal';
  end if;


  -- Validate the complete source journal and stock lines before making any
  -- reversal-side changes. A linked group ID alone is not proof of a journal.
  select count(*),
         coalesce(sum(coalesce(debit,0)),0),
         coalesce(sum(coalesce(credit,0)),0)
  into v_original_ledger_rows,v_original_debit,v_original_credit
  from public.ledger
  where company_id=v_company_id and entry_group_id=v_entry_group_id;

  if v_original_ledger_rows=0 then
    raise exception 'Original POS ledger group is missing; reconcile before reversal';
  end if;
  if abs(v_original_debit-v_original_credit)>0.01 then
    raise exception 'Original POS ledger group is unbalanced; reconcile before reversal';
  end if;

  select count(*),
         count(*) filter (where product_id is null or quantity is null or quantity<=0)
  into v_transaction_item_rows,v_invalid_item_rows
  from public.transaction_items
  where transaction_id=p_transaction_id;

  if v_transaction_item_rows=0 then
    raise exception 'POS sale has no transaction items; stock cannot be restored safely';
  end if;
  if v_invalid_item_rows>0 then
    raise exception 'POS sale contains invalid stock item rows; reconcile before reversal';
  end if;

  v_ar := coalesce(v_total,0)-coalesce(v_received,0);

  for v_item in
    select product_id,quantity
    from public.transaction_items
    where transaction_id=p_transaction_id
    order by product_id
  loop
    v_damaged_stock_id:=null;
    select ds.id,ds.qty,ds.qty_remaining
    into v_damaged_stock_id,v_damaged_qty,v_damaged_remaining
    from public.damaged_stock_dispositions d
    join public.damaged_stock ds
      on ds.id=d.damaged_stock_id and ds.company_id=d.company_id
    where d.company_id=v_company_id
      and d.transaction_id=p_transaction_id
      and d.action='discounted_resale'
      and ds.product_id=v_item.product_id
    for update of ds;

    if v_damaged_stock_id is not null then
      v_damaged_new_remaining:=coalesce(v_damaged_remaining,0)+v_item.quantity;
      if v_damaged_new_remaining>v_damaged_qty then
        raise exception 'Damaged-stock reversal exceeds original quarantine quantity';
      end if;
      update public.damaged_stock
      set qty_remaining=v_damaged_new_remaining,
          disposition=case when v_damaged_new_remaining>=v_damaged_qty
            then 'quarantine' else 'partially_disposed' end
      where id=v_damaged_stock_id and company_id=v_company_id;
    else
      update public.products
      set stock_qty=coalesce(stock_qty,0)+v_item.quantity
      where id=v_item.product_id and company_id=v_company_id;
      if not found then raise exception 'POS reversal product not found in active company'; end if;
    end if;
  end loop;

  if v_customer_id is not null and v_ar>0 then
    update public.contacts
    set current_balance=coalesce(current_balance,0)-v_ar
    where id=v_customer_id and company_id=v_company_id;
    if not found then raise exception 'POS reversal customer not found in active company'; end if;
  end if;

  -- Copy the bank dimension to the reversing journal. Older rows may have the
  -- bank ID on the transaction but not on the original cash/bank ledger line.
  insert into public.ledger(
    company_id,account_code,debit,credit,entry_group_id,ref_id,description,
    reversal_of_entry_group_id,reversal_reason,bank_account_id
  )
  select l.company_id,l.account_code,l.credit,l.debit,v_rev_group_id,p_transaction_id,
    'REVERSAL: '||coalesce(p_reason,'(no reason)'),v_entry_group_id,p_reason,
    coalesce(l.bank_account_id,
      case when l.account_code='1001' and l.debit>0
        and lower(coalesce(v_payment_type,'')) in ('bank','split')
        then v_transaction_bank_id end)
  from public.ledger l
  where l.company_id=v_company_id and l.entry_group_id=v_entry_group_id;

  get diagnostics v_reversal_rows = row_count;
  if v_reversal_rows<>v_original_ledger_rows then
    raise exception 'POS reversal journal row count does not match the original ledger group';
  end if;

  -- Reverse the exact net amount originally posted to each bank account.
  -- The transaction row lock and deterministic account ordering serialize
  -- repeated/concurrent reversals; any missing bank account aborts the whole
  -- transaction, including stock, AR, ledger and reversal flag changes.
  for v_bank_flow in
    select coalesce(l.bank_account_id,
             case when l.account_code='1001' and l.debit>0
               and lower(coalesce(v_payment_type,'')) in ('bank','split')
               then v_transaction_bank_id end) as bank_id,
           sum(coalesce(l.debit,0)-coalesce(l.credit,0)) as net_amount
    from public.ledger l
    where l.company_id=v_company_id
      and l.entry_group_id=v_entry_group_id
      and coalesce(l.bank_account_id,
          case when l.account_code='1001' and l.debit>0
            and lower(coalesce(v_payment_type,'')) in ('bank','split')
            then v_transaction_bank_id end) is not null
    group by 1
    order by 1
  loop
    update public.bank_accounts
    set current_balance=coalesce(current_balance,0)-v_bank_flow.net_amount
    where id=v_bank_flow.bank_id and company_id=v_company_id;
    if not found then
      raise exception 'POS reversal bank account % is missing from active company', v_bank_flow.bank_id;
    end if;
  end loop;

  update public.transactions
  set is_reversed=true
  where id=p_transaction_id and company_id=v_company_id and not is_reversed;
  if not found then raise exception 'POS transaction reversal state changed concurrently'; end if;

  insert into public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  values(v_company_id,(
    select id from public.profiles
    where auth_user_id=auth.uid()::text and company_id=v_company_id
      and coalesce(is_active,true) and not coalesce(is_deleted,false)
    order by created_at nulls last,id limit 1
  ),p_request_id,'POS_SALE_REVERSED',jsonb_build_object(
    'transaction_id',p_transaction_id,'original_entry_group_id',v_entry_group_id,
    'reversal_entry_group_id',v_rev_group_id,'reason',p_reason,
    'payment_type',v_payment_type,'bank_account_id',v_transaction_bank_id
  ));

  return jsonb_build_object('status','REVERSED','transaction_id',p_transaction_id,
    'original_entry_group_id',v_entry_group_id,'reversal_entry_group_id',v_rev_group_id);
end;
$function$;

revoke all on function public.rpc_reverse_pos_sale(uuid,uuid,text) from public,anon;
grant execute on function public.rpc_reverse_pos_sale(uuid,uuid,text) to authenticated;

-- Admins may manage Staff only within BOTH their own individual grants and
-- the Owner's company-wide ceiling. The company ceiling alone is not sufficient:
-- otherwise an Admin with employees permission could delegate modules they do
-- not personally possess to Staff or create over-privileged Role Templates.
create or replace function public.fn_admin_permission_ceiling_allows(p_requested_permissions text[])
returns boolean
language plpgsql
stable
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_role text;
  v_company_id uuid;
  v_individual_permissions text[];
  v_company_ceiling text[];
begin
  if auth.uid() is null or p_requested_permissions is null then return false; end if;
  if 'all' = any(p_requested_permissions) then return false; end if;

  select p.company_id, lower(btrim(coalesce(p.role,''))), p.permissions
    into v_company_id, v_role, v_individual_permissions
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and coalesce(p.is_deleted,false) = false
    and coalesce(p.is_active,true) = true
  order by p.created_at nulls last, p.id
  limit 1;

  if v_role = 'owner' then return true; end if;
  if v_role is distinct from 'admin' or v_company_id is null
     or v_individual_permissions is null
     or 'all' = any(v_individual_permissions) then
    return false;
  end if;
  if not public.fn_has_manual_permission(array['employees']::text[]) then return false; end if;

  select c.admin_permission_ceiling into v_company_ceiling
  from public.companies c where c.id = v_company_id;
  if v_company_ceiling is null or 'all' = any(v_company_ceiling) then return false; end if;

  return not exists (
    select 1
    from unnest(p_requested_permissions) requested(permission)
    where lower(btrim(requested.permission)) <> 'dashboard'
      and (
        not exists (
          select 1 from unnest(v_individual_permissions) individual(permission)
          where lower(btrim(individual.permission)) = lower(btrim(requested.permission))
        )
        or not exists (
          select 1 from unnest(v_company_ceiling) ceiling(permission)
          where lower(btrim(ceiling.permission)) = lower(btrim(requested.permission))
        )
      )
  );
end;
$function$;

create or replace function public.fn_admin_role_permission_ceiling_allows(p_permissions jsonb)
returns boolean
language plpgsql
stable
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_requested text[];
begin
  if p_permissions is null or jsonb_typeof(p_permissions) <> 'array' then
    return false;
  end if;
  select coalesce(array_agg(value), array[]::text[])
    into v_requested
  from jsonb_array_elements_text(p_permissions) as item(value);
  return public.fn_admin_permission_ceiling_allows(v_requested);
end;
$function$;

-- A non-Owner cannot create, promote, edit, or change credentials/grants of an
-- Admin profile. Existing Admin-to-Staff restrictions remain in the prior guard.
create or replace function public.fn_guard_admin_profile_owner_only()
returns trigger
language plpgsql
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_actor_role text;
  v_actor_company uuid;
  v_target_is_admin boolean;
begin
  if current_user in ('service_role','postgres','supabase_admin') then return new; end if;
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;

  v_target_is_admin :=
    lower(btrim(coalesce(new.role,''))) = 'admin'
    or (tg_op = 'UPDATE' and lower(btrim(coalesce(old.role,''))) = 'admin');

  if not v_target_is_admin then return new; end if;

  select lower(btrim(coalesce(p.role,''))), p.company_id
    into v_actor_role, v_actor_company
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and coalesce(p.is_deleted,false) = false
    and coalesce(p.is_active,true) = true
  order by p.created_at nulls last, p.id
  limit 1;

  if v_actor_role is distinct from 'owner' then
    raise exception 'Only the company Owner can create or manage Admin accounts and permissions' using errcode = '42501';
  end if;
  if v_actor_company is null or new.company_id <> v_actor_company then
    raise exception 'Admin profile must belong to the Owner company' using errcode = '42501';
  end if;
  if lower(btrim(coalesce(new.role,''))) = 'admin' then
    if new.role_id is not null then
      raise exception 'Admin accounts cannot use Staff role templates' using errcode = '22023';
    end if;
    if new.permissions is null or 'all' = any(new.permissions) then
      raise exception 'Admin permissions must be an explicit list' using errcode = '22023';
    end if;
    if exists (
      select 1 from unnest(new.permissions) requested(permission)
      where lower(requested.permission) <> 'dashboard'
        and not exists (
          select 1 from public.companies c
          cross join lateral unnest(c.admin_permission_ceiling) allowed(permission)
          where c.id = new.company_id
            and lower(allowed.permission) = lower(requested.permission)
        )
    ) then
      raise exception 'Admin permissions cannot exceed the Owner permission ceiling' using errcode = '42501';
    end if;
  end if;
  return new;
end;
$function$;

drop trigger if exists trg_profiles_admin_owner_only on public.profiles;
create trigger trg_profiles_admin_owner_only
before insert or update on public.profiles
for each row execute function public.fn_guard_admin_profile_owner_only();

-- Do not let a ceiling reduction silently leave an Admin with out-of-ceiling
-- grants. Owner must edit those Admin grants first.
create or replace function public.fn_guard_admin_grants_within_ceiling()
returns trigger
language plpgsql
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_actor_role text;
begin
  if new.admin_permission_ceiling is not distinct from old.admin_permission_ceiling then
    return new;
  end if;
  if current_user in ('service_role','postgres','supabase_admin') then return new; end if;

  select lower(btrim(coalesce(p.role,''))) into v_actor_role
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and coalesce(p.is_deleted,false) = false
    and coalesce(p.is_active,true) = true
  order by p.created_at nulls last, p.id
  limit 1;

  if v_actor_role is distinct from 'owner' then
    raise exception 'Only the company Owner can change the Admin permission ceiling' using errcode = '42501';
  end if;

  if exists (
    select 1 from public.profiles p
    cross join lateral unnest(coalesce(p.permissions,array[]::text[])) granted(permission)
    where p.company_id = new.id
      and lower(btrim(coalesce(p.role,''))) = 'admin'
      and coalesce(p.is_active,true) = true
      and coalesce(p.is_deleted,false) = false
      and lower(granted.permission) <> 'dashboard'
      and not exists (
        select 1 from unnest(new.admin_permission_ceiling) allowed(permission)
        where lower(allowed.permission) = lower(granted.permission)
      )
  ) then
    raise exception 'Reduce Admin individual grants before lowering the company ceiling' using errcode = '42501';
  end if;
  return new;
end;
$function$;

drop trigger if exists zzz_companies_admin_grants_ceiling_guard on public.companies;
create trigger zzz_companies_admin_grants_ceiling_guard
before update of admin_permission_ceiling on public.companies
for each row execute function public.fn_guard_admin_grants_within_ceiling();

-- PIN unlock must return effective Admin grants, not the company ceiling alone.
do $verify_staff_pin_individual_admin$
declare
  v_definition text;
  v_old text := $old$
  elsif v_role_lower = 'admin' then
    select c.admin_permission_ceiling into v_permissions
    from public.companies c where c.id = v_profile.company_id;
    v_permissions := coalesce(v_permissions, array[]::text[]);
$old$;
  v_new text := $new$
  elsif v_role_lower = 'admin' then
    select coalesce(array_agg(granted.permission order by granted.permission), array[]::text[])
      into v_permissions
    from unnest(coalesce(v_profile.profile_permissions,array[]::text[])) granted(permission)
    join public.companies c on c.id = v_profile.company_id
    cross join lateral unnest(c.admin_permission_ceiling) allowed(permission)
    where lower(granted.permission) = lower(allowed.permission)
      and lower(granted.permission) <> 'all';
$new$;
begin
  select pg_get_functiondef('public.verify_staff_pin(uuid,text)'::regprocedure)
    into v_definition;
  if position(v_old in v_definition) = 0 then
    raise exception 'Individual Admin migration stopped: verify_staff_pin definition changed';
  end if;
  v_definition := replace(v_definition, v_old, v_new);
  if position(v_old in v_definition) > 0 or position(v_new in v_definition) = 0 then
    raise exception 'Individual Admin migration stopped: PIN permission replacement verification failed';
  end if;
  execute v_definition;
end;
$verify_staff_pin_individual_admin$;


-- Preserve at least one active Owner per company. The current Owner may edit
-- their own profile, so this guard prevents accidental self-demotion/deactivation
-- or deletion from leaving the tenant permanently ownerless. Trusted account
-- deletion and migration operations run as postgres/service_role and bypass it.
create or replace function public.fn_guard_last_active_company_owner()
returns trigger
language plpgsql
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_other_owner_count bigint;
  v_removes_owner boolean := false;
begin
  if current_user in ('service_role','postgres','supabase_admin') then
    if tg_op = 'DELETE' then return old; end if;
    return new;
  end if;

  if lower(btrim(coalesce(old.role,''))) <> 'owner'
     or not coalesce(old.is_active,true)
     or coalesce(old.is_deleted,false) then
    if tg_op = 'DELETE' then return old; end if;
    return new;
  end if;

  if tg_op = 'DELETE' then
    v_removes_owner := true;
  elsif tg_op = 'UPDATE' then
    v_removes_owner :=
      lower(btrim(coalesce(new.role,''))) <> 'owner'
      or not coalesce(new.is_active,true)
      or coalesce(new.is_deleted,false);
  end if;

  if not v_removes_owner then return new; end if;

  select count(*) into v_other_owner_count
  from public.profiles p
  where p.company_id = old.company_id
    and p.id <> old.id
    and lower(btrim(coalesce(p.role,''))) = 'owner'
    and coalesce(p.is_active,true)
    and not coalesce(p.is_deleted,false);

  if v_other_owner_count = 0 then
    raise exception 'A company must retain at least one active Owner. Appoint another Owner before removing this one.'
      using errcode = '42501';
  end if;

  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$function$;

drop trigger if exists trg_profiles_preserve_last_owner on public.profiles;
create trigger trg_profiles_preserve_last_owner
before update or delete on public.profiles
for each row execute function public.fn_guard_last_active_company_owner();

revoke all on function public.fn_guard_last_active_company_owner() from public, anon;
grant execute on function public.fn_guard_last_active_company_owner() to authenticated, service_role;

commit;
