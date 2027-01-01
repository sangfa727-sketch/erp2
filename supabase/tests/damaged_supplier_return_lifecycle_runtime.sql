\set ON_ERROR_STOP on
-- Disposable PostgreSQL runtime coverage. Never run against Production.
\ir damaged_supplier_return_lifecycle_fixture.sql
\ir ../migrations/20261216162849_damaged_supplier_return_lifecycle.sql
\ir ../migrations/20261216162910_damaged_supplier_return_accounting_policy_v2.sql
\ir ../migrations/20270101180000_supplier_return_damage_lock_order.sql

INSERT INTO public.profiles(id,auth_user_id,company_id,is_active,is_deleted)
VALUES ('cccccccc-cccc-4ccc-8ccc-cccccccccccd','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1','ffffffff-ffff-4fff-8fff-ffffffffffff',true,false);
INSERT INTO public.bank_accounts(id,company_id,current_balance)
VALUES ('eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',1000);
SELECT set_config('test.user_id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',false);


DO $lock_order_contract$
DECLARE
  v_definition text := lower(pg_get_functiondef(
    'public.rpc_update_damaged_supplier_return_v2(text,uuid,text,numeric,numeric,text,uuid,text)'::regprocedure
  ));
  v_damage_lock integer;
  v_case_lock integer;
  v_physical_branch integer;
  v_late_damage_lock integer;
BEGIN
  v_damage_lock := position('from public.damaged_stock ds' in v_definition);
  v_case_lock := position('from public.damaged_stock_supplier_returns r' in v_definition
    from position('if v_action=''physical_return_received'' then' in v_definition));
  v_physical_branch := position('elsif v_action=''physical_return_received'' then' in v_definition);
  v_late_damage_lock := position('for update of ds' in v_definition);
  IF v_damage_lock=0 OR v_case_lock=0 OR v_damage_lock>=v_case_lock THEN
    RAISE EXCEPTION 'Physical receipt must lock Damaged Stock before Supplier Return Case';
  END IF;
  IF v_physical_branch=0 OR v_late_damage_lock>0 THEN
    RAISE EXCEPTION 'Physical receipt branch must reuse the pre-locked Damaged Stock row';
  END IF;
  IF position('security definer' in v_definition)=0
     OR position('set search_path to ''pg_catalog'', ''extensions'', ''public'', ''pg_temp''' in v_definition)=0
     OR NOT has_function_privilege('authenticated',
       'public.rpc_update_damaged_supplier_return_v2(text,uuid,text,numeric,numeric,text,uuid,text)'::regprocedure,'EXECUTE')
     OR has_function_privilege('anon',
       'public.rpc_update_damaged_supplier_return_v2(text,uuid,text,numeric,numeric,text,uuid,text)'::regprocedure,'EXECUTE') THEN
    RAISE EXCEPTION 'Supplier Return RPC security boundary changed';
  END IF;
END
$lock_order_contract$;

DO $test$
DECLARE
 c uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
 legacy_case uuid;
 supplier uuid := 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
 bank uuid := 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
 damage1 uuid := '11111111-1111-4111-8111-111111111111';
 damage2 uuid := '22222222-2222-4222-8222-222222222222';
 disposition1 uuid;
 disposition2 uuid;
 case1 uuid;
 case2 uuid;
 result jsonb;
 dispatch_ledger_count bigint;
 ledger_count bigint;
 credit_group uuid;
 permission_denied boolean := false;
 rejected_case_immutable boolean := false;
 supplier_type_denied boolean := false;
 case3 uuid;
 disposition3 uuid;
 rounding_damage uuid := '33333333-3333-4333-8333-333333333333';
 rounding_disposition uuid;
 rounding_case uuid;
 rounding_balance_before numeric(18,2);
BEGIN
 SELECT id INTO legacy_case
 FROM public.damaged_stock_supplier_returns
 WHERE company_id=c AND disposition_id='99999999-9999-4999-8999-999999999998';
 IF legacy_case IS NULL OR
    (SELECT status FROM public.damaged_stock_supplier_returns WHERE id=legacy_case) <> 'legacy_review' THEN
   RAISE EXCEPTION 'Historical Supplier Return was not isolated as legacy_review';
 END IF;
 result := public.rpc_return_damaged_stock_to_supplier(
   'legacy-return-0001','99999999-9999-4999-8999-999999999999',2,'historical return');
 IF coalesce((result->>'idempotent_replay')::boolean,false) IS NOT TRUE
    OR coalesce((result->>'legacy_review')::boolean,false) IS NOT TRUE
    OR result->>'disposition_id' <> '99999999-9999-4999-8999-999999999998'
    OR (SELECT qty_remaining FROM public.damaged_stock WHERE id='99999999-9999-4999-8999-999999999999') <> 3 THEN
   RAISE EXCEPTION 'Legacy dispatch retry was not safely recognized without reposting or changing stock';
 END IF;

 -- Old dispatch-posted cases are immutable and the v1 browser RPC is revoked.
 BEGIN
   PERFORM public.rpc_update_damaged_supplier_return_v2(
     'legacy-case-test-01',legacy_case,'accepted',1,NULL,NULL,NULL,'legacy must remain immutable');
 EXCEPTION WHEN OTHERS THEN
   IF SQLERRM NOT LIKE 'Historical Supplier Return is immutable%' THEN RAISE; END IF;
   rejected_case_immutable := true;
 END;
 IF NOT rejected_case_immutable THEN RAISE EXCEPTION 'Legacy Supplier Return was mutable'; END IF;

 -- Same-tenant Staff without damaged_stock permission must be denied.
 PERFORM set_config('test.user_id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbc',true);
 BEGIN
   PERFORM public.rpc_update_damaged_supplier_return_v2(
     'permission-denied-01',legacy_case,'accepted',1,NULL,NULL,NULL,'unauthorized staff');
 EXCEPTION WHEN OTHERS THEN
   IF SQLERRM <> 'Permission denied' THEN RAISE; END IF;
   permission_denied := true;
 END;
 IF NOT permission_denied THEN
   RAISE EXCEPTION 'Staff without damaged_stock permission unexpectedly mutated a Supplier Return';
 END IF;
 PERFORM set_config('test.user_id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',true);

 INSERT INTO public.damaged_stock(
   id,company_id,supplier_id,source_grn_id,source_grn_item_id,qty,qty_remaining,
   unit_cost,landed_unit_cost,status,disposition
 ) VALUES
 (damage1,c,supplier,'77777777-7777-4777-8777-777777777777',
  '77777777-7777-4777-8777-777777777778',10,6,10,12,'pending','partially_disposed'),
 (damage2,c,supplier,'88888888-8888-4888-8888-888888888888',
  '88888888-8888-4888-8888-888888888889',5,3,10,12,'pending','partially_disposed');

 -- Dispatch records physical transit only: no ledger or AP/subledger mutation.
 SELECT count(*) INTO dispatch_ledger_count FROM public.ledger;
 result := public.rpc_return_damaged_stock_to_supplier(
   'source-return-0001',damage1,4,'return shipment');
 disposition1 := (result->>'disposition_id')::uuid;
 IF coalesce(result->>'success','false') <> 'true'
    OR (result->>'supplier_amount')::numeric <> 40
    OR (result->>'freight_loss_amount')::numeric <> 8
    OR (result->>'inventory_value')::numeric <> 48
    OR coalesce((result->>'accounting_posted')::boolean,true) IS NOT FALSE
    OR result->>'ledger_entry_group_id' IS NOT NULL THEN
   RAISE EXCEPTION 'Dispatch did not return a transit-only result: %',result;
 END IF;
 IF (SELECT count(*) FROM public.ledger) <> dispatch_ledger_count THEN
   RAISE EXCEPTION 'Physical dispatch unexpectedly posted a journal';
 END IF;
 IF (SELECT current_balance FROM public.contacts WHERE id=supplier) <> 0 THEN
   RAISE EXCEPTION 'Physical dispatch unexpectedly changed supplier AP balance';
 END IF;
 IF (SELECT ledger_entry_group_id FROM public.damaged_stock_dispositions WHERE id=disposition1) IS NOT NULL THEN
   RAISE EXCEPTION 'Physical dispatch disposition unexpectedly has a ledger group';
 END IF;
 result := public.rpc_return_damaged_stock_to_supplier(
   'source-return-0001',damage1,4,'return shipment');
 IF coalesce((result->>'idempotent_replay')::boolean,false) IS NOT TRUE
    OR (SELECT qty_remaining FROM public.damaged_stock WHERE id=damage1) <> 2 THEN
   RAISE EXCEPTION 'Dispatch idempotent replay duplicated physical quantity';
 END IF;
 SELECT id INTO case1 FROM public.damaged_stock_supplier_returns
 WHERE company_id=c AND disposition_id=disposition1;
 IF case1 IS NULL OR
    (SELECT supplier_unit_cost FROM public.damaged_stock_supplier_returns WHERE id=case1) <> 10
    OR (SELECT landed_unit_cost FROM public.damaged_stock_supplier_returns WHERE id=case1) <> 12 THEN
   RAISE EXCEPTION 'Supplier Return case did not preserve the original GRN cost basis';
 END IF;

 -- Acceptance records quantity only; it must not post accounting.
 SELECT count(*) INTO ledger_count FROM public.ledger;
 result := public.rpc_update_damaged_supplier_return_v2(
   'accept-event-0001',case1,'accepted',3,NULL,NULL,NULL,'supplier accepted three units');
 IF result->>'status' <> 'accepted' OR (result->>'quantity')::numeric <> 3 THEN
   RAISE EXCEPTION 'Quantity-aware supplier acceptance failed: %',result;
 END IF;
 IF (SELECT count(*) FROM public.ledger) <> ledger_count
    OR (SELECT current_balance FROM public.contacts WHERE id=supplier) <> 0 THEN
   RAISE EXCEPTION 'Acceptance alone unexpectedly changed accounting';
 END IF;

 -- Fail closed for excess acceptance, unaccepted Credit Note quantity, refund before Credit Note, and rejection beyond remaining units.
 BEGIN
   PERFORM public.rpc_update_damaged_supplier_return_v2(
     'accept-over-quantity-01',case1,'accepted',2,NULL,NULL,NULL,'over accept');
   RAISE EXCEPTION 'Acceptance beyond dispatched quantity unexpectedly succeeded';
 EXCEPTION WHEN OTHERS THEN
   IF SQLERRM <> 'Accepted quantity exceeds undisposed dispatched quantity' THEN RAISE; END IF;
 END;
 BEGIN
   PERFORM public.rpc_update_damaged_supplier_return_v2(
     'credit-before-accepted-01',case1,'credit_note_confirmed',4,40,'CN-TOO-MANY',NULL,'too many units');
   RAISE EXCEPTION 'Credit Note for unaccepted quantity unexpectedly succeeded';
 EXCEPTION WHEN OTHERS THEN
   IF SQLERRM <> 'Credit Note quantity exceeds accepted quantity not yet credited' THEN RAISE; END IF;
 END;
 BEGIN
   PERFORM public.rpc_update_damaged_supplier_return_v2(
     'refund-before-credit-01',case1,'refund_recorded',NULL,1,'BANK-TOO-EARLY',bank,'refund too early');
   RAISE EXCEPTION 'Refund before confirmed Credit Note unexpectedly succeeded';
 EXCEPTION WHEN OTHERS THEN
   IF SQLERRM <> 'Refund exceeds confirmed, unconsumed Credit Note entitlement' THEN RAISE; END IF;
 END;
 BEGIN
   PERFORM public.rpc_update_damaged_supplier_return_v2(
     'reject-after-accept-01',case1,'rejected',2,NULL,'SUPPLIER-REJECT-AFTER-ACCEPT',NULL,'reject beyond unaccepted quantity');
   RAISE EXCEPTION 'Accepted return was unexpectedly rejected';
 EXCEPTION WHEN OTHERS THEN
   IF SQLERRM <> 'Supplier rejection quantity exceeds unaccepted dispatched quantity' THEN RAISE; END IF;
 END;
 result := public.rpc_update_damaged_supplier_return_v2(
   'reject-partial-case1',case1,'rejected',1,NULL,'SUPPLIER-REJECT-PARTIAL-001',NULL,'reject one remaining unit');
 IF result->>'status' <> 'rejected'
    OR (SELECT rejected_quantity FROM public.damaged_stock_supplier_returns WHERE id=case1) <> 1 THEN
   RAISE EXCEPTION 'Partial supplier rejection quantity was not recorded';
 END IF;

 -- Credit Note quantity and amount must be tied to accepted units.
 result := public.rpc_update_damaged_supplier_return_v2(
   'credit-event-0001',case1,'credit_note_confirmed',2,15,'CN-2026-001',NULL,'partial credit note');
 IF result->>'status' <> 'credit_note_confirmed' THEN
   RAISE EXCEPTION 'First partial Credit Note failed: %',result;
 END IF;
 credit_group := (result->>'ledger_entry_group_id')::uuid;
 IF credit_group IS NULL THEN RAISE EXCEPTION 'Confirmed Credit Note did not create a journal group'; END IF;
 IF NOT EXISTS (
   SELECT 1 FROM public.ledger
   WHERE company_id=c AND entry_group_id=credit_group AND account_code='2100' AND debit=15 AND credit=0
 ) OR NOT EXISTS (
   SELECT 1 FROM public.ledger
   WHERE company_id=c AND entry_group_id=credit_group AND account_code='5100' AND debit=5 AND credit=0
 ) OR NOT EXISTS (
   SELECT 1 FROM public.ledger
   WHERE company_id=c AND entry_group_id=credit_group AND account_code='5200' AND debit=4 AND credit=0
 ) OR NOT EXISTS (
   SELECT 1 FROM public.ledger
   WHERE company_id=c AND entry_group_id=credit_group AND account_code='1200' AND debit=0 AND credit=24
 ) THEN
   RAISE EXCEPTION 'Credit Note journal does not follow the approved 2100/5100/5200/1200 formula';
 END IF;
 IF (SELECT coalesce(sum(debit),0)-coalesce(sum(credit),0) FROM public.ledger
     WHERE company_id=c AND entry_group_id=credit_group) <> 0 THEN
   RAISE EXCEPTION 'Confirmed Credit Note journal is not balanced';
 END IF;
 IF (SELECT current_balance FROM public.contacts WHERE id=supplier) <> -15 THEN
   RAISE EXCEPTION 'Supplier AP balance did not change by confirmed Credit Note amount only';
 END IF;

 -- Over-crediting a quantity must fail closed and create no event/journal.
 ledger_count := (SELECT count(*) FROM public.ledger);
 BEGIN
   PERFORM public.rpc_update_damaged_supplier_return_v2(
     'credit-over-amount-01',case1,'credit_note_confirmed',1,11,'CN-INVALID',NULL,'over credit');
   RAISE EXCEPTION 'Over-crediting a supplier unit cost unexpectedly succeeded';
 EXCEPTION WHEN OTHERS THEN
   IF SQLERRM NOT LIKE 'Credit Note amount or cost allocation is ambiguous%' THEN RAISE; END IF;
 END;
 IF (SELECT count(*) FROM public.ledger) <> ledger_count THEN
   RAISE EXCEPTION 'Rejected ambiguous Credit Note changed the ledger';
 END IF;

 -- A second partial Credit Note can consume only the remaining accepted quantity.
 result := public.rpc_update_damaged_supplier_return_v2(
   'credit-event-0002',case1,'credit_note_confirmed',1,8,'CN-2026-002',NULL,'second partial credit note');
 IF result->>'status' <> 'credit_note_confirmed' THEN
   RAISE EXCEPTION 'Second partial Credit Note failed: %',result;
 END IF;
 IF (SELECT accepted_quantity FROM public.damaged_stock_supplier_returns WHERE id=case1) <> 3
    OR (SELECT credit_note_quantity FROM public.damaged_stock_supplier_returns WHERE id=case1) <> 3
    OR (SELECT accounted_quantity FROM public.damaged_stock_supplier_returns WHERE id=case1) <> 3
    OR (SELECT credit_note_amount FROM public.damaged_stock_supplier_returns WHERE id=case1) <> 23 THEN
   RAISE EXCEPTION 'Accepted/Credit Note quantity and amount allocations are inconsistent';
 END IF;
 IF (SELECT current_balance FROM public.contacts WHERE id=supplier) <> -23 THEN
   RAISE EXCEPTION 'Sequential Credit Notes did not update AP by confirmed amounts';
 END IF;

 -- Refund and offset are capped by confirmed Credit Note entitlement only.
 result := public.rpc_update_damaged_supplier_return_v2(
   'refund-event-0001',case1,'refund_recorded',NULL,5,'BANK-REF-001',bank,'partial refund');
 IF result->>'status' <> 'partially_settled' THEN
   RAISE EXCEPTION 'Credit Note refund failed: %',result;
 END IF;
 IF (SELECT current_balance FROM public.bank_accounts WHERE id=bank) <> 1005
    OR (SELECT current_balance FROM public.contacts WHERE id=supplier) <> -18 THEN
   RAISE EXCEPTION 'Refund bank/AP subledger updates are incorrect';
 END IF;

 UPDATE public.contacts SET current_balance=current_balance+100 WHERE id=supplier;
 BEGIN
   PERFORM public.rpc_update_damaged_supplier_return_v2(
     'offset-over-limit-01',case1,'offset_recorded',NULL,19,'PO-OFFSET-INVALID',NULL,'over limit');
   RAISE EXCEPTION 'AP offset beyond remaining Credit Note entitlement unexpectedly succeeded';
 EXCEPTION WHEN OTHERS THEN
   IF SQLERRM NOT LIKE 'Offset exceeds confirmed, unconsumed Credit Note entitlement%' THEN RAISE; END IF;
 END;
 result := public.rpc_update_damaged_supplier_return_v2(
   'offset-event-0001',case1,'offset_recorded',NULL,18,'PO-OFFSET-001',NULL,'settle remaining credit');
 IF result->>'status' <> 'settled' THEN RAISE EXCEPTION 'Credit Note offset failed: %',result; END IF;
 IF (SELECT current_balance FROM public.contacts WHERE id=supplier) <> 82 THEN
   RAISE EXCEPTION 'AP offset unexpectedly changed supplier balance a second time';
 END IF;

 -- Idempotent replay must not duplicate refund journal or balances.
 result := public.rpc_update_damaged_supplier_return_v2(
   'refund-event-0001',case1,'refund_recorded',NULL,5,'BANK-REF-001',bank,'partial refund');
 IF coalesce((result->>'idempotent_replay')::boolean,false) IS NOT TRUE THEN
   RAISE EXCEPTION 'Refund replay was not recognized as idempotent';
 END IF;
 IF (SELECT current_balance FROM public.bank_accounts WHERE id=bank) <> 1005
    OR (SELECT current_balance FROM public.contacts WHERE id=supplier) <> 82 THEN
   RAISE EXCEPTION 'Refund replay duplicated bank or AP balance';
 END IF;

 -- A supplier rejection does not restore quarantine or reverse a dispatch journal.
 result := public.rpc_return_damaged_stock_to_supplier(
   'source-return-0002',damage2,2,'rejected return');
 disposition2 := (result->>'disposition_id')::uuid;
 SELECT id INTO case2 FROM public.damaged_stock_supplier_returns
 WHERE company_id=c AND disposition_id=disposition2;
 IF case2 IS NULL THEN RAISE EXCEPTION 'Second Supplier Return case was not created'; END IF;
 BEGIN
   PERFORM public.rpc_update_damaged_supplier_return_v2(
     'receipt-before-reject-01',case2,'physical_return_received',1,NULL,'RECEIPT-TOO-EARLY',NULL,'early receipt');
   RAISE EXCEPTION 'Physical receipt before supplier rejection unexpectedly succeeded';
 EXCEPTION WHEN OTHERS THEN
   IF SQLERRM <> 'Physical receipt quantity exceeds supplier-rejected quantity not yet received' THEN RAISE; END IF;
 END;
 ledger_count := (SELECT count(*) FROM public.ledger);
 result := public.rpc_update_damaged_supplier_return_v2(
   'reject-event-0001',case2,'rejected',2,NULL,'SUPPLIER-REJECT-001',NULL,'supplier rejected return');
 IF result->>'status' <> 'rejected' THEN RAISE EXCEPTION 'Supplier rejection failed: %',result; END IF;
 IF (SELECT qty_remaining FROM public.damaged_stock WHERE id=damage2) <> 1
    OR (SELECT disposition FROM public.damaged_stock WHERE id=damage2) <> 'partially_disposed' THEN
   RAISE EXCEPTION 'Supplier rejection incorrectly restored quarantine before physical receipt';
 END IF;
 IF (SELECT count(*) FROM public.ledger) <> ledger_count
    OR (SELECT current_balance FROM public.contacts WHERE id=supplier) <> 82 THEN
   RAISE EXCEPTION 'Supplier rejection unexpectedly reversed accounting';
 END IF;

 -- Only evidenced physical receipt restores quarantine, and partial receipts are supported.
 result := public.rpc_update_damaged_supplier_return_v2(
   'receipt-event-0001',case2,'physical_return_received',1,NULL,'SUPPLIER-RECEIPT-001',NULL,'first unit physically received');
 IF result->>'status' <> 'rejected_return_received' THEN
   RAISE EXCEPTION 'Physical return receipt event failed: %',result;
 END IF;
 IF (SELECT qty_remaining FROM public.damaged_stock WHERE id=damage2) <> 2 THEN
   RAISE EXCEPTION 'Partial physical receipt did not restore exactly one unit';
 END IF;
 result := public.rpc_update_damaged_supplier_return_v2(
   'receipt-event-0002',case2,'physical_return_received',1,NULL,'SUPPLIER-RECEIPT-002',NULL,'second unit physically received');
 IF (SELECT qty_remaining FROM public.damaged_stock WHERE id=damage2) <> 3
    OR (SELECT physical_return_received_quantity FROM public.damaged_stock_supplier_returns WHERE id=case2) <> 2 THEN
   RAISE EXCEPTION 'Second physical receipt did not restore the exact remaining dispatched quantity';
 END IF;

 -- Both dispatched units were physically received, while the original one-unit
 -- undispatched balance remains quarantined; the source is therefore partial, pending, and dispatchable.
 IF (SELECT disposition FROM public.damaged_stock WHERE id=damage2) <> 'partially_disposed'
    OR (SELECT status FROM public.damaged_stock WHERE id=damage2) <> 'pending'
    OR (SELECT qty_remaining FROM public.damaged_stock WHERE id=damage2) <> 3
    OR (SELECT qty FROM public.damaged_stock WHERE id=damage2) <> 5 THEN
   RAISE EXCEPTION 'Physical return state mismatch: disposition=%, status=%, qty_remaining=%, qty=%',
     (SELECT disposition FROM public.damaged_stock WHERE id=damage2),
     (SELECT status FROM public.damaged_stock WHERE id=damage2),
     (SELECT qty_remaining FROM public.damaged_stock WHERE id=damage2),
     (SELECT qty FROM public.damaged_stock WHERE id=damage2);
 END IF;
 result := public.rpc_return_damaged_stock_to_supplier(
   'source-return-after-receipt-0001',damage2,1,'redispatch after evidenced physical return');
 IF coalesce((result->>'success')::boolean,false) IS NOT TRUE
    OR (SELECT qty_remaining FROM public.damaged_stock WHERE id=damage2) <> 2 THEN
   RAISE EXCEPTION 'Physically returned quarantine stock could not be dispatched again';
 END IF;
 IF (SELECT count(*) FROM public.damaged_stock_supplier_returns
     WHERE disposition_id=(result->>'disposition_id')::uuid) <> 1 THEN
   RAISE EXCEPTION 'Redispatch did not create exactly one new Supplier Return case';
 END IF;
 IF (SELECT count(*) FROM public.ledger) <> ledger_count THEN
   RAISE EXCEPTION 'Physical receipt unexpectedly posted an accounting journal';
 END IF;
 result := public.rpc_update_damaged_supplier_return_v2(
   'receipt-partial-case1',case1,'physical_return_received',1,NULL,'SUPPLIER-RECEIPT-PARTIAL-001',NULL,'receive the rejected balance');
 IF (SELECT physical_return_received_quantity FROM public.damaged_stock_supplier_returns WHERE id=case1) <> 1
    OR (SELECT qty_remaining FROM public.damaged_stock WHERE id=damage1) <> 3 THEN
   RAISE EXCEPTION 'Partial rejected quantity was not physically received into quarantine';
 END IF;

 -- Tenant isolation: another company's Owner cannot mutate this case.
 UPDATE public.profiles SET role='owner',permissions=NULL
 WHERE auth_user_id='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'
   AND company_id='ffffffff-ffff-4fff-8fff-ffffffffffff';
 PERFORM set_config('test.user_id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1',true);
 BEGIN
   PERFORM public.rpc_update_damaged_supplier_return_v2(
     'cross-tenant-0001',case1,'accepted',1,NULL,NULL,NULL,'cross tenant');
   RAISE EXCEPTION 'Cross-company Supplier Return update unexpectedly succeeded';
 EXCEPTION WHEN OTHERS THEN
   IF SQLERRM NOT LIKE 'Supplier Return case not found%' THEN RAISE; END IF;
 END;
 PERFORM set_config('test.user_id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',true);

 -- A contact converted from Supplier to Customer after dispatch must not receive
 -- Supplier AP Credit Note / refund / offset mutations.
 result := public.rpc_return_damaged_stock_to_supplier(
   'supplier-type-guard-dispatch-0001',damage2,1,'contact-type guard test');
 disposition3 := (result->>'disposition_id')::uuid;
 SELECT id INTO case3 FROM public.damaged_stock_supplier_returns
 WHERE company_id=c AND disposition_id=disposition3;
 IF case3 IS NULL THEN RAISE EXCEPTION 'Supplier type guard fixture case was not created'; END IF;
 PERFORM public.rpc_update_damaged_supplier_return_v2(
   'supplier-type-guard-accept-0001',case3,'accepted',1,NULL,NULL,NULL,'accept before contact type change');
 UPDATE public.contacts SET contact_type='customer' WHERE id=supplier AND company_id=c;
 ledger_count := (SELECT count(*) FROM public.ledger);
 supplier_type_denied := false;
 BEGIN
   PERFORM public.rpc_update_damaged_supplier_return_v2(
     'supplier-type-guard-credit-0001',case3,'credit_note_confirmed',1,10,'CN-TYPE-GUARD-001',NULL,'must reject changed contact type');
   RAISE EXCEPTION 'Supplier Credit Note unexpectedly posted to a Customer contact';
 EXCEPTION WHEN OTHERS THEN
   IF SQLERRM NOT LIKE 'Supplier not found%' THEN RAISE; END IF;
   supplier_type_denied := true;
 END;
 UPDATE public.contacts SET contact_type='supplier' WHERE id=supplier AND company_id=c;
 IF NOT supplier_type_denied
    OR (SELECT count(*) FROM public.ledger) <> ledger_count
    OR (SELECT current_balance FROM public.contacts WHERE id=supplier AND company_id=c) <> 82 THEN
   RAISE EXCEPTION 'Changed supplier contact type was not rejected without accounting side effects';
 END IF;

 -- Repeated partial Credit Notes must allocate rounded costs cumulatively.
 -- With 10.005 / 12.005 unit costs, two independently rounded one-unit
 -- postings would overstate the two-unit totals by one cent each.
 INSERT INTO public.damaged_stock(
   id,company_id,supplier_id,source_grn_id,source_grn_item_id,qty,qty_remaining,
   unit_cost,landed_unit_cost,status,disposition
 ) VALUES (
   rounding_damage,c,supplier,
   '33333333-3333-4333-8333-333333333334',
   '33333333-3333-4333-8333-333333333335',
   2,2,10.005,12.005,'pending','quarantine'
 );
 rounding_balance_before := (SELECT current_balance FROM public.contacts WHERE id=supplier);
 result := public.rpc_return_damaged_stock_to_supplier(
   'rounding-dispatch-0001',rounding_damage,2,'rounding regression');
 rounding_disposition := (result->>'disposition_id')::uuid;
 SELECT id INTO rounding_case FROM public.damaged_stock_supplier_returns
 WHERE company_id=c AND disposition_id=rounding_disposition;
 PERFORM public.rpc_update_damaged_supplier_return_v2(
   'rounding-accept-0001',rounding_case,'accepted',2,NULL,NULL,NULL,'accept two rounding units');
 result := public.rpc_update_damaged_supplier_return_v2(
   'rounding-credit-0001',rounding_case,'credit_note_confirmed',1,10.01,'CN-ROUND-001',NULL,'first partial credit');
 IF (SELECT debit FROM public.ledger WHERE entry_group_id=(result->>'ledger_entry_group_id')::uuid AND account_code='2100') <> 10.01
    OR (SELECT credit FROM public.ledger WHERE entry_group_id=(result->>'ledger_entry_group_id')::uuid AND account_code='1200') <> 12.01 THEN
   RAISE EXCEPTION 'First partial Credit Note rounded allocation is incorrect';
 END IF;
 result := public.rpc_update_damaged_supplier_return_v2(
   'rounding-credit-0002',rounding_case,'credit_note_confirmed',1,10.00,'CN-ROUND-002',NULL,'second partial credit');
 IF (SELECT debit FROM public.ledger WHERE entry_group_id=(result->>'ledger_entry_group_id')::uuid AND account_code='2100') <> 10.00
    OR (SELECT debit FROM public.ledger WHERE entry_group_id=(result->>'ledger_entry_group_id')::uuid AND account_code='5200') <> 2.00
    OR (SELECT credit FROM public.ledger WHERE entry_group_id=(result->>'ledger_entry_group_id')::uuid AND account_code='1200') <> 12.00 THEN
   RAISE EXCEPTION 'Second partial Credit Note did not use cumulative rounded-cost delta';
 END IF;
 IF (SELECT coalesce(sum(debit),0) FROM public.ledger
     WHERE ref_id=rounding_disposition AND account_code='2100') <> 20.01
    OR (SELECT coalesce(sum(debit),0) FROM public.ledger
        WHERE ref_id=rounding_disposition AND account_code='5200') <> 4.00
    OR (SELECT coalesce(sum(credit),0) FROM public.ledger
        WHERE ref_id=rounding_disposition AND account_code='1200') <> 24.01
    OR (SELECT coalesce(sum(debit),0)-coalesce(sum(credit),0) FROM public.ledger
        WHERE ref_id=rounding_disposition) <> 0
    OR (SELECT current_balance FROM public.contacts WHERE id=supplier)
       <> rounding_balance_before-20.01 THEN
   RAISE EXCEPTION 'Cumulative partial Credit Note amounts do not reconcile to total rounded GRN cost basis';
 END IF;

 -- Dispatch source contract: no direct ledger or supplier subledger writes.
 IF lower(pg_get_functiondef('public.rpc_return_damaged_stock_to_supplier(text,uuid,numeric,text)'::regprocedure))
      LIKE '%insert into public.ledger%'
    OR lower(pg_get_functiondef('public.rpc_return_damaged_stock_to_supplier(text,uuid,numeric,text)'::regprocedure))
      LIKE '%update public.contacts%' THEN
   RAISE EXCEPTION 'Dispatch RPC contains forbidden accounting side effects';
 END IF;

 IF NOT has_table_privilege('authenticated','public.damaged_stock_supplier_returns','SELECT')
    OR has_table_privilege('authenticated','public.damaged_stock_supplier_returns','INSERT')
    OR has_table_privilege('authenticated','public.damaged_stock_supplier_returns','UPDATE')
    OR has_table_privilege('authenticated','public.damaged_stock_supplier_returns','DELETE') THEN
   RAISE EXCEPTION 'Supplier Return case table is not browser read-only';
 END IF;
 IF has_function_privilege('authenticated',
      'public.rpc_update_damaged_supplier_return_v1(text,uuid,text,numeric,text,uuid,text)'::regprocedure,'EXECUTE')
    OR has_function_privilege('anon',
      'public.rpc_update_damaged_supplier_return_v2(text,uuid,text,numeric,numeric,text,uuid,text)'::regprocedure,'EXECUTE')
    OR NOT has_function_privilege('authenticated',
      'public.rpc_update_damaged_supplier_return_v2(text,uuid,text,numeric,numeric,text,uuid,text)'::regprocedure,'EXECUTE') THEN
   RAISE EXCEPTION 'Supplier Return settlement RPC grants are incorrect';
 END IF;
 IF NOT EXISTS (
   SELECT 1 FROM pg_policies
   WHERE schemaname='public' AND tablename='damaged_stock_supplier_returns'
     AND policyname='damaged_stock_supplier_returns_company_read'
     AND qual ILIKE '%fn_has_manual_permission%'
 ) OR NOT EXISTS (
   SELECT 1 FROM pg_policies
   WHERE schemaname='public' AND tablename='damaged_stock_supplier_return_events'
     AND policyname='damaged_stock_supplier_return_events_company_read'
     AND qual ILIKE '%fn_has_manual_permission%'
 ) THEN
   RAISE EXCEPTION 'Supplier Return case/event read policies do not enforce damage-module permission';
 END IF;

 RAISE NOTICE 'PASS: transit-only dispatch, quantity-aware acceptance, approved Credit Note journal, capped refund/offset, rejection without reversal, evidenced physical receipt, idempotency, tenant boundary, and legacy immutability';
END
$test$;
