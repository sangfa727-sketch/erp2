\set ON_ERROR_STOP on
\i supabase/tests/shipment_cost_fx_snapshot_fixture.sql

ALTER TABLE public.contacts
  ADD COLUMN IF NOT EXISTS contact_name text NOT NULL DEFAULT 'Supplier',
  ADD COLUMN current_balance numeric NOT NULL DEFAULT 0;
ALTER TABLE public.products ADD COLUMN IF NOT EXISTS name text NOT NULL DEFAULT 'Product';
ALTER TABLE public.bank_accounts
  ADD COLUMN current_balance numeric NOT NULL DEFAULT 0,
  ADD COLUMN opening_balance numeric NOT NULL DEFAULT 0;

CREATE TABLE public.chart_of_accounts(
  code text PRIMARY KEY,name text NOT NULL,account_type text NOT NULL
);
CREATE TABLE public.company_chart_of_accounts(
  company_id uuid NOT NULL REFERENCES public.companies(id),
  code text NOT NULL REFERENCES public.chart_of_accounts(code),
  name text NOT NULL,account_type text NOT NULL,is_active boolean NOT NULL DEFAULT true,
  PRIMARY KEY(company_id,code)
);
CREATE TABLE public.ledger(
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  company_id uuid NOT NULL,account_code text NOT NULL,
  debit numeric NOT NULL DEFAULT 0,credit numeric NOT NULL DEFAULT 0,
  entry_group_id uuid NOT NULL,reversal_of_entry_group_id uuid,ref_id uuid,
  description text,created_at timestamptz NOT NULL DEFAULT now(),bank_account_id uuid
);
CREATE TABLE public.company_accounting_period_locks(
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),company_id uuid NOT NULL,
  period_start date NOT NULL,period_end date NOT NULL,reason text NOT NULL,
  is_locked boolean NOT NULL DEFAULT true
);
CREATE OR REPLACE FUNCTION public.fn_company_accounting_date(p_company_id uuid,p_at timestamptz DEFAULT NULL)
RETURNS date LANGUAGE sql STABLE SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
  SELECT ((coalesce(p_at,now()) AT TIME ZONE c.accounting_timezone)::date)
  FROM public.companies c WHERE c.id=p_company_id
$fn$;
CREATE OR REPLACE FUNCTION public.fn_assert_accounting_period_open_date(p_company_id uuid,p_date date)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
BEGIN
  IF p_company_id IS NULL OR p_date IS NULL THEN
    RAISE EXCEPTION 'Company and accounting date are required' USING ERRCODE='22023';
  END IF;
  PERFORM 1 FROM public.companies WHERE id=p_company_id FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Company does not exist' USING ERRCODE='23503'; END IF;
  IF EXISTS(SELECT 1 FROM public.company_accounting_period_locks
    WHERE company_id=p_company_id AND is_locked AND p_date BETWEEN period_start AND period_end) THEN
    RAISE EXCEPTION 'Accounting period is locked for the selected transaction date' USING ERRCODE='55000';
  END IF;
END
$fn$;

\i supabase/migrations/20261219180000_shipment_cost_payable_foundation.sql
\i supabase/migrations/20261219210000_multi_currency_fx_foundation.sql
\i supabase/migrations/20261219230000_fx_conversion_snapshot_engine.sql
\i supabase/migrations/20261219240000_shipment_cost_fx_snapshot_integration.sql
\i supabase/migrations/20261219250000_shipment_cost_approval_lifecycle.sql
\i supabase/migrations/20261220200000_shipment_cost_ap_payable_lifecycle.sql
\i supabase/migrations/20270101010000_shipment_cost_auth_profile_actor_guard.sql
\i supabase/migrations/20261220210000_shipment_cost_ap_reconciliation_read_model.sql
\i supabase/migrations/20261220220000_foreign_currency_shipment_cost_ap_recognition.sql

INSERT INTO public.chart_of_accounts(code,name,account_type) VALUES
 ('5200','Operating Expenses','Expense'),('2100','Accounts Payable','Liability'),('1001','Cash and Bank','Asset');

DO $coa_fidelity$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.chart_of_accounts
    WHERE code='5200' AND name='Operating Expenses' AND account_type='Expense'
  ) THEN
    RAISE EXCEPTION 'Global runtime COA fixture must match Production 5200 Operating Expenses / Expense';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.company_chart_of_accounts
    WHERE code='5200' AND (name='Freight Clearing' OR account_type<>'Expense')
  ) THEN
    RAISE EXCEPTION 'Operating expense account 5200 was incorrectly modeled as Freight Clearing';
  END IF;
END
$coa_fidelity$;

CREATE TABLE public.shipment_cost_ap_concurrency_fixture(
  company_id uuid NOT NULL,cost_line_id uuid NOT NULL,user_id uuid NOT NULL
);

DO $lifecycle$
DECLARE
 c uuid:='10000000-0000-4000-8000-000000000001';
 owner_id uuid:='20000000-0000-4000-8000-000000000001';
 creator_id uuid:='20000000-0000-4000-8000-000000000002';
 reviewer_id uuid:='20000000-0000-4000-8000-000000000003';
 owner_auth_id uuid:='21000000-0000-4000-8000-000000000001';
 creator_auth_id uuid:='21000000-0000-4000-8000-000000000002';
 reviewer_auth_id uuid:='21000000-0000-4000-8000-000000000003';
 supplier_id uuid:='50000000-0000-4000-8000-000000000001';
 bank_id uuid:='60000000-0000-4000-8000-000000000001';
 trip_id uuid:='30000000-0000-4000-8000-000000000001';
 result jsonb; replay jsonb; cost_id uuid; v_payable_id uuid; settlement_id uuid;
 no_supplier_cost uuid; unapproved_cost uuid; locked_cost uuid; concurrent_cost uuid; capitalizable_cost uuid;
 rate_id uuid; foreign_cost uuid; bad boolean; n integer; group_id uuid;
BEGIN
 INSERT INTO public.companies(id,accounting_timezone) VALUES(c,'Asia/Yangon');
 INSERT INTO public.profiles(id,company_id,auth_user_id,role) VALUES
  (owner_id,c,owner_auth_id::text,'owner'),
  (creator_id,c,creator_auth_id::text,'finance'),
  (reviewer_id,c,reviewer_auth_id::text,'finance');
 INSERT INTO public.contacts(id,company_id,contact_type,is_deleted,contact_name,current_balance)
 VALUES(supplier_id,c,'supplier',false,'Carrier One',0);
 INSERT INTO public.bank_accounts(id,company_id,is_active,is_deleted,current_balance,opening_balance)
 VALUES(bank_id,c,true,false,1000,1000);
 INSERT INTO public.company_chart_of_accounts(company_id,code,name,account_type,is_active)
 SELECT c,code,name,account_type,true FROM public.chart_of_accounts;
 IF NOT EXISTS (
   SELECT 1 FROM public.company_chart_of_accounts
   WHERE company_id=c AND code='5200' AND name='Operating Expenses'
     AND account_type='Expense' AND is_active=true
 ) THEN
   RAISE EXCEPTION 'Company runtime COA fixture must match Production 5200 Operating Expenses / Expense';
 END IF;
 IF EXISTS (
   SELECT 1 FROM public.company_chart_of_accounts
   WHERE company_id=c AND code='5200'
     AND (name='Freight Clearing' OR account_type<>'Expense')
 ) THEN
   RAISE EXCEPTION 'Company operating expense account 5200 was incorrectly modeled as Freight Clearing';
 END IF;
 INSERT INTO public.transport_trips(id,company_id,trip_reference,created_by)
 VALUES(trip_id,c,'AP-LIFECYCLE-TRIP',owner_id);

 PERFORM set_config('test.company_id',c::text,false);
 PERFORM set_config('test.user_id',owner_auth_id::text,false);
 PERFORM set_config('test.permissions','finance,shipments,ap',false);
 PERFORM public.rpc_owner_set_functional_currency('MMK');

 -- Same-currency cost: independent submit/review, then Credit recognition.
 PERFORM set_config('test.user_id',creator_auth_id::text,false);
 result:=public.rpc_create_shipment_cost_line_with_fx_v1(
  trip_id,NULL,'freight','Carrier freight',100,'MMK',supplier_id,now(),
  'operating_expense',NULL,'ap-cost-create-001');
 cost_id:=(result->>'cost_line_id')::uuid;
 PERFORM public.rpc_submit_shipment_cost_line_v1(cost_id,'ap-submit-0001');
 PERFORM set_config('test.user_id',reviewer_auth_id::text,false);
 PERFORM public.rpc_review_shipment_cost_line_v1(cost_id,'approved',NULL,'ap-review-0001');
 result:=public.rpc_post_shipment_cost_payable_v1(cost_id,current_date,'ap-recognize-0001');
 v_payable_id:=(result->>'payable_id')::uuid;
 group_id:=(result->>'ledger_entry_group_id')::uuid;
 IF (SELECT submitted_by FROM public.shipment_cost_lines WHERE id=cost_id) IS DISTINCT FROM creator_id
    OR (SELECT reviewed_by FROM public.shipment_cost_lines WHERE id=cost_id) IS DISTINCT FROM reviewer_id
    OR (SELECT recognized_by FROM public.shipment_cost_lines WHERE id=cost_id) IS DISTINCT FROM reviewer_id
    OR creator_auth_id=creator_id OR reviewer_auth_id=reviewer_id THEN
  RAISE EXCEPTION 'Auth/Profile UUID separation or actor attribution failed across submit, review and credit posting';
 END IF;
 IF result->>'recognition_status'<>'recognized_credit'
    OR (SELECT posting_status FROM public.shipment_cost_lines WHERE id=cost_id)<>'posted'
    OR (SELECT current_balance FROM public.contacts WHERE id=supplier_id)<>100
    OR (SELECT recognized_amount FROM public.shipment_cost_payables WHERE id=v_payable_id)<>100
    OR (SELECT recognition_date FROM public.shipment_cost_payables WHERE id=v_payable_id)<>current_date
    OR (SELECT sum(debit-credit) FROM public.ledger WHERE entry_group_id=group_id)<>0
    OR (SELECT debit FROM public.ledger WHERE entry_group_id=group_id AND account_code='5200')<>100
    OR (SELECT credit FROM public.ledger WHERE entry_group_id=group_id AND account_code='2100')<>100 THEN
   RAISE EXCEPTION 'Credit recognition did not atomically create payable, supplier balance and balanced ledger';
 END IF;
 replay:=public.rpc_post_shipment_cost_payable_v1(cost_id,current_date,'ap-recognize-0001');
 IF (replay->>'idempotent_replay')::boolean IS NOT TRUE
    OR (replay->>'payable_id')::uuid IS DISTINCT FROM v_payable_id THEN
   RAISE EXCEPTION 'Credit recognition idempotent replay failed';
 END IF;
 bad:=false;
 BEGIN
  PERFORM public.rpc_post_shipment_cost_payable_v1(cost_id,current_date+1,'ap-recognize-0001');
 EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true;
 END;
 IF NOT bad THEN RAISE EXCEPTION 'Recognition idempotency key accepted changed payload'; END IF;

 -- Cash is fail-closed until a Drawer and custody-shift integration exists.
 bad:=false;
 BEGIN
  PERFORM public.rpc_settle_shipment_cost_payable_v1(
   v_payable_id,40,'cash',NULL,current_date,'ap-settle-cash-blocked');
 EXCEPTION WHEN SQLSTATE '55000' THEN bad:=true;
 END;
 IF NOT bad OR (SELECT current_balance FROM public.contacts WHERE id=supplier_id)<>100
    OR EXISTS (SELECT 1 FROM public.shipment_cost_settlements WHERE payable_id=v_payable_id) THEN
  RAISE EXCEPTION 'Cash settlement was not blocked before any subledger or settlement write';
 END IF;

 -- Bank partial settlement, exact-payload replay, then the exact remainder.
 result:=public.rpc_settle_shipment_cost_payable_v1(
  v_payable_id,40,'bank',bank_id,current_date,'ap-settle-bank-partial-01');
 settlement_id:=(result->>'settlement_id')::uuid;
 IF (result->>'outstanding_amount')::numeric<>60
    OR (result->>'settlement_status')<>'partially_paid'
    OR (SELECT current_balance FROM public.contacts WHERE id=supplier_id)<>60
    OR (SELECT current_balance FROM public.bank_accounts WHERE id=bank_id)<>960 THEN
  RAISE EXCEPTION 'Partial Bank settlement did not preserve the outstanding payable and bank balance';
 END IF;
 replay:=public.rpc_settle_shipment_cost_payable_v1(
  v_payable_id,40,'bank',bank_id,current_date,'ap-settle-bank-partial-01');
 IF (replay->>'idempotent_replay')::boolean IS NOT TRUE
    OR (replay->>'settlement_id')::uuid IS DISTINCT FROM settlement_id THEN
  RAISE EXCEPTION 'Bank settlement idempotent replay failed';
 END IF;
 bad:=false;
 BEGIN
  PERFORM public.rpc_settle_shipment_cost_payable_v1(
   v_payable_id,41,'bank',bank_id,current_date,'ap-settle-bank-partial-01');
 EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true;
 END;
 IF NOT bad THEN RAISE EXCEPTION 'Settlement idempotency key accepted changed amount'; END IF;
 INSERT INTO public.company_accounting_period_locks(company_id,period_start,period_end,reason)
 VALUES(c,current_date,current_date,'Settlement runtime lock');
 bad:=false;
 BEGIN
  PERFORM public.rpc_settle_shipment_cost_payable_v1(
   v_payable_id,1,'bank',bank_id,current_date,'ap-settle-locked-01');
 EXCEPTION WHEN SQLSTATE '55000' THEN bad:=true;
 END;
 IF NOT bad THEN RAISE EXCEPTION 'Locked period accepted Shipment Cost payable settlement'; END IF;
 DELETE FROM public.company_accounting_period_locks WHERE company_id=c;

 result:=public.rpc_settle_shipment_cost_payable_v1(
  v_payable_id,60,'bank',bank_id,current_date,'ap-settle-bank-0001');
 IF (result->>'outstanding_amount')::numeric<>0
    OR (result->>'settlement_status')<>'paid'
    OR (SELECT current_balance FROM public.contacts WHERE id=supplier_id)<>0
    OR (SELECT current_balance FROM public.bank_accounts WHERE id=bank_id)<>900
    OR (SELECT count(*) FROM public.shipment_cost_events WHERE cost_line_id=cost_id
        AND event_type IN ('payable_recognized','payable_settled'))<>3
    OR EXISTS (
      SELECT 1 FROM public.shipment_cost_settlements s
      WHERE s.payable_id=v_payable_id AND (
        (SELECT count(*) FROM public.ledger l WHERE l.company_id=s.company_id
          AND l.entry_group_id=s.ledger_entry_group_id AND l.ref_id=s.id)<>2
        OR (SELECT sum(l.debit) FROM public.ledger l WHERE l.company_id=s.company_id
          AND l.entry_group_id=s.ledger_entry_group_id AND l.ref_id=s.id AND l.account_code='2100')<>s.amount
        OR (SELECT sum(l.credit) FROM public.ledger l WHERE l.company_id=s.company_id
          AND l.entry_group_id=s.ledger_entry_group_id AND l.ref_id=s.id AND l.account_code='1001')<>s.amount
      )
    ) THEN
  RAISE EXCEPTION 'Final Bank settlement did not close payable and update balances';
 END IF;
 bad:=false;
 BEGIN
  PERFORM public.rpc_settle_shipment_cost_payable_v1(
   v_payable_id,0.01,'bank',bank_id,current_date,'ap-settle-overpay-01');
 EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true;
 END;
 IF NOT bad THEN RAISE EXCEPTION 'Overpayment was accepted'; END IF;

 -- Missing supplier and unapproved source cannot be recognized.
 PERFORM set_config('test.user_id',creator_auth_id::text,false);
 result:=public.rpc_create_shipment_cost_line_with_fx_v1(
  trip_id,NULL,'handling','No supplier',20,'MMK',NULL,now(),
  'operating_expense',NULL,'ap-cost-create-002');
 no_supplier_cost:=(result->>'cost_line_id')::uuid;
 PERFORM public.rpc_submit_shipment_cost_line_v1(no_supplier_cost,'ap-submit-0002');
 PERFORM set_config('test.user_id',reviewer_auth_id::text,false);
 PERFORM public.rpc_review_shipment_cost_line_v1(no_supplier_cost,'approved',NULL,'ap-review-0002');
 bad:=false;
 BEGIN PERFORM public.rpc_post_shipment_cost_payable_v1(no_supplier_cost,current_date,'ap-recognize-nosupplier'); 
 EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
 IF NOT bad THEN RAISE EXCEPTION 'Credit recognition accepted a missing supplier'; END IF;

 PERFORM set_config('test.user_id',creator_auth_id::text,false);
 result:=public.rpc_create_shipment_cost_line_with_fx_v1(
  trip_id,NULL,'handling','Not approved',15,'MMK',supplier_id,now(),
  'operating_expense',NULL,'ap-cost-create-003');
 unapproved_cost:=(result->>'cost_line_id')::uuid;
 bad:=false;
 BEGIN PERFORM public.rpc_post_shipment_cost_payable_v1(unapproved_cost,current_date,'ap-recognize-unapproved');
 EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
 IF NOT bad THEN RAISE EXCEPTION 'Unapproved cost was recognized as AP'; END IF;

 -- Capitalizable shipment costs must not be expensed through the AP recognition path.
 PERFORM set_config('test.user_id',creator_auth_id::text,false);
 result:=public.rpc_create_shipment_cost_line_with_fx_v1(
  trip_id,NULL,'freight','Capitalizable freight',25,'MMK',supplier_id,now(),
  'capitalizable',NULL,'ap-cost-create-capitalizable');
 capitalizable_cost:=(result->>'cost_line_id')::uuid;
 PERFORM public.rpc_submit_shipment_cost_line_v1(capitalizable_cost,'ap-submit-capitalizable');
 PERFORM set_config('test.user_id',reviewer_auth_id::text,false);
 PERFORM public.rpc_review_shipment_cost_line_v1(capitalizable_cost,'approved',NULL,'ap-review-capitalizable');
 bad:=false;
 BEGIN PERFORM public.rpc_post_shipment_cost_payable_v1(capitalizable_cost,current_date,'ap-recognize-capitalizable');
 EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END;
 IF NOT bad THEN RAISE EXCEPTION 'Capitalizable Shipment Cost was incorrectly recognized directly as expense'; END IF;

 -- Foreign-currency recognition posts functional carrying value but never mutates
 -- the legacy scalar supplier balance; settlement remains database-blocked.
 PERFORM set_config('test.user_id',creator_auth_id::text,false);
 result:=public.rpc_submit_fx_rate('USD',current_date,2100,'FX AP test','USD-MMK','ap-fx-rate-01');
 rate_id:=(result->>'fx_rate_id')::uuid;
 PERFORM set_config('test.user_id',reviewer_auth_id::text,false);
 PERFORM public.rpc_review_fx_rate(rate_id,true,'Independent reviewer');
 PERFORM set_config('test.user_id',creator_auth_id::text,false);
 result:=public.rpc_create_shipment_cost_line_with_fx_v1(
  trip_id,NULL,'freight','USD freight',1,'USD',supplier_id,now(),
  'operating_expense',rate_id,'ap-cost-create-004');
 foreign_cost:=(result->>'cost_line_id')::uuid;
 PERFORM public.rpc_submit_shipment_cost_line_v1(foreign_cost,'ap-submit-0004');
 PERFORM set_config('test.user_id',reviewer_auth_id::text,false);
 PERFORM public.rpc_review_shipment_cost_line_v1(foreign_cost,'approved',NULL,'ap-review-0004');
 result:=public.rpc_post_shipment_cost_payable_v1(foreign_cost,current_date,'ap-recognize-fx-foreign');
 v_payable_id:=(result->>'payable_id')::uuid;
 group_id:=(result->>'ledger_entry_group_id')::uuid;
 IF result->>'currency_code'<>'USD'
    OR (result->>'recognized_amount')::numeric<>1
    OR (result->>'functional_amount')::numeric<>2100
    OR (SELECT functional_currency_code FROM public.shipment_cost_payables WHERE id=v_payable_id)<>'MMK'
    OR (SELECT functional_amount FROM public.shipment_cost_payables WHERE id=v_payable_id)<>2100
    OR (SELECT fx_rate_id FROM public.shipment_cost_payables WHERE id=v_payable_id) IS NULL
    OR (SELECT fx_conversion_snapshot_id FROM public.shipment_cost_payables WHERE id=v_payable_id) IS NULL
    OR (SELECT debit FROM public.ledger WHERE entry_group_id=group_id AND account_code='5200')<>2100
    OR (SELECT credit FROM public.ledger WHERE entry_group_id=group_id AND account_code='2100')<>2100
    OR (SELECT current_balance FROM public.contacts WHERE id=supplier_id)<>0 THEN
  RAISE EXCEPTION 'Foreign AP recognition did not preserve USD obligation, MMK carrying value and scalar supplier balance';
 END IF;
 UPDATE public.contacts SET current_balance=1000 WHERE id=supplier_id;
 bad:=false;
 BEGIN
  PERFORM public.rpc_settle_shipment_cost_payable_v1(v_payable_id,1,'bank',bank_id,current_date,'ap-fx-settle-block');
 EXCEPTION WHEN SQLSTATE '22023' OR SQLSTATE '55000' THEN bad:=true; END;
 IF NOT bad OR EXISTS(SELECT 1 FROM public.shipment_cost_settlements WHERE payable_id=v_payable_id)
    OR (SELECT current_balance FROM public.contacts WHERE id=supplier_id)<>1000 THEN
  RAISE EXCEPTION 'Foreign-currency settlement RPC was not rejected before any settlement write';
 END IF;
 bad:=false;
 BEGIN
  INSERT INTO public.shipment_cost_settlements(
   company_id,payable_id,settlement_date,amount,payment_method,ledger_entry_group_id,
   idempotency_key,request_hash,created_by
  ) VALUES(c,v_payable_id,current_date,1,'cash',gen_random_uuid(),
   'ap-fx-trigger-01',repeat('a',64),creator_id);
 EXCEPTION WHEN SQLSTATE '55000' THEN bad:=true; END;
 IF NOT bad OR EXISTS(SELECT 1 FROM public.shipment_cost_settlements WHERE payable_id=v_payable_id) THEN
  RAISE EXCEPTION 'Foreign-currency settlement insert trigger did not fail closed';
 END IF;
 UPDATE public.contacts SET current_balance=0 WHERE id=supplier_id;

 -- Locked accounting period blocks new recognition, while an exact prior replay remains read-only.
 PERFORM set_config('test.user_id',creator_auth_id::text,false);
 result:=public.rpc_create_shipment_cost_line_with_fx_v1(
  trip_id,NULL,'handling','Locked period cost',30,'MMK',supplier_id,now(),
  'operating_expense',NULL,'ap-cost-create-005');
 locked_cost:=(result->>'cost_line_id')::uuid;
 PERFORM public.rpc_submit_shipment_cost_line_v1(locked_cost,'ap-submit-0005');
 PERFORM set_config('test.user_id',reviewer_auth_id::text,false);
 PERFORM public.rpc_review_shipment_cost_line_v1(locked_cost,'approved',NULL,'ap-review-0005');
 INSERT INTO public.company_accounting_period_locks(company_id,period_start,period_end,reason)
 VALUES(c,current_date,current_date,'Runtime lock');
 bad:=false;
 BEGIN PERFORM public.rpc_post_shipment_cost_payable_v1(locked_cost,current_date,'ap-recognize-locked');
 EXCEPTION WHEN SQLSTATE '55000' THEN bad:=true; END;
 IF NOT bad THEN RAISE EXCEPTION 'Locked period accepted Shipment Cost payable recognition'; END IF;
 DELETE FROM public.company_accounting_period_locks WHERE company_id=c;

 -- Prepare an approved source for two-session idempotency/concurrency verification in CI.
 PERFORM set_config('test.user_id',creator_auth_id::text,false);
 result:=public.rpc_create_shipment_cost_line_with_fx_v1(
  trip_id,NULL,'freight','Concurrent freight',55,'MMK',supplier_id,now(),
  'operating_expense',NULL,'ap-cost-create-concurrent');
 concurrent_cost:=(result->>'cost_line_id')::uuid;
 PERFORM public.rpc_submit_shipment_cost_line_v1(concurrent_cost,'ap-submit-concurrent');
 PERFORM set_config('test.user_id',reviewer_auth_id::text,false);
 PERFORM public.rpc_review_shipment_cost_line_v1(concurrent_cost,'approved',NULL,'ap-review-concurrent');
 INSERT INTO public.shipment_cost_ap_concurrency_fixture(company_id,cost_line_id,user_id)
 VALUES(c,concurrent_cost,reviewer_auth_id);

 -- Tenant B cannot recognize a Tenant A payable source.
 PERFORM set_config('test.company_id','10000000-0000-4000-8000-000000000002',false);
 bad:=false;
 BEGIN PERFORM public.rpc_post_shipment_cost_payable_v1(cost_id,current_date,'ap-tenant-leak-01');
 EXCEPTION WHEN SQLSTATE '22023' OR insufficient_privilege THEN bad:=true; END;
 IF NOT bad THEN RAISE EXCEPTION 'Cross-tenant Shipment Cost recognition was accepted'; END IF;

 -- No direct API writes or anonymous/service-role RPC execution.
 IF has_table_privilege('authenticated','public.shipment_cost_finance_requests','INSERT')
    OR has_table_privilege('authenticated','public.shipment_cost_payables','INSERT')
    OR has_table_privilege('authenticated','public.shipment_cost_settlements','INSERT')
    OR has_function_privilege('anon',to_regprocedure('public.rpc_post_shipment_cost_payable_v1(uuid,date,text)'),'EXECUTE')
    OR has_function_privilege('service_role',to_regprocedure('public.rpc_settle_shipment_cost_payable_v1(uuid,numeric,text,uuid,date,text)'),'EXECUTE')
    OR NOT has_function_privilege('authenticated',to_regprocedure('public.rpc_post_shipment_cost_payable_v1(uuid,date,text)'),'EXECUTE')
    OR NOT has_function_privilege('authenticated',to_regprocedure('public.rpc_settle_shipment_cost_payable_v1(uuid,numeric,text,uuid,date,text)'),'EXECUTE') THEN
   RAISE EXCEPTION 'Shipment Cost AP payable ACL is unsafe';
 END IF;
END
$lifecycle$;

SELECT 'Shipment Cost AP Payable Lifecycle PostgreSQL 17 Runtime: PASS' AS result;


-- Test-only delay makes the first request hold the idempotency lock while the
-- second CI session attempts the exact same request. Never deployed.
CREATE OR REPLACE FUNCTION public.test_shipment_cost_finance_request_pause()
RETURNS trigger LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM pg_sleep(1);
  RETURN NEW;
END
$fn$;
CREATE TRIGGER test_shipment_cost_finance_request_pause
BEFORE INSERT ON public.shipment_cost_finance_requests
FOR EACH ROW EXECUTE FUNCTION public.test_shipment_cost_finance_request_pause();
