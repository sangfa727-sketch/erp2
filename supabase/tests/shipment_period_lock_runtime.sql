\set ON_ERROR_STOP on

\ir shipment_period_lock_fixture.sql
\ir ../migrations/20261218210000_shipment_accounting_period_guard.sql

DO $tests$
DECLARE
  v_error text;
BEGIN
  -- Non-posting logistics states remain available during a locked period.
  INSERT INTO public.shipments(id,company_id,shipment_date,status)
  VALUES ('20000000-0000-4000-8000-000000000001',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2026-12-18','pending');

  UPDATE public.shipments SET status='in_transit'
  WHERE id='20000000-0000-4000-8000-000000000001';

  -- First Delivered transition is rejected inside the locked period.
  BEGIN
    UPDATE public.shipments SET status='delivered'
    WHERE id='20000000-0000-4000-8000-000000000001';
    RAISE EXCEPTION 'Locked-period delivery unexpectedly succeeded';
  EXCEPTION WHEN SQLSTATE '55000' THEN
    NULL;
  END;

  IF (SELECT status FROM public.shipments
      WHERE id='20000000-0000-4000-8000-000000000001') <> 'in_transit' THEN
    RAISE EXCEPTION 'Rejected delivery changed the shipment source row';
  END IF;

  -- New Delivered rows are also guarded.
  BEGIN
    INSERT INTO public.shipments(id,company_id,shipment_date,status)
    VALUES ('20000000-0000-4000-8000-000000000002',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2026-12-19','delivered');
    RAISE EXCEPTION 'Locked-period Delivered insert unexpectedly succeeded';
  EXCEPTION WHEN SQLSTATE '55000' THEN
    NULL;
  END;

  -- A company with the same period lock cannot affect another tenant's period.
  INSERT INTO public.shipments(id,company_id,shipment_date,status)
  VALUES ('20000000-0000-4000-8000-000000000003',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','2027-01-01','delivered');

  -- Unlocking the exact period permits delivery.
  UPDATE public.company_accounting_period_locks SET is_locked=false
  WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  UPDATE public.shipments SET status='delivered'
  WHERE id='20000000-0000-4000-8000-000000000001';

  IF (SELECT status FROM public.shipments
      WHERE id='20000000-0000-4000-8000-000000000001') <> 'delivered' THEN
    RAISE EXCEPTION 'Delivery did not succeed after period unlock';
  END IF;

  -- Repeated updates to an already Delivered row do not re-run posting guard.
  UPDATE public.shipments SET status='delivered'
  WHERE id='20000000-0000-4000-8000-000000000001';
END
$tests$;

DO $acl$
BEGIN
  IF has_function_privilege('anon',
      'public.fn_guard_shipment_delivery_period()','EXECUTE')
     OR has_function_privilege('authenticated',
      'public.fn_guard_shipment_delivery_period()','EXECUTE') THEN
    RAISE EXCEPTION 'Trigger function must not be directly executable by API roles';
  END IF;
  IF NOT has_function_privilege('authenticated',
      'public.rpc_save_shipment_v2(uuid,text,text,uuid,date,text,text,text,text,text,text,text,numeric,numeric,numeric,text,text)','EXECUTE')
     OR has_function_privilege('anon',
      'public.rpc_save_shipment_v2(uuid,text,text,uuid,date,text,text,text,text,text,text,text,numeric,numeric,numeric,text,text)','EXECUTE')
     OR EXISTS (
      SELECT 1 FROM pg_proc p
      CROSS JOIN LATERAL aclexplode(p.proacl) a
      WHERE p.oid='public.rpc_save_shipment_v2(uuid,text,text,uuid,date,text,text,text,text,text,text,text,numeric,numeric,numeric,text,text)'::regprocedure
        AND a.grantee=0 AND a.privilege_type='EXECUTE'
     ) THEN
    RAISE EXCEPTION 'Shipment RPC execute grants were not preserved';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger
    WHERE tgname='shipments_accounting_period_delivery_guard'
      AND NOT tgisinternal
  ) THEN
    RAISE EXCEPTION 'Shipment accounting-period delivery trigger is missing';
  END IF;
END
$acl$;
