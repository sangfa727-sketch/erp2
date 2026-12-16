-- Supplier Return accounting policy v2.
-- Dispatch records physical transit only. Accounting is posted only when a
-- supplier Credit Note is confirmed for an accepted quantity.
-- Existing dispatch-posted cases are frozen as legacy_review; never repost them.

alter table public.damaged_stock_supplier_returns
  add column if not exists supplier_unit_cost numeric(18,4) not null default 0,
  add column if not exists landed_unit_cost numeric(18,4) not null default 0,
  add column if not exists accepted_quantity numeric(18,2) not null default 0,
  add column if not exists rejected_quantity numeric(18,2) not null default 0,
  add column if not exists credit_note_quantity numeric(18,2) not null default 0,
  add column if not exists accounted_quantity numeric(18,2) not null default 0,
  add column if not exists physical_return_received_quantity numeric(18,2) not null default 0;

alter table public.damaged_stock_supplier_returns
  drop constraint if exists damaged_stock_supplier_returns_status_check;
alter table public.damaged_stock_supplier_returns
  add constraint damaged_stock_supplier_returns_status_check
  check (status in (
    'awaiting_supplier','accepted','credit_note_confirmed',
    'partially_refunded','partially_offset','partially_settled',
    'refunded','offset','settled','rejected','rejected_return_received',
    'legacy_review'
  ));

alter table public.damaged_stock_supplier_returns
  drop constraint if exists damaged_stock_supplier_returns_quantity_lifecycle_check;
alter table public.damaged_stock_supplier_returns
  add constraint damaged_stock_supplier_returns_quantity_lifecycle_check
  check (
    accepted_quantity >= 0 and accepted_quantity <= quantity
    and rejected_quantity >= 0 and accepted_quantity + rejected_quantity <= quantity
    and credit_note_quantity >= 0 and credit_note_quantity <= accepted_quantity
    and accounted_quantity >= 0 and accounted_quantity <= credit_note_quantity
    and physical_return_received_quantity >= 0
    and physical_return_received_quantity <= rejected_quantity
  );

alter table public.damaged_stock_supplier_return_events
  add column if not exists quantity numeric(18,2) not null default 0;
alter table public.damaged_stock_supplier_return_events
  drop constraint if exists damaged_stock_supplier_return_events_action_check;
alter table public.damaged_stock_supplier_return_events
  add constraint damaged_stock_supplier_return_events_action_check
  check (action in (
    'accepted','credit_note_confirmed','refund_recorded','offset_recorded',
    'rejected','physical_return_received'
  ));
alter table public.damaged_stock_supplier_return_events
  drop constraint if exists damaged_stock_supplier_return_events_quantity_check;
alter table public.damaged_stock_supplier_return_events
  add constraint damaged_stock_supplier_return_events_quantity_check check (quantity >= 0);

-- Every case created under the old dispatch-posting policy is immutable and
-- excluded from v2 settlement. No historical journal or balance is rewritten.
update public.damaged_stock_supplier_returns
set status='legacy_review'
where status <> 'legacy_review';

create or replace function public.fn_create_damaged_supplier_return_case()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_supplier_id uuid;
  v_source_grn_id uuid;
  v_supplier_unit_cost numeric(18,4);
  v_landed_unit_cost numeric(18,4);
begin
  if new.action <> 'supplier_return' then return new; end if;

  select ds.supplier_id, ds.source_grn_id,
         ds.unit_cost, ds.landed_unit_cost
    into v_supplier_id, v_source_grn_id,
         v_supplier_unit_cost, v_landed_unit_cost
  from public.damaged_stock ds
  where ds.id=new.damaged_stock_id and ds.company_id=new.company_id;

  if v_supplier_id is null then
    raise exception 'Supplier Return case requires a linked supplier';
  end if;

  insert into public.damaged_stock_supplier_returns(
    company_id,disposition_id,supplier_id,source_grn_id,
    quantity,supplier_amount,freight_loss_amount,inventory_value,
    supplier_unit_cost,landed_unit_cost,created_by,note
  ) values (
    new.company_id,new.id,v_supplier_id,v_source_grn_id,
    new.quantity,new.supplier_amount,new.freight_loss_amount,
    new.supplier_amount+new.freight_loss_amount,
    v_supplier_unit_cost,v_landed_unit_cost,new.created_by,new.note
  )
  on conflict (company_id,disposition_id) do nothing;
  return new;
end;
$function$;

-- The legacy seven-argument settlement RPC must not remain callable by clients.
revoke all on function public.rpc_update_damaged_supplier_return_v1(text,uuid,text,numeric,text,uuid,text)
  from public,anon,authenticated;

-- Dispatch: move units out of quarantine and create a transit/case record only.
-- No ledger posting, AP mutation, or supplier subledger mutation is permitted here.
create or replace function public.rpc_return_damaged_stock_to_supplier(
  p_idempotency_key text,
  p_damaged_stock_id uuid,
  p_quantity numeric,
  p_note text default null
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_profile_id uuid;
  v_damage public.damaged_stock%rowtype;
  v_supplier public.contacts%rowtype;
  v_quantity numeric(18,2);
  v_supplier_amount numeric(18,2);
  v_freight_loss numeric(18,2);
  v_inventory_value numeric(18,2);
  v_remaining numeric(18,2);
  v_disposition_id uuid := extensions.uuid_generate_v4();
  v_request_hash text;
  v_existing_id uuid;
  v_existing_hash text;
  v_existing_group uuid;
  v_legacy_request_hash text;
begin
  perform public.fn_assert_manual_permission(array['damaged_stock']);
  perform public.fn_assert_manual_permission(array['purchases']);
  if v_company_id is null or auth.uid() is null then
    raise exception 'Authenticated company context required' using errcode='42501';
  end if;
  if p_idempotency_key is null or length(trim(p_idempotency_key)) < 8
     or length(p_idempotency_key) > 128 then
    raise exception 'A valid idempotency key is required' using errcode='22023';
  end if;
  if p_damaged_stock_id is null or p_quantity is null or p_quantity <= 0
     or p_quantity::text in ('NaN','Infinity','-Infinity')
     or round(p_quantity,2) <> p_quantity then
    raise exception 'Return quantity must be positive with at most 2 decimals' using errcode='22023';
  end if;
  if length(coalesce(p_note,'')) > 500 then
    raise exception 'Supplier Return note is too long' using errcode='22023';
  end if;

  v_request_hash := encode(extensions.digest(jsonb_build_object(
    'action','supplier_return_transit','damaged_stock_id',p_damaged_stock_id,
    'quantity',p_quantity,'note',nullif(trim(p_note),'')
  )::text,'sha256'),'hex');
  -- Preserve idempotent retries created by the pre-v2 dispatch RPC.
  v_legacy_request_hash := encode(extensions.digest(jsonb_build_object(
    'action','supplier_return','damaged_stock_id',p_damaged_stock_id,
    'quantity',p_quantity,'note',nullif(trim(p_note),'')
  )::text,'sha256'),'hex');
  perform pg_advisory_xact_lock(hashtextextended(
    v_company_id::text||':damaged_stock_disposition:'||trim(p_idempotency_key),0
  ));

  select d.id,d.request_hash,d.ledger_entry_group_id into v_existing_id,v_existing_hash,v_existing_group
  from public.damaged_stock_dispositions d
  where d.company_id=v_company_id and d.idempotency_key=trim(p_idempotency_key);
  if found then
    if v_existing_hash is distinct from v_request_hash
       and v_existing_hash is distinct from v_legacy_request_hash then
      raise exception 'Idempotency key was reused with a different supplier-return payload' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'disposition_id',v_existing_id,
      'ledger_entry_group_id',v_existing_group,'idempotent_replay',true,
      'legacy_review',v_existing_group is not null);
  end if;

  select * into v_damage
  from public.damaged_stock
  where id=p_damaged_stock_id and company_id=v_company_id
  for update;
  if not found then raise exception 'Damaged-stock record not found in active company' using errcode='42501'; end if;
  if v_damage.status is distinct from 'pending'
     or v_damage.disposition not in ('quarantine','partially_disposed')
     or coalesce(v_damage.qty_remaining,0) <= 0 then
    raise exception 'Damaged stock has no remaining quarantined quantity' using errcode='22023';
  end if;
  if v_damage.supplier_id is null or v_damage.source_grn_id is null
     or v_damage.source_grn_item_id is null then
    raise exception 'Supplier return requires a GRN-linked quarantine record with a supplier' using errcode='22023';
  end if;
  if p_quantity > v_damage.qty_remaining then
    raise exception 'Return quantity exceeds remaining quarantined quantity' using errcode='22023';
  end if;
  if v_damage.unit_cost::text in ('NaN','Infinity','-Infinity')
     or v_damage.landed_unit_cost::text in ('NaN','Infinity','-Infinity')
     or coalesce(v_damage.unit_cost,0) <= 0
     or coalesce(v_damage.landed_unit_cost,0) < coalesce(v_damage.unit_cost,0) then
    raise exception 'Supplier and landed unit costs are invalid; reconcile the GRN cost basis' using errcode='22023';
  end if;

  select * into v_supplier
  from public.contacts
  where id=v_damage.supplier_id and company_id=v_company_id
    and lower(coalesce(contact_type,'')) in ('supplier','both')
    and not coalesce(is_deleted,false)
  for update;
  if not found then raise exception 'Supplier not found in active company' using errcode='42501'; end if;

  select p.id into v_profile_id
  from public.profiles p
  where p.auth_user_id=auth.uid()::text and p.company_id=v_company_id
    and coalesce(p.is_active,true) and not coalesce(p.is_deleted,false)
  order by p.created_at nulls last,p.id limit 1;
  if v_profile_id is null then raise exception 'Active staff profile not found' using errcode='42501'; end if;

  v_quantity := p_quantity::numeric(18,2);
  v_supplier_amount := round(v_quantity*v_damage.unit_cost,2);
  v_inventory_value := round(v_quantity*v_damage.landed_unit_cost,2);
  v_freight_loss := v_inventory_value-v_supplier_amount;
  if v_freight_loss < 0 then
    raise exception 'Supplier return freight allocation is negative; review the GRN cost basis' using errcode='22023';
  end if;
  v_remaining := v_damage.qty_remaining-v_quantity;

  insert into public.damaged_stock_dispositions(
    id,company_id,damaged_stock_id,action,quantity,supplier_amount,
    freight_loss_amount,ledger_entry_group_id,idempotency_key,request_hash,note,created_by
  ) values (
    v_disposition_id,v_company_id,v_damage.id,'supplier_return',v_quantity,
    v_supplier_amount,v_freight_loss,null,trim(p_idempotency_key),
    v_request_hash,nullif(trim(p_note),''),v_profile_id
  );

  update public.damaged_stock
  set qty_remaining=v_remaining,
      disposition=case when v_remaining>0 then 'partially_disposed' else 'returned' end
  where id=v_damage.id and company_id=v_company_id;
  if not found then raise exception 'Quarantine quantity update failed'; end if;

  insert into public.audit_events(company_id,user_id,event_name,payload_json)
  values(v_company_id,v_profile_id,'damaged_stock_supplier_return_dispatched',jsonb_build_object(
    'damaged_stock_id',v_damage.id,'disposition_id',v_disposition_id,
    'source_grn_id',v_damage.source_grn_id,'quantity',v_quantity,
    'qty_remaining',v_remaining,'supplier_amount',v_supplier_amount,
    'freight_loss_amount',v_freight_loss,'inventory_value',v_inventory_value,
    'accounting_posted',false,'physical_transit',true
  ));

  return jsonb_build_object('success',true,'disposition_id',v_disposition_id,
    'damaged_stock_id',v_damage.id,'quantity_returned',v_quantity,
    'qty_remaining',v_remaining,'supplier_amount',v_supplier_amount,
    'freight_loss_amount',v_freight_loss,'inventory_value',v_inventory_value,
    'ledger_entry_group_id',null,'accounting_posted',false);
end;
$function$;

revoke all on function public.rpc_return_damaged_stock_to_supplier(text,uuid,numeric,text)
  from public,anon;
grant execute on function public.rpc_return_damaged_stock_to_supplier(text,uuid,numeric,text)
  to authenticated;

create or replace function public.rpc_update_damaged_supplier_return_v2(
  p_idempotency_key text,
  p_supplier_return_id uuid,
  p_action text,
  p_quantity numeric default null,
  p_amount numeric default null,
  p_reference text default null,
  p_bank_account_id uuid default null,
  p_note text default null
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_profile_id uuid;
  v_case public.damaged_stock_supplier_returns%rowtype;
  v_supplier public.contacts%rowtype;
  v_damage public.damaged_stock%rowtype;
  v_bank public.bank_accounts%rowtype;
  v_action text := lower(trim(coalesce(p_action,'')));
  v_quantity numeric(18,2) := coalesce(p_quantity,0)::numeric(18,2);
  v_amount numeric(18,2) := coalesce(p_amount,0)::numeric(18,2);
  v_supplier_amount numeric(18,2);
  v_inventory_value numeric(18,2);
  v_freight_loss numeric(18,2);
  v_shortfall numeric(18,2);
  v_group_id uuid;
  v_event_id uuid := extensions.uuid_generate_v4();
  v_hash text;
  v_existing_hash text;
  v_existing jsonb;
  v_new_status text;
  v_remaining numeric(18,2);
begin
  perform public.fn_assert_manual_permission(array['damaged_stock']);
  perform public.fn_assert_manual_permission(array['purchases']);
  if v_company_id is null or auth.uid() is null then
    raise exception 'Authenticated company context required' using errcode='42501';
  end if;
  if p_idempotency_key is null or length(trim(p_idempotency_key)) < 8
     or length(p_idempotency_key)>128 then
    raise exception 'A valid idempotency key is required' using errcode='22023';
  end if;
  if p_supplier_return_id is null then raise exception 'Supplier Return case is required' using errcode='22023'; end if;
  if v_action not in ('accepted','credit_note_confirmed','refund_recorded','offset_recorded','rejected','physical_return_received') then
    raise exception 'Unsupported Supplier Return action' using errcode='22023';
  end if;
  if v_action in ('accepted','credit_note_confirmed','rejected','physical_return_received') then
    if p_quantity is null or p_quantity<=0 or p_quantity::text in ('NaN','Infinity','-Infinity')
       or round(p_quantity,2)<>p_quantity then
      raise exception 'A positive quantity with at most 2 decimals is required' using errcode='22023';
    end if;
  elsif p_quantity is not null then
    raise exception 'Quantity is not valid for this Supplier Return action' using errcode='22023';
  end if;
  if v_action in ('credit_note_confirmed','refund_recorded','offset_recorded') then
    if p_amount is null or p_amount<=0 or p_amount::text in ('NaN','Infinity','-Infinity')
       or round(p_amount,2)<>p_amount then
      raise exception 'A positive amount with at most 2 decimals is required' using errcode='22023';
    end if;
  elsif p_amount is not null then
    raise exception 'Amount is not valid for this Supplier Return action' using errcode='22023';
  end if;
  if length(coalesce(p_reference,''))>200 or length(coalesce(p_note,''))>500 then
    raise exception 'Supplier Return reference or note is too long' using errcode='22023';
  end if;
  if v_action in ('credit_note_confirmed','offset_recorded','physical_return_received')
     and nullif(trim(p_reference),'') is null then
    raise exception 'A supporting reference is required for this action' using errcode='22023';
  end if;
  if v_action='refund_recorded' and p_bank_account_id is null then
    raise exception 'Refund bank/cash account is required' using errcode='22023';
  end if;
  if v_action<>'refund_recorded' and p_bank_account_id is not null then
    raise exception 'Bank account is only valid for a recorded supplier refund' using errcode='22023';
  end if;

  v_hash := encode(extensions.digest(jsonb_build_object(
    'supplier_return_id',p_supplier_return_id,'action',v_action,
    'quantity',p_quantity,'amount',p_amount,
    'reference',nullif(trim(p_reference),''),'bank_account_id',p_bank_account_id,
    'note',nullif(trim(p_note),'')
  )::text,'sha256'),'hex');
  perform pg_advisory_xact_lock(hashtextextended(
    v_company_id::text||':damaged_supplier_return_v2:'||trim(p_idempotency_key),0
  ));

  select jsonb_build_object(
    'event_id',e.id,'supplier_return_id',e.supplier_return_id,
    'action',e.action,'quantity',e.quantity,'amount',e.amount,
    'ledger_entry_group_id',e.ledger_entry_group_id
  ),e.request_hash
  into v_existing,v_existing_hash
  from public.damaged_stock_supplier_return_events e
  where e.company_id=v_company_id and e.idempotency_key=trim(p_idempotency_key);
  if found then
    if v_existing_hash is distinct from v_hash then
      raise exception 'Idempotency key was reused with a different Supplier Return action' using errcode='22023';
    end if;
    return coalesce(v_existing,'{}'::jsonb)||jsonb_build_object('success',true,'idempotent_replay',true);
  end if;

  select * into v_case
  from public.damaged_stock_supplier_returns r
  where r.id=p_supplier_return_id and r.company_id=v_company_id
  for update;
  if not found then raise exception 'Supplier Return case not found in active company' using errcode='42501'; end if;
  if v_case.status='legacy_review' then
    raise exception 'Historical Supplier Return is immutable and requires manual reconciliation' using errcode='22023';
  end if;

  select p.id into v_profile_id
  from public.profiles p
  where p.auth_user_id=auth.uid()::text and p.company_id=v_company_id
    and coalesce(p.is_active,true) and not coalesce(p.is_deleted,false)
  order by p.created_at nulls last,p.id limit 1;
  if v_profile_id is null then raise exception 'Active staff profile not found' using errcode='42501'; end if;

  v_new_status:=v_case.status;

  if v_action='accepted' then
    if v_case.status not in ('awaiting_supplier','accepted','credit_note_confirmed','partially_refunded','partially_offset','partially_settled','settled','rejected','rejected_return_received') then
      raise exception 'Only an active Supplier Return can be accepted' using errcode='22023';
    end if;
    if v_case.accepted_quantity+v_case.rejected_quantity+v_quantity>v_case.quantity then
      raise exception 'Accepted quantity exceeds undisposed dispatched quantity' using errcode='22023';
    end if;
    v_new_status:='accepted';
    update public.damaged_stock_supplier_returns
    set accepted_quantity=accepted_quantity+v_quantity,updated_at=now()
    where id=v_case.id and company_id=v_company_id;

  elsif v_action='credit_note_confirmed' then
    if v_case.status not in ('accepted','credit_note_confirmed','partially_refunded','partially_offset','partially_settled','settled','rejected','rejected_return_received') then
      raise exception 'Supplier acceptance is required before Credit Note confirmation' using errcode='22023';
    end if;
    if nullif(trim(p_reference),'') is null
       or v_case.accepted_quantity-v_case.credit_note_quantity<v_quantity then
      raise exception 'Credit Note quantity exceeds accepted quantity not yet credited' using errcode='22023';
    end if;
    if v_case.supplier_unit_cost::text in ('NaN','Infinity','-Infinity')
       or v_case.landed_unit_cost::text in ('NaN','Infinity','-Infinity')
       or v_case.supplier_unit_cost<=0 or v_case.landed_unit_cost<v_case.supplier_unit_cost then
      raise exception 'Supplier Return cost basis is missing or invalid; reconcile before posting' using errcode='22023';
    end if;
    -- Allocate rounded cost cumulatively so multiple partial Credit Notes
    -- reconcile exactly to the rounded carrying value of the total credited qty.
    v_supplier_amount:=round((v_case.credit_note_quantity+v_quantity)*v_case.supplier_unit_cost,2)
      -round(v_case.credit_note_quantity*v_case.supplier_unit_cost,2);
    v_inventory_value:=round((v_case.credit_note_quantity+v_quantity)*v_case.landed_unit_cost,2)
      -round(v_case.credit_note_quantity*v_case.landed_unit_cost,2);
    v_freight_loss:=v_inventory_value-v_supplier_amount;
    v_shortfall:=v_supplier_amount-v_amount;
    if v_amount>v_supplier_amount or v_shortfall<0 or v_freight_loss<0 then
      raise exception 'Credit Note amount or cost allocation is ambiguous; reconcile before posting' using errcode='22023';
    end if;

    select * into v_supplier
    from public.contacts c
    where c.id=v_case.supplier_id and c.company_id=v_company_id
      and lower(coalesce(c.contact_type,'')) in ('supplier','both')
      and not coalesce(c.is_deleted,false)
    for update;
    if not found then raise exception 'Supplier not found in active company' using errcode='42501'; end if;

    v_group_id:=extensions.uuid_generate_v4();
    insert into public.ledger(
      company_id,account_code,debit,credit,ref_id,entry_group_id,description
    ) values
      (v_company_id,'2100',v_amount,0,v_case.disposition_id,v_group_id,'Supplier Return — confirmed Credit Note / AP reduction'),
      (v_company_id,'5100',v_shortfall,0,v_case.disposition_id,v_group_id,'Supplier Return — supplier credit shortfall / damage loss'),
      (v_company_id,'5200',v_freight_loss,0,v_case.disposition_id,v_group_id,'Supplier Return — non-recoverable freight loss'),
      (v_company_id,'1200',0,v_inventory_value,v_case.disposition_id,v_group_id,'Supplier Return — accepted inventory reduction');

    update public.contacts
    set current_balance=coalesce(current_balance,0)-v_amount
    where id=v_supplier.id and company_id=v_company_id;
    if not found then raise exception 'Supplier Credit Note AP balance update failed'; end if;

    update public.damaged_stock_supplier_returns
    set credit_note_quantity=credit_note_quantity+v_quantity,
        accounted_quantity=accounted_quantity+v_quantity,
        credit_note_amount=credit_note_amount+v_amount,
        credit_note_ref=case when credit_note_ref is null then trim(p_reference)
          else credit_note_ref||', '||trim(p_reference) end,
        updated_at=now()
    where id=v_case.id and company_id=v_company_id;
    v_new_status:='credit_note_confirmed';

  elsif v_action='refund_recorded' then
    if v_case.credit_note_amount<=0
       or v_amount>v_case.credit_note_amount-v_case.credit_note_refunded_amount-v_case.offset_amount then
      raise exception 'Refund exceeds confirmed, unconsumed Credit Note entitlement' using errcode='22023';
    end if;
    select * into v_supplier
    from public.contacts c
    where c.id=v_case.supplier_id and c.company_id=v_company_id
      and lower(coalesce(c.contact_type,'')) in ('supplier','both')
      and not coalesce(c.is_deleted,false)
    for update;
    if not found then raise exception 'Supplier not found in active company' using errcode='42501'; end if;
    select * into v_bank
    from public.bank_accounts b
    where b.id=p_bank_account_id and b.company_id=v_company_id
      and b.is_active=true and b.is_deleted=false
    for update;
    if not found then raise exception 'Refund bank/cash account not found or inactive' using errcode='42501'; end if;

    v_group_id:=extensions.uuid_generate_v4();
    update public.bank_accounts set current_balance=coalesce(current_balance,0)+v_amount
    where id=v_bank.id and company_id=v_company_id;
    update public.contacts set current_balance=coalesce(current_balance,0)+v_amount
    where id=v_supplier.id and company_id=v_company_id;
    insert into public.ledger(
      company_id,account_code,debit,credit,ref_id,entry_group_id,description,bank_account_id
    ) values
      (v_company_id,'1001',v_amount,0,v_case.disposition_id,v_group_id,'Supplier Return Refund Received',v_bank.id),
      (v_company_id,'2100',0,v_amount,v_case.disposition_id,v_group_id,'Supplier Credit Note Refund Settlement',null);

    update public.damaged_stock_supplier_returns
    set refunded_amount=refunded_amount+v_amount,
        credit_note_refunded_amount=credit_note_refunded_amount+v_amount,
        updated_at=now()
    where id=v_case.id and company_id=v_company_id;
    v_new_status:=case
      when v_case.credit_note_refunded_amount+v_case.offset_amount+v_amount>=v_case.credit_note_amount then 'settled'
      else 'partially_settled' end;

  elsif v_action='offset_recorded' then
    if v_case.credit_note_amount<=0
       or v_amount>v_case.credit_note_amount-v_case.credit_note_refunded_amount-v_case.offset_amount then
      raise exception 'Offset exceeds confirmed, unconsumed Credit Note entitlement' using errcode='22023';
    end if;
    if nullif(trim(p_reference),'') is null then raise exception 'AP offset reference is required' using errcode='22023'; end if;
    select * into v_supplier
    from public.contacts c
    where c.id=v_case.supplier_id and c.company_id=v_company_id
      and lower(coalesce(c.contact_type,'')) in ('supplier','both')
      and not coalesce(c.is_deleted,false)
    for update;
    if not found then raise exception 'Supplier not found in active company' using errcode='42501'; end if;
    if coalesce(v_supplier.current_balance,0)<v_amount then
      raise exception 'Supplier has insufficient verified payable balance for this credit-note offset' using errcode='22023';
    end if;
    update public.damaged_stock_supplier_returns
    set offset_amount=offset_amount+v_amount,updated_at=now()
    where id=v_case.id and company_id=v_company_id;
    v_new_status:=case
      when v_case.credit_note_refunded_amount+v_case.offset_amount+v_amount>=v_case.credit_note_amount then 'settled'
      else 'partially_settled' end;

  elsif v_action='rejected' then
    if v_case.accepted_quantity+v_case.rejected_quantity+v_quantity>v_case.quantity then
      raise exception 'Supplier rejection quantity exceeds unaccepted dispatched quantity' using errcode='22023';
    end if;
    update public.damaged_stock_supplier_returns
    set rejected_quantity=rejected_quantity+v_quantity,updated_at=now()
    where id=v_case.id and company_id=v_company_id;
    v_new_status:='rejected';

  elsif v_action='physical_return_received' then
    if v_case.rejected_quantity-v_case.physical_return_received_quantity<v_quantity then
      raise exception 'Physical receipt quantity exceeds supplier-rejected quantity not yet received' using errcode='22023';
    end if;
    if nullif(trim(p_reference),'') is null then
      raise exception 'Physical receipt evidence reference is required' using errcode='22023';
    end if;
    select ds.* into v_damage
    from public.damaged_stock ds
    join public.damaged_stock_dispositions d
      on d.damaged_stock_id=ds.id and d.company_id=ds.company_id
    where d.id=v_case.disposition_id and ds.company_id=v_company_id
    for update of ds;
    if not found then raise exception 'Damaged-stock source record not found' using errcode='42501'; end if;
    v_remaining:=coalesce(v_damage.qty_remaining,0)+v_quantity;
    if v_remaining>v_damage.qty then
      raise exception 'Physical receipt would exceed original damaged-stock quantity' using errcode='22023';
    end if;
    update public.damaged_stock
    set qty_remaining=v_remaining,
        disposition=case when v_remaining=v_damage.qty then 'quarantine' else 'partially_disposed' end,
        status='pending'
    where id=v_damage.id and company_id=v_company_id;
    update public.damaged_stock_supplier_returns
    set physical_return_received_quantity=physical_return_received_quantity+v_quantity,
        updated_at=now()
    where id=v_case.id and company_id=v_company_id;
    v_new_status:=case when v_case.status in ('rejected','rejected_return_received') then 'rejected_return_received' else v_case.status end;
  end if;

  insert into public.damaged_stock_supplier_return_events(
    id,company_id,supplier_return_id,action,quantity,amount,reference,bank_account_id,
    ledger_entry_group_id,idempotency_key,request_hash,note,created_by
  ) values (
    v_event_id,v_company_id,v_case.id,v_action,
    case when v_action in ('accepted','credit_note_confirmed','rejected','physical_return_received') then v_quantity else 0 end,
    v_amount,nullif(trim(p_reference),''),case when v_action='refund_recorded' then p_bank_account_id end,
    v_group_id,trim(p_idempotency_key),v_hash,nullif(trim(p_note),''),v_profile_id
  );

  update public.damaged_stock_supplier_returns
  set status=v_new_status,updated_at=now()
  where id=v_case.id and company_id=v_company_id;

  insert into public.audit_events(company_id,user_id,event_name,payload_json)
  values(v_company_id,v_profile_id,'damaged_supplier_return_'||v_action,jsonb_build_object(
    'supplier_return_id',v_case.id,'disposition_id',v_case.disposition_id,
    'status',v_new_status,'quantity',v_quantity,'amount',v_amount,
    'reference',nullif(trim(p_reference),''),'ledger_entry_group_id',v_group_id
  ));

  return jsonb_build_object('success',true,'supplier_return_id',v_case.id,
    'status',v_new_status,'quantity',case when v_action in ('accepted','credit_note_confirmed','rejected','physical_return_received') then v_quantity else 0 end,
    'amount',v_amount,'ledger_entry_group_id',v_group_id);
end;
$function$;

revoke all on function public.rpc_update_damaged_supplier_return_v2(text,uuid,text,numeric,numeric,text,uuid,text)
  from public,anon;
grant execute on function public.rpc_update_damaged_supplier_return_v2(text,uuid,text,numeric,numeric,text,uuid,text)
  to authenticated;

-- Make the new v2 RPC and quantity columns visible to PostgREST clients.
notify pgrst, 'reload schema';
