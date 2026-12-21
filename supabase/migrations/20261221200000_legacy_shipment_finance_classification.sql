-- Finance-only classification and FX snapshot configuration for captured Legacy Shipments.
-- Does not recognize AP, post GL, settle cash/bank, or allocate GRN inventory.
BEGIN;

DO $preflight$
BEGIN
  IF to_regclass('public.shipment_cost_lines') IS NULL
     OR to_regclass('public.shipment_cost_events') IS NULL
     OR to_regclass('public.shipment_cost_approval_requests') IS NULL
     OR to_regclass('public.fx_conversion_snapshots') IS NULL
     OR to_regclass('public.fx_rates') IS NULL
     OR to_regprocedure('public.fn_shipment_cost_assert_finance_access()') IS NULL
     OR to_regprocedure('public.fn_create_fx_conversion_snapshot_internal(text,text,numeric,text,date,uuid,text)') IS NULL
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns
       WHERE table_schema='public' AND table_name='companies' AND column_name='accounting_timezone') THEN
    RAISE EXCEPTION 'Legacy Shipment Finance Classification prerequisites are missing';
  END IF;
END;
$preflight$;

-- Narrowly permit a Finance RPC to assign an explicitly selected payee to a
-- pending Legacy Shipment capture. All other source identity changes remain blocked.
DO $validator_patch$
DECLARE
  v_def text;
  v_old text := $old$
      IF EXISTS (SELECT 1 FROM public.shipment_cost_allocations a WHERE a.company_id=OLD.company_id AND a.cost_line_id=OLD.id)
         OR EXISTS (SELECT 1 FROM public.shipment_cost_payables p WHERE p.company_id=OLD.company_id AND p.cost_line_id=OLD.id)
         OR EXISTS (SELECT 1 FROM public.shipment_cost_events e WHERE e.company_id=OLD.company_id AND e.cost_line_id=OLD.id) THEN
$old$;
  v_new text := $new$
      IF EXISTS (SELECT 1 FROM public.shipment_cost_allocations a WHERE a.company_id=OLD.company_id AND a.cost_line_id=OLD.id)
         OR EXISTS (SELECT 1 FROM public.shipment_cost_payables p WHERE p.company_id=OLD.company_id AND p.cost_line_id=OLD.id)
         OR (EXISTS (SELECT 1 FROM public.shipment_cost_events e WHERE e.company_id=OLD.company_id AND e.cost_line_id=OLD.id)
             AND NOT (
               OLD.source_kind='legacy_shipment'
               AND NEW.payee_contact_id IS DISTINCT FROM OLD.payee_contact_id
               AND NEW.legacy_shipment_id IS NOT DISTINCT FROM OLD.legacy_shipment_id
               AND NEW.trip_id IS NOT DISTINCT FROM OLD.trip_id
               AND NEW.stage_id IS NOT DISTINCT FROM OLD.stage_id
               AND NEW.currency_code IS NOT DISTINCT FROM OLD.currency_code
               AND OLD.capitalization_class='pending_policy'
               AND OLD.approval_status='draft' AND OLD.posting_status='unposted'
               AND OLD.fx_conversion_snapshot_id IS NULL
               AND (SELECT count(*) FROM public.shipment_cost_events e
                    WHERE e.company_id=OLD.company_id AND e.cost_line_id=OLD.id)=1
               AND EXISTS (SELECT 1 FROM public.shipment_cost_events e
                    WHERE e.company_id=OLD.company_id AND e.cost_line_id=OLD.id
                      AND e.event_type='legacy_shipment_cost_captured')
             )) THEN
$new$;
  v_count integer;
BEGIN
  v_def := pg_get_functiondef('public.fn_validate_shipment_cost_foundation_links()'::regprocedure);
  v_count := (length(v_def)-length(replace(v_def,v_old,''))) / length(v_old);
  IF v_count<>1 THEN
    RAISE EXCEPTION 'Expected exactly one immutable source-history guard clause; found %',v_count;
  END IF;
  EXECUTE replace(v_def,v_old,v_new);
END;
$validator_patch$;

CREATE TABLE public.legacy_shipment_finance_config_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE RESTRICT,
  cost_line_id uuid NOT NULL,
  idempotency_key text NOT NULL,
  request_hash text NOT NULL CHECK(request_hash ~ '^[0-9a-f]{64}$'),
  response jsonb NOT NULL CHECK(jsonb_typeof(response)='object'),
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE(company_id,idempotency_key),
  FOREIGN KEY(company_id,cost_line_id)
    REFERENCES public.shipment_cost_lines(company_id,id) ON DELETE RESTRICT,
  CHECK(length(btrim(idempotency_key)) BETWEEN 8 AND 96)
);
ALTER TABLE public.legacy_shipment_finance_config_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.legacy_shipment_finance_config_requests FROM PUBLIC,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION public.fn_legacy_shipment_finance_config_request_immutable()
RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,public,pg_temp
AS $fn$
BEGIN
  RAISE EXCEPTION 'Legacy Shipment Finance configuration request history is immutable'
    USING ERRCODE='55000';
END
$fn$;
CREATE TRIGGER legacy_shipment_finance_config_requests_immutable
BEFORE UPDATE OR DELETE ON public.legacy_shipment_finance_config_requests
FOR EACH ROW EXECUTE FUNCTION public.fn_legacy_shipment_finance_config_request_immutable();
CREATE TRIGGER legacy_shipment_finance_config_requests_no_truncate
BEFORE TRUNCATE ON public.legacy_shipment_finance_config_requests
FOR EACH STATEMENT EXECUTE FUNCTION public.fn_legacy_shipment_finance_config_request_immutable();

CREATE OR REPLACE FUNCTION public.rpc_configure_legacy_shipment_cost_v1(
  p_cost_line_id uuid,
  p_capitalization_class text,
  p_payee_contact_id uuid,
  p_fx_rate_id uuid,
  p_idempotency_key text
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
DECLARE
  v_company uuid;
  v_actor uuid;
  v_line public.shipment_cost_lines%ROWTYPE;
  v_shipment public.shipments%ROWTYPE;
  v_currency text;
  v_class text:=lower(btrim(coalesce(p_capitalization_class,'')));
  v_key text:=btrim(coalesce(p_idempotency_key,''));
  v_tx_date date;
  v_payload jsonb;
  v_hash text;
  v_old_hash text;
  v_response jsonb;
  v_snapshot jsonb;
  v_snap_row public.fx_conversion_snapshots%ROWTYPE;
  v_before jsonb;
BEGIN
  SELECT a.company_id,a.user_id INTO v_company,v_actor
  FROM public.fn_shipment_cost_assert_finance_access() a;
  IF auth.uid() IS NULL OR v_company IS NULL OR v_actor IS NULL THEN
    RAISE EXCEPTION 'Authenticated active company Finance context required' USING ERRCODE='42501';
  END IF;
  IF p_cost_line_id IS NULL
     OR v_class NOT IN ('operating_expense','capitalizable')
     OR p_payee_contact_id IS NULL
     OR length(v_key) NOT BETWEEN 8 AND 96 THEN
    RAISE EXCEPTION 'A Legacy Shipment cost, supported classification, explicit supplier and valid idempotency key are required'
      USING ERRCODE='22023';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(
    v_company::text||':legacy-shipment-finance-config:'||v_key,0));

  v_payload:=jsonb_build_object(
    'cost_line_id',p_cost_line_id,
    'capitalization_class',v_class,
    'payee_contact_id',p_payee_contact_id,
    'fx_rate_id',p_fx_rate_id
  );
  v_hash:=encode(extensions.digest(convert_to(v_payload::text,'UTF8'),'sha256'),'hex');
  SELECT request_hash,response INTO v_old_hash,v_response
  FROM public.legacy_shipment_finance_config_requests
  WHERE company_id=v_company AND idempotency_key=v_key;
  IF FOUND THEN
    IF v_old_hash<>v_hash THEN
      RAISE EXCEPTION 'Legacy Shipment Finance idempotency key reused with different payload'
        USING ERRCODE='22023';
    END IF;
    RETURN v_response||jsonb_build_object('idempotent_replay',true);
  END IF;

  SELECT * INTO v_line FROM public.shipment_cost_lines
  WHERE company_id=v_company AND id=p_cost_line_id FOR UPDATE;
  IF NOT FOUND OR v_line.source_kind<>'legacy_shipment'
     OR v_line.legacy_shipment_id IS NULL OR v_line.trip_id IS NOT NULL OR v_line.stage_id IS NOT NULL
     OR v_line.capitalization_class<>'pending_policy'
     OR v_line.approval_status<>'draft' OR v_line.posting_status<>'unposted'
     OR v_line.payee_contact_id IS NOT NULL
     OR v_line.fx_conversion_snapshot_id IS NOT NULL
     OR v_line.functional_currency_code IS NOT NULL OR v_line.functional_amount IS NOT NULL
     OR (SELECT count(*) FROM public.shipment_cost_events e
         WHERE e.company_id=v_company AND e.cost_line_id=v_line.id)<>1
     OR NOT EXISTS (SELECT 1 FROM public.shipment_cost_events e
         WHERE e.company_id=v_company AND e.cost_line_id=v_line.id
           AND e.event_type='legacy_shipment_cost_captured') THEN
    RAISE EXCEPTION 'Only an untouched pending Legacy Shipment capture can be configured'
      USING ERRCODE='55000';
  END IF;

  SELECT * INTO v_shipment FROM public.shipments
  WHERE id=v_line.legacy_shipment_id AND company_id=v_company FOR UPDATE;
  IF NOT FOUND OR v_shipment.status<>'delivered'
     OR v_shipment.total_charge IS DISTINCT FROM v_line.amount
     OR v_shipment.currency_code IS DISTINCT FROM v_line.currency_code THEN
    RAISE EXCEPTION 'Legacy Shipment source no longer matches the captured delivered amount and currency'
      USING ERRCODE='55000';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.contacts c
    WHERE c.id=p_payee_contact_id AND c.company_id=v_company
      AND lower(c.contact_type)='supplier' AND NOT coalesce(c.is_deleted,false)
  ) THEN
    RAISE EXCEPTION 'Finance payee must be an explicitly selected active same-company supplier'
      USING ERRCODE='42501';
  END IF;
  IF v_class='capitalizable' AND
     (v_shipment.ref_type IS DISTINCT FROM 'purchase' OR v_shipment.ref_id IS NULL
      OR NOT EXISTS(SELECT 1 FROM public.purchases p
        WHERE p.id=v_shipment.ref_id AND p.company_id=v_company)) THEN
    RAISE EXCEPTION 'Capitalizable Legacy Shipment freight requires a same-company Purchase link'
      USING ERRCODE='22023';
  END IF;

  SELECT (v_line.incurred_at AT TIME ZONE c.accounting_timezone)::date
  INTO v_tx_date FROM public.companies c WHERE c.id=v_company;
  IF v_tx_date IS NULL THEN
    RAISE EXCEPTION 'Company accounting timezone is unavailable' USING ERRCODE='55000';
  END IF;

  v_snapshot:=public.fn_create_fx_conversion_snapshot_internal(
    'shipment_cost_line',v_line.id::text,v_line.amount,v_line.currency_code,
    v_tx_date,p_fx_rate_id,'legacy-shipment-cost:'||v_key
  );
  SELECT * INTO STRICT v_snap_row FROM public.fx_conversion_snapshots
  WHERE company_id=v_company AND id=(v_snapshot->>'snapshot_id')::uuid;

  v_before:=jsonb_build_object(
    'capitalization_class',v_line.capitalization_class,
    'payee_contact_id',v_line.payee_contact_id,
    'fx_conversion_snapshot_id',v_line.fx_conversion_snapshot_id
  );
  UPDATE public.shipment_cost_lines SET
    capitalization_class=v_class,
    payee_contact_id=p_payee_contact_id,
    fx_rate_id=v_snap_row.fx_rate_id,
    fx_conversion_snapshot_id=v_snap_row.id,
    functional_currency_code=v_snap_row.functional_currency_code,
    fx_rate=v_snap_row.fx_rate,
    functional_amount=v_snap_row.functional_amount,
    fx_rate_date=v_snap_row.fx_rate_date,
    fx_source=v_snap_row.fx_rate_source,
    updated_at=now()
  WHERE company_id=v_company AND id=v_line.id
  RETURNING * INTO v_line;

  INSERT INTO public.shipment_cost_events(
    company_id,cost_line_id,event_type,actor_profile_id,
    before_snapshot,after_snapshot,evidence_sha256
  ) VALUES (
    v_company,v_line.id,'legacy_shipment_finance_configured',v_actor,
    v_before,jsonb_build_object(
      'source_kind',v_line.source_kind,
      'legacy_shipment_id',v_line.legacy_shipment_id,
      'capitalization_class',v_line.capitalization_class,
      'payee_contact_id',v_line.payee_contact_id,
      'currency_code',v_line.currency_code,
      'functional_amount',v_line.functional_amount,
      'functional_currency_code',v_line.functional_currency_code,
      'fx_rate_id',v_line.fx_rate_id,
      'fx_conversion_snapshot_id',v_line.fx_conversion_snapshot_id,
      'transaction_date',v_tx_date
    ),v_snap_row.request_hash
  );

  v_response:=jsonb_build_object(
    'success',true,'cost_line_id',v_line.id,
    'capitalization_class',v_line.capitalization_class,
    'payee_contact_id',v_line.payee_contact_id,
    'snapshot_id',v_snap_row.id,
    'functional_amount',v_snap_row.functional_amount,
    'functional_currency_code',v_snap_row.functional_currency_code,
    'idempotent_replay',false
  );
  INSERT INTO public.legacy_shipment_finance_config_requests(
    company_id,cost_line_id,idempotency_key,request_hash,response,created_by
  ) VALUES(v_company,v_line.id,v_key,v_hash,v_response,v_actor);
  RETURN v_response;
END
$fn$;

REVOKE ALL ON FUNCTION public.fn_legacy_shipment_finance_config_request_immutable()
  FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.rpc_configure_legacy_shipment_cost_v1(uuid,text,uuid,uuid,text)
  FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.rpc_configure_legacy_shipment_cost_v1(uuid,text,uuid,uuid,text)
  TO authenticated;

NOTIFY pgrst,'reload schema';
COMMIT;
