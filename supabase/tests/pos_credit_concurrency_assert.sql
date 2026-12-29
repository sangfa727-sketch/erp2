\set ON_ERROR_STOP on
DO $assert$
DECLARE
  v_first_events integer;
  v_second_events integer;
  v_first_transactions integer;
  v_second_transactions integer;
  v_balance numeric;
BEGIN
  SELECT count(*) INTO v_first_events
  FROM public.audit_events
  WHERE company_id='10000000-0000-4000-8000-000000000001'
    AND request_id='72000000-0000-4000-8000-000000000001'
    AND event_name='POS_SALE_POSTED';
  SELECT count(*) INTO v_second_events
  FROM public.audit_events
  WHERE company_id='10000000-0000-4000-8000-000000000001'
    AND request_id='72000000-0000-4000-8000-000000000002'
    AND event_name='POS_SALE_POSTED';
  SELECT count(*) INTO v_first_transactions
  FROM public.transactions t
  JOIN public.audit_events a ON a.payload_json->>'transaction_id'=t.id::text
  WHERE a.request_id='72000000-0000-4000-8000-000000000001'
    AND a.event_name='POS_SALE_POSTED';
  SELECT count(*) INTO v_second_transactions
  FROM public.transactions t
  JOIN public.audit_events a ON a.payload_json->>'transaction_id'=t.id::text
  WHERE a.request_id='72000000-0000-4000-8000-000000000002'
    AND a.event_name='POS_SALE_POSTED';
  SELECT current_balance INTO v_balance
  FROM public.contacts
  WHERE id='50000000-0000-4000-8000-000000000001';

  IF v_first_events <> 1 OR v_second_events <> 0
     OR v_first_transactions <> 1 OR v_second_transactions <> 0
     OR v_balance <> 50 THEN
    RAISE EXCEPTION
      'Concurrent credit limit guard failed: events (%, %), transactions (%, %), balance %',
      v_first_events, v_second_events, v_first_transactions, v_second_transactions, v_balance;
  END IF;
END
$assert$;
SELECT 'Concurrent POS credit limit serialization passed' AS result;
