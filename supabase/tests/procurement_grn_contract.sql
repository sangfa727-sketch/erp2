-- Static contract checks for PO-linked partial GRN receiving.
-- These checks are safe to run against any database after the migration.

do $procurement_contract$
declare
  v_create text;
  v_delete text;
  v_purchase_trigger text;
  v_purchase_guard text;
  v_damage text;
  v_item_guard text;
  v_receive text;
  v_purchase_save text;
  v_ship_save text;
  v_ship_delete text;
begin
  if not exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'purchase_items'
      and column_name = 'received_qty'
  ) then
    raise exception 'PROCUREMENT: purchase_items.received_qty is missing';
  end if;

  if exists (
    select 1
    from public.purchases p
    join public.purchase_items pi on pi.purchase_id = p.id
    where p.is_received = true and pi.received_qty <> pi.qty
  ) then
    raise exception 'PROCUREMENT: legacy fully received PO lines were not backfilled';
  end if;

  if not exists (
    select 1
    from pg_trigger t
    where t.tgrelid = 'public.purchase_items'::regclass
      and t.tgname = 'trg_guard_received_purchase_item'
      and t.tgenabled = 'O'
      and not t.tgisinternal
  ) then
    raise exception 'PROCUREMENT: received PO item guard is missing or disabled after migration';
  end if;

  if not exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'purchases'
      and column_name = 'prepaid_amount'
  ) then
    raise exception 'PROCUREMENT: purchases.prepaid_amount is missing';
  end if;

  -- grand_total is a stored generated column. PostgreSQL exposes NEW.generated
  -- values as NULL in BEFORE triggers, so the guard must compare against OLD
  -- and exclude grand_total from NEW/OLD JSON comparisons.
  if not exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'purchases'
      and column_name = 'grand_total' and is_generated = 'ALWAYS'
  ) then
    raise exception 'PROCUREMENT: purchases.grand_total must remain a generated column';
  end if;

  if not exists (
    select 1 from information_schema.columns
    where table_schema='public' and table_name='damaged_stock'
      and column_name='total_cost'
      and is_generated='ALWAYS'
      and generation_expression='(qty * unit_cost)'
  ) then
    raise exception 'GRN: damaged_stock.total_cost must be generated from supplier unit cost';
  end if;
  v_purchase_guard := pg_get_functiondef('public.fn_guard_received_purchase()'::regprocedure);
  if position('to_jsonb(new) - ''prepaid_amount'' - ''grand_total''' in lower(v_purchase_guard)) = 0
     or position('to_jsonb(new) - ''amount_paid'' - ''grand_total''' in lower(v_purchase_guard)) = 0
     or position('to_jsonb(new) - ''ledger_entry_group_id'' - ''amount_paid'' - ''grand_total''' in lower(v_purchase_guard)) = 0
     or position('coalesce(old.grand_total, 0)' in lower(v_purchase_guard)) = 0
     or position('new.grand_total is distinct from old.grand_total' in lower(v_purchase_guard)) > 0 then
    raise exception 'PROCUREMENT: BEFORE purchase guard must handle generated grand_total without rejecting valid PO updates';
  end if;

  if not exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'grn_items'
      and column_name = 'purchase_item_id'
  ) then
    raise exception 'PROCUREMENT: grn_items.purchase_item_id is missing';
  end if;

  if not exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'grn'
      and column_name = 'purchase_id'
  ) then
    raise exception 'PROCUREMENT: grn.purchase_id is missing';
  end if;

  if to_regclass('public.grn_receipt_tombstones') is null then
    raise exception 'PROCUREMENT: GRN reversal tombstone table is missing';
  end if;

  if to_regprocedure('public.rpc_create_grn_v2(text,uuid,date,text,text,text,jsonb)') is not null then
    raise exception 'PROCUREMENT: legacy GRN RPC overload remains callable';
  end if;

  v_create := pg_get_functiondef(
    'public.rpc_create_grn_v2(text,uuid,date,text,text,text,jsonb,uuid)'::regprocedure
  );
  foreach v_item_guard in array array[
    'p_purchase_id',
    'fn_assert_manual_permission(array[''grn''])',
    'fn_assert_manual_permission(array[''purchases''])',
    'purchase order is required for every new grn receipt',
    'grn_receipt_tombstones',
    'purchase_item_id',
    'for update',
    'duplicate purchase item',
    'grn quantity exceeds remaining ordered quantity',
    'received_qty = received_qty + v_qty',
    'qty_good',
    'qty_damaged',
    'v_good_qty',
    'v_damaged_qty',
    'abs((v_good_qty + v_damaged_qty) - v_qty)',
    'ap_posted',
    'disposition',
    'quarantine',
    'round(v_qty, 2) <> v_qty',
    'returning stock_qty, base_cost, landing_cost',
    'when v_old_qty < 0 then v_cost',
    'when v_old_qty < 0 then v_landed_unit_cost',
    'source_grn_item_id',
    'qty_remaining',
    'purchase_shipment_costs',
    'v_shipment_cost_total',
    'v_target_shipment_fee',
    'accounting_shipment_transport_fee',
    'v_receipt_shipment_fee',
    'v_receipt_total - v_receipt_paid - v_receipt_shipment_fee',
    'capitalized shipment freight',
    'all linked purchase shipment legs must be delivered or cancelled before grn receipt',
    'insert into public.damaged_stock',
    'landed_unit_cost',
    'sellable_qty',
    'idempotent_replay',
    'purchase_completed'
  ] loop
    if position(lower(v_item_guard) in lower(v_create)) = 0 then
      raise exception 'PROCUREMENT: GRN RPC missing required contract: %', v_item_guard;
    end if;
  end loop;

  if position('qty, unit_cost, total_cost' in lower(v_create)) > 0 then
    raise exception 'GRN: RPC must not explicitly write to generated damaged_stock.total_cost';
  end if;

  if not exists (
    select 1 from information_schema.columns
    where table_schema='public' and table_name='grn_items' and column_name='qty_good'
  ) or not exists (
    select 1 from information_schema.columns
    where table_schema='public' and table_name='grn_items' and column_name='qty_damaged'
  ) then
    raise exception 'GRN: good/damaged receipt quantity columns are missing';
  end if;
  if not exists (
    select 1 from pg_constraint where conname='grn_items_good_damaged_qty_check'
  ) then
    raise exception 'GRN: physical receipt must equal good plus damaged quantities';
  end if;
  if not exists (
    select 1 from information_schema.columns
    where table_schema='public' and table_name='damaged_stock' and column_name='source_grn_item_id'
  ) or to_regclass('public.damaged_stock_one_grn_line') is null then
    raise exception 'GRN: damaged quarantine records are not linked idempotently to GRN lines';
  end if;
  if not exists (
    select 1 from information_schema.columns
    where table_schema='public' and table_name='damaged_stock' and column_name='landed_unit_cost'
  ) then
    raise exception 'GRN: damaged quarantine value does not preserve landed cost separately from supplier unit cost';
  end if;
  if not has_table_privilege('authenticated','public.damaged_stock','SELECT') then
    raise exception 'GRN: authenticated users cannot read tenant-scoped damaged quarantine records';
  end if;
  if has_table_privilege('authenticated','public.damaged_stock','INSERT')
     or has_table_privilege('authenticated','public.damaged_stock','UPDATE')
     or has_table_privilege('authenticated','public.damaged_stock','DELETE') then
    raise exception 'GRN: damaged stock still allows direct browser DML';
  end if;
  if to_regclass('public.grn_product_cost_snapshots') is null then
    raise exception 'PROCUREMENT: weighted-average GRN cost reversal snapshots are missing';
  end if;

  if position('grn_product_cost_snapshots' in lower(v_create)) = 0
     or position('previous_base_cost' in lower(v_create)) = 0
     or position('resulting_landing_cost' in lower(v_create)) = 0 then
    raise exception 'PROCUREMENT: GRN receipt does not persist its before/after product cost basis';
  end if;

  v_item_guard := pg_get_functiondef('public.fn_guard_received_purchase_item()'::regprocedure);
  if position('purchase item cannot be moved between purchase orders' in lower(v_item_guard)) = 0 then
    raise exception 'PROCUREMENT: PO line can be reassigned and detach existing GRN receipt links';
  end if;

  v_delete := pg_get_functiondef('public.rpc_delete_grn_v2(uuid)'::regprocedure);
  if position('fn_assert_manual_permission(array[''grn''])' in lower(v_delete)) = 0
     or position('fn_assert_manual_permission(array[''purchases''])' in lower(v_delete)) = 0
     or position('received_qty' in lower(v_delete)) = 0
     or position('stock_qty' in lower(v_delete)) = 0
     or position('grn_product_cost_snapshots' in lower(v_delete)) = 0
     or position('resulting_base_cost' in lower(v_delete)) = 0
     or position('previous_landing_cost' in lower(v_delete)) = 0
     or position('damaged stock that has already been disposed' in lower(v_delete)) = 0
     or position('delete from public.damaged_stock' in lower(v_delete)) = 0
     or position('product stock or cost changed after receipt' in lower(v_delete)) = 0
     or position('reversal_of_entry_group_id' in lower(v_delete)) = 0
     or position('ap_payments' in lower(v_delete)) = 0
     or position('fully received purchase cannot be deleted' in lower(v_delete)) = 0
     or position('for update of ds' in lower(v_delete)) = 0
     or position('order by ds.id' in lower(v_delete)) = 0
     or position('is distinct from ''quarantine''' in lower(v_delete)) = 0
     or position('for update of ds' in lower(v_delete)) > position('for update of p' in lower(v_delete)) then
    raise exception 'PROCUREMENT: GRN deletion does not safely reverse partial receipts';
  end if;

  v_purchase_trigger := pg_get_functiondef('public.fn_purchase_master_logic()'::regprocedure);
  if position('stock_qty = p.stock_qty + pi.qty' in lower(v_purchase_trigger)) > 0 then
    raise exception 'PROCUREMENT: Purchase trigger still increments stock and can double count GRN receipts';
  end if;
  if position('all purchase quantities must be received through grn' in lower(v_purchase_trigger)) = 0 then
    raise exception 'PROCUREMENT: Purchase trigger does not require complete GRN receipt';
  end if;
  if position('insert into public.ledger' in lower(v_purchase_trigger)) > 0
     or position('update public.contacts' in lower(v_purchase_trigger)) > 0 then
    raise exception 'PROCUREMENT: Purchase finalization still double-posts GRN accounting';
  end if;
  if position('v_landed_unit_cost' in lower(v_create)) = 0
     or position('v_old_landing_cost' in lower(v_create)) = 0
     or position('v_good_qty * v_landed_unit_cost' in lower(v_create)) = 0
     or position('v_old_qty * v_old_landing_cost' in lower(v_create)) = 0 then
    raise exception 'PROCUREMENT: each partial GRN must update weighted-average landed cost';
  end if;

  if position('set base_cost = pi.unit_price' in lower(v_purchase_trigger)) > 0
     or position('set landing_cost = pi.unit_price' in lower(v_purchase_trigger)) > 0 then
    raise exception 'PROCUREMENT: final PO completion must not overwrite accumulated weighted-average product cost';
  end if;

  if position('insert into public.ledger' in lower(v_create)) = 0
     or position('accounting_total' in lower(v_create)) = 0
     or position('accounting_paid' in lower(v_create)) = 0
     or position('update public.contacts' in lower(v_create)) = 0 then
    raise exception 'PROCUREMENT: GRN does not post its proportional Inventory/AP/Cash accounting';
  end if;

  if to_regclass('public.shipment_requests') is null then
    raise exception 'SHIPMENTS: idempotency request table is missing';
  end if;
  if to_regclass('public.purchase_shipment_costs') is null then
    raise exception 'SHIPMENTS: delivered purchase freight capitalization table is missing';
  end if;
  if has_table_privilege('authenticated','public.purchase_shipment_costs','SELECT')
     or has_table_privilege('authenticated','public.purchase_shipment_costs','INSERT')
     or has_table_privilege('authenticated','public.purchase_shipment_costs','UPDATE')
     or has_table_privilege('authenticated','public.purchase_shipment_costs','DELETE') then
    raise exception 'SHIPMENTS: private freight-cost linkage table is directly accessible to browser roles';
  end if;
  if not exists (
    select 1 from information_schema.columns
    where table_schema='public' and table_name='grn'
      and column_name='accounting_shipment_transport_fee'
  ) then
    raise exception 'GRN: shipment freight reclassification tracking is missing';
  end if;
  if to_regclass('public.expenses_one_active_shipment_ref') is null then
    raise exception 'SHIPMENTS: duplicate active expense protection is missing';
  end if;
  v_ship_save := pg_get_functiondef(
    'public.rpc_save_shipment_v2(uuid,text,text,uuid,date,text,text,text,text,text,text,text,numeric,numeric,numeric,text,text)'::regprocedure
  );
  foreach v_item_guard in array array[
    'fn_assert_manual_permission',
    'shipment_requests',
    'pg_advisory_xact_lock',
    'request_hash',
    'rpc_record_expense_v2',
    'purchase_shipment_costs',
    'purchase shipment cannot be delivered after grn receipt',
    'new purchase shipment legs cannot be added after grn receipt',
    'purchase shipment cannot be delivered or reopened after grn receipt',
    'and not coalesce(is_received,false)',
    'and is_posted=true',
    'delivered shipment financial fields are immutable',
    'v_old.carrier_name is distinct from trim(p_carrier_name)',
    'v_old.destination is distinct from trim(p_destination)',
    'in-transit shipment cannot return to pending status',
    'company_id=v_company_id',
    'audit_events'
  ] loop
    if position(lower(v_item_guard) in lower(v_ship_save)) = 0 then
      raise exception 'SHIPMENTS: atomic save RPC missing required contract: %', v_item_guard;
    end if;
  end loop;

  v_ship_delete := pg_get_functiondef('public.rpc_delete_shipment_v2(uuid)'::regprocedure);
  if position('delivered or financially posted shipment cannot be deleted' in lower(v_ship_delete)) = 0
     or position('shipment_requests' in lower(v_ship_delete)) = 0
     or position('audit_events' in lower(v_ship_delete)) = 0 then
    raise exception 'SHIPMENTS: delete RPC does not protect posted expenses or audit draft deletion';
  end if;
  if has_table_privilege('authenticated','public.shipments','INSERT')
     or has_table_privilege('authenticated','public.shipments','UPDATE')
     or has_table_privilege('authenticated','public.shipments','DELETE') then
    raise exception 'SHIPMENTS: authenticated users retain direct DML bypass around atomic RPC';
  end if;
  if not has_function_privilege('authenticated',
       'public.rpc_save_shipment_v2(uuid,text,text,uuid,date,text,text,text,text,text,text,text,numeric,numeric,numeric,text,text)'::regprocedure,
       'EXECUTE')
     or not has_function_privilege('authenticated','public.rpc_delete_shipment_v2(uuid)'::regprocedure,'EXECUTE') then
    raise exception 'SHIPMENTS: authenticated users cannot execute controlled shipment RPCs';
  end if;

  if not (select prosecdef from pg_proc where oid='public.fn_handle_damage()'::regprocedure) then
    raise exception 'INVENTORY: damage trigger must be SECURITY DEFINER with explicit permission and tenant checks';
  end if;
  if has_table_privilege('authenticated','public.damage_inventory','UPDATE')
     or has_table_privilege('authenticated','public.damage_inventory','DELETE') then
    raise exception 'INVENTORY: posted damage rows remain mutable after stock/ledger posting';
  end if;
  if has_function_privilege('authenticated','public.fn_handle_damage()'::regprocedure,'EXECUTE')
     or has_function_privilege('anon','public.fn_handle_damage()'::regprocedure,'EXECUTE') then
    raise exception 'INVENTORY: trigger-only damage function is directly executable';
  end if;
  v_damage := pg_get_functiondef('public.fn_handle_damage()'::regprocedure);
  foreach v_item_guard in array array[
    'current_company_id',
    'new.company_id is distinct from v_company_id',
    'for update',
    'insufficient stock for damage adjustment',
    'coalesce(v_stock_qty, 0) < new.quantity',
    'coalesce(stock_qty, 0) >= new.quantity',
    'entry_group_id',
    'damage_inventory_posted'
  ] loop
    if position(lower(v_item_guard) in lower(v_damage)) = 0 then
      raise exception 'INVENTORY: legacy damage trigger missing safety contract: %', v_item_guard;
    end if;
  end loop;

  v_purchase_guard := pg_get_functiondef('public.fn_guard_received_purchase()'::regprocedure);
  if position('partial receipts cannot be modified' in lower(v_purchase_guard)) = 0
     or position('ledger_entry_group_id' in lower(v_purchase_guard)) = 0 then
    raise exception 'PROCUREMENT: partial PO immutability or ledger writeback exception is missing';
  end if;

  if position('ap_payments' in lower(v_purchase_guard)) = 0
     or position('prepaid_amount' in lower(v_purchase_guard)) = 0 then
    raise exception 'PROCUREMENT: Purchase guard does not reconcile AP payments separately from prepayment';
  end if;

  v_item_guard := pg_get_functiondef('public.fn_guard_received_purchase_item()'::regprocedure);
  if position('sum(gi.qty_received)' in lower(v_item_guard)) = 0 then
    raise exception 'PROCUREMENT: PO received quantity is not reconciled to linked GRN lines';
  end if;

  v_purchase_save := pg_get_functiondef('public.rpc_save_purchase_draft_v2(uuid,uuid,jsonb,numeric)'::regprocedure);
  if position('prepaid_amount' in lower(v_purchase_save)) = 0
     or position('ap_payments' in lower(v_purchase_save)) = 0 then
    raise exception 'PROCUREMENT: Purchase draft RPC does not persist original prepayment or protect AP-paid drafts';
  end if;

  v_receive := pg_get_functiondef('public.rpc_receive_purchase(uuid,uuid,text)'::regprocedure);
  if position('fn_assert_manual_permission(array[''grn''])' in lower(v_receive)) = 0
     or position('fn_assert_manual_permission(array[''purchases''])' in lower(v_receive)) = 0
     or position('receive all ordered quantities through grn' in lower(v_receive)) = 0 then
    raise exception 'PROCUREMENT: legacy Purchase Receive RPC can bypass GRN';
  end if;

  if has_function_privilege('anon',
       'public.rpc_create_grn_v2(text,uuid,date,text,text,text,jsonb,uuid)'::regprocedure,
       'EXECUTE') then
    raise exception 'PROCUREMENT: anonymous users can execute GRN receipt RPC';
  end if;
  if not has_function_privilege('authenticated',
       'public.rpc_create_grn_v2(text,uuid,date,text,text,text,jsonb,uuid)'::regprocedure,
       'EXECUTE') then
    raise exception 'PROCUREMENT: authenticated users cannot execute GRN receipt RPC';
  end if;
end;
$procurement_contract$;


-- Partial Supplier Return contract: quarantine quantities, AP/freight split,
-- tenant-scoped immutable disposition journal, and authenticated RPC boundary.
do $damaged_supplier_return_contract$
declare
  v_return text;
  v_item_guard text;
begin
  if not exists (
    select 1 from information_schema.columns
    where table_schema='public' and table_name='damaged_stock'
      and column_name='qty_remaining'
  ) then
    raise exception 'DAMAGED STOCK: remaining quarantine quantity is missing';
  end if;
  if to_regclass('public.damaged_stock_dispositions') is null then
    raise exception 'DAMAGED STOCK: immutable disposition journal is missing';
  end if;
  if not (select relrowsecurity from pg_class where oid='public.damaged_stock_dispositions'::regclass) then
    raise exception 'DAMAGED STOCK: disposition journal RLS is disabled';
  end if;
  if not has_table_privilege('authenticated','public.damaged_stock_dispositions','SELECT')
     or has_table_privilege('authenticated','public.damaged_stock_dispositions','INSERT')
     or has_table_privilege('authenticated','public.damaged_stock_dispositions','UPDATE')
     or has_table_privilege('authenticated','public.damaged_stock_dispositions','DELETE') then
    raise exception 'DAMAGED STOCK: disposition journal must be tenant-readable and browser read-only';
  end if;
  if not exists (
    select 1 from pg_policies
    where schemaname='public' and tablename='damaged_stock_dispositions'
      and policyname='damaged_stock_dispositions_company_read'
      and qual ilike '%current_company_id%'
  ) then
    raise exception 'DAMAGED STOCK: disposition history lacks active-company read isolation';
  end if;
  if to_regprocedure('public.rpc_return_damaged_stock_to_supplier(text,uuid,numeric,text)') is null then
    raise exception 'DAMAGED STOCK: controlled supplier-return RPC is missing';
  end if;
  if not has_function_privilege('authenticated',
       'public.rpc_return_damaged_stock_to_supplier(text,uuid,numeric,text)'::regprocedure,'EXECUTE')
     or has_function_privilege('anon',
       'public.rpc_return_damaged_stock_to_supplier(text,uuid,numeric,text)'::regprocedure,'EXECUTE') then
    raise exception 'DAMAGED STOCK: supplier-return RPC execution boundary is incorrect';
  end if;

  v_return := pg_get_functiondef(
    'public.rpc_return_damaged_stock_to_supplier(text,uuid,numeric,text)'::regprocedure
  );
  foreach v_item_guard in array array[
    'fn_assert_manual_permission(array[''damaged_stock''])',
    'fn_assert_manual_permission(array[''purchases''])',
    'for update',
    'qty_remaining',
    'source_grn_item_id',
    'supplier_amount',
    'freight_loss_amount',
    'v_inventory_value := round(v_quantity * v_damage.landed_unit_cost,2)',
    'ledger_entry_group_id',
    'idempotency_key',
    'request_hash',
    'pg_advisory_xact_lock',
    'damaged_stock_disposition',
    '''2100''',
    '''5200''',
    '''1200''',
    'current_balance',
    'audit_events',
    'partially_disposed',
    'supplier and landed unit costs cannot be negative',
    'return quantity exceeds remaining quarantined quantity'
  ] loop
    if position(lower(v_item_guard) in lower(v_return)) = 0 then
      raise exception 'DAMAGED STOCK: supplier-return RPC missing accounting/security contract: %', v_item_guard;
    end if;
  end loop;
end;
$damaged_supplier_return_contract$;


-- Discounted resale contract: reuse canonical POS accounting while quarantined
-- quantity remains outside sellable stock and the damaged landed cost drives COGS.
do $damaged_stock_resale_contract$
declare
  v_resale text;
  v_resale_guard text;
begin
  if to_regprocedure('public.rpc_resell_damaged_stock_v2(text,uuid,numeric,numeric,uuid,text)') is null then
    raise exception 'DAMAGED STOCK: controlled discounted-resale RPC is missing';
  end if;
  if not has_function_privilege('authenticated',
       'public.rpc_resell_damaged_stock_v2(text,uuid,numeric,numeric,uuid,text)'::regprocedure,'EXECUTE')
     or has_function_privilege('anon',
       'public.rpc_resell_damaged_stock_v2(text,uuid,numeric,numeric,uuid,text)'::regprocedure,'EXECUTE') then
    raise exception 'DAMAGED STOCK: discounted-resale RPC execution boundary is incorrect';
  end if;
  v_resale := pg_get_functiondef(
    'public.rpc_resell_damaged_stock_v2(text,uuid,numeric,numeric,uuid,text)'::regprocedure
  );
  foreach v_resale_guard in array array[
    'fn_assert_manual_permission(array[''damaged_stock''])',
    'fn_assert_manual_permission(array[''pos''])',
    'allow_price_edit',
    'for update',
    'qty_remaining',
    'landed_unit_cost',
    'stock_qty=coalesce(stock_qty,0)+v_quantity',
    'rpc_post_pos_sale_from_draft_v2',
    'damaged-resale:',
    'damaged_stock_disposition',
    'cost_at_sale',
    'payment_type=''cash''',
    'v_stock_after is distinct from v_product_stock',
    'transaction_id',
    'ledger_entry_group_id',
    'idempotency_key',
    'request_hash',
    'partially_disposed',
    'disposed',
    'audit_events'
  ] loop
    if position(lower(v_resale_guard) in lower(v_resale)) = 0 then
      raise exception 'DAMAGED STOCK: discounted-resale RPC missing POS/security contract: %',v_resale_guard;
    end if;
  end loop;
  if not exists (
    select 1 from pg_constraint
    where conrelid='public.damaged_stock_dispositions'::regclass
      and conname like '%action%'
      and pg_get_constraintdef(oid) ilike '%discounted_resale%'
  ) then
    raise exception 'DAMAGED STOCK: disposition journal does not permit discounted resale records';
  end if;
end;
$damaged_stock_resale_contract$;


-- Customer return and admin reversal must restore damaged resale quantity to
-- quarantine, never to sellable stock, and must not reverse the same sale twice.
do $damaged_resale_reversal_contract$
declare
  v_return text;
  v_reverse text;
  v_resale_guard text;
begin
  if not exists (
    select 1 from information_schema.columns
    where table_schema='public' and table_name='transactions' and column_name='is_reversed'
  ) then
    raise exception 'POS REVERSAL: one-time reversal flag is missing';
  end if;
  v_return := pg_get_functiondef(
    'public.rpc_record_sales_return_v2(text,uuid,uuid,jsonb,numeric,text,uuid,text)'::regprocedure
  );
  foreach v_resale_guard in array array[
    'is_reversed',
    'damaged_stock_dispositions',
    'discounted_resale',
    'qty_remaining',
    'partially_disposed',
    'quarantine',
    'update public.products',
    'sales_returns'
  ] loop
    if position(lower(v_resale_guard) in lower(v_return)) = 0 then
      raise exception 'SALES RETURN: damaged-resale quarantine restoration contract missing: %',v_resale_guard;
    end if;
  end loop;
  if not (select prosecdef from pg_proc where oid='public.rpc_reverse_pos_sale(uuid,uuid,text)'::regprocedure) then
    raise exception 'POS REVERSAL: guarded reversal function must run with controlled definer privileges';
  end if;
  v_reverse := pg_get_functiondef('public.rpc_reverse_pos_sale(uuid,uuid,text)'::regprocedure);
  foreach v_resale_guard in array array[
    'for update',
    'is_reversed',
    'sales_returns',
    'damaged_stock_dispositions',
    'discounted_resale',
    'qty_remaining',
    'partially_disposed',
    'quarantine',
    'POS sale has already been reversed'
  ] loop
    if position(lower(v_resale_guard) in lower(v_reverse)) = 0 then
      raise exception 'POS REVERSAL: damaged-resale reversal contract missing: %',v_resale_guard;
    end if;
  end loop;
end;
$damaged_resale_reversal_contract$;
