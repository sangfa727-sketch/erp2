-- Supplier Return settlement lifecycle for damaged-stock dispositions.
-- The original return posting remains atomic; this layer tracks supplier acceptance,
-- credit-note settlement, refunds, offsets, and supplier rejection/reversal.

create table if not exists public.damaged_stock_supplier_returns (
  id uuid primary key default extensions.uuid_generate_v4(),
  company_id uuid not null,
  disposition_id uuid not null references public.damaged_stock_dispositions(id) on delete cascade,
  supplier_id uuid not null references public.contacts(id) on delete restrict,
  source_grn_id uuid,
  quantity numeric(18,2) not null check (quantity > 0),
  supplier_amount numeric(18,2) not null check (supplier_amount >= 0),
  freight_loss_amount numeric(18,2) not null check (freight_loss_amount >= 0),
  inventory_value numeric(18,2) not null check (inventory_value >= 0),
  status text not null default 'awaiting_supplier'
    check (status in ('awaiting_supplier','accepted','credit_note_confirmed',
      'partially_refunded','partially_offset','partially_settled','refunded','offset','settled','rejected','legacy_review')),
  credit_note_ref text,
  credit_note_amount numeric(18,2) not null default 0 check (credit_note_amount >= 0 and credit_note_amount <= supplier_amount),
  refunded_amount numeric(18,2) not null default 0 check (refunded_amount >= 0),
  credit_note_refunded_amount numeric(18,2) not null default 0 check (credit_note_refunded_amount >= 0 and credit_note_refunded_amount <= refunded_amount),
  offset_amount numeric(18,2) not null default 0 check (offset_amount >= 0),
  created_by uuid not null references public.profiles(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  note text,
  unique(company_id, disposition_id),
  check (refunded_amount + offset_amount <= supplier_amount),
  check (credit_note_refunded_amount + offset_amount <= credit_note_amount),
  check (credit_note_amount + refunded_amount - credit_note_refunded_amount <= supplier_amount),
  check (inventory_value = supplier_amount + freight_loss_amount)
);

create index if not exists damaged_stock_supplier_returns_company_status_idx
  on public.damaged_stock_supplier_returns(company_id, status, created_at desc);

alter table public.damaged_stock_supplier_returns enable row level security;
revoke all on table public.damaged_stock_supplier_returns from public, anon, authenticated;
drop policy if exists damaged_stock_supplier_returns_company_read
  on public.damaged_stock_supplier_returns;
create policy damaged_stock_supplier_returns_company_read
  on public.damaged_stock_supplier_returns for select to authenticated
  using (company_id = public.current_company_id()
    and public.fn_has_manual_permission(array['damaged_stock']::text[]));
grant select on public.damaged_stock_supplier_returns to authenticated;

create table if not exists public.damaged_stock_supplier_return_events (
  id uuid primary key default extensions.uuid_generate_v4(),
  company_id uuid not null,
  supplier_return_id uuid not null references public.damaged_stock_supplier_returns(id) on delete cascade,
  action text not null check (action in
    ('accepted','credit_note_confirmed','refund_recorded','offset_recorded','rejected')),
  amount numeric(18,2) not null default 0 check (amount >= 0),
  reference text,
  bank_account_id uuid references public.bank_accounts(id) on delete restrict,
  ledger_entry_group_id uuid,
  idempotency_key text not null,
  request_hash text not null,
  note text,
  created_by uuid not null references public.profiles(id) on delete restrict,
  created_at timestamptz not null default now(),
  unique(company_id, idempotency_key)
);
create index if not exists damaged_stock_supplier_return_events_case_idx
  on public.damaged_stock_supplier_return_events(company_id, supplier_return_id, created_at);

alter table public.damaged_stock_supplier_return_events enable row level security;
revoke all on table public.damaged_stock_supplier_return_events from public, anon, authenticated;
drop policy if exists damaged_stock_supplier_return_events_company_read
  on public.damaged_stock_supplier_return_events;
create policy damaged_stock_supplier_return_events_company_read
  on public.damaged_stock_supplier_return_events for select to authenticated
  using (company_id = public.current_company_id()
    and public.fn_has_manual_permission(array['damaged_stock']::text[]));
grant select on public.damaged_stock_supplier_return_events to authenticated;

create or replace function public.fn_create_damaged_supplier_return_case()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_supplier_id uuid;
  v_source_grn_id uuid;
  v_created_by uuid;
begin
  if new.action <> 'supplier_return' then
    return new;
  end if;

  select ds.supplier_id, ds.source_grn_id
    into v_supplier_id, v_source_grn_id
  from public.damaged_stock ds
  where ds.id = new.damaged_stock_id
    and ds.company_id = new.company_id;

  if v_supplier_id is null then
    raise exception 'Supplier Return case requires a linked supplier';
  end if;

  v_created_by := new.created_by;
  insert into public.damaged_stock_supplier_returns(
    company_id, disposition_id, supplier_id, source_grn_id,
    quantity, supplier_amount, freight_loss_amount, inventory_value,
    created_by, note
  ) values (
    new.company_id, new.id, v_supplier_id, v_source_grn_id,
    new.quantity, new.supplier_amount, new.freight_loss_amount,
    new.supplier_amount + new.freight_loss_amount,
    v_created_by, new.note
  )
  on conflict (company_id, disposition_id) do nothing;

  return new;
end;
$function$;

drop trigger if exists trg_create_damaged_supplier_return_case
  on public.damaged_stock_dispositions;
create trigger trg_create_damaged_supplier_return_case
after insert on public.damaged_stock_dispositions
for each row
when (new.action = 'supplier_return')
execute function public.fn_create_damaged_supplier_return_case();

-- Backfill historic supplier returns as legacy_review; their settlement state is unknown.
insert into public.damaged_stock_supplier_returns(
  company_id, disposition_id, supplier_id, source_grn_id,
  quantity, supplier_amount, freight_loss_amount, inventory_value,
  status, created_by, note
)
select d.company_id, d.id, ds.supplier_id, ds.source_grn_id,
       d.quantity, d.supplier_amount, d.freight_loss_amount,
       d.supplier_amount + d.freight_loss_amount,
       'legacy_review', d.created_by, d.note
from public.damaged_stock_dispositions d
join public.damaged_stock ds
  on ds.id = d.damaged_stock_id and ds.company_id = d.company_id
where d.action = 'supplier_return'
  and ds.supplier_id is not null
on conflict (company_id, disposition_id) do nothing;

create or replace function public.rpc_update_damaged_supplier_return_v1(
  p_idempotency_key text,
  p_supplier_return_id uuid,
  p_action text,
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
  v_amount numeric(18,2) := coalesce(p_amount,0)::numeric(18,2);
  v_remaining numeric(18,2);
  v_group_id uuid;
  v_event_id uuid := extensions.uuid_generate_v4();
  v_hash text;
  v_existing_hash text;
  v_existing jsonb;
  v_new_status text;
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
  if p_supplier_return_id is null then
    raise exception 'Supplier Return case is required' using errcode='22023';
  end if;
  if v_action not in ('accepted','credit_note_confirmed','refund_recorded','offset_recorded','rejected') then
    raise exception 'Unsupported Supplier Return action' using errcode='22023';
  end if;
  if v_action in ('accepted','rejected') and p_amount is not null then
    raise exception 'This Supplier Return action does not accept an amount' using errcode='22023';
  end if;
  if p_amount is not null and (p_amount::text in ('NaN','Infinity','-Infinity') or p_amount < 0 or round(p_amount,2) <> p_amount) then
    raise exception 'Settlement amount must be finite, non-negative, and have at most 2 decimals' using errcode='22023';
  end if;
  if length(coalesce(p_reference,'')) > 200 or length(coalesce(p_note,'')) > 500 then
    raise exception 'Supplier Return reference or note is too long' using errcode='22023';
  end if;
  if v_action <> 'refund_recorded' and p_bank_account_id is not null then
    raise exception 'Bank account is only valid for a recorded supplier refund' using errcode='22023';
  end if;

  v_hash := encode(extensions.digest(jsonb_build_object(
    'supplier_return_id',p_supplier_return_id,'action',v_action,'amount',p_amount,
    'reference',nullif(trim(p_reference),''),'bank_account_id',p_bank_account_id,
    'note',nullif(trim(p_note),'')
  )::text,'sha256'),'hex');
  perform pg_advisory_xact_lock(hashtextextended(
    v_company_id::text || ':damaged_supplier_return:' || trim(p_idempotency_key),0
  ));

  select jsonb_build_object(
    'event_id',e.id,'supplier_return_id',e.supplier_return_id,
    'action',e.action,'ledger_entry_group_id',e.ledger_entry_group_id
  ), e.request_hash
    into v_existing, v_existing_hash
  from public.damaged_stock_supplier_return_events e
  where e.company_id=v_company_id and e.idempotency_key=trim(p_idempotency_key);
  if found then
    if v_existing_hash is distinct from v_hash then
      raise exception 'Idempotency key was reused with a different Supplier Return action' using errcode='22023';
    end if;
    return coalesce(v_existing,'{}'::jsonb) || jsonb_build_object('success',true,'idempotent_replay',true);
  end if;

  select * into v_case
  from public.damaged_stock_supplier_returns r
  where r.id=p_supplier_return_id and r.company_id=v_company_id
  for update;
  if not found then
    raise exception 'Supplier Return case not found in active company' using errcode='42501';
  end if;

  select p.id into v_profile_id
  from public.profiles p
  where p.auth_user_id=auth.uid()::text and p.company_id=v_company_id
    and coalesce(p.is_active,true) and not coalesce(p.is_deleted,false)
  order by p.created_at nulls last,p.id limit 1;
  if v_profile_id is null then
    raise exception 'Active staff profile not found' using errcode='42501';
  end if;

  v_new_status := v_case.status;
  v_group_id := null;

  if v_action = 'accepted' then
    if v_case.status <> 'awaiting_supplier' then
      raise exception 'Only an awaiting Supplier Return can be marked accepted' using errcode='22023';
    end if;
    v_new_status := 'accepted';

  elsif v_action = 'credit_note_confirmed' then
    if v_case.status not in ('accepted','credit_note_confirmed','partially_refunded','partially_offset','partially_settled') then
      raise exception 'Supplier must accept the return before a Credit Note is confirmed' using errcode='22023';
    end if;
    if nullif(trim(p_reference),'') is null or v_amount <= 0
       or v_amount > v_case.supplier_amount - v_case.credit_note_amount - (v_case.refunded_amount - v_case.credit_note_refunded_amount) then
      raise exception 'A valid partial/full Credit Note amount and reference are required' using errcode='22023';
    end if;
    update public.damaged_stock_supplier_returns
    set credit_note_ref=case when credit_note_ref is null then trim(p_reference)
        else credit_note_ref || ', ' || trim(p_reference) end,
        credit_note_amount=credit_note_amount+v_amount,
        status='credit_note_confirmed',updated_at=now()
    where id=v_case.id and company_id=v_company_id;
    v_new_status := 'credit_note_confirmed';

  elsif v_action = 'refund_recorded' then
    if v_case.status not in ('accepted','credit_note_confirmed','partially_refunded','partially_offset','partially_settled') then
      raise exception 'Supplier must accept the return before a refund is recorded' using errcode='22023';
    end if;
    if v_amount <= 0 or v_amount > v_case.supplier_amount - v_case.refunded_amount - v_case.offset_amount then
      raise exception 'Refund amount exceeds the unsettled Supplier Return credit' using errcode='22023';
    end if;
    if p_bank_account_id is null then
      raise exception 'Refund bank/cash account is required' using errcode='22023';
    end if;

    -- Match AP payment lock order: Supplier first, then Bank Account.
    select * into v_supplier
    from public.contacts c
    where c.id=v_case.supplier_id and c.company_id=v_company_id
      and not coalesce(c.is_deleted,false)
    for update;
    if not found then raise exception 'Supplier not found in active company' using errcode='42501'; end if;

    select * into v_bank
    from public.bank_accounts b
    where b.id=p_bank_account_id and b.company_id=v_company_id
      and b.is_active=true and b.is_deleted=false
    for update;
    if not found then
      raise exception 'Refund bank/cash account not found or inactive' using errcode='42501';
    end if;

    v_group_id := extensions.uuid_generate_v4();
    update public.bank_accounts
    set current_balance=coalesce(current_balance,0)+v_amount
    where id=v_bank.id and company_id=v_company_id;
    if not found then raise exception 'Supplier refund bank balance update failed'; end if;

    update public.contacts
    set current_balance=coalesce(current_balance,0)+v_amount
    where id=v_supplier.id and company_id=v_company_id;
    if not found then raise exception 'Supplier refund balance update failed'; end if;

    insert into public.ledger(
      company_id,account_code,debit,credit,ref_id,entry_group_id,
      description,bank_account_id
    ) values
    (v_company_id,'1001',v_amount,0,v_case.disposition_id,v_group_id,
      'Supplier Return Refund Received',v_bank.id),
    (v_company_id,'2100',0,v_amount,v_case.disposition_id,v_group_id,
      'Supplier Return Credit Settled',null);

    update public.damaged_stock_supplier_returns
    set refunded_amount=refunded_amount+v_amount,
        credit_note_refunded_amount=credit_note_refunded_amount+
          least(v_amount,greatest(credit_note_amount-credit_note_refunded_amount-offset_amount,0)),
        status=case
          when refunded_amount+v_amount+offset_amount >= supplier_amount then
            case when offset_amount > 0 then 'settled' else 'refunded' end
          when credit_note_amount > credit_note_refunded_amount+
            least(v_amount,greatest(credit_note_amount-credit_note_refunded_amount-offset_amount,0))+offset_amount then 'credit_note_confirmed'
          when credit_note_amount > 0 then 'partially_settled'
          when offset_amount > 0 then 'partially_settled'
          else 'partially_refunded'
        end,
        updated_at=now()
    where id=v_case.id and company_id=v_company_id
    returning status into v_new_status;

  elsif v_action = 'offset_recorded' then
    if v_case.status not in ('credit_note_confirmed','partially_offset','partially_refunded','partially_settled') then
      raise exception 'A confirmed Supplier Credit Note is required before offset' using errcode='22023';
    end if;
    if v_case.credit_note_amount <= 0 or v_amount <= 0
       or v_amount > v_case.credit_note_amount-v_case.credit_note_refunded_amount-v_case.offset_amount then
      raise exception 'Offset amount exceeds the unsettled Supplier Return credit' using errcode='22023';
    end if;
    if nullif(trim(p_reference),'') is null then
      raise exception 'Offset invoice/reference is required' using errcode='22023';
    end if;
    select * into v_supplier
    from public.contacts c
    where c.id=v_case.supplier_id and c.company_id=v_company_id
      and not coalesce(c.is_deleted,false)
    for update;
    if not found then raise exception 'Supplier not found in active company' using errcode='42501'; end if;
    if coalesce(v_supplier.current_balance,0) < v_amount then
      raise exception 'Supplier has insufficient verified payable balance for this credit-note offset' using errcode='22023';
    end if;
    update public.damaged_stock_supplier_returns
    set offset_amount=offset_amount+v_amount,
        status=case
          when refunded_amount+offset_amount+v_amount >= supplier_amount then
            case when refunded_amount > 0 then 'settled' else 'offset' end
          when credit_note_amount > credit_note_refunded_amount+offset_amount+v_amount then 'credit_note_confirmed'
          when credit_note_amount > 0 then 'partially_settled'
          when refunded_amount > 0 then 'partially_settled'
          else 'partially_offset'
        end,
        updated_at=now()
    where id=v_case.id and company_id=v_company_id
    returning status into v_new_status;

  elsif v_action = 'rejected' then
    if v_case.status <> 'awaiting_supplier' then
      raise exception 'Only an unaccepted Supplier Return can be rejected and reversed' using errcode='22023';
    end if;

    select * into v_damage
    from public.damaged_stock ds
    where ds.id=(select d.damaged_stock_id from public.damaged_stock_dispositions d
                 where d.id=v_case.disposition_id and d.company_id=v_company_id)
      and ds.company_id=v_company_id
    for update;
    if not found then raise exception 'Damaged-stock source record not found' using errcode='42501'; end if;
    if v_damage.status is distinct from 'pending'
       or v_damage.disposition not in ('returned','partially_disposed','disposed') then
      raise exception 'Damaged-stock state changed; reconcile before rejecting this Supplier Return' using errcode='22023';
    end if;

    select * into v_supplier
    from public.contacts c
    where c.id=v_case.supplier_id and c.company_id=v_company_id
      and not coalesce(c.is_deleted,false)
    for update;
    if not found then raise exception 'Supplier not found in active company' using errcode='42501'; end if;

    select d.ledger_entry_group_id into v_group_id
    from public.damaged_stock_dispositions d
    where d.id=v_case.disposition_id and d.company_id=v_company_id;
    if v_group_id is null or not exists (
      select 1 from public.ledger l
      where l.company_id=v_company_id and l.entry_group_id=v_group_id
    ) then
      raise exception 'Original Supplier Return ledger group is missing; reconcile before rejection' using errcode='22023';
    end if;
    if exists (
      select 1 from public.ledger l
      where l.company_id=v_company_id and l.reversal_of_entry_group_id=v_group_id
    ) then
      raise exception 'Original Supplier Return ledger group has already been reversed' using errcode='22023';
    end if;
    if exists (
      select 1 from public.ledger l
      where l.company_id=v_company_id and l.entry_group_id=v_group_id
      group by l.entry_group_id
      having abs(sum(l.debit)-sum(l.credit)) > 0.01
    ) then
      raise exception 'Original Supplier Return ledger group is unbalanced; reconcile before rejection' using errcode='22023';
    end if;

    v_group_id := extensions.uuid_generate_v4();
    insert into public.ledger(
      company_id,account_code,debit,credit,ref_id,entry_group_id,
      description,reversal_of_entry_group_id,reversal_reason,bank_account_id
    )
    select l.company_id,l.account_code,l.credit,l.debit,
      v_case.disposition_id,v_group_id,'Supplier Return Rejected — '||coalesce(l.description,''),
      d.ledger_entry_group_id,'Supplier rejected the physical return',l.bank_account_id
    from public.ledger l
    join public.damaged_stock_dispositions d
      on d.id=v_case.disposition_id and d.company_id=l.company_id
    where l.company_id=v_company_id and l.entry_group_id=d.ledger_entry_group_id;

    update public.contacts
    set current_balance=coalesce(current_balance,0)+v_case.supplier_amount
    where id=v_supplier.id and company_id=v_company_id;

    v_remaining := coalesce(v_damage.qty_remaining,0)+v_case.quantity;
    if v_remaining > v_damage.qty then
      raise exception 'Supplier Return rejection would exceed original quarantined quantity' using errcode='22023';
    end if;
    update public.damaged_stock
    set qty_remaining=v_remaining,
        disposition=case when v_remaining=v_damage.qty then 'quarantine' else 'partially_disposed' end,
        status='pending'
    where id=v_damage.id and company_id=v_company_id;

    v_new_status := 'rejected';
  end if;

  insert into public.damaged_stock_supplier_return_events(
    id,company_id,supplier_return_id,action,amount,reference,bank_account_id,
    ledger_entry_group_id,idempotency_key,request_hash,note,created_by
  ) values (
    v_event_id,v_company_id,v_case.id,v_action,v_amount,
    nullif(trim(p_reference),''),case when v_action='refund_recorded' then p_bank_account_id end,
    v_group_id,trim(p_idempotency_key),v_hash,nullif(trim(p_note),''),v_profile_id
  );

  if v_action not in ('refund_recorded','offset_recorded') then
    update public.damaged_stock_supplier_returns
    set status=v_new_status,
        updated_at=now()
    where id=v_case.id and company_id=v_company_id;
  end if;

  insert into public.audit_events(company_id,user_id,event_name,payload_json)
  values(v_company_id,v_profile_id,'damaged_supplier_return_'||v_action,jsonb_build_object(
    'supplier_return_id',v_case.id,'disposition_id',v_case.disposition_id,
    'status',v_new_status,'amount',v_amount,'reference',nullif(trim(p_reference),''),
    'ledger_entry_group_id',v_group_id
  ));

  return jsonb_build_object('success',true,'supplier_return_id',v_case.id,
    'status',v_new_status,'amount',v_amount,'ledger_entry_group_id',v_group_id);
end;
$function$;

revoke all on function public.fn_create_damaged_supplier_return_case() from public, anon, authenticated;
revoke all on function public.rpc_update_damaged_supplier_return_v1(text,uuid,text,numeric,text,uuid,text)
  from public, anon;
grant execute on function public.rpc_update_damaged_supplier_return_v1(text,uuid,text,numeric,text,uuid,text)
  to authenticated;
