-- Company-specific accounting timezone and GRN accounting-date enforcement.
BEGIN;

ALTER TABLE public.companies
  ADD COLUMN IF NOT EXISTS accounting_timezone text NOT NULL DEFAULT 'Asia/Yangon';

DO $preflight$
BEGIN
  IF to_regprocedure('public.current_company_id()') IS NULL
     OR to_regprocedure('public.fn_assert_manual_permission(text[])') IS NULL
     OR to_regprocedure('public.fn_assert_accounting_period_open_date(uuid,date)') IS NULL
     OR to_regclass('public.audit_events') IS NULL
     OR to_regclass('public.profiles') IS NULL
     OR to_regclass('public.company_accounting_period_locks') IS NULL THEN
    RAISE EXCEPTION 'Company timezone migration prerequisites are missing';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_timezone_names WHERE name='Asia/Yangon'
  ) THEN
    RAISE EXCEPTION 'Asia/Yangon timezone is not available in PostgreSQL';
  END IF;
END;
$preflight$;

-- Existing Production grants include table-level INSERT for anon,
-- authenticated and service_role, plus table-level UPDATE for authenticated and
-- service_role. Column-level REVOKE alone cannot override table-level grants.
-- Replace them with explicit compatibility allowlists that exclude timezone.
REVOKE INSERT, UPDATE ON TABLE public.companies FROM PUBLIC, anon, authenticated, service_role;
GRANT INSERT (
  id, name, allow_negative_stock, is_active, created_at,
  receipt_header, receipt_footer, show_logo, printer_paper,
  printer_connection, printer_ip, printer_auto_print, allow_price_edit,
  address, phone, email, logo_url, admin_permission_ceiling
) ON TABLE public.companies TO anon, authenticated, service_role;
GRANT UPDATE (
  id, name, allow_negative_stock, is_active, created_at,
  receipt_header, receipt_footer, show_logo, printer_paper,
  printer_connection, printer_ip, printer_auto_print, allow_price_edit,
  address, phone, email, logo_url, admin_permission_ceiling
) ON TABLE public.companies TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.fn_company_accounting_date(
  p_company_id uuid,
  p_instant timestamptz DEFAULT NULL
)
RETURNS date
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
DECLARE
  v_timezone text;
  v_effective_instant timestamptz;
BEGIN
  IF p_company_id IS NULL THEN
    RAISE EXCEPTION 'Company is required' USING ERRCODE='22023';
  END IF;

  SELECT c.accounting_timezone INTO v_timezone
  FROM public.companies c
  WHERE c.id=p_company_id
  FOR SHARE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Company does not exist' USING ERRCODE='23503';
  END IF;

  v_effective_instant := coalesce(p_instant, clock_timestamp());
  IF v_effective_instant IS NULL THEN
    RAISE EXCEPTION 'Accounting instant is required' USING ERRCODE='22023';
  END IF;

  IF v_timezone IS NULL OR NOT EXISTS (
    SELECT 1 FROM pg_timezone_names z WHERE z.name=v_timezone
  ) THEN
    RAISE EXCEPTION 'Company accounting timezone is invalid; contact the Owner' USING ERRCODE='22023';
  END IF;

  RETURN (v_effective_instant AT TIME ZONE v_timezone)::date;
END;
$function$;

REVOKE ALL ON FUNCTION public.fn_company_accounting_date(uuid,timestamptz)
  FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.rpc_owner_set_company_timezone(p_timezone text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid := public.current_company_id();
  v_profile_id uuid;
  v_old_timezone text;
  v_effective_instant timestamptz;
  v_old_date date;
  v_new_date date;
  v_new_timezone text := nullif(btrim(p_timezone),'');
BEGIN
  IF auth.uid() IS NULL OR v_company_id IS NULL THEN
    RAISE EXCEPTION 'Authenticated active company context required' USING ERRCODE='42501';
  END IF;

  IF v_new_timezone IS NULL OR length(v_new_timezone)>100 OR NOT EXISTS (
    SELECT 1 FROM pg_timezone_names z WHERE z.name=v_new_timezone
  ) THEN
    RAISE EXCEPTION 'Select a valid IANA timezone' USING ERRCODE='22023';
  END IF;

  SELECT p.id INTO v_profile_id
  FROM public.profiles p
  WHERE p.auth_user_id=auth.uid()::text
    AND p.company_id=v_company_id
    AND lower(btrim(coalesce(p.role,'')))='owner'
    AND coalesce(p.is_active,true)
    AND NOT coalesce(p.is_deleted,false)
  ORDER BY p.created_at NULLS LAST,p.id
  LIMIT 1;

  IF v_profile_id IS NULL THEN
    RAISE EXCEPTION 'Only the active Company Owner may change accounting timezone' USING ERRCODE='42501';
  END IF;

  SELECT c.accounting_timezone INTO v_old_timezone
  FROM public.companies c
  WHERE c.id=v_company_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Company not found' USING ERRCODE='23503';
  END IF;

  -- Capture the instant only after acquiring the company lock so a long lock
  -- wait cannot make a midnight boundary check use a stale accounting date.
  v_effective_instant := clock_timestamp();

  IF v_old_timezone IS DISTINCT FROM v_new_timezone THEN
    IF v_old_timezone IS NULL OR NOT EXISTS (
      SELECT 1 FROM pg_timezone_names z WHERE z.name=v_old_timezone
    ) THEN
      RAISE EXCEPTION 'Existing company accounting timezone is invalid; resolve it before changing settings'
        USING ERRCODE='22023';
    END IF;

    -- A timezone change must not move the current accounting date into or out
    -- of a locked period. Check both sides of the same instant before allowing it.
    v_old_date := (v_effective_instant AT TIME ZONE v_old_timezone)::date;
    v_new_date := (v_effective_instant AT TIME ZONE v_new_timezone)::date;
    IF EXISTS (
      SELECT 1 FROM public.company_accounting_period_locks l
      WHERE l.company_id=v_company_id AND l.is_locked
        AND (
          v_old_date BETWEEN l.period_start AND l.period_end
          OR v_new_date BETWEEN l.period_start AND l.period_end
        )
    ) THEN
      RAISE EXCEPTION 'Company timezone cannot change while the current accounting date is covered by a locked period'
        USING ERRCODE='55000';
    END IF;

    UPDATE public.companies
    SET accounting_timezone=v_new_timezone
    WHERE id=v_company_id;

    INSERT INTO public.audit_events(company_id,user_id,event_name,payload_json)
    VALUES (v_company_id,v_profile_id,'company_accounting_timezone_changed',
      jsonb_build_object('before',v_old_timezone,'after',v_new_timezone,
        'reason','Owner changed Company accounting timezone'));
  END IF;

  RETURN jsonb_build_object('success',true,'company_id',v_company_id,
    'accounting_timezone',v_new_timezone,'previous_timezone',v_old_timezone);
END;
$function$;

REVOKE ALL ON FUNCTION public.rpc_owner_set_company_timezone(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rpc_owner_set_company_timezone(text) TO authenticated;

create or replace function public.rpc_create_grn_v2(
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
  v_company_date date;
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
  v_company_date := public.fn_company_accounting_date(v_company_id);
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
    -- Preserve pre-migration idempotent retries that omitted received_date:
    -- an existing GRN's stored business date is the original hash input.
    'received_date', coalesce(p_received_date, (
      select g.received_date from public.grn g
      where g.company_id=v_company_id and g.grn_no=trim(p_grn_no)
    ), v_company_date),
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

  -- Only a new receipt is checked; exact idempotent retries remain readable.
  PERFORM public.fn_assert_accounting_period_open_date(
    v_company_id, coalesce(p_received_date, v_company_date)
  );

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
    coalesce(p_received_date, v_company_date), v_received_by,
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
        company_id, product_id, supplier_id, qty, unit_cost,
        note, status, ap_posted, created_by, source_grn_id,
        source_grn_item_id, disposition, landed_unit_cost, qty_remaining
      ) values (
        v_company_id, v_product_id, p_supplier_id, v_damaged_qty,
        v_cost,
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

  -- GRN deletion creates a reversal in the current accounting period.
  PERFORM public.fn_assert_accounting_period_open_date(v_company_id, public.fn_company_accounting_date(v_company_id));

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

REVOKE ALL ON FUNCTION public.fn_assert_accounting_period_open_date(uuid,date)
  FROM PUBLIC, anon, authenticated, service_role;
NOTIFY pgrst, 'reload schema';

COMMIT;
