\ir product_master_controls_fixture.sql
\ir ../migrations/20261223162208_product_master_accounting_controls.sql
\set ON_ERROR_STOP on

-- Existing archived test balances must survive migration unchanged.
DO $legacy_archive_preservation$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.products
    WHERE id='99999999-9999-4999-8999-999999999991'
      AND is_deleted AND stock_qty=228
  ) OR NOT EXISTS (
    SELECT 1 FROM public.products
    WHERE id='99999999-9999-4999-8999-999999999992'
      AND is_deleted AND stock_qty=20
  ) THEN
    RAISE EXCEPTION 'Migration changed or removed legacy archived test stock';
  END IF;
  IF (SELECT sum(stock_qty) FROM public.products
      WHERE id IN ('99999999-9999-4999-8999-999999999991',
                   '99999999-9999-4999-8999-999999999992')) <> 248
  THEN
    RAISE EXCEPTION 'Legacy archived test stock total changed';
  END IF;
END
$legacy_archive_preservation$;

-- Empty/missing audit reasons must fail closed at the database boundary.
SELECT set_config('test.user_id','dddddddd-dddd-4ddd-8ddd-dddddddddddd',false);
DO $required_reason$
BEGIN
  BEGIN
    PERFORM public.rpc_update_product_manual(
      '11111111-1111-4111-8111-111111111111','No Reason',250,8,NULL,'ခု',NULL
    );
    RAISE EXCEPTION 'Product update without a reason unexpectedly succeeded';
  EXCEPTION WHEN invalid_parameter_value THEN NULL;
  END;
  BEGIN
    PERFORM public.rpc_archive_product_manual(
      '55555555-5555-4555-8555-555555555555',NULL
    );
    RAISE EXCEPTION 'Product archive without a reason unexpectedly succeeded';
  EXCEPTION WHEN invalid_parameter_value THEN NULL;
  END;
END
$required_reason$;

-- Product unit cannot change through Product Master because historical quantity
-- rows do not snapshot their own unit. A dedicated conversion workflow is required.
DO $unit_immutability$
BEGIN
  BEGIN
    PERFORM public.rpc_update_product_manual(
      '11111111-1111-4111-8111-111111111111',
      'Editable Product', 200, 5, NULL, 'ပုံး', 'Attempt unit change'
    );
    RAISE EXCEPTION 'Product unit change unexpectedly succeeded';
  EXCEPTION WHEN invalid_parameter_value THEN NULL;
  END;
  IF NOT EXISTS (
    SELECT 1 FROM public.products
    WHERE id='11111111-1111-4111-8111-111111111111' AND unit='ခု'
  ) THEN RAISE EXCEPTION 'Rejected unit change modified Product unit'; END IF;

  -- A legacy NULL unit is displayed with the UI fallback but must remain NULL
  -- when an unrelated Product edit sends that fallback back to the RPC.
  PERFORM public.rpc_update_product_manual(
    '66666666-6666-4666-8666-666666666667',
    'Legacy Null Unit Updated', 25, 5, NULL, 'ခု', 'Metadata-only edit'
  );
  IF NOT EXISTS (
    SELECT 1 FROM public.products
    WHERE id='66666666-6666-4666-8666-666666666667'
      AND name='Legacy Null Unit Updated' AND unit IS NULL
  ) THEN RAISE EXCEPTION 'Metadata edit changed a legacy NULL Product unit'; END IF;
END
$unit_immutability$;

-- Product owner can update approved metadata; cost basis and stock stay immutable.
SELECT set_config('test.user_id','dddddddd-dddd-4ddd-8ddd-dddddddddddd',false);
SET ROLE authenticated;
SELECT public.rpc_update_product_manual(
  '11111111-1111-4111-8111-111111111111',
  'Renamed Product', 250, 8, NULL, 'ခု', 'Approved selling price update'
);
RESET ROLE;

DO $update_integrity$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.products
    WHERE id='11111111-1111-4111-8111-111111111111'
      AND name='Renamed Product' AND selling_price=250 AND reorder_level=8
      AND base_cost=100 AND landing_cost=125 AND stock_qty=0
  ) THEN RAISE EXCEPTION 'Product update changed protected values or failed'; END IF;
  IF (SELECT count(*) FROM public.audit_events WHERE event_name='product_updated' AND payload_json->>'reason'='Approved selling price update') <> 1
  THEN RAISE EXCEPTION 'Product update audit event or reason missing'; END IF;
END
$update_integrity$;

-- Direct REST-style UPDATE and hard DELETE must be denied.
SET ROLE authenticated;
DO $direct_acl$
BEGIN
  BEGIN
    UPDATE public.products SET base_cost=1 WHERE id='11111111-1111-4111-8111-111111111111';
    RAISE EXCEPTION 'Direct base_cost UPDATE unexpectedly succeeded';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    UPDATE public.products SET landing_cost=1 WHERE id='11111111-1111-4111-8111-111111111111';
    RAISE EXCEPTION 'Direct landing_cost UPDATE unexpectedly succeeded';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    UPDATE public.products SET selling_price=1 WHERE id='11111111-1111-4111-8111-111111111111';
    RAISE EXCEPTION 'Direct selling_price UPDATE unexpectedly succeeded';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    UPDATE public.products SET is_deleted=true WHERE id='11111111-1111-4111-8111-111111111111';
    RAISE EXCEPTION 'Direct archive UPDATE unexpectedly succeeded';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    UPDATE public.products SET stock_qty=1 WHERE id='11111111-1111-4111-8111-111111111111';
    RAISE EXCEPTION 'Direct stock_qty UPDATE unexpectedly succeeded';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    DELETE FROM public.products WHERE id='11111111-1111-4111-8111-111111111111';
    RAISE EXCEPTION 'Hard Product DELETE unexpectedly succeeded';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END
$direct_acl$;
RESET ROLE;

-- Staff without Product permission and another tenant cannot update.
SELECT set_config('test.user_id','eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',false);
SET ROLE authenticated;
DO $permission_denial$
BEGIN
  BEGIN
    PERFORM public.rpc_update_product_manual(
      '11111111-1111-4111-8111-111111111111','Unauthorized',300,5,NULL,'ခု','Unauthorized reason test'
    );
    RAISE EXCEPTION 'Staff without Product permission unexpectedly updated Product';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END
$permission_denial$;
RESET ROLE;

SELECT set_config('test.user_id','ffffffff-ffff-4fff-8fff-ffffffffffff',false);
SET ROLE authenticated;
DO $tenant_denial$
BEGIN
  BEGIN
    PERFORM public.rpc_update_product_manual(
      '11111111-1111-4111-8111-111111111111','Cross Tenant',300,5,NULL,'ခု','Cross tenant reason test'
    );
    RAISE EXCEPTION 'Cross-tenant Product update unexpectedly succeeded';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END
$tenant_denial$;
SELECT set_config('test.user_id','dddddddd-dddd-4ddd-8ddd-dddddddddddd',false);
RESET ROLE;

-- Seed a zero-quantity legacy PO line before archiving; the archive guard sees
-- no outstanding quantity, but a later qty-only update must be blocked.
INSERT INTO public.purchases(id,company_id,is_received)
VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1',
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false);
INSERT INTO public.purchase_items(id,purchase_id,product_id,qty,received_qty)
VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2',
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1',
        '55555555-5555-4555-8555-555555555555',0,0);
SET ROLE authenticated;

-- Non-zero stock and outstanding Purchase quantities block archiving.
DO $archive_guards$
BEGIN
  BEGIN
    PERFORM public.rpc_archive_product_manual('33333333-3333-4333-8333-333333333333','Stock exists');
    RAISE EXCEPTION 'Product with stock unexpectedly archived';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  BEGIN
    PERFORM public.rpc_archive_product_manual('44444444-4444-4444-8444-444444444444','Purchase pending');
    RAISE EXCEPTION 'Product with pending Purchase quantity unexpectedly archived';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  BEGIN
    PERFORM public.rpc_archive_product_manual('77777777-7777-4777-8777-777777777777','Damage pending');
    RAISE EXCEPTION 'Product with unresolved damaged stock unexpectedly archived';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
END
$archive_guards$;

-- Safe archive is soft, audited, and idempotent.
SELECT public.rpc_archive_product_manual('55555555-5555-4555-8555-555555555555','Discontinued product');
RESET ROLE;
DO $archived_quantity_edit$
BEGIN
  BEGIN
    UPDATE public.purchase_items SET qty=1
    WHERE id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2';
    RAISE EXCEPTION 'Archived Product quantity was increased through a qty-only Purchase Item update';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
END
$archived_quantity_edit$;
SET ROLE authenticated;

SELECT public.rpc_archive_product_manual('55555555-5555-4555-8555-555555555555','Duplicate archive request');
RESET ROLE;

DO $archive_integrity$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.products
    WHERE id='55555555-5555-4555-8555-555555555555' AND is_deleted)
  THEN RAISE EXCEPTION 'Safe Product was not soft archived'; END IF;
  IF (SELECT count(*) FROM public.audit_events WHERE event_name='product_archived' AND payload_json->>'reason'='Discontinued product') <> 1
  THEN RAISE EXCEPTION 'Product archive audit event or reason missing/duplicated'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.products WHERE id='11111111-1111-4111-8111-111111111111')
  THEN RAISE EXCEPTION 'Historical Product row was deleted'; END IF;
END
$archive_integrity$;


-- Purchase-item link guard rejects archived Products even through trusted writers.
INSERT INTO public.purchases(id,company_id,is_received)
VALUES ('88888888-8888-4888-8888-888888888888',
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false);
DO $archived_purchase_link$
BEGIN
  BEGIN
    INSERT INTO public.purchase_items(purchase_id,product_id,qty,received_qty)
    VALUES ('88888888-8888-4888-8888-888888888888',
            '55555555-5555-4555-8555-555555555555',1,0);
    RAISE EXCEPTION 'Archived Product was linked to a new Purchase';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
END
$archived_purchase_link$;
