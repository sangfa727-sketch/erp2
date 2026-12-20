-- PR #146: foreign-currency Shipment Cost AP recognition; settlement remains fail-closed.
BEGIN;

DO $preflight$
BEGIN
 IF to_regclass('public.shipment_cost_payables') IS NULL
 OR to_regclass('public.shipment_cost_lines') IS NULL
 OR to_regclass('public.fx_conversion_snapshots') IS NULL
 OR to_regclass('public.company_currency_settings') IS NULL
 OR to_regclass('public.shipment_cost_settlements') IS NULL
 THEN RAISE EXCEPTION 'Foreign-currency AP recognition prerequisites are missing'; END IF;
END;
$preflight$;

ALTER TABLE public.shipment_cost_payables
 ADD COLUMN IF NOT EXISTS functional_amount numeric(30,8),
 ADD COLUMN IF NOT EXISTS functional_currency_code text,
 ADD COLUMN IF NOT EXISTS fx_rate numeric(24,12),
 ADD COLUMN IF NOT EXISTS fx_rate_id uuid,
 ADD COLUMN IF NOT EXISTS fx_conversion_snapshot_id uuid;

-- Backfill existing same-currency payables from their immutable source snapshots.
UPDATE public.shipment_cost_payables p
SET functional_amount=l.functional_amount,
    functional_currency_code=l.functional_currency_code,
    fx_rate=l.fx_rate,
    fx_rate_id=l.fx_rate_id,
    fx_conversion_snapshot_id=l.fx_conversion_snapshot_id
FROM public.shipment_cost_lines l
WHERE l.company_id=p.company_id AND l.id=p.cost_line_id
  AND p.functional_amount IS NULL
  AND l.fx_conversion_snapshot_id IS NOT NULL
  AND l.functional_amount IS NOT NULL
  AND l.functional_currency_code IS NOT NULL;

DO $constraints$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='shipment_cost_payables_fx_snapshot_fk') THEN
  ALTER TABLE public.shipment_cost_payables ADD CONSTRAINT shipment_cost_payables_fx_snapshot_fk
   FOREIGN KEY(company_id,fx_conversion_snapshot_id)
   REFERENCES public.fx_conversion_snapshots(company_id,id) ON DELETE RESTRICT;
 END IF;
 IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='shipment_cost_payables_functional_check') THEN
  ALTER TABLE public.shipment_cost_payables ADD CONSTRAINT shipment_cost_payables_functional_check CHECK (
   functional_amount IS NOT NULL AND functional_amount>0
   AND functional_amount::text NOT IN ('NaN','Infinity','-Infinity')
   AND functional_currency_code IS NOT NULL
   AND functional_currency_code ~ '^[A-Z]{3}$'
   AND fx_rate IS NOT NULL AND fx_rate>0
   AND fx_rate::text NOT IN ('NaN','Infinity','-Infinity')
   AND fx_conversion_snapshot_id IS NOT NULL
  ) NOT VALID;
 END IF;
END;
$constraints$;

COMMENT ON COLUMN public.shipment_cost_payables.recognized_amount IS
 'Immutable supplier obligation in transaction currency.';
COMMENT ON COLUMN public.shipment_cost_payables.functional_amount IS
 'Immutable carrying value posted to the functional-currency ledger at recognition.';
COMMENT ON COLUMN public.shipment_cost_payables.fx_conversion_snapshot_id IS
 'Exact immutable source-bound FX conversion snapshot used at recognition.';

CREATE OR REPLACE FUNCTION public.rpc_post_shipment_cost_payable_v1(
 p_cost_line_id uuid,p_recognition_date date,p_idempotency_key text
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,extensions,public,pg_temp AS $fn$
DECLARE
 v_company uuid; v_user uuid; v_line public.shipment_cost_lines%ROWTYPE;
 v_supplier_name text; v_date date; v_functional_currency text;
 v_payload jsonb; v_replay jsonb; v_response jsonb;
 v_payable_id uuid:=gen_random_uuid(); v_group_id uuid:=gen_random_uuid();
 v_before jsonb; v_snapshot public.fx_conversion_snapshots%ROWTYPE;
BEGIN
 SELECT a.company_id,a.user_id INTO v_company,v_user
 FROM public.fn_shipment_cost_assert_finance_access() a;
 IF p_cost_line_id IS NULL THEN
  RAISE EXCEPTION 'Shipment Cost line is required' USING ERRCODE='22023';
 END IF;
 v_payload:=jsonb_build_object('cost_line_id',p_cost_line_id,'recognition_date',p_recognition_date);
 v_replay:=public.fn_shipment_cost_finance_replay(v_company,'recognize_credit',p_idempotency_key,v_payload);
 IF v_replay IS NOT NULL THEN RETURN v_replay; END IF;

 SELECT * INTO v_line FROM public.shipment_cost_lines
 WHERE company_id=v_company AND id=p_cost_line_id FOR UPDATE;
 IF NOT FOUND OR v_line.approval_status<>'approved' OR v_line.posting_status<>'unposted' THEN
  RAISE EXCEPTION 'Only an Approved and Unposted Shipment Cost can be recognized' USING ERRCODE='22023';
 END IF;
 IF v_line.capitalization_class IS DISTINCT FROM 'operating_expense' THEN
  RAISE EXCEPTION 'Shipment Cost AP credit recognition is restricted to operating expenses until landed-cost allocation is implemented' USING ERRCODE='22023';
 END IF;
 IF v_line.payee_contact_id IS NULL THEN
  RAISE EXCEPTION 'Credit recognition requires an explicit supplier/payee' USING ERRCODE='22023';
 END IF;
 SELECT functional_currency_code INTO v_functional_currency
 FROM public.company_currency_settings WHERE company_id=v_company;
 IF v_functional_currency IS NULL THEN
  RAISE EXCEPTION 'Company functional currency is not configured' USING ERRCODE='55000';
 END IF;
 SELECT * INTO v_snapshot FROM public.fx_conversion_snapshots s
 WHERE s.company_id=v_company AND s.id=v_line.fx_conversion_snapshot_id
 AND s.source_type='shipment_cost_line' AND s.source_id=v_line.id::text
 AND s.source_amount=v_line.amount AND s.source_currency_code=v_line.currency_code
 AND s.functional_amount=v_line.functional_amount
 AND s.functional_currency_code=v_functional_currency
 AND s.fx_rate=v_line.fx_rate AND s.fx_rate_id IS NOT DISTINCT FROM v_line.fx_rate_id
 AND s.fx_rate_date=v_line.fx_rate_date AND s.fx_rate_source=v_line.fx_source
 AND s.transaction_date=(v_line.incurred_at AT TIME ZONE
   (SELECT c.accounting_timezone FROM public.companies c WHERE c.id=v_company))::date;
 IF NOT FOUND OR v_line.functional_currency_code IS DISTINCT FROM v_functional_currency
    OR v_line.functional_amount IS NULL OR v_line.functional_amount<=0
    OR v_line.fx_rate IS NULL OR v_line.fx_rate<=0 THEN
  RAISE EXCEPTION 'A verified immutable source-bound FX snapshot matching the company functional currency is required' USING ERRCODE='22023';
 END IF;
 IF v_line.currency_code=v_functional_currency THEN
  IF v_line.fx_rate<>1 OR v_line.fx_rate_id IS NOT NULL
     OR v_line.functional_amount<>v_line.amount THEN
   RAISE EXCEPTION 'Same-currency recognition must use the exact 1:1 identity snapshot' USING ERRCODE='22023';
  END IF;
 ELSE
  IF v_line.fx_rate_id IS NULL OR v_snapshot.fx_rate_id IS NULL
     OR v_snapshot.fx_rate<=0
     OR v_snapshot.fx_rate_date>v_snapshot.transaction_date
     OR v_snapshot.transaction_date-v_snapshot.fx_rate_date NOT BETWEEN 0 AND 3 THEN
   RAISE EXCEPTION 'Foreign-currency recognition requires the exact approved fresh FX snapshot' USING ERRCODE='22023';
  END IF;
 END IF;

 v_date:=coalesce(p_recognition_date,public.fn_company_accounting_date(v_company,now()));
 PERFORM public.fn_assert_accounting_period_open_date(v_company,v_date);
 IF NOT EXISTS (
  SELECT 1 FROM public.company_chart_of_accounts c JOIN public.chart_of_accounts a ON a.code=c.code
  WHERE c.company_id=v_company AND c.code='5200' AND c.is_active=true
    AND lower(c.account_type)='expense' AND lower(a.account_type)='expense'
 ) OR NOT EXISTS (
  SELECT 1 FROM public.company_chart_of_accounts c JOIN public.chart_of_accounts a ON a.code=c.code
  WHERE c.company_id=v_company AND c.code='2100' AND c.is_active=true
    AND lower(c.account_type)='liability' AND lower(a.account_type)='liability'
 ) THEN
  RAISE EXCEPTION 'Active company COA mappings for Freight Clearing (5200) and Accounts Payable (2100) are required' USING ERRCODE='22023';
 END IF;
 SELECT c.contact_name INTO v_supplier_name FROM public.contacts c
 WHERE c.id=v_line.payee_contact_id AND c.company_id=v_company
 AND lower(c.contact_type)='supplier' AND NOT coalesce(c.is_deleted,false) FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Shipment Cost payee must be an active same-company supplier' USING ERRCODE='42501'; END IF;

 v_before:=jsonb_build_object('posting_status',v_line.posting_status,'approval_status',v_line.approval_status);
 PERFORM set_config('app.shipment_cost_posting_rpc','on',true);
 UPDATE public.shipment_cost_lines
 SET posting_status='posted',recognized_by=v_user,recognized_at=now(),
     recognition_method='credit',updated_at=now()
 WHERE company_id=v_company AND id=p_cost_line_id RETURNING * INTO v_line;
 PERFORM set_config('app.shipment_cost_posting_rpc','off',true);

 INSERT INTO public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at)
 VALUES
  (v_company,'5200',v_line.functional_amount,0,v_group_id,p_cost_line_id,'Shipment Cost Credit Recognition - '||v_supplier_name,now()),
  (v_company,'2100',0,v_line.functional_amount,v_group_id,p_cost_line_id,'Shipment Cost Payable - '||v_supplier_name,now());

 INSERT INTO public.shipment_cost_payables(
  id,company_id,cost_line_id,payee_contact_id,currency_code,recognized_amount,
  functional_amount,functional_currency_code,fx_rate,fx_rate_id,fx_conversion_snapshot_id,
  ledger_entry_group_id,recognized_at,recognition_date,status,created_by
 ) VALUES (
  v_payable_id,v_company,p_cost_line_id,v_line.payee_contact_id,v_line.currency_code,v_line.amount,
  v_line.functional_amount,v_line.functional_currency_code,v_line.fx_rate,v_line.fx_rate_id,
  v_line.fx_conversion_snapshot_id,v_group_id,now(),v_date,'open',v_user
 );

 -- contacts.current_balance has no currency dimension. Preserve legacy same-currency
 -- behavior only; never contaminate the scalar with a foreign-currency or functional amount.
 IF v_line.currency_code=v_functional_currency THEN
  UPDATE public.contacts SET current_balance=coalesce(current_balance,0)+v_line.amount
  WHERE id=v_line.payee_contact_id AND company_id=v_company;
 END IF;

 INSERT INTO public.shipment_cost_events(company_id,cost_line_id,event_type,actor_profile_id,before_snapshot,after_snapshot)
 VALUES(v_company,p_cost_line_id,'payable_recognized',v_user,v_before,
  jsonb_build_object('posting_status','posted','recognition_method','credit',
   'payable_id',v_payable_id,'ledger_entry_group_id',v_group_id,
   'recognized_amount',v_line.amount,'currency_code',v_line.currency_code,
   'functional_amount',v_line.functional_amount,'functional_currency_code',v_line.functional_currency_code,
   'fx_rate',v_line.fx_rate,'fx_rate_id',v_line.fx_rate_id,
   'fx_conversion_snapshot_id',v_line.fx_conversion_snapshot_id,'recognition_date',v_date));
 v_response:=jsonb_build_object('success',true,'cost_line_id',p_cost_line_id,
  'payable_id',v_payable_id,'ledger_entry_group_id',v_group_id,
  'recognition_status','recognized_credit','recognized_amount',v_line.amount,
  'currency_code',v_line.currency_code,'functional_amount',v_line.functional_amount,
  'functional_currency_code',v_line.functional_currency_code,
  'fx_conversion_snapshot_id',v_line.fx_conversion_snapshot_id,
  'recognition_date',v_date,'idempotent_replay',false);
 PERFORM public.fn_shipment_cost_finance_store(v_company,v_user,'recognize_credit',p_idempotency_key,v_payload,v_response);
 RETURN v_response;
END;
$fn$;

-- Database-level defence: no foreign-currency payable can mutate legacy Cash/Bank
-- balances or be settled until a currency-aware cash/bank subledger is delivered.
CREATE OR REPLACE FUNCTION public.fn_guard_foreign_shipment_cost_settlement()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp AS $fn$
DECLARE v_functional text; v_currency text;
BEGIN
 SELECT s.functional_currency_code INTO v_functional
 FROM public.company_currency_settings s WHERE s.company_id=NEW.company_id;
 SELECT p.currency_code INTO v_currency FROM public.shipment_cost_payables p
 WHERE p.company_id=NEW.company_id AND p.id=NEW.payable_id;
 IF v_currency IS NULL OR v_functional IS NULL OR v_currency<>v_functional THEN
  RAISE EXCEPTION 'Foreign-currency Shipment Cost settlement is disabled until currency-aware Cash/Bank subledger support is implemented' USING ERRCODE='55000';
 END IF;
 RETURN NEW;
END;
$fn$;
DROP TRIGGER IF EXISTS shipment_cost_settlement_currency_guard ON public.shipment_cost_settlements;
CREATE TRIGGER shipment_cost_settlement_currency_guard
BEFORE INSERT ON public.shipment_cost_settlements
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_foreign_shipment_cost_settlement();

REVOKE ALL ON FUNCTION public.fn_guard_foreign_shipment_cost_settlement() FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.rpc_post_shipment_cost_payable_v1(uuid,date,text) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.rpc_post_shipment_cost_payable_v1(uuid,date,text) TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;

   AND fx_rate IS NOT NULL AND fx_rate>0
   AND fx_rate::text NOT IN ('NaN','Infinity','-Infinity')
   AND fx_conversion_snapshot_id IS NOT NULL
  ) NOT VALID;
 END IF;
END;
$constraints$;

COMMENT ON COLUMN public.shipment_cost_payables.recognized_amount IS
 'Immutable supplier obligation in transaction currency.';
COMMENT ON COLUMN public.shipment_cost_payables.functional_amount IS
 'Immutable carrying value posted to the functional-currency ledger at recognition.';
COMMENT ON COLUMN public.shipment_cost_payables.fx_conversion_snapshot_id IS
 'Exact immutable source-bound FX conversion snapshot used at recognition.';

CREATE OR REPLACE FUNCTION public.rpc_post_shipment_cost_payable_v1(
 p_cost_line_id uuid,p_recognition_date date,p_idempotency_key text
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,extensions,public,pg_temp AS $fn$
DECLARE
 v_company uuid; v_user uuid; v_line public.shipment_cost_lines%ROWTYPE;
 v_supplier_name text; v_date date; v_functional_currency text;
 v_payload jsonb; v_replay jsonb; v_response jsonb;
 v_payable_id uuid:=gen_random_uuid(); v_group_id uuid:=gen_random_uuid();
 v_before jsonb; v_snapshot public.fx_conversion_snapshots%ROWTYPE;
BEGIN
 SELECT a.company_id,a.user_id INTO v_company,v_user
 FROM public.fn_shipment_cost_assert_finance_access() a;
 IF p_cost_line_id IS NULL THEN
  RAISE EXCEPTION 'Shipment Cost line is required' USING ERRCODE='22023';
 END IF;
 v_payload:=jsonb_build_object('cost_line_id',p_cost_line_id,'recognition_date',p_recognition_date);
 v_replay:=public.fn_shipment_cost_finance_replay(v_company,'recognize_credit',p_idempotency_key,v_payload);
 IF v_replay IS NOT NULL THEN RETURN v_replay; END IF;

 SELECT * INTO v_line FROM public.shipment_cost_lines
 WHERE company_id=v_company AND id=p_cost_line_id FOR UPDATE;
 IF NOT FOUND OR v_line.approval_status<>'approved' OR v_line.posting_status<>'unposted' THEN
  RAISE EXCEPTION 'Only an Approved and Unposted Shipment Cost can be recognized' USING ERRCODE='22023';
 END IF;
 IF v_line.capitalization_class IS DISTINCT FROM 'operating_expense' THEN
  RAISE EXCEPTION 'Shipment Cost AP credit recognition is restricted to operating expenses until landed-cost allocation is implemented' USING ERRCODE='22023';
 END IF;
 IF v_line.payee_contact_id IS NULL THEN
  RAISE EXCEPTION 'Credit recognition requires an explicit supplier/payee' USING ERRCODE='22023';
 END IF;
 SELECT functional_currency_code INTO v_functional_currency
 FROM public.company_currency_settings WHERE company_id=v_company;
 IF v_functional_currency IS NULL THEN
  RAISE EXCEPTION 'Company functional currency is not configured' USING ERRCODE='55000';
 END IF;
 SELECT * INTO v_snapshot FROM public.fx_conversion_snapshots s
 WHERE s.company_id=v_company AND s.id=v_line.fx_conversion_snapshot_id
 AND s.source_type='shipment_cost_line' AND s.source_id=v_line.id::text
 AND s.source_amount=v_line.amount AND s.source_currency_code=v_line.currency_code
 AND s.functional_amount=v_line.functional_amount
 AND s.functional_currency_code=v_functional_currency
 AND s.fx_rate=v_line.fx_rate AND s.fx_rate_id IS NOT DISTINCT FROM v_line.fx_rate_id
 AND s.transaction_date=(v_line.incurred_at AT TIME ZONE
   (SELECT c.accounting_timezone FROM public.companies c WHERE c.id=v_company))::date;
 IF NOT FOUND OR v_line.functional_currency_code IS DISTINCT FROM v_functional_currency
    OR v_line.functional_amount IS NULL OR v_line.functional_amount<=0
    OR v_line.fx_rate IS NULL OR v_line.fx_rate<=0 THEN
  RAISE EXCEPTION 'A verified immutable source-bound FX snapshot matching the company functional currency is required' USING ERRCODE='22023';
 END IF;
 IF v_line.currency_code=v_functional_currency THEN
  IF v_line.fx_rate<>1 OR v_line.fx_rate_id IS NOT NULL
     OR v_line.functional_amount<>v_line.amount THEN
   RAISE EXCEPTION 'Same-currency recognition must use the exact 1:1 identity snapshot' USING ERRCODE='22023';
  END IF;
 ELSE
  IF v_line.fx_rate_id IS NULL OR v_snapshot.fx_rate_id IS NULL
     OR v_snapshot.fx_rate<=0
     OR v_snapshot.fx_rate_date>v_snapshot.transaction_date
     OR v_snapshot.transaction_date-v_snapshot.fx_rate_date NOT BETWEEN 0 AND 3 THEN
   RAISE EXCEPTION 'Foreign-currency recognition requires the exact approved fresh FX snapshot' USING ERRCODE='22023';
  END IF;
 END IF;

 v_date:=coalesce(p_recognition_date,public.fn_company_accounting_date(v_company,now()));
 PERFORM public.fn_assert_accounting_period_open_date(v_company,v_date);
 IF NOT EXISTS (
  SELECT 1 FROM public.company_chart_of_accounts c JOIN public.chart_of_accounts a ON a.code=c.code
  WHERE c.company_id=v_company AND c.code='5200' AND c.is_active=true
    AND lower(c.account_type)='expense' AND lower(a.account_type)='expense'
 ) OR NOT EXISTS (
  SELECT 1 FROM public.company_chart_of_accounts c JOIN public.chart_of_accounts a ON a.code=c.code
  WHERE c.company_id=v_company AND c.code='2100' AND c.is_active=true
    AND lower(c.account_type)='liability' AND lower(a.account_type)='liability'
 ) THEN
  RAISE EXCEPTION 'Active company COA mappings for Freight Clearing (5200) and Accounts Payable (2100) are required' USING ERRCODE='22023';
 END IF;
 SELECT c.contact_name INTO v_supplier_name FROM public.contacts c
 WHERE c.id=v_line.payee_contact_id AND c.company_id=v_company
 AND lower(c.contact_type)='supplier' AND NOT coalesce(c.is_deleted,false) FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Shipment Cost payee must be an active same-company supplier' USING ERRCODE='42501'; END IF;

 v_before:=jsonb_build_object('posting_status',v_line.posting_status,'approval_status',v_line.approval_status);
 PERFORM set_config('app.shipment_cost_posting_rpc','on',true);
 UPDATE public.shipment_cost_lines
 SET posting_status='posted',recognized_by=v_user,recognized_at=now(),
     recognition_method='credit',updated_at=now()
 WHERE company_id=v_company AND id=p_cost_line_id RETURNING * INTO v_line;
 PERFORM set_config('app.shipment_cost_posting_rpc','off',true);

 INSERT INTO public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at)
 VALUES
  (v_company,'5200',v_line.functional_amount,0,v_group_id,p_cost_line_id,'Shipment Cost Credit Recognition - '||v_supplier_name,now()),
  (v_company,'2100',0,v_line.functional_amount,v_group_id,p_cost_line_id,'Shipment Cost Payable - '||v_supplier_name,now());

 INSERT INTO public.shipment_cost_payables(
  id,company_id,cost_line_id,payee_contact_id,currency_code,recognized_amount,
  functional_amount,functional_currency_code,fx_rate,fx_rate_id,fx_conversion_snapshot_id,
  ledger_entry_group_id,recognized_at,recognition_date,status,created_by
 ) VALUES (
  v_payable_id,v_company,p_cost_line_id,v_line.payee_contact_id,v_line.currency_code,v_line.amount,
  v_line.functional_amount,v_line.functional_currency_code,v_line.fx_rate,v_line.fx_rate_id,
  v_line.fx_conversion_snapshot_id,v_group_id,now(),v_date,'open',v_user
 );

 -- contacts.current_balance has no currency dimension. Preserve legacy same-currency
 -- behavior only; never contaminate the scalar with a foreign-currency or functional amount.
 IF v_line.currency_code=v_functional_currency THEN
  UPDATE public.contacts SET current_balance=coalesce(current_balance,0)+v_line.amount
  WHERE id=v_line.payee_contact_id AND company_id=v_company;
 END IF;

 INSERT INTO public.shipment_cost_events(company_id,cost_line_id,event_type,actor_profile_id,before_snapshot,after_snapshot)
 VALUES(v_company,p_cost_line_id,'payable_recognized',v_user,v_before,
  jsonb_build_object('posting_status','posted','recognition_method','credit',
   'payable_id',v_payable_id,'ledger_entry_group_id',v_group_id,
   'recognized_amount',v_line.amount,'currency_code',v_line.currency_code,
   'functional_amount',v_line.functional_amount,'functional_currency_code',v_line.functional_currency_code,
   'fx_rate',v_line.fx_rate,'fx_rate_id',v_line.fx_rate_id,
   'fx_conversion_snapshot_id',v_line.fx_conversion_snapshot_id,'recognition_date',v_date));
 v_response:=jsonb_build_object('success',true,'cost_line_id',p_cost_line_id,
  'payable_id',v_payable_id,'ledger_entry_group_id',v_group_id,
  'recognition_status','recognized_credit','recognized_amount',v_line.amount,
  'currency_code',v_line.currency_code,'functional_amount',v_line.functional_amount,
  'functional_currency_code',v_line.functional_currency_code,
  'fx_conversion_snapshot_id',v_line.fx_conversion_snapshot_id,
  'recognition_date',v_date,'idempotent_replay',false);
 PERFORM public.fn_shipment_cost_finance_store(v_company,v_user,'recognize_credit',p_idempotency_key,v_payload,v_response);
 RETURN v_response;
END;
$fn$;

-- Database-level defence: no foreign-currency payable can mutate legacy Cash/Bank
-- balances or be settled until a currency-aware cash/bank subledger is delivered.
CREATE OR REPLACE FUNCTION public.fn_guard_foreign_shipment_cost_settlement()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp AS $fn$
DECLARE v_functional text; v_currency text;
BEGIN
 SELECT s.functional_currency_code INTO v_functional
 FROM public.company_currency_settings s WHERE s.company_id=NEW.company_id;
 SELECT p.currency_code INTO v_currency FROM public.shipment_cost_payables p
 WHERE p.company_id=NEW.company_id AND p.id=NEW.payable_id;
 IF v_currency IS NULL OR v_functional IS NULL OR v_currency<>v_functional THEN
  RAISE EXCEPTION 'Foreign-currency Shipment Cost settlement is disabled until currency-aware Cash/Bank subledger support is implemented' USING ERRCODE='55000';
 END IF;
 RETURN NEW;
END;
$fn$;
DROP TRIGGER IF EXISTS shipment_cost_settlement_currency_guard ON public.shipment_cost_settlements;
CREATE TRIGGER shipment_cost_settlement_currency_guard
BEFORE INSERT ON public.shipment_cost_settlements
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_foreign_shipment_cost_settlement();

REVOKE ALL ON FUNCTION public.fn_guard_foreign_shipment_cost_settlement() FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.rpc_post_shipment_cost_payable_v1(uuid,date,text) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.rpc_post_shipment_cost_payable_v1(uuid,date,text) TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
