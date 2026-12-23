-- PR #138: controlled Credit recognition and source-bound Shipment Cost payable settlement.
-- Purchase AP semantics and the legacy Expense cash/bank path remain unchanged.
BEGIN;

DO $preflight$
BEGIN
  IF to_regclass('public.shipment_cost_lines') IS NULL
     OR to_regclass('public.shipment_cost_payables') IS NULL
     OR to_regclass('public.shipment_cost_settlements') IS NULL
     OR to_regclass('public.shipment_cost_events') IS NULL
     OR to_regclass('public.fx_conversion_snapshots') IS NULL
     OR to_regclass('public.contacts') IS NULL
     OR to_regclass('public.ledger') IS NULL
     OR to_regclass('public.chart_of_accounts') IS NULL
     OR to_regclass('public.company_chart_of_accounts') IS NULL
     OR to_regclass('public.bank_accounts') IS NULL
     OR to_regclass('public.company_currency_settings') IS NULL
     OR to_regprocedure('public.fn_shipment_cost_assert_finance_access()') IS NULL
     OR to_regprocedure('public.fn_company_accounting_date(uuid,timestamptz)') IS NULL
     OR to_regprocedure('public.fn_assert_accounting_period_open_date(uuid,date)') IS NULL
     OR to_regprocedure('auth.uid()') IS NULL
     OR to_regprocedure('extensions.digest(bytea,text)') IS NULL THEN
    RAISE EXCEPTION 'Shipment Cost AP payable lifecycle prerequisites are missing';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='contacts'
      AND column_name IN ('current_balance','contact_name','contact_type','company_id','is_deleted')
    GROUP BY table_schema,table_name HAVING count(*)=5
  ) OR NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='bank_accounts'
      AND column_name IN ('current_balance','is_active','is_deleted','company_id')
    GROUP BY table_schema,table_name HAVING count(*)=4
  ) OR NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='ledger'
      AND column_name IN ('company_id','account_code','debit','credit','entry_group_id','ref_id','description','created_at','bank_account_id')
    GROUP BY table_schema,table_name HAVING count(*)=9
  ) OR NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='company_currency_settings'
      AND column_name='functional_currency_code'
  ) THEN
    RAISE EXCEPTION 'Shipment Cost AP payable source columns do not match audited schema';
  END IF;
END;
$preflight$;

ALTER TABLE public.shipment_cost_payables
  ADD COLUMN IF NOT EXISTS recognition_date date;
COMMENT ON COLUMN public.shipment_cost_payables.status IS
  'Recognition-time state only; current settlement state must be derived from immutable settlement rows and their verified ledger groups.';

DO $payable_constraints$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='shipment_cost_payables_recognition_date_check') THEN
    ALTER TABLE public.shipment_cost_payables
      ADD CONSTRAINT shipment_cost_payables_recognition_date_check CHECK (recognition_date IS NOT NULL) NOT VALID;
  END IF;
END;
$payable_constraints$;

ALTER TABLE public.shipment_cost_lines
  ADD COLUMN IF NOT EXISTS recognized_by uuid REFERENCES public.profiles(id) ON DELETE RESTRICT,
  ADD COLUMN IF NOT EXISTS recognized_at timestamptz,
  ADD COLUMN IF NOT EXISTS recognition_method text;

DO $constraints$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='shipment_cost_lines_recognition_state_check') THEN
    ALTER TABLE public.shipment_cost_lines
      ADD CONSTRAINT shipment_cost_lines_recognition_state_check CHECK (
        (posting_status='unposted' AND recognized_by IS NULL AND recognized_at IS NULL AND recognition_method IS NULL)
        OR
        (posting_status='posted' AND recognized_by IS NOT NULL AND recognized_at IS NOT NULL
          AND recognition_method='credit')
        OR posting_status='reversed'
      ) NOT VALID;
  END IF;
END;
$constraints$;

CREATE TABLE IF NOT EXISTS public.shipment_cost_finance_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  request_type text NOT NULL CHECK(request_type IN ('recognize_credit','settle_payable')),
  idempotency_key text NOT NULL,
  request_hash text NOT NULL CHECK(request_hash ~ '^[0-9a-f]{64}$'),
  response jsonb NOT NULL,
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_cost_finance_requests_company_key
    UNIQUE(company_id,request_type,idempotency_key),
  CONSTRAINT shipment_cost_finance_requests_key_check
    CHECK(length(trim(idempotency_key)) BETWEEN 8 AND 128)
);
ALTER TABLE public.shipment_cost_finance_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.shipment_cost_finance_requests FROM PUBLIC,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION public.fn_shipment_cost_finance_request_immutable()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,public,pg_temp
AS $fn$
BEGIN
  RAISE EXCEPTION 'Shipment Cost finance idempotency records are immutable' USING ERRCODE='55000';
END;
$fn$;
DROP TRIGGER IF EXISTS shipment_cost_finance_requests_immutable ON public.shipment_cost_finance_requests;
CREATE TRIGGER shipment_cost_finance_requests_immutable
BEFORE UPDATE OR DELETE ON public.shipment_cost_finance_requests
FOR EACH ROW EXECUTE FUNCTION public.fn_shipment_cost_finance_request_immutable();

CREATE OR REPLACE FUNCTION public.fn_shipment_cost_finance_replay(
  p_company_id uuid,p_request_type text,p_idempotency_key text,p_payload jsonb
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
DECLARE v_hash text; v_old_hash text; v_response jsonb;
BEGIN
  IF p_idempotency_key IS NULL OR length(trim(p_idempotency_key)) NOT BETWEEN 8 AND 128 THEN
    RAISE EXCEPTION 'A valid Shipment Cost finance idempotency key is required' USING ERRCODE='22023';
  END IF;
  v_hash:=encode(extensions.digest(convert_to(p_payload::text,'UTF8'),'sha256'),'hex');
  PERFORM pg_advisory_xact_lock(hashtextextended(
    p_company_id::text||':shipment-cost-finance:'||p_request_type||':'||trim(p_idempotency_key),0));
  SELECT request_hash,response INTO v_old_hash,v_response
  FROM public.shipment_cost_finance_requests
  WHERE company_id=p_company_id AND request_type=p_request_type
    AND idempotency_key=trim(p_idempotency_key);
  IF FOUND THEN
    IF v_old_hash IS DISTINCT FROM v_hash THEN
      RAISE EXCEPTION 'Shipment Cost finance idempotency key reused with different payload' USING ERRCODE='22023';
    END IF;
    RETURN v_response||jsonb_build_object('idempotent_replay',true);
  END IF;
  RETURN NULL;
END;
$fn$;

CREATE OR REPLACE FUNCTION public.fn_shipment_cost_finance_store(
  p_company_id uuid,p_user_id uuid,p_request_type text,p_idempotency_key text,
  p_payload jsonb,p_response jsonb
)
RETURNS void LANGUAGE sql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
  INSERT INTO public.shipment_cost_finance_requests(
    company_id,request_type,idempotency_key,request_hash,response,created_by
  )
  VALUES(p_company_id,p_request_type,trim(p_idempotency_key),
    encode(extensions.digest(convert_to(p_payload::text,'UTF8'),'sha256'),'hex'),
    p_response,p_user_id);
$fn$;

-- Extend the #137 row guard with exactly one additional transition:
-- Approved/Unposted -> Approved/Posted through the Credit recognition RPC only.
CREATE OR REPLACE FUNCTION public.fn_guard_shipment_cost_approval_transition()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
DECLARE
  v_actor uuid:=auth.uid();
  v_approval_rpc boolean:=coalesce(current_setting('app.shipment_cost_approval_rpc',true),'')='on';
  v_posting_rpc boolean:=coalesce(current_setting('app.shipment_cost_posting_rpc',true),'')='on';
BEGIN
  IF TG_OP='DELETE' THEN
    IF OLD.approval_status<>'draft' OR OLD.posting_status<>'unposted' THEN
      RAISE EXCEPTION 'Submitted, reviewed or posted Shipment Cost is immutable' USING ERRCODE='55000';
    END IF;
    RETURN OLD;
  END IF;

  IF v_posting_rpc THEN
    IF v_actor IS NULL OR OLD.approval_status<>'approved' OR OLD.posting_status<>'unposted'
       OR NEW.approval_status IS DISTINCT FROM OLD.approval_status
       OR NEW.posting_status<>'posted'
       OR NEW.company_id IS DISTINCT FROM OLD.company_id OR NEW.id IS DISTINCT FROM OLD.id
       OR NEW.recognized_by IS DISTINCT FROM v_actor OR NEW.recognized_at IS NULL
       OR NEW.recognition_method IS DISTINCT FROM 'credit'
       OR (to_jsonb(NEW)-ARRAY['posting_status','recognized_by','recognized_at','recognition_method','updated_at'])
          IS DISTINCT FROM
          (to_jsonb(OLD)-ARRAY['posting_status','recognized_by','recognized_at','recognition_method','updated_at']) THEN
      RAISE EXCEPTION 'Only a valid Approved-to-Credit-Posted transition is allowed' USING ERRCODE='55000';
    END IF;
    RETURN NEW;
  END IF;

  IF v_approval_rpc THEN
    IF v_actor IS NULL OR NEW.company_id IS DISTINCT FROM OLD.company_id
       OR NEW.id IS DISTINCT FROM OLD.id OR NEW.posting_status IS DISTINCT FROM OLD.posting_status
       OR NEW.posting_status<>'unposted'
       OR NEW.fx_conversion_snapshot_id IS DISTINCT FROM OLD.fx_conversion_snapshot_id
       OR NEW.fx_rate_id IS DISTINCT FROM OLD.fx_rate_id
       OR NEW.amount IS DISTINCT FROM OLD.amount OR NEW.currency_code IS DISTINCT FROM OLD.currency_code
       OR NEW.functional_amount IS DISTINCT FROM OLD.functional_amount
       OR NEW.functional_currency_code IS DISTINCT FROM OLD.functional_currency_code
       OR NEW.recognized_by IS DISTINCT FROM OLD.recognized_by
       OR NEW.recognized_at IS DISTINCT FROM OLD.recognized_at
       OR NEW.recognition_method IS DISTINCT FROM OLD.recognition_method THEN
      RAISE EXCEPTION 'Invalid Shipment Cost approval transition' USING ERRCODE='55000';
    END IF;

    IF OLD.approval_status='draft' AND NEW.approval_status='submitted' THEN
      IF NEW.submitted_by IS DISTINCT FROM v_actor OR NEW.submitted_at IS NULL
         OR NEW.reviewed_by IS NOT NULL OR NEW.reviewed_at IS NOT NULL OR NEW.rejection_reason IS NOT NULL
         OR (to_jsonb(NEW)-ARRAY['approval_status','submitted_by','submitted_at','updated_at'])
            IS DISTINCT FROM
            (to_jsonb(OLD)-ARRAY['approval_status','submitted_by','submitted_at','updated_at']) THEN
        RAISE EXCEPTION 'Only a valid Draft-to-Submitted transition is allowed' USING ERRCODE='55000';
      END IF;
      RETURN NEW;
    ELSIF OLD.approval_status='submitted' AND NEW.approval_status IN ('approved','rejected') THEN
      IF NEW.reviewed_by IS DISTINCT FROM v_actor OR NEW.reviewed_at IS NULL
         OR NEW.submitted_by IS DISTINCT FROM OLD.submitted_by
         OR NEW.submitted_at IS DISTINCT FROM OLD.submitted_at
         OR (NEW.approval_status='approved' AND NEW.rejection_reason IS NOT NULL)
         OR (NEW.approval_status='rejected' AND length(trim(coalesce(NEW.rejection_reason,''))) NOT BETWEEN 5 AND 500)
         OR (to_jsonb(NEW)-ARRAY['approval_status','reviewed_by','reviewed_at','rejection_reason','updated_at'])
            IS DISTINCT FROM
            (to_jsonb(OLD)-ARRAY['approval_status','reviewed_by','reviewed_at','rejection_reason','updated_at']) THEN
        RAISE EXCEPTION 'Only a valid Submitted-to-Reviewed transition is allowed' USING ERRCODE='55000';
      END IF;
      RETURN NEW;
    END IF;
    RAISE EXCEPTION 'Unsupported Shipment Cost approval state transition' USING ERRCODE='55000';
  END IF;

  IF OLD.approval_status<>'draft' OR OLD.posting_status<>'unposted' THEN
    RAISE EXCEPTION 'Submitted, reviewed or posted Shipment Cost is immutable' USING ERRCODE='55000';
  END IF;
  RETURN NEW;
END;
$fn$;

CREATE OR REPLACE FUNCTION public.rpc_post_shipment_cost_payable_v1(
  p_cost_line_id uuid,p_recognition_date date,p_idempotency_key text
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,extensions,public,pg_temp
AS $fn$
DECLARE
  v_company uuid; v_user uuid; v_line public.shipment_cost_lines%ROWTYPE;
  v_supplier_name text; v_date date;
  v_payload jsonb; v_replay jsonb; v_response jsonb;
  v_payable_id uuid:=gen_random_uuid(); v_group_id uuid:=gen_random_uuid();
  v_amount numeric; v_before jsonb; v_functional_currency text;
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
  SELECT functional_currency_code INTO v_functional_currency
  FROM public.company_currency_settings WHERE company_id=v_company;
  IF v_functional_currency IS DISTINCT FROM 'MMK' OR v_line.currency_code IS DISTINCT FROM 'MMK' THEN
    RAISE EXCEPTION 'This migration enables MMK-only Shipment Cost AP recognition; foreign-currency recognition is enabled only by the separately reviewed FX migration' USING ERRCODE='55000';
  END IF;
  IF v_line.capitalization_class IS DISTINCT FROM 'operating_expense' THEN
    RAISE EXCEPTION 'Shipment Cost AP credit recognition is restricted to operating expenses until landed-cost allocation is implemented' USING ERRCODE='22023';
  END IF;
  IF v_line.payee_contact_id IS NULL THEN
    RAISE EXCEPTION 'Credit recognition requires an explicit supplier/payee' USING ERRCODE='22023';
  END IF;
  IF v_line.fx_conversion_snapshot_id IS NULL
     OR v_line.functional_currency_code IS NULL OR v_line.functional_amount IS NULL
     OR v_line.functional_currency_code IS DISTINCT FROM v_line.currency_code
     OR v_line.functional_amount IS DISTINCT FROM v_line.amount
     OR v_line.fx_rate IS DISTINCT FROM 1::numeric THEN
    RAISE EXCEPTION 'Credit recognition is currently restricted to a verified same-currency FX snapshot' USING ERRCODE='22023';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.fx_conversion_snapshots s
    WHERE s.company_id=v_company AND s.id=v_line.fx_conversion_snapshot_id
      AND s.source_type='shipment_cost_line' AND s.source_id=v_line.id::text
      AND s.source_amount=v_line.amount AND s.source_currency_code=v_line.currency_code
      AND s.functional_amount=v_line.amount AND s.functional_currency_code=v_line.currency_code
      AND s.fx_rate=1 AND s.fx_rate_id IS NULL
      AND s.transaction_date=(v_line.incurred_at AT TIME ZONE
        (SELECT c.accounting_timezone FROM public.companies c WHERE c.id=v_company))::date
  ) THEN
    RAISE EXCEPTION 'A verified immutable same-currency source-bound FX snapshot is required' USING ERRCODE='22023';
  END IF;

  v_date:=coalesce(p_recognition_date,public.fn_company_accounting_date(v_company,now()));
  PERFORM public.fn_assert_accounting_period_open_date(v_company,v_date);

  IF NOT EXISTS (
    SELECT 1 FROM public.company_chart_of_accounts c
    JOIN public.chart_of_accounts a ON a.code=c.code
    WHERE c.company_id=v_company AND c.code='5200' AND c.is_active=true
      AND lower(c.account_type)='expense' AND lower(a.account_type)='expense'
  ) OR NOT EXISTS (
    SELECT 1 FROM public.company_chart_of_accounts c
    JOIN public.chart_of_accounts a ON a.code=c.code
    WHERE c.company_id=v_company AND c.code='2100' AND c.is_active=true
      AND lower(c.account_type)='liability' AND lower(a.account_type)='liability'
  ) THEN
    RAISE EXCEPTION 'Active company COA mappings for Freight Clearing (5200) and Accounts Payable (2100) are required' USING ERRCODE='22023';
  END IF;

  SELECT c.contact_name INTO v_supplier_name
  FROM public.contacts c
  WHERE c.id=v_line.payee_contact_id AND c.company_id=v_company
    AND lower(c.contact_type)='supplier' AND NOT coalesce(c.is_deleted,false)
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Shipment Cost payee must be an active same-company supplier' USING ERRCODE='42501'; END IF;

  v_amount:=v_line.functional_amount;
  v_before:=jsonb_build_object('posting_status',v_line.posting_status,'approval_status',v_line.approval_status);
  PERFORM set_config('app.shipment_cost_posting_rpc','on',true);
  UPDATE public.shipment_cost_lines
  SET posting_status='posted',recognized_by=v_user,recognized_at=now(),
      recognition_method='credit',updated_at=now()
  WHERE company_id=v_company AND id=p_cost_line_id
  RETURNING * INTO v_line;
  PERFORM set_config('app.shipment_cost_posting_rpc','off',true);

  INSERT INTO public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at)
  VALUES
    (v_company,'5200',v_amount,0,v_group_id,p_cost_line_id,'Shipment Cost Credit Recognition - '||v_supplier_name,now()),
    (v_company,'2100',0,v_amount,v_group_id,p_cost_line_id,'Shipment Cost Payable - '||v_supplier_name,now());

  INSERT INTO public.shipment_cost_payables(
    id,company_id,cost_line_id,payee_contact_id,currency_code,recognized_amount,
    ledger_entry_group_id,recognized_at,recognition_date,status,created_by
  ) VALUES(
    v_payable_id,v_company,p_cost_line_id,v_line.payee_contact_id,
    v_line.currency_code,v_line.amount,v_group_id,now(),v_date,'open',v_user
  );

  UPDATE public.contacts SET current_balance=coalesce(current_balance,0)+v_amount
  WHERE id=v_line.payee_contact_id AND company_id=v_company;

  INSERT INTO public.shipment_cost_events(
    company_id,cost_line_id,event_type,actor_profile_id,before_snapshot,after_snapshot
  ) VALUES(
    v_company,p_cost_line_id,'payable_recognized',v_user,v_before,
    jsonb_build_object('posting_status','posted','recognition_method','credit',
      'payable_id',v_payable_id,'ledger_entry_group_id',v_group_id,
      'recognized_amount',v_line.amount,'currency_code',v_line.currency_code,
      'functional_amount',v_amount,'functional_currency_code',v_line.functional_currency_code,
      'recognition_date',v_date)
  );

  v_response:=jsonb_build_object('success',true,'cost_line_id',p_cost_line_id,
    'payable_id',v_payable_id,'ledger_entry_group_id',v_group_id,
    'recognition_status','recognized_credit','recognized_amount',v_line.amount,
    'currency_code',v_line.currency_code,'recognition_date',v_date,'idempotent_replay',false);
  PERFORM public.fn_shipment_cost_finance_store(
    v_company,v_user,'recognize_credit',p_idempotency_key,v_payload,v_response
  );
  RETURN v_response;
END;
$fn$;

CREATE OR REPLACE FUNCTION public.rpc_settle_shipment_cost_payable_v1(
  p_payable_id uuid,p_amount numeric,p_payment_method text,
  p_bank_account_id uuid,p_settlement_date date,p_idempotency_key text
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,extensions,public,pg_temp
AS $fn$
DECLARE
  v_company uuid; v_user uuid; v_payable public.shipment_cost_payables%ROWTYPE;
  v_supplier_balance numeric; v_supplier_name text; v_bank_balance numeric;
  v_date date; v_method text:=lower(trim(coalesce(p_payment_method,'')));
  v_paid numeric; v_outstanding numeric; v_functional_currency text;
  v_payload jsonb; v_replay jsonb; v_response jsonb;
  v_settlement_id uuid:=gen_random_uuid(); v_group_id uuid:=gen_random_uuid();
  v_before jsonb;
BEGIN
  SELECT a.company_id,a.user_id INTO v_company,v_user
  FROM public.fn_shipment_cost_assert_finance_access() a;

  IF p_payable_id IS NULL OR p_amount IS NULL OR p_amount<=0
     OR p_amount::text IN ('NaN','Infinity','-Infinity')
     OR v_method NOT IN ('cash','bank') THEN
    RAISE EXCEPTION 'A valid payable, finite positive amount and cash/bank method are required' USING ERRCODE='22023';
  END IF;
  IF (v_method='bank' AND p_bank_account_id IS NULL)
     OR (v_method='cash' AND p_bank_account_id IS NOT NULL) THEN
    RAISE EXCEPTION 'Bank settlement requires one bank account; cash settlement must not include a bank account' USING ERRCODE='22023';
  END IF;

  v_payload:=jsonb_build_object('payable_id',p_payable_id,'amount',p_amount,
    'payment_method',v_method,'bank_account_id',p_bank_account_id,'settlement_date',p_settlement_date);
  v_replay:=public.fn_shipment_cost_finance_replay(v_company,'settle_payable',p_idempotency_key,v_payload);
  IF v_replay IS NOT NULL THEN RETURN v_replay; END IF;

  SELECT * INTO v_payable FROM public.shipment_cost_payables
  WHERE company_id=v_company AND id=p_payable_id FOR UPDATE;
  IF NOT FOUND OR v_payable.status<>'open' THEN
    RAISE EXCEPTION 'An open Shipment Cost payable was not found in the active company' USING ERRCODE='42501';
  END IF;
  SELECT functional_currency_code INTO v_functional_currency
  FROM public.company_currency_settings WHERE company_id=v_company;
  IF v_payable.currency_code IS DISTINCT FROM 'MMK' OR v_functional_currency IS DISTINCT FROM 'MMK' THEN
    RAISE EXCEPTION 'Shipment Cost AP settlement is restricted to MMK until currency-aware Cash/Bank subledgers are available' USING ERRCODE='55000';
  END IF;
  IF v_method<>'bank' THEN
    RAISE EXCEPTION 'Cash settlement is disabled until a Cash Drawer, open custody shift and available Drawer balance are enforced' USING ERRCODE='55000';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.shipment_cost_lines l
    WHERE l.company_id=v_company AND l.id=v_payable.cost_line_id
      AND l.approval_status='approved' AND l.posting_status='posted'
      AND l.recognition_method='credit' AND l.payee_contact_id=v_payable.payee_contact_id
      AND l.currency_code=v_payable.currency_code AND l.amount=v_payable.recognized_amount
  ) THEN
    RAISE EXCEPTION 'Shipment Cost payable source is no longer a verified posted Credit obligation' USING ERRCODE='22023';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.ledger l
    WHERE l.company_id=v_company AND l.entry_group_id=v_payable.ledger_entry_group_id
    GROUP BY l.company_id,l.entry_group_id
    HAVING count(*)=2
      AND count(*) FILTER (WHERE l.ref_id=v_payable.cost_line_id
        AND l.account_code='5200' AND l.debit=v_payable.recognized_amount AND l.credit=0)=1
      AND count(*) FILTER (WHERE l.ref_id=v_payable.cost_line_id
        AND l.account_code='2100' AND l.debit=0 AND l.credit=v_payable.recognized_amount)=1
      AND sum(l.debit)=v_payable.recognized_amount
      AND sum(l.credit)=v_payable.recognized_amount
  ) THEN
    RAISE EXCEPTION 'Shipment Cost payable recognition journal is missing or does not match the immutable payable source' USING ERRCODE='22023';
  END IF;

  v_date:=coalesce(p_settlement_date,public.fn_company_accounting_date(v_company,now()));
  PERFORM public.fn_assert_accounting_period_open_date(v_company,v_date);

  SELECT coalesce(sum(s.amount),0) INTO v_paid
  FROM public.shipment_cost_settlements s
  WHERE s.company_id=v_company AND s.payable_id=p_payable_id;
  IF EXISTS (
    SELECT 1
    FROM public.shipment_cost_settlements s
    LEFT JOIN LATERAL (
      SELECT count(*)::integer AS line_count,
        coalesce(sum(l.debit) FILTER (WHERE l.account_code='2100'),0) AS ap_debit,
        coalesce(sum(l.credit) FILTER (WHERE l.account_code='2100'),0) AS ap_credit,
        coalesce(sum(l.debit) FILTER (WHERE l.account_code='1001'),0) AS cash_debit,
        coalesce(sum(l.credit) FILTER (WHERE l.account_code='1001'),0) AS cash_credit
      FROM public.ledger l
      WHERE l.company_id=s.company_id AND l.entry_group_id=s.ledger_entry_group_id
        AND l.ref_id=s.id
    ) j ON true
    WHERE s.company_id=v_company AND s.payable_id=p_payable_id
      AND (j.line_count<>2 OR j.ap_debit<>s.amount OR j.ap_credit<>0
        OR j.cash_debit<>0 OR j.cash_credit<>s.amount)
  ) THEN
    RAISE EXCEPTION 'A Shipment Cost settlement journal group is missing or does not exactly match its immutable payment source; settlement is blocked' USING ERRCODE='22023';
  END IF;
  v_outstanding:=v_payable.recognized_amount-v_paid;
  IF v_outstanding<=0 OR p_amount>v_outstanding THEN
    RAISE EXCEPTION 'Settlement exceeds the verified outstanding Shipment Cost payable' USING ERRCODE='22023';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.company_chart_of_accounts c
    JOIN public.chart_of_accounts a ON a.code=c.code
    WHERE c.company_id=v_company AND c.code='2100' AND c.is_active=true
      AND lower(c.account_type)='liability' AND lower(a.account_type)='liability'
  ) OR NOT EXISTS (
    SELECT 1 FROM public.company_chart_of_accounts c
    JOIN public.chart_of_accounts a ON a.code=c.code
    WHERE c.company_id=v_company AND c.code='1001' AND c.is_active=true
      AND lower(c.account_type)='asset' AND lower(a.account_type)='asset'
  ) THEN
    RAISE EXCEPTION 'Active company COA mappings for AP (2100) and Cash/Bank (1001) are required' USING ERRCODE='22023';
  END IF;

  SELECT c.current_balance,c.contact_name INTO v_supplier_balance,v_supplier_name
  FROM public.contacts c
  WHERE c.id=v_payable.payee_contact_id AND c.company_id=v_company
    AND lower(c.contact_type) ='supplier' AND NOT coalesce(c.is_deleted,false)
  FOR UPDATE;
  IF NOT FOUND OR coalesce(v_supplier_balance,0)<p_amount THEN
    RAISE EXCEPTION 'Supplier balance is insufficient or supplier is inactive' USING ERRCODE='22023';
  END IF;

  IF v_method='bank' THEN
    SELECT b.current_balance INTO v_bank_balance
    FROM public.bank_accounts b
    WHERE b.id=p_bank_account_id AND b.company_id=v_company
      AND b.is_active=true AND b.is_deleted=false
    FOR UPDATE;
    IF NOT FOUND OR coalesce(v_bank_balance,0)<p_amount THEN
      RAISE EXCEPTION 'Bank account is missing, inactive or has insufficient balance' USING ERRCODE='22023';
    END IF;
  END IF;

  v_before:=jsonb_build_object('paid_to_date',v_paid,'outstanding_amount',v_outstanding);

  INSERT INTO public.shipment_cost_settlements(
    id,company_id,payable_id,settlement_date,amount,payment_method,bank_account_id,
    ledger_entry_group_id,idempotency_key,request_hash,created_by
  ) VALUES(
    v_settlement_id,v_company,p_payable_id,v_date,p_amount,v_method,p_bank_account_id,
    v_group_id,trim(p_idempotency_key),
    encode(extensions.digest(convert_to(v_payload::text,'UTF8'),'sha256'),'hex'),v_user
  );

  UPDATE public.contacts SET current_balance=coalesce(current_balance,0)-p_amount
  WHERE id=v_payable.payee_contact_id AND company_id=v_company;
  IF v_method='bank' THEN
    UPDATE public.bank_accounts SET current_balance=coalesce(current_balance,0)-p_amount
    WHERE id=p_bank_account_id AND company_id=v_company;
  END IF;

  INSERT INTO public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at,bank_account_id)
  VALUES
    (v_company,'2100',p_amount,0,v_group_id,v_settlement_id,'Shipment Cost AP Settlement - '||v_supplier_name,now(),NULL),
    (v_company,'1001',0,p_amount,v_group_id,v_settlement_id,'Shipment Cost AP Settlement - '||v_supplier_name,now(),p_bank_account_id);

  INSERT INTO public.shipment_cost_events(
    company_id,cost_line_id,event_type,actor_profile_id,before_snapshot,after_snapshot
  ) VALUES(
    v_company,v_payable.cost_line_id,'payable_settled',v_user,v_before,
    jsonb_build_object('settlement_id',v_settlement_id,'amount',p_amount,
      'payment_method',v_method,'bank_account_id',p_bank_account_id,
      'settlement_date',v_date,'ledger_entry_group_id',v_group_id,
      'paid_to_date',v_paid+p_amount,
      'outstanding_amount',v_payable.recognized_amount-v_paid-p_amount)
  );

  v_response:=jsonb_build_object('success',true,'payable_id',p_payable_id,
    'settlement_id',v_settlement_id,'ledger_entry_group_id',v_group_id,
    'paid_to_date',v_paid+p_amount,'outstanding_amount',v_payable.recognized_amount-v_paid-p_amount,
    'settlement_status',CASE WHEN v_paid+p_amount=v_payable.recognized_amount THEN 'paid' ELSE 'partially_paid' END,
    'idempotent_replay',false);
  PERFORM public.fn_shipment_cost_finance_store(
    v_company,v_user,'settle_payable',p_idempotency_key,v_payload,v_response
  );
  RETURN v_response;
END;
$fn$;

REVOKE ALL ON FUNCTION public.fn_shipment_cost_finance_request_immutable() FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.fn_shipment_cost_finance_replay(uuid,text,text,jsonb) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.fn_shipment_cost_finance_store(uuid,uuid,text,text,jsonb,jsonb) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.rpc_post_shipment_cost_payable_v1(uuid,date,text) FROM PUBLIC,anon,service_role;
REVOKE ALL ON FUNCTION public.rpc_settle_shipment_cost_payable_v1(uuid,numeric,text,uuid,date,text) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.rpc_post_shipment_cost_payable_v1(uuid,date,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_settle_shipment_cost_payable_v1(uuid,numeric,text,uuid,date,text) TO authenticated;

CREATE INDEX IF NOT EXISTS shipment_cost_finance_requests_company_type_idx
  ON public.shipment_cost_finance_requests(company_id,request_type,created_at DESC);
CREATE INDEX IF NOT EXISTS shipment_cost_settlements_company_payable_date_idx
  ON public.shipment_cost_settlements(company_id,payable_id,settlement_date,id);

NOTIFY pgrst,'reload schema';
COMMIT;
