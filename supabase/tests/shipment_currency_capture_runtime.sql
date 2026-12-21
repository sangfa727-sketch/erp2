\set ON_ERROR_STOP on
-- PostgreSQL 17 runtime tests for explicit Shipment transaction currency.
-- The preceding fixture creates two tenants and the legacy unclassified shipment.
SELECT set_config('test.user_id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',false);

DO $historical$
DECLARE v_id uuid; v_replay jsonb;
BEGIN
 SELECT shipment_id INTO v_id FROM public.shipment_requests
 WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
   AND idempotency_key='shipment-success-0001';
 IF v_id IS NULL THEN RAISE EXCEPTION 'Expected historical fixture shipment is missing'; END IF;
 IF (SELECT currency_code FROM public.shipments WHERE id=v_id) IS NOT NULL THEN
   RAISE EXCEPTION 'Historical shipment currency was inferred or backfilled';
 END IF;
 IF EXISTS (SELECT 1 FROM public.shipment_cost_lines WHERE legacy_shipment_id=v_id) THEN
   RAISE EXCEPTION 'Historical Shipment was backfilled into the new source-cost model';
 END IF;
 -- A retry from the pre-currency client must still replay the original committed result.
 v_replay:=public.rpc_save_shipment_v2(
     NULL,'shipment-success-0001','purchase',
     'dddddddd-dddd-4ddd-8ddd-dddddddddddd','2026-12-17','road','Synthetic Carrier',
     NULL,NULL,'Origin','Destination','fixed',125,NULL,NULL,'synthetic shipment','delivered',NULL);
 IF coalesce((v_replay->>'idempotent_replay')::boolean,false) IS NOT TRUE THEN
   RAISE EXCEPTION 'Legacy idempotency retry was not preserved after currency rollout';
 END IF;
 BEGIN
   PERFORM public.rpc_save_shipment_v2(
     v_id,'historical-currency-relabel-01','purchase',
     'dddddddd-dddd-4ddd-8ddd-dddddddddddd','2026-12-17','road','Synthetic Carrier',
     NULL,NULL,'Origin','Destination','fixed',125,NULL,NULL,'synthetic shipment','delivered','MMK');
   RAISE EXCEPTION 'Historical unclassified shipment accepted an inferred currency';
 EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
 END;
END
$historical$;

DO $direct_insert$
BEGIN
 BEGIN
   INSERT INTO public.shipments(
     id,company_id,shipment_date,carrier_type,carrier_name,destination,charge_type,charge_rate
   ) VALUES (
     'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
     'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2026-12-21','road','Direct Insert','Destination','fixed',10
   );
   RAISE EXCEPTION 'Direct shipment insert without currency unexpectedly succeeded';
 EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
 END;
END
$direct_insert$;

DO $precision$
BEGIN
 BEGIN
   PERFORM public.rpc_save_shipment_v2(
     NULL,'shipment-jpy-precision-01','standalone',NULL,'2026-12-21','road','Synthetic Carrier',
     NULL,NULL,'Origin','Destination','fixed',1.5,NULL,NULL,'JPY precision','pending','JPY');
   RAISE EXCEPTION 'JPY amount with unsupported fractional precision unexpectedly succeeded';
 EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
 END;
 BEGIN
   PERFORM public.rpc_save_shipment_v2(
     NULL,'shipment-tnd-storage-01','standalone',NULL,'2026-12-21','road','Synthetic Carrier',
     NULL,NULL,'Origin','Destination','fixed',1.125,NULL,NULL,'Three-decimal storage','pending','TND');
   RAISE EXCEPTION 'Three-decimal currency exceeded Shipment storage precision but was accepted';
 EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
 END;
END
$precision$;

DO $foreign_currency$
DECLARE v_result jsonb; v_id uuid; v_expense_count bigint;
BEGIN
 v_result:=public.rpc_save_shipment_v2(
   NULL,'shipment-usd-pending-01','standalone',NULL,'2026-12-21','road','Foreign Carrier',
   NULL,NULL,'Origin','Destination','fixed',125,NULL,NULL,'USD pending capture','pending','USD');
 v_id:=(v_result->>'shipment_id')::uuid;
 IF v_id IS NULL OR (SELECT currency_code FROM public.shipments WHERE id=v_id)<>'USD' THEN
   RAISE EXCEPTION 'Explicit USD transaction currency was not persisted';
 END IF;
 BEGIN
   UPDATE public.shipments SET currency_code='MMK' WHERE id=v_id;
   RAISE EXCEPTION 'Shipment currency changed after capture';
 EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
 END;
 BEGIN
   UPDATE public.currency_master SET minor_unit=0 WHERE currency_code='USD';
   RAISE EXCEPTION 'Currency precision changed after Shipment use';
 EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
 END;
 SELECT count(*) INTO v_expense_count FROM public.expenses WHERE ref_id=v_id;
 IF v_expense_count<>0 THEN RAISE EXCEPTION 'Pending foreign-currency shipment created an Expense'; END IF;

 -- Currency is part of the idempotency payload hash.
 v_result:=public.rpc_save_shipment_v2(
   NULL,'shipment-usd-pending-01','standalone',NULL,'2026-12-21','road','Foreign Carrier',
   NULL,NULL,'Origin','Destination','fixed',125,NULL,NULL,'USD pending capture','pending','USD');
 IF coalesce((v_result->>'idempotent_replay')::boolean,false) IS NOT TRUE THEN
   RAISE EXCEPTION 'Identical currency-aware idempotent replay was not recognized';
 END IF;
 BEGIN
   PERFORM public.rpc_save_shipment_v2(
     NULL,'shipment-usd-pending-01','standalone',NULL,'2026-12-21','road','Foreign Carrier',
     NULL,NULL,'Origin','Destination','fixed',125,NULL,NULL,'USD pending capture','pending','MMK');
   RAISE EXCEPTION 'Idempotency key accepted a changed transaction currency';
 EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
 END;

 -- Delivery captures transaction currency as a pending source cost; it does not post FX or cash.
 v_result:=public.rpc_save_shipment_v2(
   v_id,'shipment-usd-delivery-01','standalone',NULL,'2026-12-21','road','Foreign Carrier',
   NULL,NULL,'Origin','Destination','fixed',125,NULL,NULL,'USD pending capture','delivered','USD');
 IF (SELECT status FROM public.shipments WHERE id=v_id)<>'delivered'
    OR (SELECT count(*) FROM public.expenses WHERE ref_id=v_id)<>0
    OR (SELECT count(*) FROM public.ledger l JOIN public.expenses e ON e.id=l.ref_id WHERE e.ref_id=v_id)<>0
    OR (SELECT count(*) FROM public.shipment_cost_lines WHERE legacy_shipment_id=v_id
        AND source_kind='legacy_shipment' AND amount=125 AND currency_code='USD'
        AND (incurred_at AT TIME ZONE 'Asia/Yangon')::date='2026-12-21'
        AND capitalization_class='pending_policy' AND approval_status='draft' AND posting_status='unposted')<>1
    OR (SELECT count(*) FROM public.shipment_cost_events e JOIN public.shipment_cost_lines l ON l.id=e.cost_line_id
        WHERE l.legacy_shipment_id=v_id AND e.event_type='legacy_shipment_cost_captured'
          AND e.actor_profile_id='cccccccc-cccc-4ccc-8ccc-cccccccccccc'
          AND e.after_snapshot->>'currency_code'='USD')<>1 THEN
   RAISE EXCEPTION 'Foreign-currency delivery did not create exactly one pending, unposted source cost without Expense/ledger';
 END IF;

 -- An identical delivery retry must not duplicate the source line or immutable event.
 v_result:=public.rpc_save_shipment_v2(
   v_id,'shipment-usd-delivery-01','standalone',NULL,'2026-12-21','road','Foreign Carrier',
   NULL,NULL,'Origin','Destination','fixed',125,NULL,NULL,'USD pending capture','delivered','USD');
 IF coalesce((v_result->>'idempotent_replay')::boolean,false) IS NOT TRUE
    OR (SELECT count(*) FROM public.shipment_cost_lines WHERE legacy_shipment_id=v_id)<>1
    OR (SELECT count(*) FROM public.shipment_cost_events e JOIN public.shipment_cost_lines l ON l.id=e.cost_line_id
        WHERE l.legacy_shipment_id=v_id AND e.event_type='legacy_shipment_cost_captured')<>1 THEN
   RAISE EXCEPTION 'Delivered Shipment retry duplicated source-cost or audit event';
 END IF;
END
$foreign_currency$;

DO $zero_charge$
DECLARE v_result jsonb; v_id uuid;
BEGIN
 v_result:=public.rpc_save_shipment_v2(
   NULL,'shipment-zero-charge-01','standalone',NULL,'2026-12-21','road','Zero Carrier',
   NULL,NULL,'Origin','Destination','fixed',0,NULL,NULL,'Zero charge','delivered','MMK');
 v_id:=(v_result->>'shipment_id')::uuid;
 IF v_id IS NULL OR (SELECT status FROM public.shipments WHERE id=v_id)<>'delivered'
    OR EXISTS (SELECT 1 FROM public.shipment_cost_lines WHERE legacy_shipment_id=v_id)
    OR EXISTS (SELECT 1 FROM public.shipment_cost_events e JOIN public.shipment_cost_lines l ON l.id=e.cost_line_id WHERE l.legacy_shipment_id=v_id)
    OR EXISTS (SELECT 1 FROM public.expenses WHERE ref_id=v_id) THEN
   RAISE EXCEPTION 'Zero-charge delivery must not create a cost source, event or Expense';
 END IF;
END
$zero_charge$;

DO $functional_currency$
DECLARE v_result jsonb; v_id uuid; v_cost_line uuid;
BEGIN
 v_result:=public.rpc_save_shipment_v2(
   NULL,'shipment-mmk-delivered-01','standalone',NULL,'2026-12-21','road','Local Carrier',
   NULL,NULL,'Origin','Destination','fixed',250,NULL,NULL,'MMK delivery','delivered','MMK');
 v_id:=(v_result->>'shipment_id')::uuid;
 v_cost_line:=nullif(v_result->>'cost_line_id','')::uuid;
 IF v_id IS NULL OR v_cost_line IS NULL OR v_result->'expense'<>'null'::jsonb THEN
   RAISE EXCEPTION 'Functional-currency delivery did not return a pending source cost without an Expense';
 END IF;
 IF (SELECT currency_code FROM public.shipments WHERE id=v_id)<>'MMK'
    OR (SELECT amount FROM public.shipment_cost_lines WHERE id=v_cost_line)<>250
    OR (SELECT count(*) FROM public.expenses WHERE ref_id=v_id)<>0
    OR (SELECT count(*) FROM public.shipment_cost_events WHERE cost_line_id=v_cost_line AND event_type='legacy_shipment_cost_captured')<>1 THEN
   RAISE EXCEPTION 'Functional-currency shipment cost capture mismatch or Expense/event was missing';
 END IF;
END
$functional_currency$;

DO $purchase_grn_guard$
DECLARE v_result jsonb; v_purchase uuid:='dddddddd-dddd-4ddd-8ddd-dddddddddddd';
BEGIN
 -- Freeform GRNs remain supported when no Purchase is attached.
 INSERT INTO public.grn(purchase_id,company_id) VALUES(NULL,'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa');

 -- An already-delivered Purchase Shipment with no historical Expense link and
 -- no captured source line is not silently allowed to omit freight either.
 INSERT INTO public.purchases(id,company_id,is_received)
 VALUES('dddddddd-dddd-4ddd-8ddd-dddddddddddf','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false);
 INSERT INTO public.shipments(
   id,company_id,ref_type,ref_id,shipment_date,carrier_type,carrier_name,destination,
   charge_type,charge_rate,status,currency_code
 ) VALUES(
   'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeef','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
   'purchase','dddddddd-dddd-4ddd-8ddd-dddddddddddf','2026-12-20','road','Historical carrier',
   'Destination','fixed',40,'delivered','MMK'
 );
 BEGIN
   INSERT INTO public.grn(purchase_id,company_id)
   VALUES('dddddddd-dddd-4ddd-8ddd-dddddddddddf','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa');
   RAISE EXCEPTION 'GRN accepted an unreconciled historical delivered Shipment without cost capture';
 EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
 END;
 IF (SELECT count(*) FROM public.grn WHERE purchase_id='dddddddd-dddd-4ddd-8ddd-dddddddddddf')<>0 THEN
   RAISE EXCEPTION 'Unreconciled historical freight block left a receipt row';
 END IF;

 v_result:=public.rpc_save_shipment_v2(
   NULL,'shipment-purchase-pending-01','purchase',v_purchase,'2026-12-21','road','Purchase Carrier',
   NULL,NULL,'Origin','Destination','fixed',75,NULL,NULL,'Pending freight','delivered','MMK');
 IF (SELECT count(*) FROM public.purchase_shipment_costs WHERE shipment_id=(v_result->>'shipment_id')::uuid)<>0
    OR (SELECT count(*) FROM public.expenses WHERE ref_id=(v_result->>'shipment_id')::uuid)<>0 THEN
   RAISE EXCEPTION 'Purchase Shipment delivery created a legacy Cash Expense or expense-linked cost row';
 END IF;
 BEGIN
   INSERT INTO public.grn(purchase_id,company_id) VALUES(v_purchase,'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa');
   RAISE EXCEPTION 'GRN accepted a Purchase with unintegrated Legacy Shipment freight';
 EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
 END;
 IF (SELECT count(*) FROM public.grn WHERE purchase_id=v_purchase)<>0 THEN
   RAISE EXCEPTION 'Blocked GRN left a receipt row';
 END IF;

 -- Even an approved/posted capitalizable line must wait until GRN allocation
 -- actually consumes it into Inventory and clears the freight component.
 UPDATE public.shipment_cost_lines
 SET capitalization_class='capitalizable',approval_status='approved',posting_status='posted'
 WHERE legacy_shipment_id=(
   SELECT id FROM public.shipments WHERE ref_type='purchase' AND ref_id=v_purchase
   ORDER BY created_at DESC LIMIT 1
 );
 BEGIN
   INSERT INTO public.grn(purchase_id,company_id) VALUES(v_purchase,'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa');
   RAISE EXCEPTION 'GRN accepted capitalizable freight before landed-cost integration';
 EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
 END;
 IF (SELECT count(*) FROM public.grn WHERE purchase_id=v_purchase)<>0 THEN
   RAISE EXCEPTION 'Capitalizable freight block left a receipt row';
 END IF;

 -- An approved Operating Expense is not inventory freight and may proceed.
 UPDATE public.shipment_cost_lines
 SET capitalization_class='operating_expense',approval_status='approved',posting_status='posted'
 WHERE legacy_shipment_id=(
   SELECT id FROM public.shipments WHERE ref_type='purchase' AND ref_id=v_purchase
   ORDER BY created_at DESC LIMIT 1
 );
 INSERT INTO public.grn(purchase_id,company_id) VALUES(v_purchase,'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa');
 IF (SELECT count(*) FROM public.grn WHERE purchase_id=v_purchase)<>1 THEN
   RAISE EXCEPTION 'Approved Operating Expense incorrectly blocked GRN';
 END IF;
END
$purchase_grn_guard$;

SELECT 'shipment transaction currency capture runtime: PASS' AS result;
