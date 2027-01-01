-- Canonicalize Supplier Return physical receipt lock order.
-- Damaged Stock is locked before Supplier Return Case, matching dispatch/resale.
-- The discovery lookup is deliberately unlocked and revalidated after both locks.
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
  v_locked_disposition_id uuid;
  v_locked_damaged_stock_id uuid;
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

  -- Physical receipt shares Damaged Stock with dispatch/resale/GRN paths.
  -- Use an unlocked, tenant-scoped lookup only to discover the first lock target;
  -- all linkage is revalidated after both authoritative row locks are held.
  if v_action='physical_return_received' then
    select r.disposition_id,d.damaged_stock_id
      into v_locked_disposition_id,v_locked_damaged_stock_id
    from public.damaged_stock_supplier_returns r
    join public.damaged_stock_dispositions d
      on d.id=r.disposition_id and d.company_id=r.company_id
    where r.id=p_supplier_return_id and r.company_id=v_company_id;

    if not found or v_locked_disposition_id is null or v_locked_damaged_stock_id is null then
      raise exception 'Supplier Return damaged-stock linkage not found in active company' using errcode='42501';
    end if;

    select * into v_damage
    from public.damaged_stock ds
    where ds.id=v_locked_damaged_stock_id and ds.company_id=v_company_id
    for update;
    if not found then raise exception 'Damaged-stock source record not found' using errcode='42501'; end if;
  end if;

  select * into v_case
  from public.damaged_stock_supplier_returns r
  where r.id=p_supplier_return_id and r.company_id=v_company_id
  for update;
  if not found then raise exception 'Supplier Return case not found in active company' using errcode='42501'; end if;

  if v_action='physical_return_received' then
    -- Revalidate the unlocked lookup after the canonical Damaged Stock -> Case locks.
    if v_case.disposition_id is distinct from v_locked_disposition_id
       or not exists (
         select 1
         from public.damaged_stock_dispositions d
         where d.id=v_case.disposition_id
           and d.company_id=v_company_id
           and d.damaged_stock_id=v_locked_damaged_stock_id
       )
       or v_damage.id is distinct from v_locked_damaged_stock_id then
      raise exception 'Supplier Return damaged-stock linkage changed; retry the action' using errcode='40001';
    end if;
  end if;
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
    -- v_damage was locked before v_case and the relationship revalidated above.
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
