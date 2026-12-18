\set ON_ERROR_STOP on

\ir sales_period_lock_fixture.sql
\ir ../migrations/20261218220000_sales_accounting_period_guard.sql
\ir ../migrations/20261218220000_sales_accounting_period_guard.sql

DO $tests$
BEGIN
  INSERT INTO public.transactions(id,company_id,created_at,is_posted)
  VALUES ('20000000-0000-4000-8000-000000000001',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2026-12-18 04:00:00+00',false);

  BEGIN
    UPDATE public.transactions SET is_posted=true
    WHERE id='20000000-0000-4000-8000-000000000001';
    RAISE EXCEPTION 'Locked-period POS posting unexpectedly succeeded';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
  IF (SELECT is_posted FROM public.transactions
      WHERE id='20000000-0000-4000-8000-000000000001') THEN
    RAISE EXCEPTION 'Rejected POS posting changed transaction state';
  END IF;

  BEGIN
    INSERT INTO public.transactions(id,company_id,created_at,is_posted)
    VALUES ('20000000-0000-4000-8000-000000000002',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2026-12-18 04:00:00+00',true);
    RAISE EXCEPTION 'Locked-period posted transaction insert unexpectedly succeeded';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;

  BEGIN
    INSERT INTO public.transactions(id,company_id,created_at,is_posted)
    VALUES ('20000000-0000-4000-8000-000000000003',
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','2027-01-01 01:00:00+00',true);
    RAISE EXCEPTION 'LA-local December sale unexpectedly bypassed lock';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
  INSERT INTO public.transactions(id,company_id,created_at,is_posted)
  VALUES ('20000000-0000-4000-8000-000000000004',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','2026-12-01 01:00:00+00',true);

  BEGIN
    UPDATE public.products SET stock_qty=stock_qty+1
    WHERE id='40000000-0000-4000-8000-000000000001';
    INSERT INTO public.sales_returns(id,company_id,return_date)
    VALUES ('30000000-0000-4000-8000-000000000001',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2026-12-18 04:00:00+00');
    RAISE EXCEPTION 'Locked-period Sales Return unexpectedly succeeded';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
  IF (SELECT stock_qty FROM public.products WHERE id='40000000-0000-4000-8000-000000000001') <> 10 THEN
    RAISE EXCEPTION 'Rejected Sales Return did not roll back earlier stock mutation';
  END IF;
  INSERT INTO public.sales_returns(id,company_id,return_date)
  VALUES ('30000000-0000-4000-8000-000000000002',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','2027-01-01 10:00:00+00');

  INSERT INTO public.sales_returns(id,company_id,return_date,is_voided)
  VALUES ('30000000-0000-4000-8000-000000000004',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2026-11-20 04:00:00+00',false);
  BEGIN
    UPDATE public.products SET stock_qty=stock_qty+3
    WHERE id='40000000-0000-4000-8000-000000000001';
    UPDATE public.sales_returns SET is_voided=true
    WHERE id='30000000-0000-4000-8000-000000000004';
    RAISE EXCEPTION 'Locked-period Sales Return void unexpectedly succeeded';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
  IF (SELECT is_voided FROM public.sales_returns
      WHERE id='30000000-0000-4000-8000-000000000004') THEN
    RAISE EXCEPTION 'Rejected Sales Return void changed return state';
  END IF;
  IF (SELECT stock_qty FROM public.products WHERE id='40000000-0000-4000-8000-000000000001') <> 10 THEN
    RAISE EXCEPTION 'Rejected Sales Return void did not roll back earlier stock mutation';
  END IF;

  INSERT INTO public.transactions(id,company_id,created_at,is_posted,is_reversed)
  VALUES ('20000000-0000-4000-8000-000000000005',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2026-11-20 04:00:00+00',true,false);
  BEGIN
    UPDATE public.products SET stock_qty=stock_qty+2
    WHERE id='40000000-0000-4000-8000-000000000001';
    UPDATE public.transactions SET is_reversed=true
    WHERE id='20000000-0000-4000-8000-000000000005';
    RAISE EXCEPTION 'Locked-period POS reversal unexpectedly succeeded';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
  IF (SELECT is_reversed FROM public.transactions
      WHERE id='20000000-0000-4000-8000-000000000005') THEN
    RAISE EXCEPTION 'Rejected POS reversal changed transaction state';
  END IF;
  IF (SELECT stock_qty FROM public.products WHERE id='40000000-0000-4000-8000-000000000001') <> 10 THEN
    RAISE EXCEPTION 'Rejected POS reversal did not roll back earlier stock mutation';
  END IF;

  UPDATE public.company_accounting_period_locks SET is_locked=false
  WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  UPDATE public.transactions SET is_posted=true
  WHERE id='20000000-0000-4000-8000-000000000001';
  UPDATE public.transactions SET is_reversed=true
  WHERE id='20000000-0000-4000-8000-000000000005';
  INSERT INTO public.sales_returns(id,company_id,return_date)
  VALUES ('30000000-0000-4000-8000-000000000003',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2026-12-18 04:00:00+00');
  UPDATE public.sales_returns SET is_voided=true
  WHERE id='30000000-0000-4000-8000-000000000004';

  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger
    WHERE tgname='trg_seq_sales' AND NOT tgisinternal AND tgenabled IN ('O','A')
  ) THEN RAISE EXCEPTION 'Existing transaction sequence trigger was removed or disabled'; END IF;
END
$tests$;

DO $acl$
BEGIN
  IF has_function_privilege('anon','public.fn_guard_sales_transaction_period()','EXECUTE')
     OR has_function_privilege('authenticated','public.fn_guard_sales_transaction_period()','EXECUTE')
     OR has_function_privilege('service_role','public.fn_guard_sales_transaction_period()','EXECUTE')
     OR has_function_privilege('anon','public.fn_guard_sales_return_period()','EXECUTE')
     OR has_function_privilege('authenticated','public.fn_guard_sales_return_period()','EXECUTE')
     OR has_function_privilege('service_role','public.fn_guard_sales_return_period()','EXECUTE') THEN
    RAISE EXCEPTION 'Sales trigger functions must not be directly executable by API roles';
  END IF;

  IF NOT has_function_privilege('service_role','public.rpc_post_pos_sale_from_draft(uuid,text,jsonb)','EXECUTE')
     OR has_function_privilege('authenticated','public.rpc_post_pos_sale_from_draft(uuid,text,jsonb)','EXECUTE')
     OR NOT has_function_privilege('authenticated','public.rpc_post_pos_sale_from_draft_v2(uuid,text,jsonb)','EXECUTE')
     OR has_function_privilege('anon','public.rpc_post_pos_sale_from_draft_v2(uuid,text,jsonb)','EXECUTE')
     OR NOT has_function_privilege('authenticated','public.rpc_reverse_pos_sale(uuid,uuid,text)','EXECUTE')
     OR has_function_privilege('anon','public.rpc_reverse_pos_sale(uuid,uuid,text)','EXECUTE')
     OR NOT has_function_privilege('authenticated','public.rpc_record_sales_return_v2(text,uuid,uuid,jsonb,numeric,text,uuid,text)','EXECUTE')
     OR NOT has_function_privilege('service_role','public.rpc_record_sales_return_v2(text,uuid,uuid,jsonb,numeric,text,uuid,text)','EXECUTE')
     OR has_function_privilege('anon','public.rpc_record_sales_return_v2(text,uuid,uuid,jsonb,numeric,text,uuid,text)','EXECUTE') THEN
    RAISE EXCEPTION 'Existing Sales RPC execute grants were not preserved';
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_proc p CROSS JOIN LATERAL aclexplode(p.proacl) a
    WHERE p.oid IN (
      'public.rpc_post_pos_sale_from_draft(uuid,text,jsonb)'::regprocedure,
      'public.rpc_post_pos_sale_from_draft_v2(uuid,text,jsonb)'::regprocedure,
      'public.rpc_reverse_pos_sale(uuid,uuid,text)'::regprocedure,
      'public.rpc_record_sales_return_v2(text,uuid,uuid,jsonb,numeric,text,uuid,text)'::regprocedure
    ) AND a.grantee=0 AND a.privilege_type='EXECUTE'
  ) THEN RAISE EXCEPTION 'PUBLIC execute privilege unexpectedly exists on Sales RPCs'; END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger
    WHERE tgname='transactions_sales_accounting_period_insert_guard'
      AND NOT tgisinternal AND tgenabled IN ('O','A')
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_trigger
    WHERE tgname='transactions_sales_accounting_period_update_guard'
      AND NOT tgisinternal AND tgenabled IN ('O','A')
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_trigger
    WHERE tgname='sales_returns_accounting_period_guard'
      AND NOT tgisinternal AND tgenabled IN ('O','A')
  ) THEN RAISE EXCEPTION 'One or more Sales accounting-period triggers are missing or disabled'; END IF;
END
$acl$;
