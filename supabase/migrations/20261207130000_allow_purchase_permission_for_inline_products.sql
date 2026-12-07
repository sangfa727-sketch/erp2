-- Align Purchase-created Product permission checks with products_insert RLS.
-- The RPC already requires purchases permission; allow that same permission
-- to authorize Product creation inside the Purchase workflow.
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
  if v_new_products then perform public.fn_assert_manual_permission(array['products','purchases']); end if;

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
