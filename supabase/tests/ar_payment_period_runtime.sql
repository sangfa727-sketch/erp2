\set ON_ERROR_STOP on
\ir ar_payment_period_fixture.sql
\ir ../migrations/20261218230000_ar_payment_accounting_period_guard.sql
\ir ../migrations/20261218230000_ar_payment_accounting_period_guard.sql

DO $tests$
BEGIN
  -- Locked period blocks AR payment insertion.
  BEGIN
    INSERT INTO public.ar_payments(id,company_id,payment_date)
    VALUES ('50000000-0000-4000-8000-000000000001',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2026-12-18');
    RAISE EXCEPTION 'Locked-period AR payment unexpectedly succeeded';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
  IF EXISTS (SELECT 1 FROM public.ar_payments
      WHERE id='50000000-0000-4000-8000-000000000001') THEN
    RAISE EXCEPTION 'Rejected AR payment inserted a source row';
  END IF;

  -- Seed a valid existing payment before testing guarded updates.
  INSERT INTO public.ar_payments(id,company_id,payment_date)
  VALUES ('50000000-0000-4000-8000-000000000003',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2026-11-30');

  -- Updating an existing payment into a locked period must also be rejected.
  BEGIN
    UPDATE public.ar_payments SET payment_date='2026-12-18'
    WHERE id='50000000-0000-4000-8000-000000000003';
    RAISE EXCEPTION 'AR payment date update into a locked period unexpectedly succeeded';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
  IF (SELECT payment_date FROM public.ar_payments WHERE id='50000000-0000-4000-8000-000000000003') <> '2026-11-30'::date THEN
    RAISE EXCEPTION 'Rejected AR payment date update changed the source row';
  END IF;

  -- An AR payment cannot be moved across company boundaries.
  BEGIN
    UPDATE public.ar_payments SET company_id='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
    WHERE id='50000000-0000-4000-8000-000000000003';
    RAISE EXCEPTION 'AR payment company reassignment unexpectedly succeeded';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;
  IF (SELECT company_id FROM public.ar_payments WHERE id='50000000-0000-4000-8000-000000000003') <> 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::uuid THEN
    RAISE EXCEPTION 'Rejected AR payment company reassignment changed the source row';
  END IF;

  -- Explicit NULL payment_date must fall back to the company-local date and remain guarded.
  BEGIN
    INSERT INTO public.ar_payments(id,company_id,payment_date)
    VALUES ('50000000-0000-4000-8000-000000000005',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',NULL);
    RAISE EXCEPTION 'NULL-date AR payment bypassed the locked company-local period';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;

  -- Same date in another tenant is evaluated against that tenant's own locks.
  INSERT INTO public.ar_payments(id,company_id,payment_date)
  VALUES ('50000000-0000-4000-8000-000000000002',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','2027-01-01');

  -- Unlocking permits the previously locked date.
  UPDATE public.company_accounting_period_locks SET is_locked=false
  WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  INSERT INTO public.ar_payments(id,company_id,payment_date)
  VALUES ('50000000-0000-4000-8000-000000000004',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2026-12-18');
END
$tests$;

DO $acl$
BEGIN
  IF has_function_privilege('anon','public.fn_guard_ar_payment_period()','EXECUTE')
     OR has_function_privilege('authenticated','public.fn_guard_ar_payment_period()','EXECUTE')
     OR has_function_privilege('service_role','public.fn_guard_ar_payment_period()','EXECUTE') THEN
    RAISE EXCEPTION 'AR payment trigger function is directly executable by API roles';
  END IF;
  IF NOT has_function_privilege('authenticated',
       'public.rpc_record_ar_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text)','EXECUTE')
     OR has_function_privilege('anon',
       'public.rpc_record_ar_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text)','EXECUTE')
     OR has_function_privilege('service_role',
       'public.rpc_record_ar_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text)','EXECUTE') THEN
    RAISE EXCEPTION 'Existing AR payment RPC ACL changed';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger
    WHERE tgname='ar_payments_accounting_period_guard'
      AND NOT tgisinternal AND tgenabled IN ('O','A')
  ) THEN RAISE EXCEPTION 'AR payment period trigger missing or disabled'; END IF;
END
$acl$;
