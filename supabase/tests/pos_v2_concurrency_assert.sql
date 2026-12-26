\set ON_ERROR_STOP on
DO $assert$
DECLARE
  v_keys integer;
  v_events integer;
  v_transactions integer;
BEGIN
  SELECT count(*) INTO v_keys FROM public.idempotency_keys
  WHERE company_id='10000000-0000-4000-8000-000000000001'
    AND scope='POS_SALE_POST' AND key='pos-v2-concurrent-retry-0010'
    AND first_request_id='70000000-0000-4000-8000-000000000010';
  SELECT count(*) INTO v_events FROM public.audit_events
  WHERE company_id='10000000-0000-4000-8000-000000000001'
    AND request_id='70000000-0000-4000-8000-000000000010'
    AND event_name='POS_SALE_POSTED';
  SELECT count(*) INTO v_transactions FROM public.transactions t
  JOIN public.audit_events a ON a.payload_json->>'transaction_id'=t.id::text
  WHERE a.company_id='10000000-0000-4000-8000-000000000001'
    AND a.request_id='70000000-0000-4000-8000-000000000010'
    AND a.event_name='POS_SALE_POSTED';
  IF v_keys <> 1 OR v_events <> 1 OR v_transactions <> 1 THEN
    RAISE EXCEPTION 'Concurrent retry must commit exactly one key, audit event and transaction (%, %, %)',
      v_keys, v_events, v_transactions;
  END IF;
END
$assert$;
