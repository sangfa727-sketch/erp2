\set ON_ERROR_STOP on
\i supabase/tests/fx_foundation_fixture.sql
\i supabase/migrations/20261219210000_multi_currency_fx_foundation.sql
\i supabase/migrations/20261219230000_fx_conversion_snapshot_engine.sql

DO $test$
DECLARE
  c1 uuid:='10000000-0000-4000-8000-000000000001';
  c2 uuid:='10000000-0000-4000-8000-000000000002';
  c3 uuid:='10000000-0000-4000-8000-000000000003';
  c4 uuid:='10000000-0000-4000-8000-000000000004';
  c5 uuid:='10000000-0000-4000-8000-000000000005';
  c6 uuid:='10000000-0000-4000-8000-000000000006';
  owner1 uuid:='20000000-0000-4000-8000-000000000001';
  fin1 uuid:='20000000-0000-4000-8000-000000000002';
  fin2 uuid:='20000000-0000-4000-8000-000000000003';
  owner2 uuid:='20000000-0000-4000-8000-000000000004';
  owner3 uuid:='20000000-0000-4000-8000-000000000007';
  owner4 uuid:='20000000-0000-4000-8000-000000000008';
  owner5 uuid:='20000000-0000-4000-8000-000000000009';
  owner6 uuid:='20000000-0000-4000-8000-000000000010';
  fin3 uuid:='20000000-0000-4000-8000-000000000005';
  fin3a uuid:='20000000-0000-4000-8000-000000000011';
  fin3b uuid:='20000000-0000-4000-8000-000000000012';
  fin4a uuid:='20000000-0000-4000-8000-000000000013';
  fin4b uuid:='20000000-0000-4000-8000-000000000014';
  fin5a uuid:='20000000-0000-4000-8000-000000000015';
  fin5b uuid:='20000000-0000-4000-8000-000000000016';
  fin6a uuid:='20000000-0000-4000-8000-000000000017';
  fin6b uuid:='20000000-0000-4000-8000-000000000018';
  rate_today uuid;
  rate_day3 uuid;
  rate_day4 uuid;
  rate_future uuid;
  rate_pending uuid;
  rate_rejected uuid;
  rate_other_company uuid;
  rate_jpy uuid;
  rate_vnd uuid;
  rate_krw uuid;
  rate_lak uuid;
  r jsonb;
  snap_id uuid;
  n integer;
  bad boolean;
  got numeric;
BEGIN
  INSERT INTO public.companies VALUES(c1),(c2),(c3),(c4),(c5),(c6);
  INSERT INTO public.profiles(id,company_id,auth_user_id,role) VALUES
    (owner1,c1,owner1::text,'owner'),(fin1,c1,fin1::text,'finance'),
    (fin2,c1,fin2::text,'finance'),(owner2,c2,owner2::text,'owner'),
    (fin3,c2,fin3::text,'finance'),(owner3,c3,owner3::text,'owner'),
    (owner4,c4,owner4::text,'owner'),(owner5,c5,owner5::text,'owner'),
    (owner6,c6,owner6::text,'owner'),
    (fin3a,c3,fin3a::text,'finance'),(fin3b,c3,fin3b::text,'finance'),
    (fin4a,c4,fin4a::text,'finance'),(fin4b,c4,fin4b::text,'finance'),
    (fin5a,c5,fin5a::text,'finance'),(fin5b,c5,fin5b::text,'finance'),
    (fin6a,c6,fin6a::text,'finance'),(fin6b,c6,fin6b::text,'finance');

  IF (SELECT minor_unit FROM public.currency_master WHERE currency_code='MMK')<>2
     OR (SELECT minor_unit FROM public.currency_master WHERE currency_code='LAK')<>2
     OR (SELECT minor_unit FROM public.currency_master WHERE currency_code='JPY')<>0
     OR (SELECT minor_unit FROM public.currency_master WHERE currency_code='VND')<>0
     OR (SELECT minor_unit FROM public.currency_master WHERE currency_code='KRW')<>0 THEN
    RAISE EXCEPTION 'Currency minor-unit metadata regression';
  END IF;

  -- Missing functional currency is a hard stop.
  PERFORM set_config('test.company_id',c3::text,false);
  PERFORM set_config('test.user_id',owner3::text,false);
  PERFORM set_config('test.permissions','finance',false);
  bad:=false;
  BEGIN
    PERFORM public.fn_create_fx_conversion_snapshot_internal('manual_adjustment','no-functional-currency',1,'USD',current_date,NULL,'snapshot-no-functional-01');
  EXCEPTION WHEN SQLSTATE '55000' THEN bad:=true;
  END;
  IF NOT bad THEN RAISE EXCEPTION 'Snapshot accepted without configured functional currency'; END IF;
  PERFORM public.rpc_owner_set_functional_currency('JPY');
  bad:=false;
  BEGIN PERFORM public.fn_create_fx_conversion_snapshot_internal('manual_adjustment','jpy-invalid-source-precision',1.5,'JPY',current_date,NULL,'snapshot-jpy-invalid-precision-01');
  EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'JPY source amount with fractional minor unit accepted'; END IF;
  r:=public.fn_create_fx_conversion_snapshot_internal('manual_adjustment','jpy-identity',2,'JPY',current_date,NULL,'snapshot-jpy-identity-01');
  IF (r->>'functional_amount')::numeric<>2 THEN RAISE EXCEPTION 'JPY identity conversion failed'; END IF;
  PERFORM set_config('test.user_id',fin3a::text,false);
  r:=public.rpc_submit_fx_rate('USD',current_date,1.5,'PG17 test','USD-JPY','fx-snap-jpy-01');
  rate_jpy:=(r->>'fx_rate_id')::uuid;
  PERFORM set_config('test.user_id',fin3b::text,false);
  PERFORM public.rpc_review_fx_rate(rate_jpy,true,'Independent JPY rate approval');
  PERFORM set_config('test.user_id',fin3a::text,false);
  r:=public.fn_create_fx_conversion_snapshot_internal('manual_adjustment','jpy-converted',1,'USD',current_date,rate_jpy,'snapshot-jpy-converted-01');
  IF (r->>'functional_amount')::numeric<>2 THEN RAISE EXCEPTION 'JPY functional minor-unit conversion rounding failed'; END IF;

  PERFORM set_config('test.company_id',c4::text,false);
  PERFORM set_config('test.user_id',owner4::text,false);
  PERFORM public.rpc_owner_set_functional_currency('VND');
  bad:=false;
  BEGIN PERFORM public.fn_create_fx_conversion_snapshot_internal('manual_adjustment','vnd-invalid-source-precision',1.5,'VND',current_date,NULL,'snapshot-vnd-invalid-precision-01');
  EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'VND source amount with fractional minor unit accepted'; END IF;
  PERFORM set_config('test.user_id',fin4a::text,false);
  r:=public.rpc_submit_fx_rate('USD',current_date,1.5,'PG17 test','USD-VND','fx-snap-vnd-01');
  rate_vnd:=(r->>'fx_rate_id')::uuid;
  PERFORM set_config('test.user_id',fin4b::text,false);
  PERFORM public.rpc_review_fx_rate(rate_vnd,true,'Independent VND rate approval');
  PERFORM set_config('test.user_id',fin4a::text,false);
  r:=public.fn_create_fx_conversion_snapshot_internal('manual_adjustment','vnd-converted',1,'USD',current_date,rate_vnd,'snapshot-vnd-converted-01');
  IF (r->>'functional_amount')::numeric<>2 THEN RAISE EXCEPTION 'VND functional minor-unit conversion rounding failed'; END IF;

  PERFORM set_config('test.company_id',c5::text,false);
  PERFORM set_config('test.user_id',owner5::text,false);
  PERFORM public.rpc_owner_set_functional_currency('KRW');
  bad:=false;
  BEGIN PERFORM public.fn_create_fx_conversion_snapshot_internal('manual_adjustment','krw-invalid-source-precision',1.5,'KRW',current_date,NULL,'snapshot-krw-invalid-precision-01');
  EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'KRW source amount with fractional minor unit accepted'; END IF;
  PERFORM set_config('test.user_id',fin5a::text,false);
  r:=public.rpc_submit_fx_rate('USD',current_date,1.5,'PG17 test','USD-KRW','fx-snap-krw-01');
  rate_krw:=(r->>'fx_rate_id')::uuid;
  PERFORM set_config('test.user_id',fin5b::text,false);
  PERFORM public.rpc_review_fx_rate(rate_krw,true,'Independent KRW rate approval');
  PERFORM set_config('test.user_id',fin5a::text,false);
  r:=public.fn_create_fx_conversion_snapshot_internal('manual_adjustment','krw-converted',1,'USD',current_date,rate_krw,'snapshot-krw-converted-01');
  IF (r->>'functional_amount')::numeric<>2 THEN RAISE EXCEPTION 'KRW functional minor-unit conversion rounding failed'; END IF;

  PERFORM set_config('test.company_id',c6::text,false);
  PERFORM set_config('test.user_id',owner6::text,false);
  PERFORM public.rpc_owner_set_functional_currency('LAK');
  bad:=false;
  BEGIN PERFORM public.fn_create_fx_conversion_snapshot_internal('manual_adjustment','lak-invalid-source-precision',1.005,'LAK',current_date,NULL,'snapshot-lak-invalid-precision-01');
  EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'LAK source amount with excess minor-unit precision accepted'; END IF;
  PERFORM set_config('test.user_id',fin6a::text,false);
  r:=public.rpc_submit_fx_rate('USD',current_date,1.005,'PG17 test','USD-LAK','fx-snap-lak-01');
  rate_lak:=(r->>'fx_rate_id')::uuid;
  PERFORM set_config('test.user_id',fin6b::text,false);
  PERFORM public.rpc_review_fx_rate(rate_lak,true,'Independent LAK rate approval');
  PERFORM set_config('test.user_id',fin6a::text,false);
  r:=public.fn_create_fx_conversion_snapshot_internal('manual_adjustment','lak-converted',1,'USD',current_date,rate_lak,'snapshot-lak-converted-01');
  IF (r->>'functional_amount')::numeric<>1.01 THEN RAISE EXCEPTION 'LAK functional minor-unit conversion rounding failed'; END IF;

  PERFORM set_config('test.company_id',c1::text,false);

  PERFORM set_config('test.user_id',owner1::text,false);
  PERFORM set_config('test.permissions','finance',false);
  PERFORM public.rpc_owner_set_functional_currency('MMK');
  PERFORM set_config('test.user_id',fin1::text,false);

  -- The rate submission boundary rejects non-positive and non-finite inputs.
  bad:=false;
  BEGIN PERFORM public.rpc_submit_fx_rate('USD',current_date,0,'PG17 test',NULL,'fx-snap-zero-rate-01');
  EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'Zero FX rate accepted'; END IF;
  bad:=false;
  BEGIN PERFORM public.rpc_submit_fx_rate('USD',current_date,-1,'PG17 test',NULL,'fx-snap-negative-rate-01');
  EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'Negative FX rate accepted'; END IF;
  bad:=false;
  BEGIN PERFORM public.rpc_submit_fx_rate('USD',current_date,'NaN'::numeric,'PG17 test',NULL,'fx-snap-nan-rate-01');
  EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'NaN FX rate accepted'; END IF;
  bad:=false;
  BEGIN PERFORM public.rpc_submit_fx_rate('USD',current_date,'Infinity'::numeric,'PG17 test',NULL,'fx-snap-infinite-rate-01');
  EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'Infinite FX rate accepted'; END IF;
  bad:=false;
  BEGIN PERFORM public.rpc_submit_fx_rate('USD',current_date,1.0000000000001,'PG17 test',NULL,'fx-snap-excess-precision-01');
  EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'FX rate with more than 12 decimal places accepted'; END IF;
  bad:=false;
  BEGIN PERFORM public.rpc_submit_fx_rate('USD',current_date,1000000000000,'PG17 test',NULL,'fx-snap-rate-overflow-01');
  EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'FX rate beyond numeric(24,12) range accepted'; END IF;

  r:=public.rpc_submit_fx_rate('USD',current_date,0.5,'PG17 test','TODAY','fx-snap-today-01');
  rate_today:=(r->>'fx_rate_id')::uuid;
  IF (SELECT rate FROM public.fx_rates WHERE id=rate_today)
     <> (SELECT (snapshot->>'rate')::numeric FROM public.fx_rate_events
         WHERE fx_rate_id=rate_today AND event_type='submitted') THEN
    RAISE EXCEPTION 'Submitted FX rate differs from persisted rate snapshot';
  END IF;
  r:=public.rpc_submit_fx_rate('USD',current_date-3,0.5,'PG17 test','DAY3','fx-snap-day3-01');
  rate_day3:=(r->>'fx_rate_id')::uuid;
  r:=public.rpc_submit_fx_rate('USD',current_date-4,0.5,'PG17 test','DAY4','fx-snap-day4-01');
  rate_day4:=(r->>'fx_rate_id')::uuid;
  r:=public.rpc_submit_fx_rate('USD',current_date+1,0.5,'PG17 test','FUTURE','fx-snap-future-01');
  rate_future:=(r->>'fx_rate_id')::uuid;
  r:=public.rpc_submit_fx_rate('USD',current_date-1,0.5,'PG17 test','PENDING','fx-snap-pending-01');
  rate_pending:=(r->>'fx_rate_id')::uuid;
  r:=public.rpc_submit_fx_rate('THB',current_date,1.25,'PG17 test','REJECTED','fx-snap-rejected-01');
  rate_rejected:=(r->>'fx_rate_id')::uuid;

  PERFORM set_config('test.user_id',fin2::text,false);
  PERFORM public.rpc_review_fx_rate(rate_today,true,'Independent test approval');
  PERFORM public.rpc_review_fx_rate(rate_day3,true,'Independent test approval');
  PERFORM public.rpc_review_fx_rate(rate_day4,true,'Independent test approval');
  PERFORM public.rpc_review_fx_rate(rate_future,true,'Independent test approval');
  PERFORM public.rpc_review_fx_rate(rate_rejected,false,'Rejected test rate');
  bad:=false;
  BEGIN UPDATE public.fx_rates SET rate=3 WHERE id=rate_today;
  EXCEPTION WHEN SQLSTATE '55000' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'Approved FX rate mutation accepted'; END IF;

  PERFORM set_config('test.company_id',c2::text,false);
  PERFORM set_config('test.user_id',owner2::text,false);
  PERFORM public.rpc_owner_set_functional_currency('USD');
  PERFORM set_config('test.user_id',fin3::text,false);
  r:=public.rpc_submit_fx_rate('THB',current_date,1.25,'PG17 test','OTHER COMPANY','fx-snap-other-company-01');
  rate_other_company:=(r->>'fx_rate_id')::uuid;
  PERFORM set_config('test.user_id',owner2::text,false);
  -- Owner cannot approve own rate; create an independent finance reviewer in tenant 2.
  INSERT INTO public.profiles(id,company_id,auth_user_id,role)
    VALUES('20000000-0000-4000-8000-000000000006',c2,'20000000-0000-4000-8000-000000000006','finance');
  PERFORM set_config('test.user_id','20000000-0000-4000-8000-000000000006',false);
  PERFORM public.rpc_review_fx_rate(rate_other_company,true,'Independent tenant-2 approval');
  r:=public.fn_create_fx_conversion_snapshot_internal('cash_receipt','tenant2-only',5,'USD',current_date,NULL,'snapshot-tenant2-only-01');

  PERFORM set_config('test.company_id',c1::text,false);
  PERFORM set_config('test.user_id',fin1::text,false);

  -- Exact approved rate, numeric arithmetic, and positive/negative half-unit rounding.
  r:=public.fn_create_fx_conversion_snapshot_internal('shipment_cost','cost-001',0.01,'USD',current_date,rate_today,'snapshot-positive-half-01');
  snap_id:=(r->>'snapshot_id')::uuid;
  IF (r->>'functional_amount')::numeric<>0.01 OR (r->>'idempotent_replay')::boolean THEN
    RAISE EXCEPTION 'Positive half-unit rounding or initial snapshot failed: %',r;
  END IF;
  r:=public.fn_create_fx_conversion_snapshot_internal('shipment_cost','cost-002',-0.01,'USD',current_date,rate_today,'snapshot-negative-half-01');
  IF (r->>'functional_amount')::numeric<>-0.01 THEN
    RAISE EXCEPTION 'Negative half-unit rounding must be away from zero: %',r;
  END IF;

  -- Exact idempotent retry; changed payload on same key must fail without creating a row.
  r:=public.fn_create_fx_conversion_snapshot_internal('shipment_cost','cost-001',0.01,'USD',current_date,rate_today,'snapshot-positive-half-01');
  IF (r->>'snapshot_id')::uuid<>snap_id OR (r->>'idempotent_replay')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 'Snapshot exact retry did not replay';
  END IF;
  SELECT count(*) INTO n FROM public.fx_conversion_snapshots WHERE company_id=c1;
  bad:=false;
  BEGIN
    PERFORM public.fn_create_fx_conversion_snapshot_internal('shipment_cost','cost-001',0.02,'USD',current_date,rate_today,'snapshot-positive-half-01');
  EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true;
  END;
  IF NOT bad THEN RAISE EXCEPTION 'Changed payload idempotency reuse accepted'; END IF;
  IF (SELECT count(*) FROM public.fx_conversion_snapshots WHERE company_id=c1)<>n THEN
    RAISE EXCEPTION 'Failed idempotent request left a partial snapshot';
  END IF;

  -- Three calendar days inclusive; four days stale and future effective date are blocked.
  r:=public.fn_create_fx_conversion_snapshot_internal('manual_adjustment','boundary-day3',1,'USD',current_date,rate_day3,'snapshot-day3-boundary-01');
  IF (r->>'functional_amount')::numeric<>0.5 THEN RAISE EXCEPTION 'Day-3 inclusive boundary failed'; END IF;
  bad:=false;
  BEGIN PERFORM public.fn_create_fx_conversion_snapshot_internal('manual_adjustment','stale-day4',1,'USD',current_date,rate_day4,'snapshot-stale-day4-01');
  EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'Four-day stale FX rate accepted'; END IF;
  bad:=false;
  BEGIN PERFORM public.fn_create_fx_conversion_snapshot_internal('manual_adjustment','future-rate',1,'USD',current_date,rate_future,'snapshot-future-rate-01');
  EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'Future-dated FX rate accepted'; END IF;

  -- Pending, rejected, wrong company and wrong currency pair must all fail closed.
  bad:=false;
  BEGIN PERFORM public.fn_create_fx_conversion_snapshot_internal('manual_adjustment','pending-rate',1,'USD',current_date-1,rate_pending,'snapshot-pending-rate-01');
  EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'Pending FX rate accepted'; END IF;
  bad:=false;
  BEGIN PERFORM public.fn_create_fx_conversion_snapshot_internal('manual_adjustment','rejected-rate',1,'THB',current_date,rate_rejected,'snapshot-rejected-rate-01');
  EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'Rejected FX rate accepted'; END IF;
  bad:=false;
  BEGIN PERFORM public.fn_create_fx_conversion_snapshot_internal('manual_adjustment','wrong-tenant-rate',1,'THB',current_date,rate_other_company,'snapshot-wrong-tenant-rate-01');
  EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'Cross-company FX rate accepted'; END IF;
  bad:=false;
  BEGIN PERFORM public.fn_create_fx_conversion_snapshot_internal('manual_adjustment','wrong-pair',1,'THB',current_date,rate_today,'snapshot-wrong-pair-01');
  EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'Wrong currency-pair FX rate accepted'; END IF;

  -- Same-currency identity conversion is 1:1 and must not accept an FX row.
  bad:=false;
  BEGIN PERFORM public.fn_create_fx_conversion_snapshot_internal('cash_receipt','invalid-mmk-source-precision',12.345,'MMK',current_date,NULL,'snapshot-invalid-mmk-precision-01');
  EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'MMK source amount with excess minor-unit precision accepted'; END IF;
  r:=public.fn_create_fx_conversion_snapshot_internal('cash_receipt','same-currency',12.34,'MMK',current_date,NULL,'snapshot-same-currency-01');
  IF (r->>'functional_amount')::numeric<>12.34 THEN RAISE EXCEPTION 'Same-currency identity conversion failed'; END IF;
  bad:=false;
  BEGIN PERFORM public.fn_create_fx_conversion_snapshot_internal('cash_receipt','same-currency-with-rate',1,'MMK',current_date,rate_today,'snapshot-same-currency-rate-01');
  EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'Same-currency conversion accepted an FX rate ID'; END IF;

  -- Reject zero, non-finite, excessive precision and malformed inputs.
  bad:=false;
  BEGIN PERFORM public.fn_create_fx_conversion_snapshot_internal('manual_adjustment','zero-amount',0,'USD',current_date,rate_today,'snapshot-zero-amount-01');
  EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'Zero source amount accepted'; END IF;
  bad:=false;
  BEGIN PERFORM public.fn_create_fx_conversion_snapshot_internal('manual_adjustment','excess-precision',1.000000001,'USD',current_date,rate_today,'snapshot-excess-precision-01');
  EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'Excess source precision accepted'; END IF;
  bad:=false;
  BEGIN PERFORM public.fn_create_fx_conversion_snapshot_internal('manual_adjustment','infinite-amount','Infinity'::numeric,'USD',current_date,rate_today,'snapshot-infinite-amount-01');
  EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'Infinite source amount accepted'; END IF;
  bad:=false;
  BEGIN PERFORM public.fn_create_fx_conversion_snapshot_internal('manual_adjustment','unsupported-currency',1,'ZZZ',current_date,NULL,'snapshot-unsupported-currency-01');
  EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'Unsupported source currency accepted'; END IF;
  UPDATE public.currency_master SET is_active=false WHERE currency_code='EUR';
  bad:=false;
  BEGIN PERFORM public.fn_create_fx_conversion_snapshot_internal('manual_adjustment','inactive-currency',1,'EUR',current_date,NULL,'snapshot-inactive-currency-01');
  EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'Inactive source currency accepted'; END IF;

  -- Immutable snapshot, event, and approved-rate provenance.
  bad:=false;
  BEGIN UPDATE public.fx_conversion_snapshots SET functional_amount=999 WHERE id=snap_id;
  EXCEPTION WHEN SQLSTATE '55000' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'Snapshot mutation accepted'; END IF;
  bad:=false;
  BEGIN DELETE FROM public.fx_conversion_snapshot_events WHERE snapshot_id=snap_id;
  EXCEPTION WHEN SQLSTATE '55000' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'Snapshot event deletion accepted'; END IF;
  bad:=false;
  BEGIN TRUNCATE public.fx_conversion_snapshot_events;
  EXCEPTION WHEN SQLSTATE '55000' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'Snapshot event truncation accepted'; END IF;
  bad:=false;
  BEGIN TRUNCATE public.fx_conversion_snapshot_events,public.fx_conversion_snapshots;
  EXCEPTION WHEN SQLSTATE '55000' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'Snapshot/event truncation accepted'; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.fx_conversion_snapshots s
    JOIN public.fx_rates r ON r.company_id=s.company_id AND r.id=s.fx_rate_id
    WHERE s.id=snap_id AND r.status='approved' AND s.fx_rate=r.rate
      AND s.fx_rate_date=r.effective_date AND s.fx_rate_source=r.rate_source
  ) THEN RAISE EXCEPTION 'Snapshot did not preserve exact approved-rate provenance'; END IF;

  -- Finance permission and active-company boundary.
  PERFORM set_config('test.permissions','shipments',false);
  bad:=false;
  BEGIN PERFORM public.fn_create_fx_conversion_snapshot_internal('shipment_cost','no-finance',1,'USD',current_date,rate_today,'snapshot-no-finance-01');
  EXCEPTION WHEN insufficient_privilege THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'Non-Finance actor created FX snapshot'; END IF;
  PERFORM set_config('test.permissions','finance',false);
  PERFORM set_config('test.company_id',c2::text,false);
  PERFORM set_config('test.user_id',owner2::text,false);
  bad:=false;
  BEGIN PERFORM public.fn_create_fx_conversion_snapshot_internal('manual_adjustment','foreign-snapshot',1,'THB',current_date,rate_today,'snapshot-foreign-tenant-01');
  EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
  IF NOT bad THEN RAISE EXCEPTION 'Foreign tenant rate was accepted'; END IF;

  IF has_table_privilege('authenticated','public.fx_conversion_snapshots','INSERT')
     OR has_table_privilege('authenticated','public.fx_conversion_snapshots','UPDATE')
     OR has_table_privilege('authenticated','public.fx_conversion_snapshot_events','DELETE')
     OR has_table_privilege('anon','public.fx_conversion_snapshots','SELECT')
     OR has_function_privilege('anon','public.fn_create_fx_conversion_snapshot_internal(text,text,numeric,text,date,uuid,text)','EXECUTE')
     OR has_function_privilege('service_role','public.fn_create_fx_conversion_snapshot_internal(text,text,numeric,text,date,uuid,text)','EXECUTE')
     OR has_function_privilege('authenticated','public.fn_create_fx_conversion_snapshot_internal(text,text,numeric,text,date,uuid,text)','EXECUTE') THEN
    RAISE EXCEPTION 'FX snapshot direct-write or privileged RPC ACL is unsafe';
  END IF;
END
$test$;

SET ROLE authenticated;
SELECT set_config('test.company_id','10000000-0000-4000-8000-000000000001',false);
SELECT set_config('test.user_id','20000000-0000-4000-8000-000000000003',false);
SELECT set_config('test.permissions','finance',false);
DO $rls$
DECLARE n integer;
BEGIN
  SELECT count(*) INTO n FROM public.fx_conversion_snapshots;
  IF n<>4 THEN RAISE EXCEPTION 'Tenant finance snapshot visibility expected 4, got %',n; END IF;
  SELECT count(*) INTO n FROM public.fx_conversion_snapshot_events;
  IF n<>4 THEN RAISE EXCEPTION 'Tenant finance event visibility expected 4, got %',n; END IF;
  SELECT count(*) INTO n FROM public.fx_conversion_snapshots WHERE company_id='10000000-0000-4000-8000-000000000002';
  IF n<>0 THEN RAISE EXCEPTION 'Company-1 actor can see company-2 snapshot'; END IF;
END
$rls$;
SELECT set_config('test.company_id','10000000-0000-4000-8000-000000000002',false);
SELECT set_config('test.user_id','20000000-0000-4000-8000-000000000005',false);
DO $tenant$
DECLARE n integer;
BEGIN
  SELECT count(*) INTO n FROM public.fx_conversion_snapshots;
  IF n<>1 THEN RAISE EXCEPTION 'Tenant-2 finance snapshot visibility expected 1, got %',n; END IF;
  SELECT count(*) INTO n FROM public.fx_conversion_snapshot_events;
  IF n<>1 THEN RAISE EXCEPTION 'Tenant-2 finance event visibility expected 1, got %',n; END IF;
END
$tenant$;
RESET ROLE;
SELECT 'FX conversion snapshot engine PostgreSQL 17 runtime: PASS' AS result;
