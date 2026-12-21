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

 -- The legacy expense path is not FX-aware: foreign-currency delivery must fail atomically.
 BEGIN
   PERFORM public.rpc_save_shipment_v2(
     v_id,'shipment-usd-delivery-01','standalone',NULL,'2026-12-21','road','Foreign Carrier',
     NULL,NULL,'Origin','Destination','fixed',125,NULL,NULL,'USD pending capture','delivered','USD');
   RAISE EXCEPTION 'Foreign-currency delivery unexpectedly posted through legacy MMK expense path';
 EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
 END;
 IF (SELECT status FROM public.shipments WHERE id=v_id)<>'pending'
    OR (SELECT count(*) FROM public.expenses WHERE ref_id=v_id)<>0
    OR (SELECT count(*) FROM public.ledger l JOIN public.expenses e ON e.id=l.ref_id WHERE e.ref_id=v_id)<>0 THEN
   RAISE EXCEPTION 'Blocked foreign-currency delivery left partial state';
 END IF;
END
$foreign_currency$;

DO $functional_currency$
DECLARE v_result jsonb; v_id uuid; v_expense uuid;
BEGIN
 v_result:=public.rpc_save_shipment_v2(
   NULL,'shipment-mmk-delivered-01','standalone',NULL,'2026-12-21','road','Local Carrier',
   NULL,NULL,'Origin','Destination','fixed',250,NULL,NULL,'MMK delivery','delivered','MMK');
 v_id:=(v_result->>'shipment_id')::uuid;
 v_expense:=nullif(v_result->'expense'->>'expense_id','')::uuid;
 IF v_id IS NULL OR v_expense IS NULL THEN
   RAISE EXCEPTION 'Functional-currency delivery did not preserve the existing Expense workflow';
 END IF;
 IF (SELECT currency_code FROM public.shipments WHERE id=v_id)<>'MMK'
    OR (SELECT amount FROM public.expenses WHERE id=v_expense)<>250 THEN
   RAISE EXCEPTION 'Functional-currency shipment amount/currency mismatch';
 END IF;
END
$functional_currency$;

SELECT 'shipment transaction currency capture runtime: PASS' AS result;
