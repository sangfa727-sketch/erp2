\set ON_ERROR_STOP on
\ir ap_payment_period_fixture.sql
\ir ../migrations/20261219010000_ap_payment_accounting_period_guard.sql
\ir ../migrations/20261219010000_ap_payment_accounting_period_guard.sql

DO $tests$
BEGIN
  -- Locked accounting period rejects a direct AP payment insert.
  BEGIN
    INSERT INTO public.ap_payments(id,company_id,payment_date)
    VALUES ('60000000-0000-4000-8000-000000000001',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2026-12-18');
    RAISE EXCEPTION 'Locked-period AP payment unexpectedly succeeded';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
  IF EXISTS (SELECT 1 FROM public.ap_payments
      WHERE id='60000000-0000-4000-8000-000000000001') THEN
    RAISE EXCEPTION 'Rejected AP payment inserted a source row';
  END IF;

  -- Seed a valid payment before guarded update checks.
  INSERT INTO public.ap_payments(id,company_id,payment_date)
  VALUES ('60000000-0000-4000-8000-000000000003',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2026-11-30');

  -- Lock the original date, then verify the payment cannot be moved out to an open date.
  INSERT INTO public.company_accounting_period_locks(id,company_id,period_start,period_end,is_locked)
  VALUES ('10000000-0000-4000-8000-000000000005',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2026-11-30','2026-11-30',true);
  BEGIN
    UPDATE public.ap_payments SET payment_date='2026-11-29'
    WHERE id='60000000-0000-4000-8000-000000000003';
    RAISE EXCEPTION 'AP payment was moved out of its locked original period';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
  IF (SELECT payment_date FROM public.ap_payments WHERE id='60000000-0000-4000-8000-000000000003') <> '2026-11-30'::date THEN
    RAISE EXCEPTION 'Rejected AP payment move-out changed the source row';
  END IF;

  BEGIN
    UPDATE public.ap_payments SET payment_date='2026-12-18'
    WHERE id='60000000-0000-4000-8000-000000000003';
    RAISE EXCEPTION 'AP payment date update into a locked period unexpectedly succeeded';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
  IF (SELECT payment_date FROM public.ap_payments WHERE id='60000000-0000-4000-8000-000000000003') <> '2026-11-30'::date THEN
    RAISE EXCEPTION 'Rejected AP payment date update changed the source row';
  END IF;

  BEGIN
    UPDATE public.ap_payments SET company_id='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
    WHERE id='60000000-0000-4000-8000-000000000003';
    RAISE EXCEPTION 'AP payment company reassignment unexpectedly succeeded';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;
  IF (SELECT company_id FROM public.ap_payments WHERE id='60000000-0000-4000-8000-000000000003') <> 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::uuid THEN
    RAISE EXCEPTION 'Rejected AP payment company reassignment changed the source row';
  END IF;

  -- NULL dates must use the company-local date and cannot bypass a locked period.
  BEGIN
    INSERT INTO public.ap_payments(id,company_id,payment_date)
    VALUES ('60000000-0000-4000-8000-000000000005',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',NULL);
    RAISE EXCEPTION 'NULL-date AP payment bypassed the locked company-local period';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;

  -- The shared base fixture also locks Tenant B's December period; unlock Tenant B's own period first.
  -- This isolates the assertion: Tenant A's lock must not affect Tenant B on the exact same date.
  UPDATE public.company_accounting_period_locks SET is_locked=false
  WHERE company_id='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
  INSERT INTO public.ap_payments(id,company_id,payment_date)
  VALUES ('60000000-0000-4000-8000-000000000002',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','2026-12-18');

  UPDATE public.company_accounting_period_locks SET is_locked=false
  WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  INSERT INTO public.ap_payments(id,company_id,payment_date)
  VALUES ('60000000-0000-4000-8000-000000000004',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2026-12-18');
END
$tests$;

DO $acl$
BEGIN
  IF has_function_privilege('anon','public.fn_guard_ap_payment_period()','EXECUTE')
     OR has_function_privilege('authenticated','public.fn_guard_ap_payment_period()','EXECUTE')
     OR has_function_privilege('service_role','public.fn_guard_ap_payment_period()','EXECUTE') THEN
    RAISE EXCEPTION 'AP payment trigger function is directly executable by API roles';
  END IF;
  IF NOT has_function_privilege('authenticated',
       'public.rpc_record_ap_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text)','EXECUTE')
     OR has_function_privilege('anon',
       'public.rpc_record_ap_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text)','EXECUTE')
     OR has_function_privilege('service_role',
       'public.rpc_record_ap_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text)','EXECUTE') THEN
    RAISE EXCEPTION 'Existing AP payment RPC ACL changed';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger
    WHERE tgname='ap_payments_accounting_period_guard'
      AND NOT tgisinternal AND tgenabled IN ('O','A')
  ) THEN RAISE EXCEPTION 'AP payment period trigger missing or disabled'; END IF;
END
$acl$;
