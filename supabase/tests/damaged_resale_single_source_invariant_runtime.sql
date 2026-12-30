\set ON_ERROR_STOP on

-- Disposable PostgreSQL fixture for the damaged-resale transaction invariant.
CREATE TABLE public.damaged_stock_dispositions (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL,
  transaction_id uuid,
  action text NOT NULL
);

INSERT INTO public.damaged_stock_dispositions(id,company_id,transaction_id,action)
VALUES
  ('10000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','discounted_resale');

\i supabase/migrations/20261230190000_damaged_resale_single_source_invariant.sql

DO $test$
BEGIN
  BEGIN
    INSERT INTO public.damaged_stock_dispositions(id,company_id,transaction_id,action)
    VALUES
      ('10000000-0000-4000-8000-000000000002','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','discounted_resale');
    RAISE EXCEPTION 'Duplicate damaged-resale source for one transaction was accepted';
  EXCEPTION WHEN unique_violation THEN
    NULL;
  END;

  -- A different transaction in the same tenant remains valid.
  INSERT INTO public.damaged_stock_dispositions(id,company_id,transaction_id,action)
  VALUES
    ('10000000-0000-4000-8000-000000000003','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','cccccccc-cccc-4ccc-8ccc-cccccccccccc','discounted_resale');

  -- The same transaction UUID in another tenant is isolated by company_id.
  INSERT INTO public.damaged_stock_dispositions(id,company_id,transaction_id,action)
  VALUES
    ('10000000-0000-4000-8000-000000000004','dddddddd-dddd-4ddd-8ddd-dddddddddddd','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','discounted_resale');

  -- Other disposition actions are outside this partial uniqueness rule.
  INSERT INTO public.damaged_stock_dispositions(id,company_id,transaction_id,action)
  VALUES
    ('10000000-0000-4000-8000-000000000005','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','write_off');

  IF (SELECT count(*) FROM public.damaged_stock_dispositions WHERE action='discounted_resale') <> 3 THEN
    RAISE EXCEPTION 'Damaged-resale source uniqueness test fixture count mismatch';
  END IF;
END
$test$;

SELECT 'damaged_resale_single_source_invariant_runtime: PASS' AS result;
