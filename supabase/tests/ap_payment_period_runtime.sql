\set ON_ERROR_STOP on
\ir ap_payment_period_fixture.sql
\ir ../migrations/20261219010000_ap_payment_accounting_period_guard.sql
\ir ../migrations/20261219010000_ap_payment_accounting_period_guard.sql

DO $tests$
BEGIN
  BEGIN
    INSERT INTO public.ap_payments(id,company_id,payment_date)
    VALUES ('60000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2026-12-18');
    RAISE EXCEPTION 'Locked-period AP payment unexpectedly succeeded';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
  IF EXISTS (SELECT 1 FROM public.ap_payments WHERE id='60000000-0000-4000-8000-000000000001') THEN
    RAISE EXCEPTION 'Rejected AP payment inserted a source row';
  END IF;

  INSERT INTO public.ap_payments(id,company_id,payment_date)
  VALUES ('60000000-0000-4000-8000-000000000003','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2026-11-30');
  INSERT INTO public.company_accounting_period_locks(id,company_id,period_start,period_end,is_locked)
  VALUES ('10000000-0000-4000-8000-000000000005','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2026-11-30','2026-11-30',true);
  BEGIN
    UPDATE public.ap_payments SET payment_date='2026-11-29' WHERE id='60000000-0000-4000-8000-000000000003';
    RAISE EXCEPTION 'AP payment was moved out of its locked original period';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
  IF (SELECT payment_date FROM public.ap_payments WHERE id='60000000-0000-4000-8000-000000000003') <> '2026-11-30'::date THEN
    RAISE EXCEPTION 'Rejected AP payment move-out changed the source row';
  END IF;

  BEGIN
    UPDATE public.ap_payments SET payment_date='2026-12-18' WHERE id='60000000-0000-4000-8000-000000000003';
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

  BEGIN
    INSERT INTO public.ap_payments(id,company_id,payment_date)
    VALUES ('60000000-0000-4000-8000-000000000005','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',NULL);
    RAISE EXCEPTION 'NULL-date AP payment bypassed the locked company-local period';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;

  -- Unlock Tenant B's own lock so Tenant A's lock is the only lock on this date.
  UPDATE public.company_accounting_period_locks SET is_locked=false
  WHERE company_id='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
  INSERT INTO public.ap_payments(id,company_id,payment_date)
  VALUES ('60000000-0000-4000-8000-000000000002','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','2026-12-18');

  UPDATE public.company_accounting_period_locks SET is_locked=false
  WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  INSERT INTO public.ap_payments(id,company_id,payment_date)
  VALUES ('60000000-0000-4000-8000-000000000004','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2026-12-18');
END
$tests$;

-- Exercise the real AP payment RPC, not only its table trigger.
DO $rpc$
DECLARE
  v_first jsonb;
  v_replay jsonb;
  v_contact_before numeric;
  v_bank_before numeric;
  v_ledger_before integer;
  v_payment_date date;
  v_payment_id uuid;
BEGIN
  PERFORM set_config('app.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
  v_payment_date := public.fn_company_accounting_date('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', NULL);
  INSERT INTO public.company_accounting_period_locks(id,company_id,period_start,period_end,is_locked)
  VALUES ('10000000-0000-4000-8000-000000000007',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',v_payment_date,v_payment_date,true);

  INSERT INTO public.contacts(id,company_id,contact_name,contact_type,current_balance)
  VALUES ('70000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Runtime Supplier','supplier',100);
  INSERT INTO public.purchases(id,company_id,supplier_id,grand_total,items_total,amount_paid,is_received)
  VALUES ('70000000-0000-4000-8000-000000000002','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    '70000000-0000-4000-8000-000000000001',100,100,0,true);
  INSERT INTO public.bank_accounts(id,company_id,current_balance)
  VALUES ('70000000-0000-4000-8000-000000000003','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',500);
  INSERT INTO public.ledger(company_id,account_code,debit,credit,ref_id,description)
  VALUES
    ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','1200',100,0,'70000000-0000-4000-8000-000000000002','Purchase inventory'),
    ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2100',0,100,'70000000-0000-4000-8000-000000000002','Purchase payable');

  SELECT current_balance INTO v_contact_before FROM public.contacts WHERE id='70000000-0000-4000-8000-000000000001';
  SELECT current_balance INTO v_bank_before FROM public.bank_accounts WHERE id='70000000-0000-4000-8000-000000000003';
  SELECT count(*) INTO v_ledger_before FROM public.ledger;

  -- The RPC must reject before mutating Purchase, Supplier, Bank, AP or Ledger.
  BEGIN
    PERFORM public.rpc_record_ap_payment_v2(
      'ap-period-runtime-locked-001','70000000-0000-4000-8000-000000000001',25,'bank',
      '70000000-0000-4000-8000-000000000002','70000000-0000-4000-8000-000000000003',
      NULL,'locked-period test'
    );
    RAISE EXCEPTION 'Real AP payment RPC unexpectedly posted in a locked period';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;

  IF EXISTS (SELECT 1 FROM public.ap_payments WHERE idempotency_key='ap-period-runtime-locked-001')
     OR (SELECT amount_paid FROM public.purchases WHERE id='70000000-0000-4000-8000-000000000002') <> 0
     OR (SELECT current_balance FROM public.contacts WHERE id='70000000-0000-4000-8000-000000000001') <> v_contact_before
     OR (SELECT current_balance FROM public.bank_accounts WHERE id='70000000-0000-4000-8000-000000000003') <> v_bank_before
     OR (SELECT count(*) FROM public.ledger) <> v_ledger_before THEN
    RAISE EXCEPTION 'Rejected real AP payment RPC partially mutated accounting data';
  END IF;

  UPDATE public.company_accounting_period_locks SET is_locked=false
  WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
    AND v_payment_date BETWEEN period_start AND period_end;

  v_first := public.rpc_record_ap_payment_v2(
    'ap-period-runtime-locked-001','70000000-0000-4000-8000-000000000001',25,'bank',
    '70000000-0000-4000-8000-000000000002','70000000-0000-4000-8000-000000000003',
    NULL,'locked-period test'
  );
  v_payment_id := (v_first->>'payment_id')::uuid;

  IF coalesce((v_first->>'success')::boolean,false) IS NOT TRUE
     OR (SELECT payment_date FROM public.ap_payments WHERE id=v_payment_id) <> v_payment_date
     OR (SELECT amount_paid FROM public.purchases WHERE id='70000000-0000-4000-8000-000000000002') <> 25
     OR (SELECT current_balance FROM public.contacts WHERE id='70000000-0000-4000-8000-000000000001') <> 75
     OR (SELECT current_balance FROM public.bank_accounts WHERE id='70000000-0000-4000-8000-000000000003') <> 475
     OR (SELECT count(*) FROM public.ledger WHERE ref_id=v_payment_id) <> 2
     OR (SELECT coalesce(sum(debit-credit),0) FROM public.ledger WHERE ref_id=v_payment_id) <> 0 THEN
    RAISE EXCEPTION 'Real AP payment RPC failed to post balanced and reconciled accounting entries';
  END IF;

  INSERT INTO public.company_accounting_period_locks(id,company_id,period_start,period_end,is_locked)
  VALUES ('10000000-0000-4000-8000-000000000006','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',v_payment_date,v_payment_date,true);

  -- Exact idempotent replay must remain read-only before the period-lock assertion.
  v_replay := public.rpc_record_ap_payment_v2(
    'ap-period-runtime-locked-001','70000000-0000-4000-8000-000000000001',25,'bank',
    '70000000-0000-4000-8000-000000000002','70000000-0000-4000-8000-000000000003',
    NULL,'locked-period test'
  );

  IF coalesce((v_replay->>'idempotent_replay')::boolean,false) IS NOT TRUE
     OR (v_replay->>'payment_id')::uuid <> v_payment_id
     OR (SELECT count(*) FROM public.ap_payments WHERE idempotency_key='ap-period-runtime-locked-001') <> 1
     OR (SELECT amount_paid FROM public.purchases WHERE id='70000000-0000-4000-8000-000000000002') <> 25
     OR (SELECT current_balance FROM public.contacts WHERE id='70000000-0000-4000-8000-000000000001') <> 75
     OR (SELECT current_balance FROM public.bank_accounts WHERE id='70000000-0000-4000-8000-000000000003') <> 475
     OR (SELECT count(*) FROM public.ledger WHERE ref_id=v_payment_id) <> 2 THEN
    RAISE EXCEPTION 'Exact AP idempotent replay was not read-only while the accounting period was locked';
  END IF;
END
$rpc$;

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