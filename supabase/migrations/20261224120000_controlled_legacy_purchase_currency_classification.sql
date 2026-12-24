BEGIN;

DO $preflight$
BEGIN
  IF to_regclass('public.purchases') IS NULL
     OR to_regclass('public.currency_master') IS NULL
     OR to_regclass('public.company_currency_settings') IS NULL
     OR to_regclass('public.purchase_shipment_costs') IS NULL
     OR to_regclass('public.ap_payments') IS NULL
     OR to_regclass('public.grn') IS NULL
     OR to_regclass('public.ledger') IS NULL
     OR to_regclass('public.audit_events') IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema='public' AND table_name='purchases'
         AND column_name='purchase_currency_code'
     )
     OR NOT EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema='public' AND table_name='audit_events'
         AND column_name='request_id'
     ) THEN
    RAISE EXCEPTION 'Purchase currency foundation must be applied before legacy classification';
  END IF;
END
$preflight$;

CREATE TABLE IF NOT EXISTS public.purchase_currency_classification_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL,
  request_id uuid NOT NULL,
  request_hash text NOT NULL,
  purchase_id uuid NOT NULL,
  actor_profile_id uuid NOT NULL,
  result_json jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(company_id, request_id)
);

ALTER TABLE public.purchase_currency_classification_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.purchase_currency_classification_requests FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.rpc_classify_legacy_purchase_currency_v1(
  p_request_id uuid,
  p_purchase_id uuid,
  p_currency_code text,
  p_reason text,
  p_source_evidence text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,extensions,public,pg_temp
AS $fn$
DECLARE
  v_company uuid := public.current_company_id();
  v_actor uuid;
  v_currency text := upper(btrim(coalesce(p_currency_code,'')));
  v_reason text := btrim(coalesce(p_reason,''));
  v_evidence text := btrim(coalesce(p_source_evidence,''));
  v_hash text;
  v_claimed boolean;
  v_existing public.purchase_currency_classification_requests%rowtype;
  v_purchase public.purchases%rowtype;
  v_functional text;
  v_result jsonb;
BEGIN
  IF auth.uid() IS NULL OR v_company IS NULL THEN
    RAISE EXCEPTION 'Authenticated active company context required' USING ERRCODE='42501';
  END IF;

  PERFORM public.fn_assert_manual_permission(ARRAY['purchase_currency_classify']);

  SELECT p.id INTO v_actor
  FROM public.profiles p
  WHERE p.auth_user_id=auth.uid()::text
    AND p.company_id=v_company
    AND coalesce(p.is_active,true)
    AND NOT coalesce(p.is_deleted,false)
  ORDER BY p.created_at NULLS LAST,p.id
  LIMIT 1;
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Active staff profile not found' USING ERRCODE='42501';
  END IF;

  IF p_request_id IS NULL OR p_purchase_id IS NULL THEN
    RAISE EXCEPTION 'Request ID and Purchase ID are required' USING ERRCODE='22023';
  END IF;
  IF v_currency !~ '^[A-Z]{3}$'
     OR NOT EXISTS (
       SELECT 1 FROM public.currency_master c
       WHERE c.currency_code=v_currency AND c.is_active
     ) THEN
    RAISE EXCEPTION 'Purchase currency is unsupported or inactive' USING ERRCODE='22023';
  END IF;
  IF char_length(v_reason) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Classification reason must contain 1 to 500 characters' USING ERRCODE='22023';
  END IF;
  IF char_length(v_evidence) NOT BETWEEN 3 AND 1000 THEN
    RAISE EXCEPTION 'Source evidence must contain 3 to 1000 characters' USING ERRCODE='22023';
  END IF;

  v_hash := md5(concat_ws(chr(31),p_purchase_id::text,v_currency,v_reason,v_evidence));

  INSERT INTO public.purchase_currency_classification_requests(
    company_id,request_id,request_hash,purchase_id,actor_profile_id
  ) VALUES(v_company,p_request_id,v_hash,p_purchase_id,v_actor)
  ON CONFLICT(company_id,request_id) DO NOTHING;
  v_claimed := FOUND;

  IF NOT v_claimed THEN
    SELECT * INTO v_existing
    FROM public.purchase_currency_classification_requests r
    WHERE r.company_id=v_company AND r.request_id=p_request_id
    FOR UPDATE;
    IF NOT FOUND OR v_existing.request_hash IS DISTINCT FROM v_hash THEN
      RAISE EXCEPTION 'Request ID was already used with a different classification payload'
        USING ERRCODE='22023';
    END IF;
    IF v_existing.result_json IS NULL THEN
      RAISE EXCEPTION 'Classification request is incomplete; retry with a new request ID'
        USING ERRCODE='55000';
    END IF;
    RETURN v_existing.result_json || jsonb_build_object('idempotent_replay',true);
  END IF;

  SELECT * INTO v_purchase
  FROM public.purchases p
  WHERE p.id=p_purchase_id AND p.company_id=v_company
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Purchase not found in active company' USING ERRCODE='42501';
  END IF;

  IF v_purchase.purchase_currency_code IS NOT NULL THEN
    RAISE EXCEPTION 'Purchase currency is already classified' USING ERRCODE='55000';
  END IF;
  IF coalesce(v_purchase.is_received,false)
     OR coalesce(v_purchase.amount_paid,0)<>0
     OR coalesce(v_purchase.prepaid_amount,0)<>0 THEN
    RAISE EXCEPTION 'Purchase has receipt or payment activity and requires Finance reconciliation'
      USING ERRCODE='55000';
  END IF;
  IF EXISTS (
       SELECT 1 FROM public.grn g
       WHERE g.purchase_id=p_purchase_id AND g.company_id=v_company
     )
     OR EXISTS (
       SELECT 1 FROM public.ap_payments ap
       WHERE ap.purchase_id=p_purchase_id AND ap.company_id=v_company
     )
     OR EXISTS (
       SELECT 1 FROM public.purchase_shipment_costs sc
       WHERE sc.purchase_id=p_purchase_id AND sc.company_id=v_company
     )
     OR EXISTS (
       SELECT 1 FROM public.ledger l
       WHERE l.company_id=v_company
         AND (l.ref_id=p_purchase_id
           OR (v_purchase.ledger_entry_group_id IS NOT NULL
             AND l.entry_group_id=v_purchase.ledger_entry_group_id))
     ) THEN
    RAISE EXCEPTION 'Purchase has historical accounting activity and requires Finance reconciliation'
      USING ERRCODE='55000';
  END IF;

  IF v_currency<>'MMK' THEN
    SELECT s.functional_currency_code INTO v_functional
    FROM public.company_currency_settings s
    WHERE s.company_id=v_company;
    IF v_functional IS NULL THEN
      RAISE EXCEPTION 'Company functional currency must be configured before foreign currency classification'
        USING ERRCODE='55000';
    END IF;
    IF coalesce(v_purchase.transport_fee,0)<>0 THEN
      RAISE EXCEPTION 'Foreign currency classification is blocked while legacy transport fee is non-zero'
        USING ERRCODE='55000';
    END IF;
  END IF;

  UPDATE public.purchases p
  SET purchase_currency_code=v_currency
  WHERE p.id=p_purchase_id AND p.company_id=v_company
    AND p.purchase_currency_code IS NULL;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Purchase currency classification did not update exactly one row'
      USING ERRCODE='55000';
  END IF;

  v_result := jsonb_build_object(
    'success',true,
    'purchase_id',p_purchase_id,
    'po_no',v_purchase.po_no,
    'purchase_currency_code',v_currency,
    'idempotent_replay',false
  );

  INSERT INTO public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  VALUES(
    v_company,v_actor,p_request_id,'purchase_currency_classified',
    jsonb_build_object(
      'purchase_id',p_purchase_id,
      'po_no',v_purchase.po_no,
      'previous_currency_code',null,
      'purchase_currency_code',v_currency,
      'reason',v_reason,
      'source_evidence',v_evidence,
      'classification_path','controlled_single_purchase_v1'
    )
  );

  UPDATE public.purchase_currency_classification_requests
  SET result_json=v_result
  WHERE company_id=v_company AND request_id=p_request_id;

  RETURN v_result;
END
$fn$;

REVOKE ALL ON FUNCTION public.rpc_classify_legacy_purchase_currency_v1(uuid,uuid,text,text,text)
  FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.rpc_classify_legacy_purchase_currency_v1(uuid,uuid,text,text,text)
  TO authenticated;

COMMIT;
