-- PR #20: unify Purchase Order receipt with GRN and prevent duplicate stock posting.
-- PO-linked receipts are serialized on the purchase row. Each GRN posts stock
-- and its proportional Inventory/AP/Cash ledger batch exactly once.

alter table public.purchase_items
  add column if not exists received_qty numeric not null default 0;

alter table public.purchases
  add column if not exists prepaid_amount numeric not null default 0;

alter table public.purchase_items
  drop constraint if exists purchase_items_received_qty_bounds;

alter table public.purchase_items
  add constraint purchase_items_received_qty_bounds
  check (
    received_qty >= 0
    and received_qty <= qty
    and received_qty::text not in ('NaN', 'Infinity', '-Infinity')
  );

-- Legacy purchases already marked fully received predate GRN-linked counters.
-- The currently deployed guard rejects every update to received PO lines, so
-- disable only that guard while this narrowly-scoped migration backfill runs.
-- The migration executes transactionally; a failure rolls back the trigger state.
alter table public.purchase_items
  disable trigger trg_guard_received_purchase_item;

update public.purchase_items pi
set received_qty = pi.qty
from public.purchases p
where p.id = pi.purchase_id
  and p.is_received = true
  and coalesce(pi.received_qty, 0) = 0;

alter table public.purchase_items
  enable trigger trg_guard_received_purchase_item;

alter table public.grn_items
  add column if not exists purchase_item_id uuid;

alter table public.grn
  add column if not exists ledger_entry_group_id uuid,
  add column if not exists accounting_total numeric not null default 0,
  add column if not exists accounting_paid numeric not null default 0;

do $migration$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.grn_items'::regclass
      and conname = 'grn_items_purchase_item_id_fkey'
  ) then
    alter table public.grn_items
      add constraint grn_items_purchase_item_id_fkey
      foreign key (purchase_item_id) references public.purchase_items(id)
      on delete restrict;
  end if;
end;
$migration$;

do $migration$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.grn'::regclass
      and conname = 'grn_purchase_id_fkey'
  ) then
    alter table public.grn
      add constraint grn_purchase_id_fkey
      foreign key (purchase_id) references public.purchases(id)
      on delete restrict;
  end if;
end;
$migration$;

create index if not exists idx_purchase_items_purchase_received
  on public.purchase_items(purchase_id, received_qty);

create index if not exists idx_grn_company_purchase
  on public.grn(company_id, purchase_id)
  where purchase_id is not null;

create index if not exists idx_grn_items_purchase_item
  on public.grn_items(purchase_item_id)
  where purchase_item_id is not null;

-- Keep a tombstone after a GRN reversal so a delayed retry cannot recreate the
-- deleted receipt with the same idempotency number.
create table if not exists public.grn_receipt_tombstones (
  company_id uuid not null,
  grn_no text not null,
  request_hash text,
  deleted_at timestamptz not null default now(),
  deleted_by uuid,
  primary key (company_id, grn_no)
);
alter table public.grn_receipt_tombstones enable row level security;
revoke all on table public.grn_receipt_tombstones from public, anon, authenticated;


-- Preserve the exact cost/quantity basis so a partial GRN reversal cannot
-- silently leave weighted-average product costs inflated or stale.
create table if not exists public.grn_product_cost_snapshots (
  company_id uuid not null,
  grn_id uuid not null references public.grn(id) on delete cascade,
  product_id uuid not null references public.products(id) on delete restrict,
  previous_stock_qty numeric not null,
  previous_base_cost numeric not null,
  previous_landing_cost numeric not null,
  resulting_stock_qty numeric not null,
  resulting_base_cost numeric not null,
  resulting_landing_cost numeric not null,
  primary key (grn_id, product_id)
);
alter table public.grn_product_cost_snapshots enable row level security;
revoke all on table public.grn_product_cost_snapshots from public, anon, authenticated;

-- Once any part of a PO has been received, its commercial terms are immutable.
-- The final false -> true transition is allowed only after every line is full.
create or replace function public.rpc_save_purchase_draft_v2(
  p_purchase_id uuid,
  p_supplier_id uuid,
  p_items jsonb,
  p_amount_paid numeric default 0
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid;
  v_purchase public.purchases%rowtype;
  v_item jsonb;
  v_product_id uuid;
  v_qty numeric;
  v_unit_price numeric;
  v_product_name text;
  v_unit text;
  v_items_total numeric := 0;
  v_resolved_items jsonb := '[]'::jsonb;
  v_new_products boolean := false;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  v_company_id := public.current_company_id();
  if v_company_id is null then
    raise exception 'Active company context required' using errcode = '42501';
  end if;
  perform public.fn_assert_manual_permission(array['purchases']);

  if p_items is null or jsonb_typeof(p_items) <> 'array'
     or jsonb_array_length(p_items) < 1 or jsonb_array_length(p_items) > 500 then
    raise exception 'Purchase must contain between 1 and 500 items';
  end if;
  if p_amount_paid is null or p_amount_paid < 0
     or p_amount_paid::text in ('NaN', 'Infinity', '-Infinity') then
    raise exception 'Purchase prepayment is invalid';
  end if;
  if p_supplier_id is not null and not exists (
    select 1 from public.contacts c
    where c.id = p_supplier_id and c.company_id = v_company_id
      and lower(coalesce(c.contact_type, '')) = 'supplier'
      and coalesce(c.is_deleted, false) = false
  ) then
    raise exception 'Supplier does not belong to the active company';
  end if;

  select exists (
    select 1 from jsonb_array_elements(p_items) item
    where nullif(trim(coalesce(item->>'product_id', '')), '') is null
      and nullif(trim(coalesce(item->>'new_name', item->>'newName', '')), '') is not null
  ) into v_new_products;
  if v_new_products then perform public.fn_assert_manual_permission(array['products']); end if;

  for v_item in select value from jsonb_array_elements(p_items)
  loop
    v_qty := nullif(trim(coalesce(v_item->>'qty', '')), '')::numeric;
    v_unit_price := nullif(trim(coalesce(v_item->>'unit_price', '')), '')::numeric;
    if v_qty is null or v_qty <= 0 or v_qty::text in ('NaN', 'Infinity', '-Infinity') then
      raise exception 'Purchase item quantity must be a positive finite number';
    end if;
    if v_unit_price is null or v_unit_price < 0
       or v_unit_price::text in ('NaN', 'Infinity', '-Infinity') then
      raise exception 'Purchase item unit price must be a non-negative finite number';
    end if;

    if nullif(trim(coalesce(v_item->>'product_id', '')), '') is not null then
      v_product_id := (v_item->>'product_id')::uuid;
    else
      v_product_name := nullif(trim(coalesce(v_item->>'new_name', v_item->>'newName', '')), '');
      if v_product_name is null then
        raise exception 'Each purchase item requires an existing product or a new product name';
      end if;
      v_unit := coalesce(nullif(trim(v_item->>'unit'), ''), 'ခု');
      insert into public.products(company_id, name, base_cost, selling_price, stock_qty, reorder_level, unit)
      values(v_company_id, v_product_name, v_unit_price, v_unit_price, 0, 5, v_unit)
      returning id into v_product_id;
    end if;

    if not exists (
      select 1 from public.products p
      where p.id = v_product_id and p.company_id = v_company_id
        and coalesce(p.is_deleted, false) = false
    ) then
      raise exception 'Purchase product does not belong to the active company or is deleted';
    end if;
    v_items_total := v_items_total + (v_qty * v_unit_price);
    v_resolved_items := v_resolved_items || jsonb_build_array(jsonb_build_object(
      'product_id', v_product_id, 'qty', v_qty, 'unit_price', v_unit_price
    ));
  end loop;

  if p_purchase_id is null then
    insert into public.purchases(
      company_id, supplier_id, items_total, amount_paid, prepaid_amount, is_received
    ) values(
      v_company_id, p_supplier_id, v_items_total, p_amount_paid, p_amount_paid, false
    ) returning * into v_purchase;
  else
    select * into v_purchase
    from public.purchases p
    where p.id = p_purchase_id and p.company_id = v_company_id
    for update;
    if not found then raise exception 'Purchase not found in active company'; end if;
    if coalesce(v_purchase.is_received, false) then
      raise exception 'Received purchase cannot be modified';
    end if;
    if exists (
      select 1 from public.ap_payments ap
      where ap.purchase_id = p_purchase_id and ap.company_id = v_company_id
    ) then
      raise exception 'Purchase with AP payments cannot be edited; reverse payments first';
    end if;
    if p_amount_paid > v_items_total + coalesce(v_purchase.transport_fee, 0) then
      raise exception 'Prepayment cannot exceed purchase total';
    end if;
    update public.purchases
    set supplier_id = p_supplier_id,
        items_total = v_items_total,
        amount_paid = p_amount_paid,
        prepaid_amount = p_amount_paid
    where id = p_purchase_id and company_id = v_company_id
    returning * into v_purchase;
    delete from public.purchase_items where purchase_id = p_purchase_id;
  end if;

  -- Lock products only after the PO row: GRN uses the same PO -> product order.
  perform p.id
  from public.products p
  where p.id in (select (item->>'product_id')::uuid from jsonb_array_elements(v_resolved_items) item)
  order by p.id for key share;

  if p_amount_paid > coalesce(v_purchase.grand_total, v_items_total + coalesce(v_purchase.transport_fee, 0)) then
    raise exception 'Prepayment cannot exceed purchase total';
  end if;

  insert into public.purchase_items(purchase_id, product_id, qty, unit_price)
  select v_purchase.id, (item->>'product_id')::uuid,
         (item->>'qty')::numeric, (item->>'unit_price')::numeric
  from jsonb_array_elements(v_resolved_items) item;

  return jsonb_build_object(
    'success', true,
    'purchase_id', v_purchase.id,
    'po_no', v_purchase.po_no,
    'items_total', v_items_total,
    'grand_total', v_items_total + coalesce(v_purchase.transport_fee, 0),
    'amount_paid', p_amount_paid,
    'prepaid_amount', p_amount_paid,
    'is_received', false
  );
end;
$function$;

create or replace function public.fn_guard_received_purchase()
returns trigger
language plpgsql
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_has_receipt boolean := false;
  v_all_received boolean := false;
  v_profile_id uuid;
begin
  if tg_op = 'DELETE' then
    if coalesce(old.is_received, false) or old.ledger_entry_group_id is not null or exists (
      select 1 from public.purchase_items pi
      where pi.purchase_id = old.id and coalesce(pi.received_qty, 0) > 0
    ) then
      raise exception 'Purchase with received goods cannot be deleted';
    end if;
    return old;
  end if;

  if tg_op = 'UPDATE' then
    if coalesce(old.is_received, false) then
    -- grand_total is GENERATED ALWAYS and PostgreSQL exposes NEW.grand_total as NULL
    -- in BEFORE triggers. Exclude it from row comparisons and validate against OLD.
      -- One-time legacy backfill: derive original prepayment from the paid total
      -- less AP payments already recorded for this PO.
      if new.amount_paid is not distinct from old.amount_paid
         and new.prepaid_amount is distinct from old.prepaid_amount
         and new.prepaid_amount is not distinct from greatest(
           0,
           coalesce(old.amount_paid, 0) - coalesce((
             select sum(ap.amount) from public.ap_payments ap
             where ap.purchase_id = old.id and ap.company_id = new.company_id
           ), 0)
         )
         and (to_jsonb(new) - 'prepaid_amount' - 'grand_total') is not distinct from (to_jsonb(old) - 'prepaid_amount' - 'grand_total') then
        return new;
      end if;

      -- AP payment RPC inserts its payment row first, then updates only amount_paid.
      if (to_jsonb(new) - 'amount_paid' - 'grand_total') is distinct from (to_jsonb(old) - 'amount_paid' - 'grand_total')
         or new.amount_paid is distinct from (
           coalesce(new.prepaid_amount, 0) + coalesce((
             select sum(ap.amount)
             from public.ap_payments ap
             where ap.purchase_id = old.id and ap.company_id = new.company_id
           ), 0)
         )
         or coalesce(new.amount_paid, 0) > coalesce(old.grand_total, 0) then
        raise exception 'Received purchase commercial terms are immutable; only reconciled AP payments may update amount_paid';
      end if;
      return new;
    end if;

    select
      coalesce(bool_or(coalesce(pi.received_qty, 0) > 0), false),
      coalesce(bool_and(pi.received_qty = pi.qty), false)
    into v_has_receipt, v_all_received
    from public.purchase_items pi
    where pi.purchase_id = old.id;

    if v_has_receipt and not coalesce(new.is_received, false) then
      -- A linked GRN may write the aggregate ledger group; an AP payment may
      -- increase amount_paid only when the payment row proves the exact delta.
      if (to_jsonb(new) - 'ledger_entry_group_id' - 'amount_paid' - 'grand_total')
         is distinct from (to_jsonb(old) - 'ledger_entry_group_id' - 'amount_paid' - 'grand_total')
         or new.ledger_entry_group_id is null
         or new.amount_paid is distinct from (
           coalesce(new.prepaid_amount, 0) + coalesce((
             select sum(ap.amount)
             from public.ap_payments ap
             where ap.purchase_id = old.id and ap.company_id = new.company_id
           ), 0)
         )
         or not exists (
           select 1
           from public.grn g
           join public.ledger l
             on l.ref_id = g.id
            and l.entry_group_id = new.ledger_entry_group_id
            and l.company_id = new.company_id
           where g.purchase_id = old.id
         ) then
        raise exception 'Purchase with partial receipts cannot be modified';
      end if;
      return new;
    end if;

    if coalesce(new.is_received, false) then
      if new.company_id is distinct from old.company_id
         or new.supplier_id is distinct from old.supplier_id
         or new.po_no is distinct from old.po_no
         or new.transport_fee is distinct from old.transport_fee
         or new.items_total is distinct from old.items_total
         or new.amount_paid is distinct from old.amount_paid
         or new.prepaid_amount is distinct from old.prepaid_amount then
        raise exception 'Purchase fields cannot change while receiving';
      end if;
      if not v_all_received then
        raise exception 'Purchase cannot be finalized before all PO quantities are received';
      end if;
    end if;
    return new;
  end if;

  if new.recorded_by is null and auth.uid() is not null then
    select p.id into v_profile_id
    from public.profiles p
    where p.auth_user_id = auth.uid()::text
      and p.company_id = new.company_id
      and coalesce(p.is_active, true)
      and not coalesce(p.is_deleted, false)
    order by p.created_at nulls last, p.id
    limit 1;
    new.recorded_by := v_profile_id;
  end if;
  return new;
end;
$function$;

revoke all on function public.fn_handle_damage() from public, anon, authenticated;
revoke insert, update, delete on public.damaged_stock from public, anon, authenticated;
grant select on public.damaged_stock to authenticated;
revoke update, delete on public.damage_inventory from public, anon, authenticated;

-- Backfill legacy PO prepayments after the new guard is installed. The guard
-- permits only this exact derived metadata update on already-received POs.
update public.purchases p
set prepaid_amount = greatest(
  0,
  coalesce(p.amount_paid, 0) - coalesce((
    select sum(ap.amount)
    from public.ap_payments ap
    where ap.purchase_id = p.id and ap.company_id = p.company_id
  ), 0)
)
where coalesce(p.prepaid_amount, 0) = 0;

-- Permit only the received_qty counter to change after the first receipt.
create or replace function public.fn_guard_received_purchase_item()
returns trigger
language plpgsql
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_purchase_id uuid;
  v_is_received boolean := false;
  v_has_receipt boolean := false;
begin
  if tg_op = 'DELETE' then
    v_purchase_id := old.purchase_id;
  else
    v_purchase_id := new.purchase_id;
  end if;

  select coalesce(p.is_received, false),
         exists (
           select 1 from public.purchase_items pi
           where pi.purchase_id = v_purchase_id
             and coalesce(pi.received_qty, 0) > 0
         )
  into v_is_received, v_has_receipt
  from public.purchases p
  where p.id = v_purchase_id;

  if v_is_received then
    raise exception 'Items of a received purchase cannot be modified';
  end if;

  if tg_op = 'DELETE' then
    if v_has_receipt then
      raise exception 'Items of a partially received purchase cannot be deleted';
    end if;
    return old;
  end if;

  if tg_op = 'INSERT' then
    if v_has_receipt then
      raise exception 'Items cannot be added to a partially received purchase';
    end if;
    if new.received_qty is distinct from 0::numeric then
      raise exception 'New PO lines must start with zero received quantity';
    end if;
    return new;
  end if;

  -- A PO line is a permanent receipt anchor. Moving it to another PO would
  -- detach existing GRN lines from their owning purchase and bypass the
  -- destination-PO-only receipt guard.
  if new.purchase_id is distinct from old.purchase_id then
    raise exception 'Purchase item cannot be moved between Purchase Orders';
  end if;

  if v_has_receipt and (
    new.product_id is distinct from old.product_id
    or new.qty is distinct from old.qty
    or new.unit_price is distinct from old.unit_price
  ) then
    raise exception 'Commercial PO lines cannot change after receipt begins';
  end if;

  if new.received_qty is distinct from (
    select coalesce(sum(gi.qty_received), 0)
    from public.grn_items gi
    where gi.purchase_item_id = new.id
  ) then
    raise exception 'PO received quantity must equal the sum of linked GRN lines';
  end if;
  return new;
end;
$function$;

-- GRN is the sole stock and financial posting path. Product cost is updated
-- incrementally inside each GRN transaction using weighted-average costing;
-- final PO completion must never overwrite the accumulated cost basis.
create or replace function public.fn_purchase_master_logic()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_item_total numeric(18,2);
  v_all_received boolean := false;
begin
  if coalesce(new.is_received, false) and not coalesce(old.is_received, false) then
    if new.company_id is null then raise exception 'Purchase company is required'; end if;
    if new.supplier_id is null then raise exception 'Supplier is required'; end if;

    select
      coalesce(sum(qty * unit_price), 0),
      coalesce(bool_and(received_qty = qty), false)
    into v_item_total, v_all_received
    from public.purchase_items
    where purchase_id = new.id;

    if v_item_total <= 0 then
      raise exception 'Purchase must contain items before receiving';
    end if;
    if not coalesce(v_all_received, false) then
      raise exception 'All purchase quantities must be received through GRN before finalization';
    end if;
    if abs(v_item_total - coalesce(new.items_total, 0)) > 0.05 then
      raise exception 'Purchase item total mismatch: items %, stored total %', v_item_total, new.items_total;
    end if;
    if coalesce(new.amount_paid, 0) < 0 or coalesce(new.amount_paid, 0) > coalesce(new.grand_total, 0) then
      raise exception 'Purchase amount_paid is invalid';
    end if;
    if coalesce(new.amount_paid, 0) is distinct from (
      coalesce(new.prepaid_amount, 0) + coalesce((
        select sum(ap.amount) from public.ap_payments ap
        where ap.purchase_id = new.id and ap.company_id = new.company_id
      ), 0)
    ) then
      raise exception 'Purchase paid total does not reconcile to prepayment plus AP payments';
    end if;
    if new.ledger_entry_group_id is null or not exists (
      select 1 from public.ledger l
      join public.grn g on g.id = l.ref_id
      where g.purchase_id = new.id
        and l.company_id = new.company_id
        and l.entry_group_id = new.ledger_entry_group_id
    ) then
      raise exception 'Purchase receipt ledger group is missing';
    end if;

    perform 1 from public.contacts
    where id = new.supplier_id
      and company_id = new.company_id
      and is_deleted = false
    for update;
    if not found then raise exception 'Supplier not found for company'; end if;

    if exists (
      select 1 from public.purchase_items pi
      where pi.purchase_id = new.id
        and not exists (
          select 1 from public.products p
          where p.id = pi.product_id
            and p.company_id = new.company_id
            and not coalesce(p.is_deleted, false)
        )
    ) then
      raise exception 'Purchase contains product outside company or deleted product';
    end if;

    -- Stock quantity, inventory value and weighted-average product costs were
    -- already updated atomically by each linked GRN. Do not overwrite those
    -- accumulated costs at final PO completion.
  end if;
  return new;
end;
$function$;

-- Split physical receipts into sellable and quarantine quantities.
alter table public.grn_items
  add column if not exists qty_good numeric(18,2) not null default 0,
  add column if not exists qty_damaged numeric(18,2) not null default 0;
alter table public.damaged_stock
  add column if not exists source_grn_id uuid,
  add column if not exists source_grn_item_id uuid,
  add column if not exists disposition text not null default 'quarantine',
  add column if not exists landed_unit_cost numeric(18,4) not null default 0,
  add column if not exists qty_remaining numeric(18,2);
update public.damaged_stock
set qty_remaining = case
  when disposition = 'quarantine' and status = 'pending' then qty
  else 0
end
where qty_remaining is null;
alter table public.damaged_stock
  alter column qty_remaining set default 0,
  alter column qty_remaining set not null;
do $remaining_constraints$
begin
  if not exists (select 1 from pg_constraint where conname='damaged_stock_qty_remaining_bounds') then
    alter table public.damaged_stock add constraint damaged_stock_qty_remaining_bounds
      check (qty_remaining >= 0 and qty_remaining <= qty
        and qty_remaining::text not in ('NaN','Infinity','-Infinity'));
  end if;
end;
$remaining_constraints$;
do $constraints$
begin
  if not exists (select 1 from pg_constraint where conname='damaged_stock_source_grn_fk') then
    alter table public.damaged_stock add constraint damaged_stock_source_grn_fk
      foreign key (source_grn_id) references public.grn(id) on delete restrict;
  end if;
  if not exists (select 1 from pg_constraint where conname='damaged_stock_source_grn_item_fk') then
    alter table public.damaged_stock add constraint damaged_stock_source_grn_item_fk
      foreign key (source_grn_item_id) references public.grn_items(id) on delete restrict;
  end if;
  if not exists (select 1 from pg_constraint where conname='damaged_stock_disposition_check') then
    alter table public.damaged_stock add constraint damaged_stock_disposition_check
      check (disposition in ('quarantine','returned','resold','written_off','partially_disposed','disposed'));
  end if;
end;
$constraints$;
update public.grn_items
set qty_good = qty_received, qty_damaged = 0
where qty_good = 0 and qty_damaged = 0;

do $grn_qty_constraints$
begin
  if not exists (select 1 from pg_constraint where conname='grn_items_good_damaged_qty_check') then
    alter table public.grn_items add constraint grn_items_good_damaged_qty_check
      check (qty_good >= 0 and qty_damaged >= 0
        and abs((qty_good + qty_damaged) - qty_received) <= 0.0001);
  end if;
end;
$grn_qty_constraints$;

create unique index if not exists damaged_stock_one_grn_line
  on public.damaged_stock(source_grn_item_id) where source_grn_item_id is not null;

alter table public.grn
  add column if not exists accounting_shipment_transport_fee numeric(18,2) not null default 0;

create table if not exists public.purchase_shipment_costs (
  id uuid primary key default uuid_generate_v4(),
  company_id uuid not null,
  purchase_id uuid not null references public.purchases(id) on delete restrict,
  shipment_id uuid not null references public.shipments(id) on delete restrict,
  expense_id uuid not null references public.expenses(id) on delete restrict,
  amount numeric(18,2) not null check (amount > 0),
  created_at timestamptz not null default now(),
  unique(shipment_id),
  unique(expense_id)
);
create index if not exists purchase_shipment_costs_company_purchase_idx
  on public.purchase_shipment_costs(company_id,purchase_id);
alter table public.purchase_shipment_costs enable row level security;
revoke all on table public.purchase_shipment_costs from public, anon, authenticated;

-- Replace the old freeform GRN function with a backwards-compatible signature
-- that can also receive against a specific PO line.
drop function if exists public.rpc_create_grn_v2(text, uuid, date, text, text, text, jsonb);

create function public.rpc_create_grn_v2(
  p_grn_no text,
  p_supplier_id uuid,
  p_received_date date,
  p_vehicle_no text,
  p_carrier_name text,
  p_notes text,
  p_items jsonb,
  p_purchase_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_profile_id uuid;
  v_received_by text;
  v_grn_id uuid := uuid_generate_v4();
  v_purchase public.purchases%rowtype;
  v_line jsonb;
  v_purchase_item_id uuid;
  v_product_id uuid;
  v_product_name text;
  v_qty numeric;
  v_good_qty numeric;
  v_damaged_qty numeric;
  v_grn_item_id uuid;
  v_cost numeric;
  v_old_qty numeric;
  v_new_qty numeric;
  v_old_base_cost numeric;
  v_old_landing_cost numeric;
  v_new_base_cost numeric;
  v_new_landing_cost numeric;
  v_landed_unit_cost numeric;
  v_ordered_qty numeric;
  v_received_qty numeric;
  v_po_unit_price numeric;
  v_count integer := 0;
  v_request_hash text;
  v_existing_id uuid;
  v_existing_hash text;
  v_existing_count integer;
  v_total_ordered_value numeric(18,2);
  v_cumulative_received_value numeric(18,2);
  v_target_total numeric(18,2);
  v_target_paid numeric(18,2);
  v_target_shipment_fee numeric(18,2);
  v_prior_total numeric(18,2);
  v_prior_paid numeric(18,2);
  v_prior_shipment_fee numeric(18,2);
  v_shipment_cost_total numeric(18,2) := 0;
  v_receipt_total numeric(18,2);
  v_receipt_paid numeric(18,2);
  v_receipt_shipment_fee numeric(18,2);
  v_receipt_debt numeric(18,2);
  v_group_id uuid;
  v_is_final boolean := false;
begin
  if p_purchase_id is null then
    raise exception 'Purchase Order is required for every new GRN receipt' using errcode = '22023';
  end if;
  perform public.fn_assert_manual_permission(array['grn']);
  if v_company_id is null then raise exception 'No company context' using errcode = '42501'; end if;
  if nullif(trim(p_grn_no), '') is null or length(p_grn_no) > 80 then
    raise exception 'Valid GRN number is required' using errcode = '22023';
  end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array'
     or jsonb_array_length(p_items) = 0 or jsonb_array_length(p_items) > 200 then
    raise exception 'GRN must contain between 1 and 200 items' using errcode = '22023';
  end if;

  if p_purchase_id is not null then
    perform public.fn_assert_manual_permission(array['purchases']);
    select * into v_purchase
    from public.purchases
    where id = p_purchase_id and company_id = v_company_id
    for update;
    if not found then raise exception 'Purchase not found in active company' using errcode = '42501'; end if;
    if exists (
      select 1 from public.shipments sh
      where sh.company_id=v_company_id and sh.ref_type='purchase'
        and sh.ref_id=p_purchase_id and sh.status not in ('delivered','cancelled')
    ) then
      raise exception 'All linked purchase shipment legs must be delivered or cancelled before GRN receipt' using errcode = '22023';
    end if;
    select coalesce(sum(psc.amount),0) into v_shipment_cost_total
    from public.purchase_shipment_costs psc
    where psc.company_id=v_company_id and psc.purchase_id=p_purchase_id;
  end if;

  if exists (
    select 1 from public.grn_receipt_tombstones t
    where t.company_id = v_company_id and t.grn_no = trim(p_grn_no)
  ) then
    raise exception 'GRN number was already reversed; create a new GRN number for a new receipt' using errcode = '22023';
  end if;

  v_request_hash := encode(digest(jsonb_build_object(
    'supplier_id', p_supplier_id,
    'purchase_id', p_purchase_id,
    'received_date', coalesce(p_received_date, current_date),
    'vehicle_no', nullif(trim(p_vehicle_no), ''),
    'carrier_name', nullif(trim(p_carrier_name), ''),
    'notes', nullif(trim(p_notes), ''),
    'items', p_items
  )::text, 'sha256'), 'hex');

  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text || ':grn:' || trim(p_grn_no), 0));
  select g.id, g.request_hash,
         (select count(*) from public.grn_items gi where gi.grn_id = g.id)
    into v_existing_id, v_existing_hash, v_existing_count
  from public.grn g
  where g.company_id = v_company_id and g.grn_no = trim(p_grn_no)
  for update;
  if found then
    if v_existing_hash is distinct from v_request_hash then
      raise exception 'GRN number was already used for a different receipt payload' using errcode = '22023';
    end if;
    return jsonb_build_object('success', true, 'grn_id', v_existing_id,
      'grn_no', trim(p_grn_no), 'item_count', v_existing_count, 'idempotent_replay', true);
  end if;

  -- Recheck after the row-lock wait: a concurrent GRN deletion may have
  -- committed its tombstone while this request was waiting on the GRN row.
  if exists (
    select 1 from public.grn_receipt_tombstones t
    where t.company_id = v_company_id and t.grn_no = trim(p_grn_no)
  ) then
    raise exception 'GRN number was already reversed; create a new GRN number for a new receipt' using errcode = '22023';
  end if;

  if p_purchase_id is not null then
    if coalesce(v_purchase.is_received, false) then
      raise exception 'Purchase is already fully received' using errcode = '22023';
    end if;
    if p_supplier_id is distinct from v_purchase.supplier_id or p_supplier_id is null then
      raise exception 'GRN supplier must match the Purchase Order supplier' using errcode = '22023';
    end if;
    if exists (
      select 1 from jsonb_array_elements(p_items) item
      where nullif(trim(coalesce(item->>'purchase_item_id', '')), '') is null
    ) then
      raise exception 'Every PO-linked GRN line must reference a purchase item' using errcode = '22023';
    end if;
    if (
      select count(*) from jsonb_array_elements(p_items)
    ) <> (
      select count(distinct (item->>'purchase_item_id')::uuid)
      from jsonb_array_elements(p_items) item
    ) then
      raise exception 'Duplicate purchase item in GRN payload' using errcode = '22023';
    end if;

    perform pi.id
    from public.purchase_items pi
    join (
      select distinct (item->>'purchase_item_id')::uuid as id
      from jsonb_array_elements(p_items) item
    ) requested on requested.id = pi.id
    where pi.purchase_id = p_purchase_id
    order by pi.id
    for update of pi;

    if (
      select count(*) from jsonb_array_elements(p_items) item
      join public.purchase_items pi
        on pi.id = (item->>'purchase_item_id')::uuid
       and pi.purchase_id = p_purchase_id
    ) <> jsonb_array_length(p_items) then
      raise exception 'One or more PO lines do not belong to this purchase' using errcode = '22023';
    end if;
  end if;

  select p.id, p.full_name into v_profile_id, v_received_by
  from public.profiles p
  where p.auth_user_id = auth.uid()::text and p.company_id = v_company_id
    and coalesce(p.is_active, true) and not coalesce(p.is_deleted, false)
  order by p.created_at nulls last, p.id limit 1;
  if v_profile_id is null then raise exception 'Active staff profile not found' using errcode = '42501'; end if;

  if p_supplier_id is not null and not exists (
    select 1 from public.contacts c
    where c.id = p_supplier_id and c.company_id = v_company_id
      and lower(coalesce(c.contact_type, '')) in ('supplier', 'both')
      and not coalesce(c.is_deleted, false)
  ) then
    raise exception 'Supplier not found in current company' using errcode = '42501';
  end if;

  -- Lock existing products in stable order before changing any stock.
  perform p.id
  from public.products p
  join (
    select distinct nullif(item->>'product_id', '')::uuid as product_id
    from jsonb_array_elements(p_items) item
    where nullif(item->>'product_id', '') is not null
    union
    select pi.product_id
    from jsonb_array_elements(p_items) item
    join public.purchase_items pi
      on pi.id = nullif(item->>'purchase_item_id', '')::uuid
    where p_purchase_id is not null
  ) requested on requested.product_id = p.id
  where p.company_id = v_company_id and not coalesce(p.is_deleted, false)
  order by p.id
  for update of p;

  insert into public.grn(id, company_id, grn_no, supplier_id, purchase_id, received_date,
    received_by, vehicle_no, carrier_name, notes, request_hash, created_at)
  values (v_grn_id, v_company_id, trim(p_grn_no), p_supplier_id, p_purchase_id,
    coalesce(p_received_date, current_date), v_received_by,
    nullif(trim(p_vehicle_no), ''), nullif(trim(p_carrier_name), ''),
    nullif(trim(p_notes), ''), v_request_hash, clock_timestamp());

  for v_line in select value from jsonb_array_elements(p_items)
  loop
    v_qty := coalesce(nullif(v_line->>'qty_received', '')::numeric, 0);
    v_good_qty := coalesce(nullif(v_line->>'qty_good', '')::numeric, v_qty);
    v_damaged_qty := coalesce(nullif(v_line->>'qty_damaged', '')::numeric, 0);
    v_cost := coalesce(nullif(v_line->>'unit_cost', '')::numeric, 0);
    if v_qty <= 0 or v_qty::text in ('NaN', 'Infinity', '-Infinity')
       or v_good_qty < 0 or v_good_qty::text in ('NaN', 'Infinity', '-Infinity')
       or v_damaged_qty < 0 or v_damaged_qty::text in ('NaN', 'Infinity', '-Infinity')
       or round(v_qty, 2) <> v_qty
       or round(v_good_qty, 2) <> v_good_qty
       or round(v_damaged_qty, 2) <> v_damaged_qty
       or abs((v_good_qty + v_damaged_qty) - v_qty) > 0.0001
       or v_cost < 0 or v_cost::text in ('NaN', 'Infinity', '-Infinity') then
      raise exception 'GRN physical quantity must equal good plus damaged quantity; all quantities and costs must be finite and non-negative' using errcode = '22023';
    end if;

    v_purchase_item_id := nullif(v_line->>'purchase_item_id', '')::uuid;
    if p_purchase_id is not null then
      select pi.product_id, pi.qty, pi.received_qty, pi.unit_price
        into v_product_id, v_ordered_qty, v_received_qty, v_po_unit_price
      from public.purchase_items pi
      where pi.id = v_purchase_item_id and pi.purchase_id = p_purchase_id
      for update;
      if not found then raise exception 'PO line not found in active purchase' using errcode = '22023'; end if;
      if nullif(v_line->>'product_id', '') is not null
         and (v_line->>'product_id')::uuid is distinct from v_product_id then
        raise exception 'GRN product does not match the selected PO line' using errcode = '22023';
      end if;
      if abs(v_cost - v_po_unit_price) > 0.0001 then
        raise exception 'GRN unit cost must match the Purchase Order unit price' using errcode = '22023';
      end if;
      if v_qty > (v_ordered_qty - v_received_qty) then
        raise exception 'GRN quantity exceeds remaining ordered quantity' using errcode = '22023';
      end if;
    else
      if v_purchase_item_id is not null then
        raise exception 'Purchase item cannot be supplied without a Purchase Order' using errcode = '22023';
      end if;
      v_product_id := nullif(v_line->>'product_id', '')::uuid;
      if v_product_id is null then
        perform public.fn_assert_manual_permission(array['products']);
        v_product_name := nullif(trim(v_line->>'new_name'), '');
        if v_product_name is null or length(v_product_name) > 200 then
          raise exception 'New product name is required' using errcode = '22023';
        end if;
        insert into public.products(company_id, name, base_cost, selling_price, stock_qty, unit, reorder_level)
        values (v_company_id, v_product_name, v_cost, v_cost, 0,
          coalesce(nullif(trim(v_line->>'unit'), ''), 'ခု'), 5)
        returning id into v_product_id;
      end if;
    end if;

    select coalesce(p.stock_qty, 0),
           coalesce(p.base_cost, 0),
           coalesce(p.landing_cost, p.base_cost, 0)
      into v_old_qty, v_old_base_cost, v_old_landing_cost
    from public.products p
    where p.id = v_product_id and p.company_id = v_company_id
      and not coalesce(p.is_deleted, false)
    for update;
    if not found then raise exception 'GRN product not found in current company' using errcode = '42501'; end if;

    -- Allocate the PO's freight by each line's purchase value, then calculate
    -- a weighted-average cost for every partial receipt. This makes goods
    -- available for sale at a correct cost before the final shipment arrives.
    if p_purchase_id is null or coalesce(v_purchase.items_total, 0) <= 0 then
      raise exception 'Valid Purchase Order cost basis is required for GRN' using errcode = '22023';
    end if;
    v_landed_unit_cost := v_cost
      + ((coalesce(v_purchase.transport_fee, 0) + v_shipment_cost_total) * v_cost / v_purchase.items_total);
    v_new_qty := v_old_qty + v_good_qty;
    update public.products
       set stock_qty = v_new_qty,
           base_cost = case
             when v_good_qty <= 0 then v_old_base_cost
             when v_old_qty < 0 then v_cost
             when v_new_qty > 0 then round(((v_old_qty * v_old_base_cost) + (v_good_qty * v_cost)) / v_new_qty, 4)
             else v_cost end,
           landing_cost = case
             when v_good_qty <= 0 then v_old_landing_cost
             when v_old_qty < 0 then v_landed_unit_cost
             when v_new_qty > 0 then round(((v_old_qty * v_old_landing_cost) + (v_good_qty * v_landed_unit_cost)) / v_new_qty, 4)
             else v_landed_unit_cost end
     where id = v_product_id and company_id = v_company_id
     returning stock_qty, base_cost, landing_cost
       into v_new_qty, v_new_base_cost, v_new_landing_cost;

    insert into public.grn_product_cost_snapshots(
      company_id, grn_id, product_id,
      previous_stock_qty, previous_base_cost, previous_landing_cost,
      resulting_stock_qty, resulting_base_cost, resulting_landing_cost
    ) values (
      v_company_id, v_grn_id, v_product_id,
      v_old_qty, v_old_base_cost, v_old_landing_cost,
      v_new_qty, v_new_base_cost, v_new_landing_cost
    )
    on conflict (grn_id, product_id) do update
    set resulting_stock_qty = excluded.resulting_stock_qty,
        resulting_base_cost = excluded.resulting_base_cost,
        resulting_landing_cost = excluded.resulting_landing_cost;

    insert into public.grn_items(
      grn_id, product_id, purchase_item_id, batch_no, qty_received, qty_good, qty_damaged, unit_cost
    )
    values (
      v_grn_id, v_product_id, v_purchase_item_id,
      coalesce(nullif(trim(v_line->>'batch_no'), ''), trim(p_grn_no)),
      v_qty, v_good_qty, v_damaged_qty, v_cost
    )
    returning id into v_grn_item_id;

    if v_damaged_qty > 0 then
      insert into public.damaged_stock(
        company_id, product_id, supplier_id, qty, unit_cost, total_cost,
        note, status, ap_posted, created_by, source_grn_id,
        source_grn_item_id, disposition, landed_unit_cost, qty_remaining
      ) values (
        v_company_id, v_product_id, p_supplier_id, v_damaged_qty,
        v_cost, round(v_damaged_qty * v_landed_unit_cost, 2),
        'GRN ' || trim(p_grn_no) || ' — quarantine on receipt',
        'pending', false, v_profile_id, v_grn_id, v_grn_item_id, 'quarantine',
        v_landed_unit_cost, v_damaged_qty
      );
    end if;

    if p_purchase_id is not null then
      update public.purchase_items
      set received_qty = received_qty + v_qty
      where id = v_purchase_item_id and purchase_id = p_purchase_id;
    end if;

    insert into public.audit_events(company_id, user_id, event_name, payload_json)
    values (v_company_id, v_profile_id, 'grn_stock_received', jsonb_build_object(
      'grn_id', v_grn_id, 'purchase_id', p_purchase_id,
      'purchase_item_id', v_purchase_item_id, 'product_id', v_product_id,
      'previous_qty', v_old_qty, 'physical_received_qty', v_qty,
      'sellable_qty', v_good_qty, 'damaged_qty', v_damaged_qty,
      'delta', v_good_qty, 'new_qty', v_new_qty
    ));
    v_count := v_count + 1;
  end loop;

  if p_purchase_id is not null then
    select
      coalesce(sum(pi.qty * pi.unit_price), 0),
      coalesce(sum(pi.received_qty * pi.unit_price), 0)
    into v_total_ordered_value, v_cumulative_received_value
    from public.purchase_items pi
    where pi.purchase_id = p_purchase_id;

    if v_total_ordered_value <= 0
       or abs(v_total_ordered_value - coalesce(v_purchase.items_total, 0)) > 0.05 then
      raise exception 'Purchase item total is invalid for receipt accounting' using errcode = '22023';
    end if;
    if v_purchase.grand_total is null or v_purchase.grand_total < 0
       or coalesce(v_purchase.amount_paid, 0) < 0
       or coalesce(v_purchase.amount_paid, 0) > v_purchase.grand_total then
      raise exception 'Purchase grand total or amount paid is invalid for receipt accounting' using errcode = '22023';
    end if;

    v_is_final := not exists (
      select 1 from public.purchase_items pi
      where pi.purchase_id = p_purchase_id and pi.received_qty < pi.qty
    );

    v_target_total := case
      when v_is_final then coalesce(v_purchase.grand_total, 0) + v_shipment_cost_total
      else round((coalesce(v_purchase.grand_total, 0) + v_shipment_cost_total)
        * v_cumulative_received_value / v_total_ordered_value, 2)
    end;
    v_target_paid := case
      when v_is_final then coalesce(v_purchase.prepaid_amount, 0)
      else round(coalesce(v_purchase.prepaid_amount, 0) * v_cumulative_received_value / v_total_ordered_value, 2)
    end;
    v_target_shipment_fee := case
      when v_is_final then v_shipment_cost_total
      else round(v_shipment_cost_total * v_cumulative_received_value / v_total_ordered_value, 2)
    end;

    select coalesce(sum(g.accounting_total), 0),
           coalesce(sum(g.accounting_paid), 0),
           coalesce(sum(g.accounting_shipment_transport_fee), 0)
      into v_prior_total, v_prior_paid, v_prior_shipment_fee
    from public.grn g
    where g.purchase_id = p_purchase_id and g.id <> v_grn_id;

    v_receipt_total := round(v_target_total - v_prior_total, 2);
    v_receipt_paid := round(v_target_paid - v_prior_paid, 2);
    v_receipt_shipment_fee := round(v_target_shipment_fee - v_prior_shipment_fee, 2);
    v_receipt_debt := round(v_receipt_total - v_receipt_paid - v_receipt_shipment_fee, 2);
    if v_receipt_total < 0 or v_receipt_paid < 0 or v_receipt_shipment_fee < 0 or v_receipt_debt < 0 then
      raise exception 'Receipt accounting allocation is inconsistent; review previous GRNs before continuing' using errcode = '22023';
    end if;

    v_group_id := coalesce(v_purchase.ledger_entry_group_id, uuid_generate_v4());

    -- Keep the journal free of zero-value lines while preserving each non-zero
    -- Inventory/AP/Cash/Freight component as part of the same atomic receipt.
    insert into public.ledger(company_id, account_code, debit, credit, ref_id, entry_group_id, description)
    values (v_company_id, '1200', v_receipt_total, 0, v_grn_id, v_group_id,
      'Inventory Inbound — GRN ' || trim(p_grn_no));

    if v_receipt_debt > 0 then
      insert into public.ledger(company_id, account_code, debit, credit, ref_id, entry_group_id, description)
      values (v_company_id, '2100', 0, v_receipt_debt, v_grn_id, v_group_id,
        'A/P for Supplier — GRN ' || trim(p_grn_no));
    end if;
    if v_receipt_paid > 0 then
      insert into public.ledger(company_id, account_code, debit, credit, ref_id, entry_group_id, description)
      values (v_company_id, '1001', 0, v_receipt_paid, v_grn_id, v_group_id,
        'Supplier Prepayment — GRN ' || trim(p_grn_no));
    end if;
    if v_receipt_shipment_fee > 0 then
      insert into public.ledger(company_id, account_code, debit, credit, ref_id, entry_group_id, description)
      values (v_company_id, '5200', 0, v_receipt_shipment_fee, v_grn_id, v_group_id,
        'Capitalized Shipment Freight — GRN ' || trim(p_grn_no));
    end if;

    update public.contacts
    set current_balance = coalesce(current_balance, 0) + v_receipt_debt
    where id = p_supplier_id and company_id = v_company_id;
    if not found then raise exception 'Supplier disappeared during receipt accounting'; end if;

    update public.grn
    set ledger_entry_group_id = v_group_id,
        accounting_total = v_receipt_total,
        accounting_paid = v_receipt_paid,
        accounting_shipment_transport_fee = v_receipt_shipment_fee
    where id = v_grn_id and company_id = v_company_id;

    if v_purchase.ledger_entry_group_id is null then
      update public.purchases
      set ledger_entry_group_id = v_group_id
      where id = p_purchase_id and company_id = v_company_id;
    end if;

    if v_is_final then
      update public.purchases
      set is_received = true, received_at = now(), received_by = v_received_by
      where id = p_purchase_id and company_id = v_company_id and not is_received;
    end if;
  end if;

  return jsonb_build_object('success', true, 'grn_id', v_grn_id,
    'grn_no', trim(p_grn_no), 'purchase_id', p_purchase_id, 'item_count', v_count,
    'purchase_completed', case when p_purchase_id is null then null else
      (select is_received from public.purchases where id = p_purchase_id) end);
end;
$function$;

-- A posted PO cannot be reversed by deleting a GRN because its financial
-- entries are already committed. Partial GRNs can be deleted atomically.
create or replace function public.rpc_delete_grn_v2(p_grn_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_profile_id uuid;
  v_grn record;
  v_item record;
  v_old_qty numeric;
  v_new_qty numeric;
  v_old_base_cost numeric;
  v_old_landing_cost numeric;
  v_count integer := 0;
  v_supplier_id uuid;
  v_locked_purchase_id uuid;
  v_supplier_balance numeric;
  v_ap_debt numeric(18,2) := 0;
  v_reversal_gid uuid := uuid_generate_v4();
begin
  perform public.fn_assert_manual_permission(array['grn']);
  if v_company_id is null then raise exception 'No company context' using errcode = '42501'; end if;
  if p_grn_id is null then raise exception 'GRN is required' using errcode = '22023'; end if;

  -- Read the PO reference first without locking the GRN. GRN creation locks
  -- PO -> GRN, so deletion must use the same order to avoid a retry/delete
  -- deadlock when both operations target the same receipt.
  select g.id, g.grn_no, g.purchase_id, g.ledger_entry_group_id, g.created_at, g.request_hash
    into v_grn
  from public.grn g
  where g.id = p_grn_id and g.company_id = v_company_id;
  if not found then raise exception 'GRN not found in current company' using errcode = '42501'; end if;
  v_locked_purchase_id := v_grn.purchase_id;

  if v_locked_purchase_id is not null then
    perform public.fn_assert_manual_permission(array['purchases']);
    select p.supplier_id into v_supplier_id
    from public.purchases p
    where p.id = v_locked_purchase_id and p.company_id = v_company_id
    for update;
    if not found then raise exception 'Linked purchase not found in current company' using errcode = '42501'; end if;
  end if;

  select g.id, g.grn_no, g.purchase_id, g.ledger_entry_group_id, g.created_at, g.request_hash
    into v_grn
  from public.grn g
  where g.id = p_grn_id and g.company_id = v_company_id
  for update;
  if not found then raise exception 'GRN was removed while waiting for its Purchase lock' using errcode = '42501'; end if;
  if v_grn.purchase_id is distinct from v_locked_purchase_id then
    raise exception 'GRN Purchase reference changed; retry the reversal' using errcode = '40001';
  end if;

  if v_grn.purchase_id is not null then
    if exists (
      select 1 from public.purchases p
      where p.id = v_grn.purchase_id and p.is_received
    ) then
      raise exception 'GRN for a fully received Purchase cannot be deleted; use a controlled purchase reversal workflow' using errcode = '22023';
    end if;
    if exists (
      select 1 from public.ap_payments ap
      where ap.company_id = v_company_id
        and (
          ap.purchase_id = v_grn.purchase_id
          or (ap.contact_id = v_supplier_id and ap.created_at >= v_grn.created_at)
        )
    ) then
      raise exception 'AP payments may have settled this GRN liability; reverse the payment before deleting the GRN' using errcode = '22023';
    end if;
    if exists (
      select 1 from public.grn later
      where later.purchase_id = v_grn.purchase_id
        and (later.created_at > v_grn.created_at
          or (later.created_at = v_grn.created_at and later.id > v_grn.id))
    ) then
      raise exception 'Only the latest partial GRN for this Purchase can be deleted; reverse later GRNs first' using errcode = '22023';
    end if;
  end if;

  select p.id into v_profile_id
  from public.profiles p
  where p.auth_user_id = auth.uid()::text and p.company_id = v_company_id
    and coalesce(p.is_active, true) and not coalesce(p.is_deleted, false)
  order by p.created_at nulls last, p.id limit 1;
  if v_profile_id is null then raise exception 'Active staff profile not found' using errcode = '42501'; end if;

  if exists (
    select 1 from public.grn_items gi
    left join public.products p on p.id = gi.product_id and p.company_id = v_company_id
    where gi.grn_id = p_grn_id and p.id is null
  ) then raise exception 'GRN contains a product outside the current company' using errcode = '42501'; end if;

  if exists (
    select 1 from public.damaged_stock ds
    where ds.source_grn_id = p_grn_id
      and (ds.disposition is distinct from 'quarantine' or ds.status is distinct from 'pending')
  ) then
    raise exception 'GRN contains damaged stock that has already been disposed; reverse the disposition before deleting the GRN' using errcode = '22023';
  end if;

  -- Disposition RPCs lock damaged_stock before products. Use the same order
  -- here, then revalidate after any lock wait to avoid delete/resale deadlocks
  -- and prevent a disposition racing past the precondition check.
  perform ds.id
  from public.damaged_stock ds
  where ds.source_grn_id = p_grn_id and ds.company_id = v_company_id
  order by ds.id
  for update of ds;

  if exists (
    select 1 from public.damaged_stock ds
    where ds.source_grn_id = p_grn_id
      and (ds.disposition is distinct from 'quarantine' or ds.status is distinct from 'pending')
  ) then
    raise exception 'GRN contains damaged stock that has already been disposed; reverse the disposition before deleting the GRN' using errcode = '22023';
  end if;

  perform p.id
  from public.products p
  join (select gi.product_id from public.grn_items gi
        where gi.grn_id = p_grn_id group by gi.product_id) gi on gi.product_id = p.id
  where p.company_id = v_company_id
  order by p.id
  for update of p;

  for v_item in
    select s.product_id, s.previous_stock_qty, s.previous_base_cost,
           s.previous_landing_cost, s.resulting_stock_qty,
           s.resulting_base_cost, s.resulting_landing_cost
    from public.grn_product_cost_snapshots s
    where s.grn_id = p_grn_id and s.company_id = v_company_id
    order by s.product_id
  loop
    select p.stock_qty, p.base_cost, coalesce(p.landing_cost, p.base_cost)
      into v_old_qty, v_old_base_cost, v_old_landing_cost
    from public.products p
    where p.id = v_item.product_id and p.company_id = v_company_id
    for update;
    if not found then raise exception 'GRN product no longer exists in current company' using errcode = '42501'; end if;
    if v_old_qty is distinct from v_item.resulting_stock_qty
       or v_old_base_cost is distinct from v_item.resulting_base_cost
       or v_old_landing_cost is distinct from v_item.resulting_landing_cost then
      raise exception 'Cannot reverse GRN %: product stock or cost changed after receipt; use a controlled inventory adjustment', v_grn.grn_no using errcode = '22023';
    end if;
  end loop;

  if not exists (
    select 1 from public.grn_product_cost_snapshots s
    where s.grn_id = p_grn_id and s.company_id = v_company_id
  ) then
    raise exception 'GRN cost reversal snapshot is missing; deletion is blocked for data integrity' using errcode = '22023';
  end if;

  if v_grn.purchase_id is not null and v_grn.ledger_entry_group_id is not null then
    select coalesce(sum(l.credit - l.debit), 0)
      into v_ap_debt
    from public.ledger l
    where l.ref_id = p_grn_id
      and l.entry_group_id = v_grn.ledger_entry_group_id
      and l.company_id = v_company_id
      and l.account_code = '2100';

    select coalesce(c.current_balance, 0) into v_supplier_balance
    from public.contacts c
    where c.id = v_supplier_id and c.company_id = v_company_id
    for update;
    if not found then raise exception 'Purchase supplier not found during GRN reversal' using errcode = '42501'; end if;
    if v_supplier_balance < v_ap_debt then
      raise exception 'Supplier AP for this GRN has already been paid; reverse the AP payment before deleting the GRN' using errcode = '22023';
    end if;

    update public.contacts
    set current_balance = coalesce(current_balance, 0) - v_ap_debt
    where id = v_supplier_id and company_id = v_company_id;

    insert into public.ledger(
      company_id, account_code, debit, credit, ref_id, entry_group_id,
      description, reversal_of_entry_group_id, reversal_reason
    )
    select l.company_id, l.account_code, l.credit, l.debit, p_grn_id,
      v_reversal_gid, 'Reversal of GRN ' || v_grn.grn_no || ': ' || coalesce(l.description, ''),
      v_grn.ledger_entry_group_id, 'Partial GRN deleted before Purchase completion'
    from public.ledger l
    where l.ref_id = p_grn_id
      and l.entry_group_id = v_grn.ledger_entry_group_id
      and l.company_id = v_company_id;
  end if;

  for v_item in
    select s.product_id, s.previous_stock_qty, s.previous_base_cost,
           s.previous_landing_cost, s.resulting_stock_qty
    from public.grn_product_cost_snapshots s
    where s.grn_id = p_grn_id and s.company_id = v_company_id
    order by s.product_id
  loop
    update public.products
       set stock_qty = v_item.previous_stock_qty,
           base_cost = v_item.previous_base_cost,
           landing_cost = v_item.previous_landing_cost
     where id = v_item.product_id and company_id = v_company_id;
    insert into public.audit_events(company_id, user_id, event_name, payload_json)
    values (v_company_id, v_profile_id, 'grn_stock_reversed', jsonb_build_object(
      'grn_id', p_grn_id, 'grn_no', v_grn.grn_no, 'purchase_id', v_grn.purchase_id,
      'product_id', v_item.product_id, 'previous_qty', v_item.resulting_stock_qty,
      'delta', v_item.previous_stock_qty - v_item.resulting_stock_qty,
      'new_qty', v_item.previous_stock_qty,
      'restored_base_cost', v_item.previous_base_cost,
      'restored_landing_cost', v_item.previous_landing_cost
    ));
    v_count := v_count + 1;
  end loop;

  insert into public.grn_receipt_tombstones(company_id, grn_no, request_hash, deleted_by)
  values (v_company_id, v_grn.grn_no, v_grn.request_hash, v_profile_id)
  on conflict (company_id, grn_no) do nothing;

  delete from public.damaged_stock
  where source_grn_id = p_grn_id and company_id = v_company_id
    and disposition = 'quarantine' and status = 'pending';
  delete from public.grn_items where grn_id = p_grn_id;
  if v_grn.purchase_id is not null then
    update public.purchase_items pi
    set received_qty = coalesce((
      select sum(gi.qty_received)
      from public.grn_items gi
      where gi.purchase_item_id = pi.id
    ), 0)
    where pi.purchase_id = v_grn.purchase_id;
  end if;
  delete from public.grn where id = p_grn_id and company_id = v_company_id;
  return jsonb_build_object('success', true, 'grn_id', p_grn_id,
    'purchase_id', v_grn.purchase_id, 'item_count', v_count);
end;
$function$;




-- Atomic shipment lifecycle: a delivered shipment and its financial expense
-- must commit or roll back together. Request keys protect retries/concurrent tabs.
create table if not exists public.shipment_requests (
  id uuid primary key default uuid_generate_v4(),
  company_id uuid not null,
  idempotency_key text not null,
  request_hash text not null,
  shipment_id uuid not null references public.shipments(id) on delete restrict,
  created_at timestamptz not null default now(),
  unique(company_id, idempotency_key)
);
create unique index if not exists expenses_one_active_shipment_ref
  on public.expenses(company_id,ref_id)
  where ref_type='shipment' and ref_id is not null and is_voided=false;
alter table public.shipment_requests enable row level security;
revoke all on table public.shipment_requests from public, anon, authenticated;

create or replace function public.rpc_save_shipment_v2(
  p_id uuid,
  p_idempotency_key text,
  p_ref_type text,
  p_ref_id uuid,
  p_shipment_date date,
  p_carrier_type text,
  p_carrier_name text,
  p_vehicle_number text,
  p_tracking_number text,
  p_origin text,
  p_destination text,
  p_charge_type text,
  p_charge_rate numeric,
  p_quantity numeric,
  p_weight_kg numeric,
  p_notes text,
  p_status text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_shipment_id uuid := coalesce(p_id, uuid_generate_v4());
  v_total numeric(18,2);
  v_hash text;
  v_existing_hash text;
  v_existing_shipment uuid;
  v_old public.shipments%rowtype;
  v_new public.shipments%rowtype;
  v_expense jsonb;
  v_expense_id uuid;
begin
  perform public.fn_assert_manual_permission(array['shipments']);
  if v_company_id is null then raise exception 'No company context' using errcode='42501'; end if;
  if p_idempotency_key is null or length(trim(p_idempotency_key)) < 8 or length(p_idempotency_key)>128 then
    raise exception 'A valid shipment idempotency key is required' using errcode='22023';
  end if;
  if nullif(trim(p_carrier_name),'') is null or nullif(trim(p_destination),'') is null then
    raise exception 'Carrier and destination are required' using errcode='22023';
  end if;
  if p_carrier_type is null or p_carrier_type not in ('road','sea','air','express') then raise exception 'Invalid carrier type' using errcode='22023'; end if;
  if p_charge_type is null or p_charge_type not in ('fixed','per_unit','per_weight') then raise exception 'Invalid charge type' using errcode='22023'; end if;
  if p_status is null or p_status not in ('pending','in_transit','delivered','cancelled') then raise exception 'Invalid shipment status' using errcode='22023'; end if;
  if p_charge_rate is null or p_charge_rate < 0 or p_charge_rate::text in ('NaN','Infinity','-Infinity') then
    raise exception 'Charge rate must be a finite non-negative amount' using errcode='22023';
  end if;
  if p_charge_type='per_unit' and (p_quantity is null or p_quantity <= 0 or p_quantity::text in ('NaN','Infinity','-Infinity')) then
    raise exception 'A positive quantity is required for per-unit charges' using errcode='22023';
  end if;
  if p_charge_type='per_weight' and (p_weight_kg is null or p_weight_kg <= 0 or p_weight_kg::text in ('NaN','Infinity','-Infinity')) then
    raise exception 'A positive weight is required for per-weight charges' using errcode='22023';
  end if;
  v_total := case p_charge_type
    when 'fixed' then p_charge_rate
    when 'per_unit' then p_charge_rate * p_quantity
    when 'per_weight' then p_charge_rate * p_weight_kg
  end;
  if v_total > 9999999999999999.99 then raise exception 'Shipment charge exceeds supported precision' using errcode='22003'; end if;

  if p_ref_type is null or p_ref_type not in ('standalone','purchase','sale') then raise exception 'Invalid shipment reference type' using errcode='22023'; end if;
  if p_ref_type='standalone' and p_ref_id is not null then raise exception 'Standalone shipment cannot have a reference id' using errcode='22023'; end if;
  if p_ref_type='purchase' then
    perform 1 from public.purchases
    where id=p_ref_id and company_id=v_company_id and not coalesce(is_received,false)
    for key share;
    if not found then raise exception 'Purchase reference is not open in the active company' using errcode='42501'; end if;
  elsif p_ref_type='sale' then
    perform 1 from public.transactions
    where id=p_ref_id and company_id=v_company_id and is_posted=true
    for key share;
    if not found then raise exception 'Posted sale reference is not in the active company' using errcode='42501'; end if;
  end if;

  v_hash := encode(digest(jsonb_build_object(
    'id',p_id,'ref_type',p_ref_type,'ref_id',p_ref_id,'shipment_date',p_shipment_date,
    'carrier_type',p_carrier_type,'carrier_name',trim(p_carrier_name),
    'vehicle_number',p_vehicle_number,'tracking_number',p_tracking_number,
    'origin',p_origin,'destination',trim(p_destination),'charge_type',p_charge_type,
    'charge_rate',p_charge_rate,'quantity',p_quantity,'weight_kg',p_weight_kg,
    'notes',p_notes,'status',p_status
  )::text,'sha256'),'hex');
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':shipment:'||p_idempotency_key,0));
  select request_hash, shipment_id into v_existing_hash,v_existing_shipment
  from public.shipment_requests where company_id=v_company_id and idempotency_key=p_idempotency_key;
  if found then
    if v_existing_hash is distinct from v_hash then raise exception 'Shipment idempotency key reused with different data' using errcode='22023'; end if;
    return jsonb_build_object('success',true,'shipment_id',v_existing_shipment,'idempotent_replay',true);
  end if;

  if p_id is null then
    if p_ref_type='purchase' and p_status<>'cancelled'
       and exists (select 1 from public.grn where purchase_id=p_ref_id and company_id=v_company_id) then
      raise exception 'New purchase shipment legs cannot be added after GRN receipt; use a controlled landed-cost adjustment' using errcode='22023';
    end if;
    insert into public.shipments(
      id,company_id,ref_type,ref_id,shipment_date,carrier_type,carrier_name,
      vehicle_number,tracking_number,origin,destination,charge_type,charge_rate,
      quantity,weight_kg,total_charge,notes,status
    ) values (
      v_shipment_id,v_company_id,p_ref_type,p_ref_id,coalesce(p_shipment_date,current_date),
      p_carrier_type,trim(p_carrier_name),nullif(trim(p_vehicle_number),''),nullif(trim(p_tracking_number),''),
      nullif(trim(p_origin),''),trim(p_destination),p_charge_type,p_charge_rate,
      case when p_charge_type='per_unit' then p_quantity else null end,
      case when p_charge_type='per_weight' then p_weight_kg else null end,
      v_total,p_notes,p_status
    ) returning * into v_new;
  else
    select * into v_old from public.shipments
    where id=p_id and company_id=v_company_id for update;
    if not found then raise exception 'Shipment not found in active company' using errcode='42501'; end if;
    if p_ref_type='purchase' and p_status<>'cancelled'
       and v_old.status is distinct from 'delivered'
       and exists (select 1 from public.grn where purchase_id=p_ref_id and company_id=v_company_id) then
      raise exception 'Purchase shipment cannot be delivered or reopened after GRN receipt; use a controlled landed-cost adjustment' using errcode='22023';
    end if;
    if v_old.status='delivered' and (
      v_old.ref_type is distinct from p_ref_type or v_old.ref_id is distinct from p_ref_id
      or v_old.shipment_date is distinct from coalesce(p_shipment_date,current_date)
      or v_old.carrier_name is distinct from trim(p_carrier_name)
      or v_old.destination is distinct from trim(p_destination)
      or v_old.charge_type is distinct from p_charge_type
      or v_old.charge_rate is distinct from p_charge_rate
      or v_old.quantity is distinct from case when p_charge_type='per_unit' then p_quantity else null end
      or v_old.weight_kg is distinct from case when p_charge_type='per_weight' then p_weight_kg else null end
      or v_old.total_charge is distinct from v_total
    ) then
      raise exception 'Delivered shipment financial fields are immutable; create a reversal/adjustment instead' using errcode='22023';
    end if;
    if v_old.status='delivered' and p_status<>'delivered' then
      raise exception 'Delivered shipment cannot be moved back to an unposted status' using errcode='22023';
    end if;
    if v_old.status='in_transit' and p_status='pending' then
      raise exception 'In-transit shipment cannot return to pending status' using errcode='22023';
    end if;
    if v_old.status='cancelled' and p_status<>'cancelled' then
      raise exception 'Cancelled shipment cannot be reopened; create a new shipment' using errcode='22023';
    end if;
    update public.shipments set
      ref_type=p_ref_type,ref_id=p_ref_id,shipment_date=coalesce(p_shipment_date,current_date),
      carrier_type=p_carrier_type,carrier_name=trim(p_carrier_name),
      vehicle_number=nullif(trim(p_vehicle_number),''),tracking_number=nullif(trim(p_tracking_number),''),
      origin=nullif(trim(p_origin),''),destination=trim(p_destination),
      charge_type=p_charge_type,charge_rate=p_charge_rate,
      quantity=case when p_charge_type='per_unit' then p_quantity else null end,
      weight_kg=case when p_charge_type='per_weight' then p_weight_kg else null end,
      total_charge=v_total,notes=p_notes,status=p_status
    where id=p_id and company_id=v_company_id returning * into v_new;
  end if;

  insert into public.shipment_requests(company_id,idempotency_key,request_hash,shipment_id)
  values(v_company_id,p_idempotency_key,v_hash,v_shipment_id);

  if p_status='delivered' and v_total>0 and v_old.status is distinct from 'delivered' then
    if p_ref_type='purchase' then
      perform 1 from public.purchases
      where id=p_ref_id and company_id=v_company_id and not coalesce(is_received,false)
      for update;
      if not found then raise exception 'Purchase is already received or unavailable for shipment cost capitalization' using errcode='22023'; end if;
      if exists (select 1 from public.grn where purchase_id=p_ref_id and company_id=v_company_id) then
        raise exception 'Purchase shipment cannot be delivered after GRN receipt; use a controlled landed-cost adjustment' using errcode='22023';
      end if;
    end if;

    v_expense := public.rpc_record_expense_v2(
      'shipment:'||v_shipment_id::text||':delivery',
      coalesce(p_shipment_date,current_date),
      'သယ်ယူကုန်ကျ',
      'သယ်ယူကုန်ကျ - '||coalesce(trim(p_carrier_name),'')||
        case when nullif(trim(p_destination),'') is not null then ' → '||trim(p_destination) else '' end,
      v_total,'cash',null,'shipment',v_shipment_id
    );

    if p_ref_type='purchase' then
      v_expense_id := nullif(v_expense->>'expense_id','')::uuid;
      if v_expense_id is null then raise exception 'Shipment expense posting did not return an expense id'; end if;
      insert into public.purchase_shipment_costs(company_id,purchase_id,shipment_id,expense_id,amount)
      values(v_company_id,p_ref_id,v_shipment_id,v_expense_id,v_total);
    end if;
  end if;

  insert into public.audit_events(company_id,user_id,event_name,payload_json)
  values(v_company_id,(
    select id from public.profiles
    where auth_user_id=auth.uid()::text and company_id=v_company_id
      and coalesce(is_active,true) and not coalesce(is_deleted,false)
    order by created_at nulls last,id limit 1
  ),case when p_id is null then 'shipment_created' else 'shipment_updated' end,
  jsonb_build_object('shipment_id',v_shipment_id,'status',p_status,'total_charge',v_total,'expense_posted',v_expense is not null));

  return jsonb_build_object('success',true,'shipment_id',v_shipment_id,'total_charge',v_total,'expense',v_expense);
end;
$function$;

create or replace function public.rpc_delete_shipment_v2(p_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_shipment public.shipments%rowtype;
begin
  perform public.fn_assert_manual_permission(array['shipments']);
  if v_company_id is null then raise exception 'No company context' using errcode='42501'; end if;
  select * into v_shipment from public.shipments
  where id=p_id and company_id=v_company_id for update;
  if not found then raise exception 'Shipment not found in active company' using errcode='42501'; end if;
  if v_shipment.status='delivered' or exists(
    select 1 from public.expenses e where e.company_id=v_company_id
      and e.ref_type='shipment' and e.ref_id=p_id and not e.is_voided
  ) then
    raise exception 'A delivered or financially posted shipment cannot be deleted; use a controlled reversal' using errcode='22023';
  end if;
  delete from public.shipment_requests where shipment_id=p_id and company_id=v_company_id;
  delete from public.shipments where id=p_id and company_id=v_company_id;
  insert into public.audit_events(company_id,user_id,event_name,payload_json)
  values(v_company_id,(
    select id from public.profiles
    where auth_user_id=auth.uid()::text and company_id=v_company_id
      and coalesce(is_active,true) and not coalesce(is_deleted,false)
    order by created_at nulls last,id limit 1
  ),'shipment_deleted',jsonb_build_object('shipment_id',p_id,'status',v_shipment.status));
  return jsonb_build_object('success',true,'deleted',true);
end;
$function$;

revoke all on function public.rpc_save_shipment_v2(uuid,text,text,uuid,date,text,text,text,text,text,text,text,numeric,numeric,numeric,text,text) from public, anon;
revoke all on function public.rpc_delete_shipment_v2(uuid) from public, anon;
grant execute on function public.rpc_save_shipment_v2(uuid,text,text,uuid,date,text,text,text,text,text,text,text,numeric,numeric,numeric,text,text) to authenticated;
grant execute on function public.rpc_delete_shipment_v2(uuid) to authenticated;
revoke insert, update, delete on public.shipments from public, anon, authenticated;
grant select on public.shipments to authenticated;

-- Harden the legacy damage-inventory adjustment path. The trigger must never
-- decrement another tenant's product or allow a damage write to create stock
-- below zero; the stock change and balanced ledger batch stay atomic.
create or replace function public.fn_handle_damage()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_profile_id uuid;
  v_stock_qty numeric;
  v_cost numeric(18,4);
  v_group_id uuid := uuid_generate_v4();
begin
  perform public.fn_assert_manual_permission(array['damaged_stock']);
  if auth.uid() is null or v_company_id is null
     or new.company_id is distinct from v_company_id then
    raise exception 'Damage record does not belong to the authenticated company' using errcode = '42501';
  end if;
  if new.product_id is null or new.quantity is null or new.quantity <= 0
     or new.quantity::text in ('NaN', 'Infinity', '-Infinity') then
    raise exception 'Damage quantity and product are invalid' using errcode = '22023';
  end if;

  select p.stock_qty, coalesce(p.landing_cost, p.base_cost, 0)
    into v_stock_qty, v_cost
  from public.products p
  where p.id = new.product_id
    and p.company_id = v_company_id
    and not coalesce(p.is_deleted, false)
  for update;
  if not found then
    raise exception 'Damage product does not belong to the active company' using errcode = '42501';
  end if;
  if coalesce(v_stock_qty, 0) < new.quantity then
    raise exception 'Insufficient stock for damage adjustment' using errcode = '22023';
  end if;

  select p.id into v_profile_id
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and p.company_id = v_company_id
    and coalesce(p.is_active, true)
    and not coalesce(p.is_deleted, false)
  order by p.created_at nulls last, p.id
  limit 1;
  if v_profile_id is null then
    raise exception 'Active staff profile not found' using errcode = '42501';
  end if;

  update public.products
  set stock_qty = stock_qty - new.quantity
  where id = new.product_id
    and company_id = v_company_id
    and coalesce(stock_qty, 0) >= new.quantity;
  if not found then
    raise exception 'Stock changed during damage adjustment; retry the operation' using errcode = '40001';
  end if;

  insert into public.ledger(
    company_id, account_code, debit, credit, ref_id, entry_group_id, description
  ) values
    (v_company_id, '5100', new.quantity * v_cost, 0, new.id, v_group_id,
     'Damage Loss: ' || coalesce(new.reason, 'Inventory damage')),
    (v_company_id, '1200', 0, new.quantity * v_cost, new.id, v_group_id,
     'Stock Reduction (Damage)');

  insert into public.audit_events(company_id, user_id, event_name, payload_json)
  values (v_company_id, v_profile_id, 'damage_inventory_posted', jsonb_build_object(
    'damage_id', new.id, 'product_id', new.product_id,
    'quantity', new.quantity, 'unit_cost', v_cost,
    'stock_before', v_stock_qty, 'stock_after', v_stock_qty - new.quantity,
    'ledger_entry_group_id', v_group_id
  ));

  return new;
end;
$function$;

-- Retain the legacy RPC entry point, but it can only finalize a fully GRN-received PO.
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
  if auth.uid() is null then raise exception 'Authentication required' using errcode = '42501'; end if;
  perform public.fn_assert_manual_permission(array['grn']);
  perform public.fn_assert_manual_permission(array['purchases']);
  v_my_company_id := public.current_company_id();
  if v_my_company_id is null or p_company_id is null or v_my_company_id <> p_company_id then
    raise exception 'Forbidden: company context does not match authenticated user' using errcode = '42501';
  end if;
  if p_purchase_id is null then raise exception 'purchase_id is required'; end if;

  select * into v_purchase from public.purchases
  where id = p_purchase_id and company_id = p_company_id
  for update;
  if not found then raise exception 'Purchase not found in active company' using errcode = '42501'; end if;
  if v_purchase.is_received then raise exception 'Purchase is already fully received'; end if;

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
  where p.auth_user_id = auth.uid()::text and p.company_id = v_my_company_id
    and not coalesce(p.is_deleted, false) and coalesce(p.is_active, true)
  order by p.created_at nulls last, p.id limit 1;

  update public.purchases
  set is_received = true, received_at = v_now, received_by = v_received_by
  where id = p_purchase_id and company_id = p_company_id;

  return jsonb_build_object('success', true, 'purchase_id', p_purchase_id,
    'po_no', v_purchase.po_no, 'received_at', v_now, 'received_by', v_received_by,
    'grand_total', v_purchase.grand_total,
    'ledger_entry_group_id', (select ledger_entry_group_id from public.purchases where id = p_purchase_id),
    'note', 'GRN posts stock; Purchase finalization posts the financial batch once');
end;
$function$;

revoke all on function public.rpc_create_grn_v2(text, uuid, date, text, text, text, jsonb, uuid) from public, anon;
grant execute on function public.rpc_create_grn_v2(text, uuid, date, text, text, text, jsonb, uuid) to authenticated, service_role;
revoke all on function public.rpc_delete_grn_v2(uuid) from public, anon;
grant execute on function public.rpc_delete_grn_v2(uuid) to authenticated, service_role;
revoke all on function public.rpc_receive_purchase(uuid, uuid, text) from public, anon, service_role;
grant execute on function public.rpc_receive_purchase(uuid, uuid, text) to authenticated;


-- Immutable damaged-stock disposition journal. Partial returns/resales reduce
-- qty_remaining while preserving the original GRN cost basis for auditability.
create table if not exists public.damaged_stock_dispositions (
  id uuid primary key default uuid_generate_v4(),
  company_id uuid not null,
  damaged_stock_id uuid not null references public.damaged_stock(id) on delete restrict,
  action text not null check (action in ('supplier_return','discounted_resale','write_off')),
  quantity numeric(18,2) not null check (quantity > 0 and quantity::text not in ('NaN','Infinity','-Infinity')),
  supplier_amount numeric(18,2) not null default 0 check (supplier_amount >= 0),
  freight_loss_amount numeric(18,2) not null default 0 check (freight_loss_amount >= 0),
  resale_unit_price numeric(18,2),
  transaction_id uuid references public.transactions(id) on delete restrict,
  ledger_entry_group_id uuid,
  idempotency_key text not null,
  request_hash text not null,
  note text,
  created_by uuid not null references public.profiles(id) on delete restrict,
  created_at timestamptz not null default now(),
  unique(company_id, idempotency_key)
);
create index if not exists damaged_stock_dispositions_item_created_idx
  on public.damaged_stock_dispositions(company_id, damaged_stock_id, created_at);
alter table public.damaged_stock_dispositions enable row level security;
revoke all on table public.damaged_stock_dispositions from public, anon, authenticated;
drop policy if exists damaged_stock_dispositions_company_read on public.damaged_stock_dispositions;
create policy damaged_stock_dispositions_company_read
  on public.damaged_stock_dispositions for select to authenticated
  using (company_id = public.current_company_id());
grant select on table public.damaged_stock_dispositions to authenticated;

-- Return quarantined goods to the supplier using the supplier cost only for AP.
-- The non-recoverable freight portion is expensed; inventory is credited at landed cost.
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
  v_group_id uuid := uuid_generate_v4();
  v_disposition_id uuid := uuid_generate_v4();
  v_request_hash text;
  v_existing_id uuid;
  v_existing_hash text;
  v_existing_group uuid;
begin
  perform public.fn_assert_manual_permission(array['damaged_stock']);
  perform public.fn_assert_manual_permission(array['purchases']);
  if v_company_id is null then
    raise exception 'Active company context required' using errcode = '42501';
  end if;
  if p_idempotency_key is null or length(trim(p_idempotency_key)) < 8
     or length(p_idempotency_key) > 128 then
    raise exception 'A valid idempotency key is required' using errcode = '22023';
  end if;
  if p_damaged_stock_id is null or p_quantity is null or p_quantity <= 0
     or p_quantity::text in ('NaN','Infinity','-Infinity')
     or round(p_quantity,2) <> p_quantity then
    raise exception 'Return quantity must be a positive value with at most 2 decimals' using errcode = '22023';
  end if;

  v_request_hash := encode(digest(jsonb_build_object(
    'action','supplier_return',
    'damaged_stock_id',p_damaged_stock_id,
    'quantity',p_quantity,
    'note',nullif(trim(p_note),'')
  )::text,'sha256'),'hex');
  perform pg_advisory_xact_lock(hashtextextended(
    v_company_id::text || ':damaged_stock_disposition:' || trim(p_idempotency_key),0
  ));
  select d.id,d.request_hash,d.ledger_entry_group_id
    into v_existing_id,v_existing_hash,v_existing_group
  from public.damaged_stock_dispositions d
  where d.company_id=v_company_id and d.idempotency_key=trim(p_idempotency_key);
  if found then
    if v_existing_hash is distinct from v_request_hash then
      raise exception 'Idempotency key was reused with a different supplier-return payload' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'disposition_id',v_existing_id,
      'ledger_entry_group_id',v_existing_group,'idempotent_replay',true);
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
  if coalesce(v_damage.unit_cost,0) < 0 or coalesce(v_damage.landed_unit_cost,0) < 0 then
    raise exception 'Supplier and landed unit costs cannot be negative' using errcode='22023';
  end if;
  if coalesce(v_damage.landed_unit_cost,0) < coalesce(v_damage.unit_cost,0) then
    raise exception 'Landed unit cost cannot be below supplier unit cost' using errcode='22023';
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
  v_inventory_value := round(v_quantity * v_damage.landed_unit_cost,2);
  v_supplier_amount := round(v_quantity * v_damage.unit_cost,2);
  v_freight_loss := v_inventory_value - v_supplier_amount;
  if v_freight_loss < 0 then
    raise exception 'Supplier return freight allocation is negative; review the GRN cost basis' using errcode='22023';
  end if;
  v_remaining := v_damage.qty_remaining - v_quantity;

  insert into public.damaged_stock_dispositions(
    id,company_id,damaged_stock_id,action,quantity,supplier_amount,
    freight_loss_amount,ledger_entry_group_id,idempotency_key,request_hash,note,created_by
  ) values (
    v_disposition_id,v_company_id,v_damage.id,'supplier_return',v_quantity,
    v_supplier_amount,v_freight_loss,v_group_id,trim(p_idempotency_key),
    v_request_hash,nullif(trim(p_note),''),v_profile_id
  );

  insert into public.ledger(
    company_id,account_code,debit,credit,ref_id,entry_group_id,description
  ) values
    (v_company_id,'2100',v_supplier_amount,0,v_disposition_id,v_group_id,
      'Supplier Return — AP reduction'),
    (v_company_id,'5200',v_freight_loss,0,v_disposition_id,v_group_id,
      'Supplier Return — non-recoverable freight loss'),
    (v_company_id,'1200',0,v_inventory_value,v_disposition_id,v_group_id,
      'Supplier Return — quarantined inventory reduction');

  update public.contacts
  set current_balance=coalesce(current_balance,0)-v_supplier_amount
  where id=v_supplier.id and company_id=v_company_id;
  if not found then raise exception 'Supplier balance update failed'; end if;

  update public.damaged_stock
  set qty_remaining=v_remaining,
      disposition=case
        when v_remaining > 0 then 'partially_disposed'
        when exists (
          select 1 from public.damaged_stock_dispositions d
          where d.company_id=v_company_id and d.damaged_stock_id=v_damage.id
            and d.action <> 'supplier_return'
        ) then 'disposed'
        else 'returned'
      end
  where id=v_damage.id and company_id=v_company_id;

  insert into public.audit_events(company_id,user_id,event_name,payload_json)
  values(v_company_id,v_profile_id,'damaged_stock_supplier_returned',jsonb_build_object(
    'damaged_stock_id',v_damage.id,'disposition_id',v_disposition_id,
    'source_grn_id',v_damage.source_grn_id,'quantity',v_quantity,
    'qty_remaining',v_remaining,'supplier_amount',v_supplier_amount,
    'freight_loss_amount',v_freight_loss,'inventory_value',v_inventory_value,
    'ledger_entry_group_id',v_group_id
  ));

  return jsonb_build_object('success',true,'disposition_id',v_disposition_id,
    'damaged_stock_id',v_damage.id,'quantity_returned',v_quantity,
    'qty_remaining',v_remaining,'supplier_amount',v_supplier_amount,
    'freight_loss_amount',v_freight_loss,'inventory_value',v_inventory_value,
    'ledger_entry_group_id',v_group_id);
end;
$function$;

revoke all on function public.rpc_return_damaged_stock_to_supplier(text,uuid,numeric,text) from public,anon;
grant execute on function public.rpc_return_damaged_stock_to_supplier(text,uuid,numeric,text) to authenticated;


-- Discounted resale reuses the canonical POS posting engine. Quarantined
-- quantity is made temporarily available under a product row lock, its landed
-- cost is used for COGS, and the sellable stock balance is restored exactly.
create or replace function public.rpc_resell_damaged_stock_v2(
  p_idempotency_key text,
  p_damaged_stock_id uuid,
  p_quantity numeric,
  p_unit_price numeric,
  p_customer_id uuid default null,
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
  v_product_stock numeric(18,2);
  v_stock_after numeric(18,2);
  v_old_landing_cost numeric(18,4);
  v_product_price numeric(18,2);
  v_allow_price_edit boolean := false;
  v_quantity numeric(18,2);
  v_unit_price numeric(18,2);
  v_total numeric(18,2);
  v_remaining numeric(18,2);
  v_request_hash text;
  v_existing_id uuid;
  v_existing_hash text;
  v_existing_tx uuid;
  v_existing_group uuid;
  v_request_id uuid := uuid_generate_v4();
  v_disposition_id uuid := uuid_generate_v4();
  v_result jsonb;
  v_transaction_id uuid;
  v_group_id uuid;
  v_draft jsonb;
begin
  perform public.fn_assert_manual_permission(array['damaged_stock']);
  perform public.fn_assert_manual_permission(array['pos']);
  if v_company_id is null then
    raise exception 'Active company context required' using errcode='42501';
  end if;
  if p_idempotency_key is null or length(trim(p_idempotency_key)) < 8
     or length(p_idempotency_key) > 128 then
    raise exception 'A valid idempotency key is required' using errcode='22023';
  end if;
  if p_damaged_stock_id is null or p_quantity is null or p_quantity <= 0
     or p_quantity::text in ('NaN','Infinity','-Infinity')
     or round(p_quantity,2) <> p_quantity then
    raise exception 'Resale quantity must be positive with at most 2 decimals' using errcode='22023';
  end if;
  if p_unit_price is null or p_unit_price <= 0
     or p_unit_price::text in ('NaN','Infinity','-Infinity')
     or round(p_unit_price,2) <> p_unit_price then
    raise exception 'Resale unit price must be positive with at most 2 decimals' using errcode='22023';
  end if;

  v_request_hash := encode(digest(jsonb_build_object(
    'action','discounted_resale',
    'damaged_stock_id',p_damaged_stock_id,
    'quantity',p_quantity,
    'unit_price',p_unit_price,
    'customer_id',p_customer_id,
    'note',nullif(trim(p_note),'')
  )::text,'sha256'),'hex');
  perform pg_advisory_xact_lock(hashtextextended(
    v_company_id::text || ':damaged_stock_disposition:' || trim(p_idempotency_key),0
  ));
  select d.id,d.request_hash,d.transaction_id,d.ledger_entry_group_id
    into v_existing_id,v_existing_hash,v_existing_tx,v_existing_group
  from public.damaged_stock_dispositions d
  where d.company_id=v_company_id and d.idempotency_key=trim(p_idempotency_key);
  if found then
    if v_existing_hash is distinct from v_request_hash then
      raise exception 'Idempotency key was reused with a different discounted-resale payload' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'disposition_id',v_existing_id,
      'transaction_id',v_existing_tx,'ledger_entry_group_id',v_existing_group,
      'idempotent_replay',true);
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
  if p_quantity > v_damage.qty_remaining then
    raise exception 'Resale quantity exceeds remaining quarantined quantity' using errcode='22023';
  end if;
  if coalesce(v_damage.landed_unit_cost,0) <= 0 then
    raise exception 'Damaged stock landed cost must be positive for resale COGS' using errcode='22023';
  end if;

  select coalesce(c.allow_price_edit,false) into v_allow_price_edit
  from public.companies c where c.id=v_company_id;
  if not v_allow_price_edit then
    raise exception 'Discounted resale requires company price override to be enabled' using errcode='42501';
  end if;

  if p_customer_id is not null then
    perform 1 from public.contacts c
    where c.id=p_customer_id and c.company_id=v_company_id
      and lower(coalesce(c.contact_type,'')) in ('customer','both')
      and not coalesce(c.is_deleted,false)
    for update;
    if not found then raise exception 'Customer not found in active company' using errcode='42501'; end if;
  end if;

  select p.id into v_profile_id
  from public.profiles p
  where p.auth_user_id=auth.uid()::text and p.company_id=v_company_id
    and coalesce(p.is_active,true) and not coalesce(p.is_deleted,false)
  order by p.created_at nulls last,p.id limit 1;
  if v_profile_id is null then raise exception 'Active staff profile not found' using errcode='42501'; end if;

  select coalesce(p.stock_qty,0),p.landing_cost,p.selling_price
    into v_product_stock,v_old_landing_cost,v_product_price
  from public.products p
  where p.id=v_damage.product_id and p.company_id=v_company_id
    and not coalesce(p.is_deleted,false)
  for update;
  if not found then raise exception 'Damaged-stock product not found in active company' using errcode='42501'; end if;
  if v_product_price is null or p_unit_price >= v_product_price then
    raise exception 'Discounted resale price must be below the current standard selling price' using errcode='22023';
  end if;

  v_quantity := p_quantity::numeric(18,2);
  v_unit_price := p_unit_price::numeric(18,2);
  v_total := round(v_quantity*v_unit_price,2);
  if v_total <= 0 then raise exception 'Discounted resale total must be positive' using errcode='22023'; end if;
  v_remaining := v_damage.qty_remaining-v_quantity;

  -- Hold the product row lock through POS posting. The base POS RPC deducts
  -- this temporary quantity and records the damaged landed cost as cost_at_sale.
  update public.products
  set stock_qty=coalesce(stock_qty,0)+v_quantity,
      landing_cost=v_damage.landed_unit_cost
  where id=v_damage.product_id and company_id=v_company_id;

  v_draft := jsonb_build_object(
    'occurred_at',now(),
    'parties',jsonb_build_object(
      'customer_id',coalesce(p_customer_id::text,''),
      'staff_profile_id',v_profile_id::text
    ),
    'references',jsonb_build_object('external_ref','DAMAGED_STOCK_RESALE:'||v_damage.id::text),
    'totals',jsonb_build_object('grand_total',v_total,'amount_paid',v_total),
    'payment',jsonb_build_object('payment_type','cash','bank_account_id',''),
    'lines',jsonb_build_array(jsonb_build_object(
      'product_id',v_damage.product_id,'qty',v_quantity,'unit_price',v_unit_price
    ))
  );
  v_result := public.rpc_post_pos_sale_from_draft_v2(
    v_request_id,'damaged-resale:'||trim(p_idempotency_key),v_draft
  );
  if coalesce(v_result->>'status','') <> 'POSTED' then
    raise exception 'Canonical POS posting did not create a new sale: %',coalesce(v_result->>'status','unknown');
  end if;
  v_transaction_id := (v_result->>'transaction_id')::uuid;
  v_group_id := (v_result->>'entry_group_id')::uuid;

  select coalesce(p.stock_qty,0) into v_stock_after
  from public.products p
  where p.id=v_damage.product_id and p.company_id=v_company_id
  for update;
  if v_stock_after is distinct from v_product_stock then
    raise exception 'Temporary quarantine stock was not fully restored after POS posting' using errcode='40001';
  end if;
  update public.products
  set landing_cost=v_old_landing_cost
  where id=v_damage.product_id and company_id=v_company_id;

  update public.transactions
  set payment_type='cash',bank_account_id=null
  where id=v_transaction_id and company_id=v_company_id;
  if not found then raise exception 'Posted damaged-stock resale transaction is missing'; end if;

  insert into public.damaged_stock_dispositions(
    id,company_id,damaged_stock_id,action,quantity,resale_unit_price,
    transaction_id,ledger_entry_group_id,idempotency_key,request_hash,note,created_by
  ) values (
    v_disposition_id,v_company_id,v_damage.id,'discounted_resale',v_quantity,
    v_unit_price,v_transaction_id,v_group_id,trim(p_idempotency_key),
    v_request_hash,nullif(trim(p_note),''),v_profile_id
  );

  update public.damaged_stock
  set qty_remaining=v_remaining,
      disposition=case
        when v_remaining > 0 then 'partially_disposed'
        when exists (
          select 1 from public.damaged_stock_dispositions d
          where d.company_id=v_company_id and d.damaged_stock_id=v_damage.id
            and d.action <> 'discounted_resale'
        ) then 'disposed'
        else 'resold'
      end
  where id=v_damage.id and company_id=v_company_id;

  insert into public.audit_events(company_id,user_id,event_name,payload_json)
  values(v_company_id,v_profile_id,'damaged_stock_discounted_resale',jsonb_build_object(
    'damaged_stock_id',v_damage.id,'disposition_id',v_disposition_id,
    'source_grn_id',v_damage.source_grn_id,'quantity',v_quantity,
    'qty_remaining',v_remaining,'unit_price',v_unit_price,'total_amount',v_total,
    'transaction_id',v_transaction_id,'ledger_entry_group_id',v_group_id,
    'landed_unit_cost',v_damage.landed_unit_cost
  ));

  return jsonb_build_object('success',true,'disposition_id',v_disposition_id,
    'damaged_stock_id',v_damage.id,'quantity_resold',v_quantity,
    'qty_remaining',v_remaining,'unit_price',v_unit_price,'total_amount',v_total,
    'transaction_id',v_transaction_id,'ledger_entry_group_id',v_group_id);
end;
$function$;

revoke all on function public.rpc_resell_damaged_stock_v2(text,uuid,numeric,numeric,uuid,text) from public,anon;
grant execute on function public.rpc_resell_damaged_stock_v2(text,uuid,numeric,numeric,uuid,text) to authenticated;


-- Sales returns of discounted damaged-stock resales restore quarantine quantity,
-- not ordinary product stock. Reversed sales cannot be returned a second time.
create or replace function public.rpc_record_sales_return_v2(
 p_idempotency_key text,
 p_original_transaction_id uuid,
 p_customer_id uuid,
 p_items jsonb,
 p_total_amount numeric,
 p_refund_method text default 'credit',
 p_bank_account_id uuid default null,
 p_note text default null
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
 v_company uuid := public.current_company_id();
 v_return uuid := uuid_generate_v4();
 v_group uuid := uuid_generate_v4();
 v_tx record;
 v_line jsonb;
 v_product uuid;
 v_qty numeric;
 v_price numeric;
 v_input_price numeric;
 v_original_qty numeric;
 v_already_returned numeric;
 v_cost numeric;
 v_cogs numeric := 0;
 v_calc_total numeric := 0;
 v_method text := lower(coalesce(p_refund_method,'credit'));
 v_request_hash text;
 v_existing_id uuid;
 v_existing_hash text;
 v_existing_group uuid;
 v_damaged_stock_id uuid;
 v_damaged_qty numeric;
 v_damaged_remaining numeric;
 v_damaged_new_remaining numeric;
begin
 perform public.fn_assert_manual_permission(array['sales_return']);
 if v_company is null then raise exception 'No company context'; end if;
 if p_idempotency_key is null or length(trim(p_idempotency_key)) < 8
    or length(p_idempotency_key) > 128 then
   raise exception 'A valid idempotency key is required' using errcode='22023';
 end if;
 if p_items is null or jsonb_typeof(p_items) <> 'array'
    or jsonb_array_length(p_items)=0 or jsonb_array_length(p_items)>200 then
   raise exception 'Return must contain between 1 and 200 items' using errcode='22023';
 end if;
 v_request_hash := encode(digest(jsonb_build_object(
   'original_transaction_id',p_original_transaction_id,'customer_id',p_customer_id,
   'items',p_items,'total_amount',p_total_amount,'refund_method',v_method,
   'bank_account_id',case when v_method='cash' then p_bank_account_id else null end,
   'note',p_note
 )::text,'sha256'),'hex');
 perform pg_advisory_xact_lock(hashtextextended(v_company::text||':sales_return:'||trim(p_idempotency_key),0));
 select sr.id,sr.request_hash,sr.ledger_entry_group_id
 into v_existing_id,v_existing_hash,v_existing_group
 from public.sales_returns sr
 where sr.company_id=v_company and sr.idempotency_key=trim(p_idempotency_key);
 if found then
   if v_existing_hash is distinct from v_request_hash then
     raise exception 'Idempotency key was already used for a different sales return' using errcode='22023';
   end if;
   return jsonb_build_object('success',true,'sales_return_id',v_existing_id,
     'ledger_entry_group_id',v_existing_group,'idempotent_replay',true);
 end if;

 if p_original_transaction_id is null then raise exception 'Original transaction is required'; end if;
 if p_total_amount is null or p_total_amount<=0
    or p_total_amount::text in ('NaN','Infinity','-Infinity') then
   raise exception 'Return amount must be positive and finite' using errcode='22023';
 end if;
 if v_method not in ('credit','cash') then raise exception 'refund_method must be credit or cash'; end if;
 if v_method='credit' and p_customer_id is null then
   raise exception 'Customer is required for credit refund' using errcode='22023';
 end if;
 if exists (
   select 1 from (
     select nullif(item->>'product_id','')::uuid as product_id
     from jsonb_array_elements(p_items) as x(item)
     group by nullif(item->>'product_id','')::uuid
     having count(*)>1
   ) duplicates
 ) then
   raise exception 'Duplicate product lines are not allowed in a sales return' using errcode='22023';
 end if;

 select t.* into v_tx
 from public.transactions t
 where t.id=p_original_transaction_id and t.company_id=v_company and t.is_posted=true
 for update;
 if not found then raise exception 'Original posted transaction not found'; end if;
 if coalesce(v_tx.is_reversed,false) then
   raise exception 'Reversed sale cannot receive another sales return' using errcode='22023';
 end if;
 if v_tx.customer_id is distinct from p_customer_id then
   raise exception 'Return customer does not match original sale';
 end if;

 if p_customer_id is not null then
   perform 1 from public.contacts c
   where c.id=p_customer_id and c.company_id=v_company
     and c.is_deleted=false
   for update;
   if not found then raise exception 'Customer not found'; end if;
 end if;

 if v_method='cash' then
   if p_bank_account_id is null then raise exception 'Bank/cash account is required for cash refund'; end if;
   perform 1 from public.bank_accounts
   where id=p_bank_account_id and company_id=v_company and is_active=true and is_deleted=false
   for update;
   if not found then raise exception 'Bank account not found or inactive'; end if;
 elsif p_bank_account_id is not null then
   raise exception 'Credit refund cannot include bank account';
 end if;

 for v_line in select * from jsonb_array_elements(p_items) loop
   v_product:=nullif(v_line->>'product_id','')::uuid;
   v_qty:=coalesce(nullif(v_line->>'return_qty','')::numeric,0);
   v_input_price:=coalesce(nullif(v_line->>'unit_price','')::numeric,0);
   if v_product is null or v_qty<=0
      or v_qty::text in ('NaN','Infinity','-Infinity')
      or round(v_qty,2)<>v_qty then
     raise exception 'Invalid return item quantity';
   end if;

   select ti.quantity,ti.unit_price,ti.cost_at_sale
   into v_original_qty,v_price,v_cost
   from public.transaction_items ti
   where ti.transaction_id=p_original_transaction_id and ti.product_id=v_product
   for update;
   if not found then raise exception 'Product was not sold on original transaction'; end if;
   if v_input_price::text in ('NaN','Infinity','-Infinity')
      or round(v_input_price,2)<>v_input_price
      or abs(v_input_price-v_price)>0.01 then
     raise exception 'Return unit price does not match original sale';
   end if;

   select coalesce(sum((sr_item->>'return_qty')::numeric),0)
   into v_already_returned
   from public.sales_returns sr
   cross join lateral jsonb_array_elements(sr.items) sr_item
   where sr.original_transaction_id=p_original_transaction_id
     and sr.is_voided=false
     and nullif(sr_item->>'product_id','')::uuid=v_product;
   if v_qty>(v_original_qty-coalesce(v_already_returned,0)) then
     raise exception 'Return quantity exceeds sold quantity for product %',v_product;
   end if;

   v_damaged_stock_id := null;
   select ds.id,ds.qty,ds.qty_remaining
   into v_damaged_stock_id,v_damaged_qty,v_damaged_remaining
   from public.damaged_stock_dispositions d
   join public.damaged_stock ds
     on ds.id=d.damaged_stock_id and ds.company_id=d.company_id
   where d.company_id=v_company
     and d.transaction_id=p_original_transaction_id
     and d.action='discounted_resale'
     and ds.product_id=v_product
   for update of ds;

   if v_damaged_stock_id is not null then
     v_damaged_new_remaining:=coalesce(v_damaged_remaining,0)+v_qty;
     if v_damaged_new_remaining>v_damaged_qty then
       raise exception 'Damaged-stock return exceeds original quarantine quantity';
     end if;
     update public.damaged_stock
     set qty_remaining=v_damaged_new_remaining,
         disposition=case when v_damaged_new_remaining>=v_damaged_qty
           then 'quarantine' else 'partially_disposed' end
     where id=v_damaged_stock_id and company_id=v_company;
   else
     perform 1 from public.products
     where id=v_product and company_id=v_company and is_deleted=false
     for update;
     if not found then raise exception 'Product not found'; end if;
     update public.products
     set stock_qty=coalesce(stock_qty,0)+v_qty
     where id=v_product and company_id=v_company;
   end if;

   v_calc_total:=v_calc_total+(v_qty*v_price);
   v_cogs:=v_cogs+(v_qty*coalesce(v_cost,0));
 end loop;

 if abs(v_calc_total-p_total_amount)>0.01 then
   raise exception 'Return total does not match item totals';
 end if;

 insert into public.sales_returns(
   id,company_id,original_transaction_id,customer_id,items,total_amount,
   refund_method,bank_account_id,note,ledger_entry_group_id,is_voided,
   created_at,idempotency_key,request_hash
 ) values (
   v_return,v_company,p_original_transaction_id,p_customer_id,p_items,p_total_amount,
   v_method,case when v_method='cash' then p_bank_account_id end,p_note,
   v_group,false,now(),trim(p_idempotency_key),v_request_hash
 );

 insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at,bank_account_id)
 values
 (v_company,'4000',p_total_amount,0,v_group,v_return,'Sales Return - Revenue reversal',now(),null),
 (v_company,'1200',v_cogs,0,v_group,v_return,'Sales Return - Inventory restored',now(),null),
 (v_company,'5000',0,v_cogs,v_group,v_return,'Sales Return - COGS reversal',now(),null);

 if v_method='credit' then
   update public.contacts set current_balance=coalesce(current_balance,0)-p_total_amount
   where id=p_customer_id and company_id=v_company;
   insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at)
   values(v_company,'1100',0,p_total_amount,v_group,v_return,'Sales Return - Customer credit',now());
 else
   update public.bank_accounts set current_balance=coalesce(current_balance,0)-p_total_amount
   where id=p_bank_account_id and company_id=v_company;
   insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at,bank_account_id)
   values(v_company,'1001',0,p_total_amount,v_group,v_return,'Sales Return - Refund',now(),p_bank_account_id);
 end if;

 return jsonb_build_object('success',true,'sales_return_id',v_return,
   'ledger_entry_group_id',v_group,'cogs_reversed',v_cogs);
end;
$function$;

revoke all on function public.rpc_record_sales_return_v2(text,uuid,uuid,jsonb,numeric,text,uuid,text) from public,anon;
grant execute on function public.rpc_record_sales_return_v2(text,uuid,uuid,jsonb,numeric,text,uuid,text) to authenticated;


-- Make POS reversal one-time and restore discounted damaged sales to quarantine.
alter table public.transactions
  add column if not exists is_reversed boolean not null default false;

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
  v_is_admin boolean := public.is_admin();
  v_entry_group_id uuid;
  v_rev_group_id uuid := uuid_generate_v4();
  v_total numeric(18,2);
  v_received numeric(18,2);
  v_ar numeric(18,2);
  v_customer_id uuid;
  v_is_posted boolean;
  v_is_reversed boolean;
  v_item record;
  v_damaged_stock_id uuid;
  v_damaged_qty numeric(18,2);
  v_damaged_remaining numeric(18,2);
  v_damaged_new_remaining numeric(18,2);
begin
  if v_company_id is null then raise exception 'No company context'; end if;
  if p_request_id is null then raise exception 'request_id is required'; end if;
  if p_transaction_id is null then raise exception 'transaction_id is required'; end if;
  if not v_is_admin then raise exception 'Admin only reversal' using errcode='42501'; end if;

  select ledger_entry_group_id,total_amount,amount_received,customer_id,
         is_posted,coalesce(is_reversed,false)
  into v_entry_group_id,v_total,v_received,v_customer_id,v_is_posted,v_is_reversed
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
  end if;

  insert into public.ledger(
    company_id,account_code,debit,credit,entry_group_id,ref_id,description,
    reversal_of_entry_group_id,reversal_reason
  )
  select l.company_id,l.account_code,l.credit,l.debit,v_rev_group_id,p_transaction_id,
    'REVERSAL: '||coalesce(p_reason,'(no reason)'),v_entry_group_id,p_reason
  from public.ledger l
  where l.company_id=v_company_id and l.entry_group_id=v_entry_group_id;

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
    'reversal_entry_group_id',v_rev_group_id,'reason',p_reason
  ));

  return jsonb_build_object('status','REVERSED','transaction_id',p_transaction_id,
    'original_entry_group_id',v_entry_group_id,'reversal_entry_group_id',v_rev_group_id);
end;
$function$;

revoke all on function public.rpc_reverse_pos_sale(uuid,uuid,text) from public,anon;
grant execute on function public.rpc_reverse_pos_sale(uuid,uuid,text) to authenticated;


-- Extend company deletion to cover every tenant-owned table introduced by PR #20.
-- This function is replaced only after all referenced tables exist.
create or replace function public.fn_delete_own_account()
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, extensions, pg_temp
as $function$
declare
  v_auth_uid uuid := auth.uid();
  v_company_id uuid := public.current_company_id();
  v_role text;
  v_company_auth_user_ids uuid[] := array[]::uuid[];
begin
  if v_auth_uid is null or v_company_id is null then
    raise exception 'Active company profile not found' using errcode = '42501';
  end if;

  -- Resolve the role again within the exact active tenant context. The legacy
  -- helper is retained as a consistency check, but is not trusted across tenants.
  v_role := lower(coalesce(public.current_user_role(), ''));
  select lower(coalesce(p.role, '')) into v_role
  from public.profiles p
  where p.auth_user_id = v_auth_uid::text
    and p.company_id = v_company_id
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
  order by p.created_at nulls last, p.id
  limit 1;

  if v_role not in ('admin', 'owner') then
    raise exception 'Only an active company Admin or Owner can delete company data' using errcode = '42501';
  end if;

  -- Storage objects must be removed through the Storage API, never by deleting
  -- storage.objects rows in SQL. Fail before any company data is changed.
  if exists (
    select 1
    from storage.objects o
    where o.bucket_id = 'company-logos'
      and o.name like v_company_id::text || '.%'
  ) or exists (
    select 1
    from public.profiles p
    join auth.users u
      on u.id = case
        when p.auth_user_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
        then p.auth_user_id::uuid
        else null
      end
    join storage.objects o on o.owner_id = u.id::text
    where p.company_id = v_company_id
      and not exists (
        select 1
        from public.profiles other_profile
        where other_profile.auth_user_id = p.auth_user_id
          and other_profile.company_id <> v_company_id
      )
  ) then
    raise exception 'Company-owned or staff-owned Storage objects must be removed through the Supabase Storage API before deleting the company'
      using errcode = '55000';
  end if;

  -- Remove company-scoped support/AI records before their referenced contacts,
  -- conversations, and Auth identities are deleted.
  delete from public.support_pending_orders where company_id = v_company_id;
  delete from public.support_tickets where company_id = v_company_id;
  delete from public.support_conversations where company_id = v_company_id;
  delete from public.ai_config where company_id = v_company_id;

  -- Remove new PR #20 child journals before their referenced business rows.
  delete from public.damaged_stock_dispositions where company_id = v_company_id;
  delete from public.grn_product_cost_snapshots where company_id = v_company_id;
  delete from public.grn_receipt_tombstones where company_id = v_company_id;
  delete from public.purchase_shipment_costs where company_id = v_company_id;
  delete from public.shipment_requests where company_id = v_company_id;

  delete from public.transaction_items
  where transaction_id in (select id from public.transactions where company_id = v_company_id);
  delete from public.transactions where company_id = v_company_id;
  delete from public.sales_returns where company_id = v_company_id;
  delete from public.ar_payments
  where contact_id in (select id from public.contacts where company_id = v_company_id);
  delete from public.ap_payments
  where contact_id in (select id from public.contacts where company_id = v_company_id);
  delete from public.contacts where company_id = v_company_id;
  delete from public.grn_items
  where grn_id in (select id from public.grn where company_id = v_company_id);
  delete from public.grn where company_id = v_company_id;
  delete from public.purchase_items
  where purchase_id in (select id from public.purchases where company_id = v_company_id);
  delete from public.purchases where company_id = v_company_id;
  delete from public.shipments where company_id = v_company_id;
  delete from public.damage_inventory where company_id = v_company_id;
  delete from public.damaged_stock where company_id = v_company_id;
  delete from public.expenses where company_id = v_company_id;
  delete from public.employees where company_id = v_company_id;
  delete from public.ledger where company_id = v_company_id;
  delete from public.audit_events where company_id = v_company_id;
  delete from public.n8n_chat_histories
  where session_id like 'erp-%' and metadata::text like '%' || v_company_id::text || '%';
  delete from public.product_categories
  where product_id in (select id from public.products where company_id = v_company_id);
  delete from public.products where company_id = v_company_id;
  delete from public.categories where company_id = v_company_id;
  delete from public.bank_accounts where company_id = v_company_id;
  delete from public.bank_account_types where company_id = v_company_id;
  delete from public.receipt_settings where company_id = v_company_id;
  delete from public.printer_settings where company_id = v_company_id;
  delete from public.roles where company_id = v_company_id;
  delete from public.uom where company_id = v_company_id;
  delete from public.company_chart_of_accounts where company_id = v_company_id;
  delete from public.sequence_tracker where company_id = v_company_id;
  delete from public.idempotency_keys where company_id = v_company_id;
  delete from public.profile_telegram_map
  where profile_id in (select id from public.profiles where company_id = v_company_id);
  delete from public.request_log where company_id = v_company_id;
  delete from public.request_payloads where company_id = v_company_id;
  delete from public.transport_services where company_id = v_company_id;
  -- Capture only real Auth users linked exclusively to this company. Staff rows
  -- may contain legacy non-UUID placeholders, and a shared Auth identity must
  -- remain intact if it is still linked to another tenant.
  select coalesce(array_agg(distinct u.id), array[]::uuid[])
    into v_company_auth_user_ids
  from public.profiles p
  join auth.users u
    on u.id = case
      when p.auth_user_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      then p.auth_user_id::uuid
      else null
    end
  where p.company_id = v_company_id
    and not exists (
      select 1
      from public.profiles other_profile
      where other_profile.auth_user_id = p.auth_user_id
        and other_profile.company_id <> v_company_id
    );

  delete from public.profiles where company_id = v_company_id;
  delete from public.companies where id = v_company_id;
  -- Remove all Auth identities owned only by this tenant, including the caller.
  delete from auth.users where id = any(v_company_auth_user_ids);
end;
$function$;

revoke all on function public.fn_delete_own_account() from public, anon;
grant execute on function public.fn_delete_own_account() to authenticated;
