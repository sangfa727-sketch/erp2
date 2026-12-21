\set ON_ERROR_STOP on
\i supabase/tests/shipment_cost_foundation_fixture.sql
\i supabase/migrations/20261219180000_shipment_cost_payable_foundation.sql
\i supabase/migrations/20261221120000_shipment_cost_legacy_source_foundation.sql
CREATE TABLE public.ledger(
 id bigserial PRIMARY KEY,company_id uuid NOT NULL,account_code text NOT NULL,
 debit numeric NOT NULL DEFAULT 0,credit numeric NOT NULL DEFAULT 0,
 entry_group_id uuid NOT NULL,ref_id uuid NOT NULL,description text,
 created_at timestamptz NOT NULL DEFAULT now()
);
\i supabase/migrations/20261221170000_legacy_shipment_cost_grn_allocation_foundation.sql

DO $test$
DECLARE
  c1 uuid:='10000000-0000-4000-8000-000000000001';
  c2 uuid:='10000000-0000-4000-8000-000000000002';
  u1 uuid:='20000000-0000-4000-8000-000000000001';
  u2 uuid:='20000000-0000-4000-8000-000000000002';
  supplier1 uuid:='30000000-0000-4000-8000-000000000001';
  customer1 uuid:='30000000-0000-4000-8000-000000000002';
  supplier2 uuid:='30000000-0000-4000-8000-000000000003';
  purchase1 uuid:='40000000-0000-4000-8000-000000000001';
  purchase2 uuid:='40000000-0000-4000-8000-000000000002';
  product1 uuid:='50000000-0000-4000-8000-000000000001';
  product2 uuid:='50000000-0000-4000-8000-000000000002';
  line1 uuid:='60000000-0000-4000-8000-000000000001';
  line2 uuid:='60000000-0000-4000-8000-000000000002';
  trip1 uuid:='70000000-0000-4000-8000-000000000001';
  trip2 uuid:='70000000-0000-4000-8000-000000000002';
  stage1 uuid:='80000000-0000-4000-8000-000000000001';
  stage2 uuid:='80000000-0000-4000-8000-000000000002';
  stage3 uuid:='80000000-0000-4000-8000-000000000003';
  cargo1 uuid:='90000000-0000-4000-8000-000000000001';
  cargo2 uuid:='90000000-0000-4000-8000-000000000002';
  stage_cargo1 uuid:='a0000000-0000-4000-8000-000000000001';
  stage_cargo2 uuid:='a0000000-0000-4000-8000-000000000002';
  stage_cargo3 uuid:='a0000000-0000-4000-8000-000000000003';
  cost1 uuid:='b0000000-0000-4000-8000-000000000001';
  legacy_cost1 uuid:='b0000000-0000-4000-8000-000000000002';
  legacy_shipment1 uuid:='b1000000-0000-4000-8000-000000000001';
  legacy_shipment2 uuid:='b1000000-0000-4000-8000-000000000002';
  legacy_shipment_pending uuid:='b1000000-0000-4000-8000-000000000003';
  legacy_shipment_bad_purchase uuid:='b1000000-0000-4000-8000-000000000004';
  grn1 uuid:='b2000000-0000-4000-8000-000000000001';
  grn2 uuid:='b2000000-0000-4000-8000-000000000002';
  grn3 uuid:='b2000000-0000-4000-8000-000000000003';
  allocation_event uuid;
  journal_group uuid:='b3000000-0000-4000-8000-000000000001';
  payable1 uuid:='c0000000-0000-4000-8000-000000000001';
  bank1 uuid:='d0000000-0000-4000-8000-000000000001';
  carrier1 uuid:='e0000000-0000-4000-8000-000000000001';
  failed boolean;
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_constraint c
    WHERE c.conrelid='public.legacy_shipment_cost_grn_allocations'::regclass
      AND c.confrelid='public.companies'::regclass
      AND c.contype='f'
      AND c.confdeltype='r'
  ) THEN
    RAISE EXCEPTION 'Company deletion must be restricted while immutable Legacy Shipment GRN allocations exist';
  END IF;
  INSERT INTO public.companies VALUES(c1),(c2);
  INSERT INTO public.profiles VALUES(u1,c1),(u2,c2);
  INSERT INTO public.contacts(id,company_id,contact_type,is_deleted,contact_name) VALUES
    (supplier1,c1,'supplier',false,'Supplier One'),(customer1,c1,'customer',false,'Customer One'),(supplier2,c2,'supplier',false,'Supplier Two');
  INSERT INTO public.purchases(id,company_id,supplier_id,po_no) VALUES
    (purchase1,c1,supplier1,'PO-TRIP-001'),(purchase2,c2,supplier2,'PO-TRIP-002');
  INSERT INTO public.grn(id,company_id,purchase_id,received_date) VALUES
    (grn1,c1,purchase1,current_date),(grn2,c2,purchase2,current_date),(grn3,c1,purchase1,current_date);
  INSERT INTO public.products VALUES(product1,c1,'box',false),(product2,c2,'box',false);
  INSERT INTO public.shipments(id,company_id,ref_type,ref_id,status,total_charge,currency_code) VALUES
    (legacy_shipment1,c1,'purchase',purchase1,'delivered',50,'MMK'),
    (legacy_shipment2,c2,'purchase',purchase2,'delivered',50,'MMK'),
    (legacy_shipment_pending,c1,'purchase',purchase1,'in_transit',25,'MMK'),
    (legacy_shipment_bad_purchase,c1,'purchase',purchase2,'delivered',30,'MMK');
  INSERT INTO public.purchase_items(id,purchase_id,product_id,qty,received_qty) VALUES(line1,purchase1,product1,10,0),(line2,purchase1,product1,2,0);
  INSERT INTO public.bank_accounts VALUES(bank1,c1,true,false);
  PERFORM set_config('test.company_id',c1::text,false);
  PERFORM set_config('test.permissions','shipments,ap',false);

  INSERT INTO public.transport_carrier_profiles(id,company_id,contact_id,carrier_label,created_by)
  VALUES(carrier1,c1,supplier1,'Carrier One',u1);

  failed:=false;
  BEGIN
    INSERT INTO public.transport_carrier_profiles(company_id,contact_id,carrier_label,created_by)
    VALUES(c1,customer1,'Not a carrier',u1);
  EXCEPTION WHEN insufficient_privilege THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Customer contact was accepted as a carrier'; END IF;

  failed:=false;
  BEGIN
    INSERT INTO public.transport_carrier_profiles(company_id,contact_id,carrier_label,created_by)
    VALUES(c1,supplier2,'Cross-company carrier',u1);
  EXCEPTION WHEN insufficient_privilege THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Cross-company carrier contact was accepted'; END IF;

  INSERT INTO public.transport_trips(id,company_id,trip_reference,created_by)
  VALUES(trip1,c1,'TRIP-001',u1),(trip2,c1,'TRIP-002',u1);

  INSERT INTO public.trip_cargo(
    id,company_id,trip_id,purchase_id,purchase_line_id,product_id,planned_qty,
    purchase_unit_snapshot,stock_unit_snapshot,created_by
  ) VALUES(cargo1,c1,trip1,purchase1,line1,product1,10,'box','box',u1),
          (cargo2,c1,trip1,purchase1,line2,product1,2,'box','box',u1);

  failed:=false;
  BEGIN
    INSERT INTO public.trip_cargo(company_id,trip_id,purchase_id,purchase_line_id,product_id,planned_qty,
      purchase_unit_snapshot,stock_unit_snapshot,created_by)
    VALUES(c1,trip2,purchase1,line1,product1,1,'box','box',u1);
  EXCEPTION WHEN SQLSTATE '22023' THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Purchase line quantity was over-allocated across Trips'; END IF;

  failed:=false;
  BEGIN
    INSERT INTO public.trip_cargo(company_id,trip_id,purchase_id,purchase_line_id,product_id,planned_qty,
      purchase_unit_snapshot,stock_unit_snapshot,created_by)
    VALUES(c1,trip1,purchase2,line1,product1,1,'box','box',u1);
  EXCEPTION WHEN insufficient_privilege THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Cross-company Purchase was accepted into Trip Cargo'; END IF;

  failed:=false;
  BEGIN
    INSERT INTO public.trip_cargo(company_id,trip_id,purchase_id,purchase_line_id,product_id,planned_qty,
      purchase_unit_snapshot,stock_unit_snapshot,created_by)
    VALUES(c1,trip1,purchase1,line1,product1,1,'piece','piece',u1);
  EXCEPTION WHEN SQLSTATE '22023' OR insufficient_privilege THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Mismatched Purchase/Stock unit was accepted'; END IF;

  INSERT INTO public.transport_stages(id,company_id,trip_id,stage_no,origin,destination,
    carrier_profile_id,carrier_name_snapshot,created_by)
  VALUES(stage1,c1,trip1,1,'Origin','Hub',carrier1,'Carrier One',u1),
        (stage2,c1,trip2,1,'Hub','Destination',carrier1,'Carrier One',u1),
        (stage3,c1,trip1,2,'Hub','Destination',carrier1,'Carrier One',u1);

  INSERT INTO public.stage_cargo(id,company_id,stage_id,trip_cargo_id,planned_qty,dispatched_qty,created_by)
  VALUES(stage_cargo1,c1,stage1,cargo1,10,10,u1),
        (stage_cargo3,c1,stage1,cargo2,2,2,u1);

  INSERT INTO public.transport_trip_events(company_id,trip_id,stage_id,trip_cargo_id,stage_cargo_id,event_type,actor_profile_id,after_snapshot)
  VALUES(c1,trip1,stage1,cargo1,stage_cargo1,'stage_cargo_dispatched',u1,'{"dispatched_qty":10}');
  failed:=false;
  BEGIN
    UPDATE public.transport_trip_events SET reason='tampered' WHERE trip_id=trip1;
  EXCEPTION WHEN object_not_in_prerequisite_state THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Transport trip event history was mutable'; END IF;

  failed:=false;
  BEGIN
    INSERT INTO public.stage_cargo(company_id,stage_id,trip_cargo_id,planned_qty,created_by)
    VALUES(c1,stage2,cargo1,1,u1);
  EXCEPTION WHEN foreign_key_violation OR insufficient_privilege THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Stage Cargo linked across Trips'; END IF;

  failed:=false;
  BEGIN
    INSERT INTO public.stage_cargo(company_id,stage_id,trip_cargo_id,planned_qty,created_by)
    VALUES(c1,stage1,cargo1,11,u1);
  EXCEPTION WHEN SQLSTATE '22023' THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Stage Cargo quantity above Trip Cargo quantity was accepted'; END IF;

  UPDATE public.stage_cargo SET received_qty=10,unloaded_qty=5 WHERE id=stage_cargo1;
  failed:=false;
  BEGIN
    INSERT INTO public.stage_cargo(company_id,stage_id,trip_cargo_id,planned_qty,created_by)
    VALUES(c1,stage3,cargo1,6,u1);
  EXCEPTION WHEN SQLSTATE '22023' THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Later Stage exceeded previous verified unloaded quantity'; END IF;

  INSERT INTO public.stage_cargo(id,company_id,stage_id,trip_cargo_id,planned_qty,created_by)
  VALUES(stage_cargo2,c1,stage3,cargo1,5,u1);

  failed:=false;
  BEGIN
    UPDATE public.transport_stages SET trip_id=trip2 WHERE id=stage1;
  EXCEPTION WHEN object_not_in_prerequisite_state THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Stage with operational history was reassigned to another Trip'; END IF;

  failed:=false;
  BEGIN
    UPDATE public.trip_cargo SET trip_id=trip2 WHERE id=cargo1;
  EXCEPTION WHEN object_not_in_prerequisite_state THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Trip Cargo with Stage history was reassigned to another Trip'; END IF;

  failed:=false;
  BEGIN
    UPDATE public.stage_cargo SET unloaded_qty=4 WHERE id=stage_cargo1;
  EXCEPTION WHEN SQLSTATE '22023' THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Stage Cargo movement quantity was allowed to move backwards'; END IF;

  INSERT INTO public.shipment_cost_lines(
    id,company_id,trip_id,stage_id,cost_code,description,amount,currency_code,
    payee_contact_id,incurred_at,capitalization_class,created_by
) VALUES(cost1,c1,trip1,stage1,'freight','Freight charge',100,'MMK',
    supplier1,now(),'capitalizable',u1);
  IF (SELECT source_kind FROM public.shipment_cost_lines WHERE id=cost1)<>'trip_stage' THEN
    RAISE EXCEPTION 'Existing Trip source default discriminator is incorrect';
  END IF;

  -- Legacy source identity is additive and cannot be confused with Trip rows.
  INSERT INTO public.shipment_cost_lines(
    id,company_id,source_kind,legacy_shipment_id,trip_id,stage_id,
    cost_code,description,amount,currency_code,incurred_at,created_by
  ) VALUES(legacy_cost1,c1,'legacy_shipment',legacy_shipment1,NULL,NULL,
    'freight','Legacy shipment freight',50,'MMK',now(),u1);
  IF NOT EXISTS (
    SELECT 1 FROM public.shipment_cost_lines
    WHERE id=legacy_cost1 AND source_kind='legacy_shipment'
      AND trip_id IS NULL AND stage_id IS NULL
      AND legacy_shipment_id=legacy_shipment1
      AND capitalization_class='pending_policy'
      AND approval_status='draft' AND posting_status='unposted'
      AND payee_contact_id IS NULL
  ) THEN RAISE EXCEPTION 'Legacy source must be captured as pending, unposted and without inferred payee'; END IF;

  UPDATE public.shipment_cost_lines
  SET capitalization_class='capitalizable',approval_status='approved',posting_status='posted',
      functional_currency_code='MMK',fx_rate=1,functional_amount=50,
      fx_rate_date=current_date,fx_source='isolated fixture: same-currency'
  WHERE id=legacy_cost1;

  UPDATE public.purchase_items SET received_qty=4 WHERE id=line1;
  INSERT INTO public.shipment_cost_events(
    company_id,cost_line_id,event_type,actor_profile_id,after_snapshot
  ) VALUES(c1,legacy_cost1,'legacy_grn_allocation_created',u1,
    '{"grn_id":"b2000000-0000-4000-8000-000000000001","allocated_amount":16.666667,"ledger_entry_group_id":"b3000000-0000-4000-8000-000000000001"}')
  RETURNING id INTO allocation_event;
  INSERT INTO public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description)
  VALUES(c1,'1200',16.666667,0,journal_group,grn1,'Inventory inbound — legacy freight'),
        (c1,'5200',0,16.666667,journal_group,grn1,'Capitalized legacy shipment freight');
  INSERT INTO public.legacy_shipment_cost_grn_allocations(
    company_id,cost_line_id,purchase_id,grn_id,source_event_id,ledger_entry_group_id,
    allocated_amount,functional_currency_code,
    allocation_basis,purchase_total_value_snapshot,cumulative_received_value_before,
    cumulative_received_value_after,actor_profile_id,idempotency_key,request_hash
  ) VALUES(c1,legacy_cost1,purchase1,grn1,allocation_event,journal_group,16.666667,'MMK','purchase_value',12,0,4,u1,
    'legacy-grn-0001',repeat('c',64));
  IF (SELECT coalesce(sum(allocated_amount),0) FROM public.legacy_shipment_cost_grn_allocations
      WHERE company_id=c1 AND cost_line_id=legacy_cost1)<>16.666667 THEN
    RAISE EXCEPTION 'Legacy Shipment GRN allocation was not recorded exactly';
  END IF;

  failed:=false;
  BEGIN
    INSERT INTO public.legacy_shipment_cost_grn_allocations(
      company_id,cost_line_id,purchase_id,grn_id,source_event_id,ledger_entry_group_id,allocated_amount,functional_currency_code,
      allocation_basis,purchase_total_value_snapshot,cumulative_received_value_before,
      cumulative_received_value_after,actor_profile_id,idempotency_key,request_hash
    ) VALUES(c1,legacy_cost1,purchase1,grn1,allocation_event,journal_group,33.333334,'MMK','purchase_value',12,4,12,u1,
      'legacy-grn-0002',repeat('d',64));
  EXCEPTION WHEN SQLSTATE '22023' THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'GRN allocations above recognized functional cost were accepted'; END IF;

  UPDATE public.purchase_items SET received_qty=10 WHERE id=line1;
  UPDATE public.purchase_items SET received_qty=2 WHERE id=line2;
  -- A mismatched source-event journal link must be rejected before allocation.
  INSERT INTO public.shipment_cost_events(
    company_id,cost_line_id,event_type,actor_profile_id,after_snapshot
  ) VALUES(c1,legacy_cost1,'legacy_grn_allocation_created',u1,
    '{"grn_id":"b2000000-0000-4000-8000-000000000003","allocated_amount":33.333333,"ledger_entry_group_id":"b3000000-0000-4000-8000-000000000001"}')
  RETURNING id INTO allocation_event;
  failed:=false;
  BEGIN
    INSERT INTO public.legacy_shipment_cost_grn_allocations(
      company_id,cost_line_id,purchase_id,grn_id,source_event_id,ledger_entry_group_id,
      allocated_amount,functional_currency_code,allocation_basis,purchase_total_value_snapshot,
      cumulative_received_value_before,cumulative_received_value_after,actor_profile_id,idempotency_key,request_hash
    ) VALUES(c1,legacy_cost1,purchase1,grn3,allocation_event,
      'b3000000-0000-4000-8000-000000000002',33.333333,'MMK','purchase_value',12,4,12,u1,
      'legacy-grn-wrong-ledger-0001',repeat('g',64));
  EXCEPTION WHEN SQLSTATE '42501' THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Allocation accepted a ledger group different from its immutable source event'; END IF;

  INSERT INTO public.shipment_cost_events(
    company_id,cost_line_id,event_type,actor_profile_id,after_snapshot
  ) VALUES(c1,legacy_cost1,'legacy_grn_allocation_created',u1,
    '{"grn_id":"b2000000-0000-4000-8000-000000000003","allocated_amount":33.333333,"ledger_entry_group_id":"b3000000-0000-4000-8000-000000000002"}')
  RETURNING id INTO allocation_event;
  INSERT INTO public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description)
  VALUES(c1,'1200',33.333333,0,'b3000000-0000-4000-8000-000000000002',grn3,'Inventory inbound — final legacy freight'),
        (c1,'5200',0,33.333333,'b3000000-0000-4000-8000-000000000002',grn3,'Capitalized final legacy shipment freight');
  INSERT INTO public.legacy_shipment_cost_grn_allocations(
    company_id,cost_line_id,purchase_id,grn_id,source_event_id,ledger_entry_group_id,
    allocated_amount,functional_currency_code,allocation_basis,purchase_total_value_snapshot,
    cumulative_received_value_before,cumulative_received_value_after,actor_profile_id,idempotency_key,request_hash
  ) VALUES(c1,legacy_cost1,purchase1,grn3,allocation_event,
    'b3000000-0000-4000-8000-000000000002',33.333333,'MMK','purchase_value',12,4,12,u1,
    'legacy-grn-final-0001',repeat('f',64));
  IF (SELECT sum(allocated_amount) FROM public.legacy_shipment_cost_grn_allocations
      WHERE company_id=c1 AND cost_line_id=legacy_cost1)<>50 THEN
    RAISE EXCEPTION 'Partial plus final GRN allocation did not reconcile to the exact recognized cost amount';
  END IF;

  failed:=false;
  BEGIN
    INSERT INTO public.legacy_shipment_cost_grn_allocations(
      company_id,cost_line_id,purchase_id,grn_id,source_event_id,ledger_entry_group_id,
      allocated_amount,functional_currency_code,allocation_basis,purchase_total_value_snapshot,cumulative_received_value_before,
      cumulative_received_value_after,actor_profile_id,idempotency_key,request_hash
    ) VALUES(c1,legacy_cost1,purchase1,grn2,allocation_event,journal_group,1,'MMK','purchase_value',12,4,5,u1,
      'legacy-grn-0003',repeat('e',64));
  EXCEPTION WHEN insufficient_privilege OR foreign_key_violation OR SQLSTATE '42501' THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Cross-company GRN allocation was accepted'; END IF;

  failed:=false;
  BEGIN
    UPDATE public.legacy_shipment_cost_grn_allocations SET allocated_amount=19
    WHERE company_id=c1 AND cost_line_id=legacy_cost1;
  EXCEPTION WHEN object_not_in_prerequisite_state THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Legacy Shipment GRN allocation was mutable'; END IF;

  failed:=false;
  BEGIN
    DELETE FROM public.legacy_shipment_cost_grn_allocations
    WHERE company_id=c1 AND cost_line_id=legacy_cost1;
  EXCEPTION WHEN object_not_in_prerequisite_state THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Legacy Shipment GRN allocation was deletable'; END IF;

  failed:=false;
  BEGIN
    UPDATE public.shipments SET total_charge=51 WHERE id=legacy_shipment1;
  EXCEPTION WHEN SQLSTATE '55000' THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Captured Legacy Shipment accounting amount was mutable'; END IF;

  failed:=false;
  BEGIN
    UPDATE public.shipments SET status='cancelled' WHERE id=legacy_shipment1;
  EXCEPTION WHEN SQLSTATE '55000' THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Captured Legacy Shipment accounting status was mutable'; END IF;

  failed:=false;
  BEGIN
    INSERT INTO public.shipment_cost_lines(
      company_id,source_kind,legacy_shipment_id,trip_id,stage_id,
      cost_code,description,amount,currency_code,incurred_at,created_by
    ) VALUES(c1,'legacy_shipment',legacy_shipment2,NULL,NULL,
      'freight','Cross-company source',50,'MMK',now(),u1);
  EXCEPTION WHEN insufficient_privilege THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Cross-company Legacy Shipment source was accepted'; END IF;

  failed:=false;
  BEGIN
    INSERT INTO public.shipment_cost_lines(
      company_id,source_kind,legacy_shipment_id,trip_id,stage_id,
      cost_code,description,amount,currency_code,incurred_at,created_by
    ) VALUES(c1,'legacy_shipment',legacy_shipment_bad_purchase,NULL,NULL,
      'freight','Cross-company Purchase source',30,'MMK',now(),u1);
  EXCEPTION WHEN insufficient_privilege THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Legacy Shipment with cross-company Purchase reference was accepted'; END IF;

  failed:=false;
  BEGIN
    INSERT INTO public.shipment_cost_lines(
      company_id,source_kind,legacy_shipment_id,trip_id,stage_id,
      cost_code,description,amount,currency_code,incurred_at,capitalization_class,
      approval_status,posting_status,payee_contact_id,created_by
    ) VALUES(c1,'legacy_shipment',legacy_shipment1,NULL,NULL,
      'freight','Attempted pre-classification posting',50,'MMK',now(),
      'operating_expense','approved','posted',supplier1,u1);
  EXCEPTION WHEN SQLSTATE '22023' THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Legacy source was created already classified, approved or posted'; END IF;

  failed:=false;
  BEGIN
    INSERT INTO public.shipment_cost_lines(
      company_id,source_kind,legacy_shipment_id,trip_id,stage_id,
      cost_code,description,amount,currency_code,incurred_at,created_by
    ) VALUES(c1,'legacy_shipment',legacy_shipment1,NULL,NULL,
      'freight','Mismatched amount',49,'MMK',now(),u1);
  EXCEPTION WHEN SQLSTATE '22023' THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Legacy source amount mismatch was accepted'; END IF;

  failed:=false;
  BEGIN
    INSERT INTO public.shipment_cost_lines(
      company_id,source_kind,legacy_shipment_id,trip_id,stage_id,
      cost_code,description,amount,currency_code,incurred_at,created_by
    ) VALUES(c1,'legacy_shipment',legacy_shipment1,NULL,NULL,
      'freight','Duplicate source identity',50,'MMK',now(),u1);
  EXCEPTION WHEN unique_violation THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Duplicate Legacy Shipment source line was accepted'; END IF;

  failed:=false;
  BEGIN
    UPDATE public.shipment_cost_lines SET legacy_shipment_id=legacy_shipment2
    WHERE id=legacy_cost1;
  EXCEPTION WHEN object_not_in_prerequisite_state THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Legacy Shipment source identity was mutable'; END IF;

  failed:=false;
  BEGIN
    INSERT INTO public.shipment_cost_lines(
      company_id,source_kind,legacy_shipment_id,trip_id,stage_id,
      cost_code,description,amount,currency_code,incurred_at,created_by
    ) VALUES(c1,'legacy_shipment',legacy_shipment_pending,NULL,NULL,
      'freight','Undelivered source',25,'MMK',now(),u1);
  EXCEPTION WHEN SQLSTATE '22023' THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Undelivered Legacy Shipment source was accepted'; END IF;

  failed:=false;
  BEGIN
    INSERT INTO public.shipment_cost_lines(
      company_id,source_kind,legacy_shipment_id,trip_id,stage_id,
      cost_code,description,amount,currency_code,incurred_at,created_by
    ) VALUES(c1,'legacy_shipment',legacy_shipment1,trip1,NULL,
      'freight','Mixed source identity',50,'MMK',now(),u1);
  EXCEPTION WHEN SQLSTATE '22023' OR check_violation THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Mixed Trip and Legacy source shape was accepted'; END IF;

  failed:=false;
  BEGIN
    INSERT INTO public.shipment_cost_lines(company_id,trip_id,cost_code,description,amount,currency_code,incurred_at,created_by)
    VALUES(c1,trip1,'freight','Bad currency',10,'MMKK',now(),u1);
  EXCEPTION WHEN SQLSTATE '22023' OR check_violation THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Invalid currency code was accepted'; END IF;

  failed:=false;
  BEGIN
    INSERT INTO public.shipment_cost_lines(company_id,trip_id,stage_id,cost_code,description,amount,currency_code,incurred_at,created_by)
    VALUES(c1,trip1,stage2,'freight','Wrong stage',10,'MMK',now(),u1);
  EXCEPTION WHEN insufficient_privilege THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Cost Line linked to a different Trip Stage'; END IF;

  INSERT INTO public.shipment_cost_allocations(
    company_id,cost_line_id,trip_cargo_id,purchase_id,allocated_amount,allocation_basis,created_by
  ) VALUES(c1,cost1,cargo1,purchase1,100,'direct',u1);

  failed:=false;
  BEGIN
    INSERT INTO public.shipment_cost_allocations(company_id,cost_line_id,trip_cargo_id,purchase_id,allocated_amount,allocation_basis,created_by)
    VALUES(c1,cost1,cargo1,purchase2,10,'direct',u1);
  EXCEPTION WHEN insufficient_privilege THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Allocation to a different Purchase was accepted'; END IF;

  failed:=false;
  BEGIN
    INSERT INTO public.shipment_cost_allocations(company_id,cost_line_id,trip_cargo_id,purchase_id,allocated_amount,allocation_basis,created_by)
    VALUES(c1,cost1,cargo2,purchase1,1,'direct',u1);
  EXCEPTION WHEN SQLSTATE '22023' THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Aggregate shipment cost allocations exceeded source cost amount'; END IF;

  failed:=false;
  BEGIN
    UPDATE public.shipment_cost_lines SET amount=99 WHERE id=cost1;
  EXCEPTION WHEN SQLSTATE '22023' THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Source cost amount was reduced below active allocations'; END IF;

  failed:=false;
  BEGIN
    UPDATE public.shipment_cost_lines SET trip_id=trip2,stage_id=NULL WHERE id=cost1;
  EXCEPTION WHEN object_not_in_prerequisite_state THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Shipment Cost Line with allocations was reassigned to another Trip'; END IF;

  UPDATE public.shipment_cost_allocations SET allocation_status='locked' WHERE company_id=c1 AND cost_line_id=cost1;
  failed:=false;
  BEGIN
    UPDATE public.shipment_cost_allocations SET allocated_amount=99 WHERE company_id=c1 AND cost_line_id=cost1;
  EXCEPTION WHEN object_not_in_prerequisite_state THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Locked Shipment Cost Allocation was mutable'; END IF;

  failed:=false;
  BEGIN
    UPDATE public.shipment_cost_lines SET approval_status='approved',posting_status='posted' WHERE id=cost1;
  EXCEPTION WHEN check_violation THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Shipment cost posting bypassed the required functional-currency/FX snapshot gate'; END IF;

  UPDATE public.shipment_cost_lines
  SET approval_status='approved',posting_status='posted',
      functional_currency_code='MMK',fx_rate=1,functional_amount=100,
      fx_rate_date=current_date,fx_source='isolated fixture: same-currency'
  WHERE id=cost1;

  INSERT INTO public.shipment_cost_payables(
    id,company_id,cost_line_id,payee_contact_id,currency_code,recognized_amount,
    ledger_entry_group_id,recognized_at,created_by
  ) VALUES(payable1,c1,cost1,supplier1,'MMK',100,'f0000000-0000-4000-8000-000000000001',now(),u1);

  failed:=false;
  BEGIN
    INSERT INTO public.shipment_cost_payables(company_id,cost_line_id,payee_contact_id,currency_code,recognized_amount,created_by)
    VALUES(c1,cost1,customer1,'MMK',100,u1);
  EXCEPTION WHEN unique_violation OR insufficient_privilege THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Duplicate or invalid shipment payable was accepted'; END IF;

  INSERT INTO public.shipment_cost_settlements(
    company_id,payable_id,settlement_date,amount,payment_method,bank_account_id,
    ledger_entry_group_id,idempotency_key,request_hash,created_by
  ) VALUES(c1,payable1,current_date,25,'bank',bank1,'f0000000-0000-4000-8000-000000000002','shipment-pay-0001',repeat('a',64),u1);

  failed:=false;
  BEGIN
    INSERT INTO public.shipment_cost_settlements(
      company_id,payable_id,settlement_date,amount,payment_method,bank_account_id,
      ledger_entry_group_id,idempotency_key,request_hash,created_by
    ) VALUES(c1,payable1,current_date,10,'bank',null,'f0000000-0000-4000-8000-000000000003','shipment-pay-0002',repeat('b',64),u1);
  EXCEPTION WHEN check_violation THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Bank settlement without bank account was accepted'; END IF;

  INSERT INTO public.shipment_cost_events(company_id,cost_line_id,event_type,actor_profile_id,after_snapshot)
  VALUES(c1,cost1,'created',u1,'{"status":"draft"}');

  failed:=false;
  BEGIN
    UPDATE public.shipment_cost_events SET reason='tampered' WHERE cost_line_id=cost1;
  EXCEPTION WHEN object_not_in_prerequisite_state THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Shipment cost audit event was mutable'; END IF;

  failed:=false;
  BEGIN
    UPDATE public.shipment_cost_lines SET amount=200 WHERE id=cost1;
  EXCEPTION WHEN object_not_in_prerequisite_state THEN failed:=true;
  END;
  IF NOT failed THEN RAISE EXCEPTION 'Posted Shipment Cost Line was mutable'; END IF;

  IF has_table_privilege('authenticated','public.transport_trips','INSERT')
     OR has_table_privilege('authenticated','public.transport_trip_events','INSERT')
     OR has_table_privilege('authenticated','public.shipment_cost_payables','UPDATE')
     OR has_table_privilege('authenticated','public.shipment_cost_settlements','DELETE')
     OR has_table_privilege('authenticated','public.legacy_shipment_cost_grn_allocations','INSERT')
     OR has_table_privilege('authenticated','public.legacy_shipment_cost_grn_allocations','UPDATE')
     OR has_table_privilege('authenticated','public.legacy_shipment_cost_grn_allocations','DELETE')
     OR has_table_privilege('authenticated','public.legacy_shipment_cost_grn_allocations','SELECT') THEN
    RAISE EXCEPTION 'Authenticated direct write privileges unexpectedly granted';
  END IF;
  IF NOT has_table_privilege('authenticated','public.transport_trips','SELECT') THEN
    RAISE EXCEPTION 'Authenticated read privilege missing';
  END IF;
  IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.legacy_shipment_cost_grn_allocations'::regclass) THEN
    RAISE EXCEPTION 'Legacy Shipment GRN allocation table must enforce RLS';
  END IF;
END
$test$;

SET ROLE authenticated;
SELECT set_config('test.company_id','10000000-0000-4000-8000-000000000001',false);
SELECT set_config('test.permissions','shipments,ap',false);
DO $rls$
DECLARE n integer;
BEGIN
  SELECT count(*) INTO n FROM public.transport_trips;
  IF n<>2 THEN RAISE EXCEPTION 'Tenant A should see only its two Trips; got %',n; END IF;
END
$rls$;
SELECT set_config('test.permissions','ap',false);
DO $ap_scope$
DECLARE n integer;
BEGIN
  SELECT count(*) INTO n FROM public.transport_trips;
  IF n<>0 THEN RAISE EXCEPTION 'AP-only staff must not read transport trip operational records'; END IF;
  SELECT count(*) INTO n FROM public.shipment_cost_lines;
  IF n<>2 THEN RAISE EXCEPTION 'AP-only staff must read both company shipment cost sources; got %',n; END IF;
END
$ap_scope$;
SELECT set_config('test.permissions','shipments,ap',false);
SELECT set_config('test.company_id','10000000-0000-4000-8000-000000000002',false);
DO $rls$
DECLARE n integer;
BEGIN
  SELECT count(*) INTO n FROM public.transport_trips;
  IF n<>0 THEN RAISE EXCEPTION 'Tenant B leaked Tenant A Trip rows'; END IF;
  SELECT count(*) INTO n FROM public.shipment_cost_lines;
  IF n<>0 THEN RAISE EXCEPTION 'Tenant B leaked Tenant A Trip or Legacy Shipment cost rows'; END IF;
END
$rls$;
RESET ROLE;

SELECT 'shipment cost foundation runtime: PASS' AS result;
