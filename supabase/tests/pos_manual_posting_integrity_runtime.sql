\set ON_ERROR_STOP on
\ir pos_manual_posting_integrity_fixture.sql
\ir ../migrations/20261227020000_pos_manual_posting_integrity_guard.sql
-- Reapplication must be idempotent and preserve the patched RPC bodies.
\ir ../migrations/20261227020000_pos_manual_posting_integrity_guard.sql

DO $runtime$
DECLARE
  v_pos jsonb;
  v_legacy jsonb;
  v_ar jsonb;
  v_pos_id uuid;
  v_legacy_id uuid;
  v_ar_id uuid;
  v_pos_group uuid;
  v_failed boolean;
BEGIN
  -- Canonical POS writer must stamp the source and commit a reconciled journal.
  v_pos := public.rpc_post_pos_sale_from_draft(
    '40000000-0000-4000-8000-000000000001',
    'pos-integrity-fixture-001',
    '{"total":100,"paid":60}'::jsonb
  );
  v_pos_id := (v_pos->>'transaction_id')::uuid;
  SET CONSTRAINTS ALL IMMEDIATE;
  SET CONSTRAINTS ALL DEFERRED;
  SELECT ledger_entry_group_id INTO v_pos_group FROM public.transactions WHERE id=v_pos_id;
  IF (SELECT posting_source FROM public.transactions WHERE id=v_pos_id) <> 'pos_sale' THEN
    RAISE EXCEPTION 'Canonical POS writer did not set posting_source';
  END IF;

  IF (SELECT posting_integrity_finalized FROM public.transactions WHERE id=v_pos_id) IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'POS posting did not finalize after deferred integrity validation';
  END IF;

  -- Manual AR is valid without transaction_items and has exactly its AR/revenue journal.
  v_ar := public.rpc_create_manual_ar(
    'manual-ar-fixture-001','50000000-0000-4000-8000-000000000001',80,current_date,'fixture'
  );
  v_ar_id := (v_ar->>'transaction_id')::uuid;
  SET CONSTRAINTS ALL IMMEDIATE;
  SET CONSTRAINTS ALL DEFERRED;
  IF (SELECT posting_source FROM public.transactions WHERE id=v_ar_id) <> 'manual_ar'
     OR EXISTS (SELECT 1 FROM public.transaction_items WHERE transaction_id=v_ar_id)
     OR (SELECT count(*) FROM public.ledger WHERE ref_id=v_ar_id) <> 2 THEN
    RAISE EXCEPTION 'Manual AR source / no-items / journal contract failed';
  END IF;

  -- Server-only legacy POS writer remains valid but is now covered by the same guard.
  v_legacy := public.rpc_record_sale(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',NULL,NULL,'[]'::jsonb,'cash',30
  );
  v_legacy_id := (v_legacy->>'transaction_id')::uuid;
  SET CONSTRAINTS ALL IMMEDIATE;
  SET CONSTRAINTS ALL DEFERRED;
  IF (SELECT posting_source FROM public.transactions WHERE id=v_legacy_id) <> 'pos_sale' THEN
    RAISE EXCEPTION 'Legacy POS writer was not covered by source guard';
  END IF;

  -- AR payment may update amount_received without changing the original AR recognition journal.
  UPDATE public.transactions SET amount_received=25 WHERE id=v_ar_id;
  INSERT INTO public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id)
  VALUES
    ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','1001',25,0,
      '60000000-0000-4000-8000-000000000001','60000000-0000-4000-8000-000000000002'),
    ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','1100',0,25,
      '60000000-0000-4000-8000-000000000001','60000000-0000-4000-8000-000000000002');

  -- POS reversal writes a separate linked group; original posted proof remains immutable.
  UPDATE public.transactions SET is_reversed=true WHERE id=v_pos_id;
  INSERT INTO public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,reversal_of_entry_group_id)
  SELECT company_id,account_code,credit,debit,
         '70000000-0000-4000-8000-000000000001',ref_id,v_pos_group
  FROM public.ledger
  WHERE entry_group_id=v_pos_group;

  -- Existing legacy posted row with NULL source and incomplete evidence remains untouched.
  UPDATE public.transactions SET is_reversed=true
  WHERE id='10000000-0000-4000-8000-000000000001';
  IF (SELECT posting_source FROM public.transactions
      WHERE id='10000000-0000-4000-8000-000000000001') IS NOT NULL THEN
    RAISE EXCEPTION 'Legacy row was backfilled unexpectedly';
  END IF;

  -- Direct service-role/table writes cannot create a new posted transaction without source.
  v_failed := false;
  BEGIN
    INSERT INTO public.transactions(id,company_id,total_amount,is_posted)
    VALUES('80000000-0000-4000-8000-000000000001',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',10,true);
  EXCEPTION WHEN check_violation THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'Posted NULL-source bypass unexpectedly succeeded'; END IF;

  v_failed := false;
  BEGIN
    INSERT INTO public.transactions(id,company_id,total_amount,is_posted,posting_source)
    VALUES('80000000-0000-4000-8000-000000000002',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',10,true,'other');
  EXCEPTION WHEN check_violation THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'Invalid posting_source unexpectedly succeeded'; END IF;

  -- A POS header with no items must fail at deferred commit validation.
  v_failed := false;
  BEGIN
    BEGIN
      INSERT INTO public.transactions(id,company_id,total_amount,is_posted,posting_source,ledger_entry_group_id)
      VALUES('80000000-0000-4000-8000-000000000003',
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',10,true,'pos_sale',
        '80000000-0000-4000-8000-000000000013');
      INSERT INTO public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id)
      VALUES('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','1001',10,0,
        '80000000-0000-4000-8000-000000000013','80000000-0000-4000-8000-000000000003'),
        ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','4000',0,10,
        '80000000-0000-4000-8000-000000000013','80000000-0000-4000-8000-000000000003');
      SET CONSTRAINTS ALL IMMEDIATE;
    EXCEPTION WHEN check_violation THEN v_failed := true;
    END;
  END;
  IF NOT v_failed OR EXISTS (SELECT 1 FROM public.transactions WHERE id='80000000-0000-4000-8000-000000000003') THEN
    RAISE EXCEPTION 'Deferred missing-item integrity guard did not rollback invalid POS';
  END IF;

  -- A Manual AR source with missing / incorrect journal must fail at commit.
  v_failed := false;
  BEGIN
    BEGIN
      INSERT INTO public.transactions(id,company_id,total_amount,is_posted,posting_source,ledger_entry_group_id)
      VALUES('80000000-0000-4000-8000-000000000004',
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',12,true,'manual_ar',
        '80000000-0000-4000-8000-000000000014');
      SET CONSTRAINTS ALL IMMEDIATE;
    EXCEPTION WHEN check_violation THEN v_failed := true;
    END;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'Missing Manual AR journal unexpectedly committed'; END IF;

  -- Manual AR cannot link a customer owned by another company.
  v_failed := false;
  BEGIN
    BEGIN
      INSERT INTO public.transactions(id,company_id,customer_id,total_amount,is_posted,posting_source,ledger_entry_group_id)
      VALUES('80000000-0000-4000-8000-000000000008',
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        '50000000-0000-4000-8000-000000000002',12,true,'manual_ar',
        '80000000-0000-4000-8000-000000000018');
      INSERT INTO public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id)
      VALUES('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','1100',12,0,
        '80000000-0000-4000-8000-000000000018','80000000-0000-4000-8000-000000000008'),
        ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','4000',0,12,
        '80000000-0000-4000-8000-000000000018','80000000-0000-4000-8000-000000000008');
      SET CONSTRAINTS ALL IMMEDIATE;
    EXCEPTION WHEN check_violation THEN v_failed := true;
    END;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'Cross-company Manual AR customer unexpectedly passed'; END IF;

  -- A balanced journal cannot hide a POS item-total mismatch.
  v_failed := false;
  BEGIN
    BEGIN
      INSERT INTO public.transactions(id,company_id,total_amount,is_posted,posting_source,ledger_entry_group_id)
      VALUES('80000000-0000-4000-8000-000000000005',
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',10,true,'pos_sale',
        '80000000-0000-4000-8000-000000000015');
      INSERT INTO public.transaction_items(transaction_id,product_id,quantity,unit_price,cost_at_sale)
      VALUES('80000000-0000-4000-8000-000000000005',
        '20000000-0000-4000-8000-000000000001',1,9,0);
      INSERT INTO public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id)
      VALUES('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','1001',10,0,
        '80000000-0000-4000-8000-000000000015','80000000-0000-4000-8000-000000000005'),
        ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','4000',0,10,
        '80000000-0000-4000-8000-000000000015','80000000-0000-4000-8000-000000000005');
      SET CONSTRAINTS ALL IMMEDIATE;
    EXCEPTION WHEN check_violation THEN v_failed := true;
    END;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'POS item-total mismatch unexpectedly passed'; END IF;

  -- POS items cannot reference another company's product.
  v_failed := false;
  BEGIN
    BEGIN
      INSERT INTO public.transactions(id,company_id,total_amount,is_posted,posting_source,ledger_entry_group_id)
      VALUES('80000000-0000-4000-8000-000000000007',
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',10,true,'pos_sale',
        '80000000-0000-4000-8000-000000000017');
      INSERT INTO public.transaction_items(transaction_id,product_id,quantity,unit_price,cost_at_sale)
      VALUES('80000000-0000-4000-8000-000000000007',
        '20000000-0000-4000-8000-000000000002',1,10,0);
      INSERT INTO public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id)
      VALUES('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','1001',10,0,
        '80000000-0000-4000-8000-000000000017','80000000-0000-4000-8000-000000000007'),
        ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','4000',0,10,
        '80000000-0000-4000-8000-000000000017','80000000-0000-4000-8000-000000000007');
      SET CONSTRAINTS ALL IMMEDIATE;
    EXCEPTION WHEN check_violation THEN v_failed := true;
    END;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'Cross-company POS product reference unexpectedly passed'; END IF;

  -- Manual AR must not be reclassified to POS by adding transaction items.
  v_failed := false;
  BEGIN
    BEGIN
      INSERT INTO public.transactions(id,company_id,total_amount,is_posted,posting_source,ledger_entry_group_id)
      VALUES('80000000-0000-4000-8000-000000000006',
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',12,true,'manual_ar',
        '80000000-0000-4000-8000-000000000016');
      INSERT INTO public.transaction_items(transaction_id,product_id,quantity,unit_price,cost_at_sale)
      VALUES('80000000-0000-4000-8000-000000000006',
        '20000000-0000-4000-8000-000000000001',1,12,0);
      INSERT INTO public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id)
      VALUES('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','1100',12,0,
        '80000000-0000-4000-8000-000000000016','80000000-0000-4000-8000-000000000006'),
        ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','4000',0,12,
        '80000000-0000-4000-8000-000000000016','80000000-0000-4000-8000-000000000006');
      SET CONSTRAINTS ALL IMMEDIATE;
    EXCEPTION WHEN check_violation THEN v_failed := true;
    END;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'Manual AR with transaction items unexpectedly passed'; END IF;

  -- A posted POS item cannot be removed while leaving its header and ledger behind.
  v_failed := false;
  BEGIN
    BEGIN
      DELETE FROM public.transaction_items
      WHERE transaction_id=v_pos_id;
      SET CONSTRAINTS ALL IMMEDIATE;
    EXCEPTION WHEN check_violation THEN v_failed := true;
    END;
  END;
  IF NOT v_failed OR (SELECT count(*) FROM public.transaction_items WHERE transaction_id=v_pos_id)=0 THEN
    RAISE EXCEPTION 'Deferred item-deletion guard did not preserve POS evidence';
  END IF;

  -- Cross-company ledger rows cannot be attached to a tenant's posting group.
  v_failed := false;
  BEGIN
    BEGIN
      INSERT INTO public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id)
      VALUES('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','1001',1,0,v_pos_group,v_pos_id);
      SET CONSTRAINTS ALL IMMEDIATE;
    EXCEPTION WHEN check_violation THEN v_failed := true;
    END;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'Cross-tenant ledger row unexpectedly passed'; END IF;

  -- Source classification is immutable after assignment.
  v_failed := false;
  BEGIN
    UPDATE public.transactions SET posting_source='manual_ar' WHERE id=v_pos_id;
  EXCEPTION WHEN check_violation THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'posting_source mutation unexpectedly succeeded'; END IF;

  -- Finalized item evidence cannot be edited, deleted, or appended after commit.
  v_failed := false;
  BEGIN
    UPDATE public.transaction_items SET unit_price=unit_price+1 WHERE transaction_id=v_pos_id;
  EXCEPTION WHEN check_violation THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'Finalized POS item mutation unexpectedly succeeded'; END IF;

  v_failed := false;
  BEGIN
    INSERT INTO public.transaction_items(transaction_id,product_id,quantity,unit_price,cost_at_sale)
    VALUES(v_pos_id,'20000000-0000-4000-8000-000000000001',1,0,0);
  EXCEPTION WHEN check_violation THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'Finalized POS item append unexpectedly succeeded'; END IF;

  v_failed := false;
  BEGIN
    INSERT INTO public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id)
    VALUES('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','1001',1,0,v_pos_group,v_pos_id);
  EXCEPTION WHEN check_violation THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'Finalized original ledger append unexpectedly succeeded'; END IF;

  -- Source-scoped posted headers cannot be deleted, unposted or financially rewritten.
  v_failed := false;
  BEGIN
    DELETE FROM public.transactions WHERE id=v_pos_id;
  EXCEPTION WHEN check_violation THEN v_failed := true;
  END;
  IF NOT v_failed OR NOT EXISTS (SELECT 1 FROM public.transactions WHERE id=v_pos_id) THEN
    RAISE EXCEPTION 'Source-scoped posted transaction deletion unexpectedly succeeded';
  END IF;

  v_failed := false;
  BEGIN
    UPDATE public.transactions SET total_amount=total_amount+1 WHERE id=v_pos_id;
  EXCEPTION WHEN check_violation THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'Posted financial header mutation unexpectedly succeeded'; END IF;

  v_failed := false;
  BEGIN
    UPDATE public.transactions SET posting_integrity_finalized=false WHERE id=v_pos_id;
  EXCEPTION WHEN check_violation THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'Posting finalization reset unexpectedly succeeded'; END IF;

  v_failed := false;
  BEGIN
    UPDATE public.transactions SET is_posted=false WHERE id=v_pos_id;
  EXCEPTION WHEN check_violation THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'Posted transaction unposting unexpectedly succeeded'; END IF;

  v_failed := false;
  BEGIN
    UPDATE public.transactions SET amount_received=amount_received-1 WHERE id=v_pos_id;
  EXCEPTION WHEN check_violation THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'Posted received-amount decrease unexpectedly succeeded'; END IF;

  v_failed := false;
  BEGIN
    UPDATE public.transactions SET is_reversed=false WHERE id=v_pos_id;
  EXCEPTION WHEN check_violation THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'POS reversal flag rollback unexpectedly succeeded'; END IF;

  -- Existing legacy posted rows remain updatable under their previous semantics.
  UPDATE public.transactions SET amount_received=1
  WHERE id='10000000-0000-4000-8000-000000000001';

  -- Zero-value sale remains valid when item/COGS evidence is present and balanced.
  -- This fixture's canonical writer has positive COGS, so total=0 posts only COGS/inventory.
  PERFORM public.rpc_post_pos_sale_from_draft(
    '40000000-0000-4000-8000-000000000009',
    'pos-integrity-zero-total-001',
    '{"total":0,"paid":0}'::jsonb
  );
  SET CONSTRAINTS ALL IMMEDIATE;
  SET CONSTRAINTS ALL DEFERRED;

  IF (SELECT count(*) FROM public.transactions WHERE posting_source='pos_sale') <> 3 THEN
    RAISE EXCEPTION 'Expected canonical, legacy and zero-total POS transactions';
  END IF;
  IF has_function_privilege('anon','public.fn_assert_posted_transaction_integrity(uuid)','EXECUTE')
     OR has_function_privilege('authenticated','public.fn_assert_posted_transaction_integrity(uuid)','EXECUTE')
     OR has_function_privilege('service_role','public.fn_assert_posted_transaction_integrity(uuid)','EXECUTE') THEN
    RAISE EXCEPTION 'Internal integrity function is executable by API roles';
  END IF;
END
$runtime$;


-- Repeat the NULL-source bypass as the actual privileged application role.
GRANT USAGE ON SCHEMA public, extensions TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.transactions, public.transaction_items, public.ledger TO service_role;
BEGIN;
SET LOCAL ROLE service_role;
DO $service_role$
DECLARE
  v_failed boolean := false;
BEGIN
  BEGIN
    INSERT INTO public.transactions(id,company_id,total_amount,is_posted)
    VALUES('90000000-0000-4000-8000-000000000001',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',5,true);
  EXCEPTION WHEN check_violation THEN v_failed := true;
  END;
  IF NOT v_failed THEN
    RAISE EXCEPTION 'service_role direct posted NULL-source insert unexpectedly succeeded';
  END IF;
END
$service_role$;
ROLLBACK;

SELECT 'POS + Manual AR posting integrity runtime assertions passed' AS result;
