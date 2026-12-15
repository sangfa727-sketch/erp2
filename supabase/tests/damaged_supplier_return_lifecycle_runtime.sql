\set ON_ERROR_STOP on
-- Disposable PostgreSQL runtime coverage. Never run against Production.
\ir damaged_supplier_return_lifecycle_fixture.sql
\ir ../migrations/20261215150000_damaged_supplier_return_lifecycle.sql

INSERT INTO public.profiles(id,auth_user_id,company_id,is_active,is_deleted)
VALUES ('cccccccc-cccc-4ccc-8ccc-cccccccccccd','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1','ffffffff-ffff-4fff-8fff-ffffffffffff',true,false);
INSERT INTO public.bank_accounts(id,company_id,current_balance)
VALUES ('eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',1000);
SELECT set_config('test.user_id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',false);

DO $test$
DECLARE
 c uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
 legacy_case uuid := '99999999-9999-4999-8999-999999999996';
 supplier uuid := 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
 bank uuid := 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
 actor uuid := 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
 damage1 uuid := '11111111-1111-4111-8111-111111111111';
 damage2 uuid := '22222222-2222-4222-8222-222222222222';
 disposition1 uuid := '33333333-3333-4333-8333-333333333333';
 disposition2 uuid := '44444444-4444-4444-8444-444444444444';
 group1 uuid := '55555555-5555-4555-8555-555555555555';
 group2 uuid := '66666666-6666-4666-8666-666666666666';
 case1 uuid;
 case2 uuid;
 result jsonb;
 balance numeric;
 permission_denied boolean := false;
BEGIN
 SELECT id INTO legacy_case FROM public.damaged_stock_supplier_returns
 WHERE company_id=c AND disposition_id='99999999-9999-4999-8999-999999999998';
 IF legacy_case IS NULL OR (SELECT status FROM public.damaged_stock_supplier_returns WHERE id=legacy_case) <> 'legacy_review' THEN
   RAISE EXCEPTION 'Historical Supplier Return was not isolated for manual review';
 END IF;

 -- Same-tenant Staff without damaged_stock permission must be denied by the fixture guard.
 PERFORM set_config('test.user_id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbc',true);
 BEGIN
   PERFORM public.rpc_update_damaged_supplier_return_v1(
     'permission-denied-01',legacy_case,'accepted',NULL,NULL,NULL,'unauthorized staff');
 EXCEPTION WHEN OTHERS THEN
   IF SQLERRM <> 'Permission denied' THEN RAISE; END IF;
   permission_denied := true;
 END;
 IF NOT permission_denied THEN
   RAISE EXCEPTION 'Staff without damaged_stock permission unexpectedly mutated a Supplier Return';
 END IF;
 PERFORM set_config('test.user_id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',true);

 INSERT INTO public.damaged_stock(id,company_id,supplier_id,source_grn_id,qty,qty_remaining,status,disposition)
 VALUES
 (damage1,c,supplier,'77777777-7777-4777-8777-777777777777',10,6,'pending','partially_disposed'),
 (damage2,c,supplier,'88888888-8888-4888-8888-888888888888',5,3,'pending','partially_disposed');

 -- Simulate the existing atomic Supplier Return posting (Dr AP + freight / Cr inventory).
 UPDATE public.contacts SET current_balance=current_balance-40 WHERE id=supplier;
 INSERT INTO public.damaged_stock_dispositions(
   id,company_id,damaged_stock_id,action,quantity,supplier_amount,freight_loss_amount,
   ledger_entry_group_id,idempotency_key,request_hash,note,created_by
 ) VALUES (
   disposition1,c,damage1,'supplier_return',4,40,8,group1,'source-return-0001',
   'source-hash-1','return shipment',actor
 );
 INSERT INTO public.ledger(company_id,account_code,debit,credit,ref_id,entry_group_id,description)
 VALUES
 (c,'2100',40,0,disposition1,group1,'supplier return AP'),
 (c,'5200',8,0,disposition1,group1,'freight loss'),
 (c,'1200',0,48,disposition1,group1,'inventory return');

 SELECT id INTO case1 FROM public.damaged_stock_supplier_returns
 WHERE company_id=c AND disposition_id=disposition1;
 IF case1 IS NULL THEN RAISE EXCEPTION 'Supplier Return case was not created by disposition trigger'; END IF;

 result := public.rpc_update_damaged_supplier_return_v1(
   'accept-event-0001',case1,'accepted',NULL,NULL,NULL,'supplier accepted');
 IF result->>'status' <> 'accepted' THEN RAISE EXCEPTION 'Supplier acceptance state failed: %',result; END IF;

 result := public.rpc_update_damaged_supplier_return_v1(
   'refund-event-0001',case1,'refund_recorded',10,'BANK-REF-001',bank,'direct partial refund');
 IF result->>'status' <> 'partially_refunded' THEN RAISE EXCEPTION 'Direct partial refund state failed: %',result; END IF;
 IF (SELECT current_balance FROM public.bank_accounts WHERE id=bank) <> 1010 THEN
   RAISE EXCEPTION 'Refund did not increase the selected bank balance exactly once';
 END IF;
 IF (SELECT current_balance FROM public.contacts WHERE id=supplier) <> -30 THEN
   RAISE EXCEPTION 'Refund did not restore supplier subledger balance exactly once';
 END IF;

 -- The later GRN creates a payable of 100; the prior supplier credit leaves 70 payable.
 UPDATE public.contacts SET current_balance=current_balance+100 WHERE id=supplier;
 result := public.rpc_update_damaged_supplier_return_v1(
   'credit-event-0001',case1,'credit_note_confirmed',20,'CN-2026-001',NULL,'first partial credit note after direct refund');
 IF result->>'status' <> 'credit_note_confirmed' THEN RAISE EXCEPTION 'Credit Note after direct refund failed: %',result; END IF;

 result := public.rpc_update_damaged_supplier_return_v1(
   'refund-event-0002',case1,'refund_recorded',5,'BANK-REF-002',bank,'refund against credit note');
 IF result->>'status' <> 'credit_note_confirmed' THEN RAISE EXCEPTION 'Partial credit-note refund state failed: %',result; END IF;

 result := public.rpc_update_damaged_supplier_return_v1(
   'offset-event-0001',case1,'offset_recorded',15,'PO-OFFSET-001',NULL,'offset first credit note');
 IF result->>'status' <> 'partially_settled' THEN RAISE EXCEPTION 'First credit-note offset failed: %',result; END IF;

 result := public.rpc_update_damaged_supplier_return_v1(
   'credit-event-0002',case1,'credit_note_confirmed',10,'CN-2026-002',NULL,'second partial credit note');
 IF result->>'status' <> 'credit_note_confirmed' THEN RAISE EXCEPTION 'Sequential partial credit note failed: %',result; END IF;

 result := public.rpc_update_damaged_supplier_return_v1(
   'refund-event-0003',case1,'refund_recorded',5,'BANK-REF-003',bank,'second partial credit-note refund');
 IF result->>'status' <> 'credit_note_confirmed' THEN RAISE EXCEPTION 'Second partial refund failed: %',result; END IF;

 result := public.rpc_update_damaged_supplier_return_v1(
   'offset-event-0002',case1,'offset_recorded',5,'PO-OFFSET-002',NULL,'offset remaining credit note');
 IF result->>'status' <> 'settled' THEN RAISE EXCEPTION 'Mixed refund/offset settlement failed: %',result; END IF;

 -- The offset action is a reconciliation marker only; the source GRN already posted the payable.
 result := public.rpc_update_damaged_supplier_return_v1(
   'refund-event-0001',case1,'refund_recorded',10,'BANK-REF-001',bank,'direct partial refund');
 IF coalesce((result->>'idempotent_replay')::boolean,false) IS NOT TRUE THEN
   RAISE EXCEPTION 'Refund replay was not recognized as idempotent';
 END IF;
 IF (SELECT current_balance FROM public.bank_accounts WHERE id=bank) <> 1020 THEN
   RAISE EXCEPTION 'Refund replay duplicated bank balance';
 END IF;
 IF (SELECT current_balance FROM public.contacts WHERE id=supplier) <> 80 THEN
   RAISE EXCEPTION 'Supplier balance changed during offset confirmation';
 END IF;

 -- A return rejected by the supplier must reverse its original journal and restore quarantine.
 UPDATE public.contacts SET current_balance=current_balance-20 WHERE id=supplier;
 INSERT INTO public.damaged_stock_dispositions(
   id,company_id,damaged_stock_id,action,quantity,supplier_amount,freight_loss_amount,
   ledger_entry_group_id,idempotency_key,request_hash,note,created_by
 ) VALUES (
   disposition2,c,damage2,'supplier_return',2,20,4,group2,'source-return-0002',
   'source-hash-2','rejected return',actor
 );
 INSERT INTO public.ledger(company_id,account_code,debit,credit,ref_id,entry_group_id,description)
 VALUES
 (c,'2100',20,0,disposition2,group2,'supplier return AP'),
 (c,'5200',4,0,disposition2,group2,'freight loss'),
 (c,'1200',0,24,disposition2,group2,'inventory return');
 SELECT id INTO case2 FROM public.damaged_stock_supplier_returns
 WHERE company_id=c AND disposition_id=disposition2;

 result := public.rpc_update_damaged_supplier_return_v1(
   'reject-event-0001',case2,'rejected',NULL,'SUPPLIER-REJECT-001',NULL,'supplier rejected physical return');
 IF result->>'status' <> 'rejected' THEN RAISE EXCEPTION 'Supplier rejection state failed: %',result; END IF;
 IF (SELECT qty_remaining FROM public.damaged_stock WHERE id=damage2) <> 5
    OR (SELECT disposition FROM public.damaged_stock WHERE id=damage2) <> 'quarantine' THEN
   RAISE EXCEPTION 'Rejected return did not restore the original quarantine quantity';
 END IF;
 IF (SELECT current_balance FROM public.contacts WHERE id=supplier) <> 80 THEN
   RAISE EXCEPTION 'Rejected return did not reverse supplier subledger amount';
 END IF;
 IF NOT EXISTS (
   SELECT 1 FROM public.ledger
   WHERE company_id=c AND reversal_of_entry_group_id=group2
     AND abs(debit-credit)>0
 ) THEN
   RAISE EXCEPTION 'Rejected return did not create a linked reversal journal';
 END IF;

 -- Tenant isolation: an Owner in another company passes module permission but cannot see/mutate this case.
 UPDATE public.profiles SET role='owner',permissions=NULL
 WHERE auth_user_id='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'
   AND company_id='ffffffff-ffff-4fff-8fff-ffffffffffff';
 PERFORM set_config('test.user_id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1',true);
 BEGIN
   PERFORM public.rpc_update_damaged_supplier_return_v1(
     'cross-tenant-0001',case1,'accepted',NULL,NULL,NULL,'cross tenant');
   RAISE EXCEPTION 'Cross-company Supplier Return update unexpectedly succeeded';
 EXCEPTION WHEN OTHERS THEN
   IF SQLERRM NOT LIKE 'Supplier Return case not found%' THEN RAISE; END IF;
 END;
 PERFORM set_config('test.user_id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',true);

 IF NOT has_table_privilege('authenticated','public.damaged_stock_supplier_returns','SELECT')
    OR has_table_privilege('authenticated','public.damaged_stock_supplier_returns','INSERT')
    OR has_table_privilege('authenticated','public.damaged_stock_supplier_returns','UPDATE')
    OR has_table_privilege('authenticated','public.damaged_stock_supplier_returns','DELETE') THEN
   RAISE EXCEPTION 'Supplier Return case table is not browser read-only';
 END IF;
 IF has_function_privilege('anon',
      'public.rpc_update_damaged_supplier_return_v1(text,uuid,text,numeric,text,uuid,text)'::regprocedure,'EXECUTE')
    OR NOT has_function_privilege('authenticated',
      'public.rpc_update_damaged_supplier_return_v1(text,uuid,text,numeric,text,uuid,text)'::regprocedure,'EXECUTE') THEN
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

 RAISE NOTICE 'PASS: supplier return case creation, acceptance, partial credit note, refund, offset, idempotency, rejection reversal, quarantine restore, and tenant boundary';
END
$test$;
