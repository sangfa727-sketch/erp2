\set ON_ERROR_STOP on
-- Disposable PostgreSQL 17 test only. Never run against Production.
\ir damaged_supplier_return_lifecycle_runtime.sql

-- Match the production disposition schema for the direct resale guard case.
ALTER TABLE public.damaged_stock_dispositions ADD COLUMN resale_unit_price numeric(18,2);

CREATE TABLE IF NOT EXISTS public.companies (
  id uuid PRIMARY KEY,
  accounting_timezone text NOT NULL DEFAULT 'Asia/Yangon'
);
INSERT INTO public.companies(id,accounting_timezone)
VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Asia/Yangon')
ON CONFLICT (id) DO NOTHING;
CREATE TABLE IF NOT EXISTS public.company_accounting_period_locks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id),
  period_start date NOT NULL,
  period_end date NOT NULL,
  is_locked boolean NOT NULL DEFAULT false,
  CHECK (period_end >= period_start)
);
CREATE OR REPLACE FUNCTION public.fn_assert_accounting_period_open_date(
  p_company_id uuid, p_effective_date date
)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp AS $fn$
BEGIN
  IF p_company_id IS NULL OR p_effective_date IS NULL THEN
    RAISE EXCEPTION 'Company and accounting date are required' USING ERRCODE='22023';
  END IF;
  PERFORM 1 FROM public.companies WHERE id=p_company_id FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Company does not exist' USING ERRCODE='23503'; END IF;
  IF EXISTS (
    SELECT 1 FROM public.company_accounting_period_locks
    WHERE company_id=p_company_id AND is_locked
      AND p_effective_date BETWEEN period_start AND period_end
  ) THEN
    RAISE EXCEPTION 'Accounting period is locked for the selected transaction date'
      USING ERRCODE='55000';
  END IF;
END
$fn$;

DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN
    CREATE ROLE service_role NOLOGIN;
  END IF;
END
$roles$;

\ir ../migrations/20261219030000_damaged_stock_accounting_period_guard.sql

DO $test$
DECLARE
  c uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  supplier uuid := 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
  bank uuid := 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
  damage uuid := '44444444-4444-4444-8444-444444444444';
  disposition uuid;
  return_case uuid;
  result jsonb;
  ledger_before bigint;
  events_before bigint;
  qty_before numeric;
  bank_before numeric;
  rejected boolean;
  replay jsonb;
BEGIN
  PERFORM set_config('test.user_id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',true);
  INSERT INTO public.damaged_stock(
    id,company_id,supplier_id,source_grn_id,source_grn_item_id,qty,qty_remaining,
    unit_cost,landed_unit_cost,status,disposition
  ) VALUES (
    damage,c,supplier,'44444444-4444-4444-8444-444444444445',
    '44444444-4444-4444-8444-444444444446',4,4,10,12,'pending','quarantine'
  );

  -- Create dispatch and accepted Credit Note before the period is locked.
  result := public.rpc_return_damaged_stock_to_supplier(
    'period-dispatch-0001',damage,2,'period guard fixture');
  disposition := (result->>'disposition_id')::uuid;
  SELECT id INTO return_case FROM public.damaged_stock_supplier_returns
    WHERE company_id=c AND disposition_id=disposition;
  IF return_case IS NULL THEN RAISE EXCEPTION 'Supplier Return fixture case missing'; END IF;
  PERFORM public.rpc_update_damaged_supplier_return_v2(
    'period-accept-0001',return_case,'accepted',0.5,NULL,NULL,NULL,'accept before lock');
  PERFORM public.rpc_update_damaged_supplier_return_v2(
    'period-reject-0001',return_case,'rejected',0.5,NULL,NULL,NULL,'reject partial balance');
  PERFORM public.rpc_update_damaged_supplier_return_v2(
    'period-credit-0001',return_case,'credit_note_confirmed',0.5,5,'CN-PERIOD-001',NULL,'credit before lock');

  INSERT INTO public.company_accounting_period_locks(
    company_id,period_start,period_end,is_locked
  ) VALUES(c,(statement_timestamp() AT TIME ZONE 'Asia/Yangon')::date,
           (statement_timestamp() AT TIME ZONE 'Asia/Yangon')::date,true);

  -- Prove the fixture's company-local lock date is visible to the shared guard.
  rejected := false;
  BEGIN
    PERFORM public.fn_assert_accounting_period_open_date(
      c,(statement_timestamp() AT TIME ZONE 'Asia/Yangon')::date);
  EXCEPTION WHEN SQLSTATE '55000' THEN rejected := true;
  END;
  IF NOT rejected THEN
    RAISE EXCEPTION 'Locked-period fixture did not block its own company-local date';
  END IF;

  -- Exact dispatch replay remains read-only and succeeds before the insert trigger.
  replay := public.rpc_return_damaged_stock_to_supplier(
    'period-dispatch-0001',damage,2,'period guard fixture');
  IF coalesce((replay->>'idempotent_replay')::boolean,false) IS NOT TRUE THEN
    RAISE EXCEPTION 'Exact dispatch replay was not preserved while period locked';
  END IF;

  -- New dispatch must fail atomically while locked.
  qty_before := (SELECT qty_remaining FROM public.damaged_stock WHERE id=damage);
  rejected := false;
  BEGIN
    PERFORM public.rpc_return_damaged_stock_to_supplier(
      'period-dispatch-0002',damage,1,'must reject while locked');
  EXCEPTION WHEN SQLSTATE '55000' THEN rejected := true;
  END;
  IF NOT rejected OR (SELECT qty_remaining FROM public.damaged_stock WHERE id=damage) <> qty_before
     OR EXISTS (SELECT 1 FROM public.damaged_stock_dispositions
                WHERE company_id=c AND idempotency_key='period-dispatch-0002') THEN
    RAISE EXCEPTION 'Locked-period dispatch did not reject atomically';
  END IF;

  -- Refund and offset are financial settlement mutations; both must roll back.
  SELECT count(*) INTO ledger_before FROM public.ledger;
  SELECT count(*) INTO events_before FROM public.damaged_stock_supplier_return_events;
  SELECT current_balance INTO bank_before FROM public.bank_accounts WHERE id=bank;
  rejected := false;
  BEGIN
    PERFORM public.rpc_update_damaged_supplier_return_v2(
      'period-refund-0001',return_case,'refund_recorded',NULL,2.5,'REFUND-PERIOD-001',bank,'must reject');
  EXCEPTION WHEN SQLSTATE '55000' THEN rejected := true;
  END;
  IF NOT rejected
     OR (SELECT count(*) FROM public.ledger) <> ledger_before
     OR (SELECT count(*) FROM public.damaged_stock_supplier_return_events) <> events_before
     OR (SELECT current_balance FROM public.bank_accounts WHERE id=bank) <> bank_before THEN
    RAISE EXCEPTION 'Locked-period refund was not rejected atomically';
  END IF;

  rejected := false;
  BEGIN
    PERFORM public.rpc_update_damaged_supplier_return_v2(
      'period-offset-0001',return_case,'offset_recorded',NULL,2.5,'OFFSET-PERIOD-001',NULL,'must reject');
  EXCEPTION WHEN SQLSTATE '55000' THEN rejected := true;
  END;
  IF NOT rejected
     OR (SELECT count(*) FROM public.damaged_stock_supplier_return_events) <> events_before THEN
    RAISE EXCEPTION 'Locked-period offset was not rejected atomically';
  END IF;

  -- Physical receipt is an inventory movement and must be rejected while locked.
  qty_before := (SELECT qty_remaining FROM public.damaged_stock WHERE id=damage);
  rejected := false;
  BEGIN
    PERFORM public.rpc_update_damaged_supplier_return_v2(
      'period-receipt-0001',return_case,'physical_return_received',0.25,NULL,
      'RECEIPT-PERIOD-001',NULL,'must reject');
  EXCEPTION WHEN SQLSTATE '55000' THEN rejected := true;
  END;
  IF NOT rejected
     OR (SELECT qty_remaining FROM public.damaged_stock WHERE id=damage) <> qty_before
     OR (SELECT count(*) FROM public.damaged_stock_supplier_return_events) <> events_before THEN
    RAISE EXCEPTION 'Locked-period physical receipt was not rejected atomically';
  END IF;

  -- Lifecycle-only acceptance/rejection remains allowed while closed; no financial posting.
  result := public.rpc_update_damaged_supplier_return_v2(
    'period-accept-0002',return_case,'accepted',0.25,NULL,NULL,NULL,'non-financial acceptance');
  IF coalesce((result->>'success')::boolean,false) IS NOT TRUE THEN
    RAISE EXCEPTION 'Non-financial Supplier acceptance should remain available while locked';
  END IF;

  -- Discounted resale disposition is also an inventory mutation and is guarded.
  rejected := false;
  BEGIN
    INSERT INTO public.damaged_stock_dispositions(
      id,company_id,damaged_stock_id,action,quantity,resale_unit_price,
      idempotency_key,request_hash,created_by
    ) VALUES (
      '44444444-4444-4444-8444-444444444447',c,damage,'discounted_resale',0.25,8,
      'period-resale-0001','period-resale-hash','cccccccc-cccc-4ccc-8ccc-cccccccccccc'
    );
  EXCEPTION WHEN SQLSTATE '55000' THEN rejected := true;
  END;
  IF NOT rejected OR EXISTS (
    SELECT 1 FROM public.damaged_stock_dispositions
    WHERE company_id=c AND idempotency_key='period-resale-0001'
  ) THEN
    RAISE EXCEPTION 'Locked-period discounted resale disposition was not rejected';
  END IF;

  -- Direct API execution of the trigger function remains denied.
  IF has_function_privilege('authenticated',
      'public.fn_guard_damaged_stock_accounting_period()'::regprocedure,'EXECUTE')
     OR has_function_privilege('anon',
      'public.fn_guard_damaged_stock_accounting_period()'::regprocedure,'EXECUTE') THEN
    RAISE EXCEPTION 'Period trigger function is directly executable by API roles';
  END IF;
END
$test$;

DO $verify$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname='damaged_stock_disposition_accounting_period_guard' AND NOT tgisinternal)
     OR NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname='damaged_supplier_return_event_accounting_period_guard' AND NOT tgisinternal) THEN
    RAISE EXCEPTION 'Damaged Stock period guard triggers were not installed';
  END IF;
  RAISE NOTICE 'PASS: company-local period guards, atomic Supplier Return settlement, inventory receipt protection, exact replay, and API ACL';
END
$verify$;
