-- Controlled, one-at-a-time classification of eligible legacy Purchase currency.
-- Depends on 20261220235900_purchase_currency_foundation.sql.
BEGIN;

DO $preflight$
BEGIN
  IF current_user <> 'postgres'
     OR to_regclass('public.purchases') IS NULL
     OR to_regclass('public.purchase_items') IS NULL
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.purchases'::regclass AND attname='purchase_currency_code' AND NOT attisdropped)
     OR to_regprocedure('public.rpc_save_purchase_draft_currency_v1(uuid,uuid,jsonb,numeric,text)') IS NULL
     OR to_regclass('public.currency_master') IS NULL
     OR to_regclass('public.company_currency_settings') IS NULL
     OR to_regclass('public.grn') IS NULL
     OR to_regclass('public.ap_payments') IS NULL
     OR to_regclass('public.purchase_shipment_costs') IS NULL
     OR to_regclass('public.audit_events') IS NULL
     OR to_regclass('public.ledger') IS NULL
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.audit_events'::regclass AND attname='request_id' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.purchase_items'::regclass AND attname='purchase_id' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.purchase_items'::regclass AND attname='received_qty' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.purchases'::regclass AND attname='is_received' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.purchases'::regclass AND attname='received_at' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.purchases'::regclass AND attname='amount_paid' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.purchases'::regclass AND attname='prepaid_amount' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.purchases'::regclass AND attname='transport_fee' AND NOT attisdropped)
     OR to_regclass('public.companies') IS NULL
     OR to_regclass('public.profiles') IS NULL
     OR to_regclass('public.roles') IS NULL
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.companies'::regclass AND attname='id' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.profiles'::regclass AND attname='id' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.profiles'::regclass AND attname='role_id' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.roles'::regclass AND attname='id' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.roles'::regclass AND attname='company_id' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.roles'::regclass AND attname='permissions' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.profiles'::regclass AND attname='auth_user_id' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.profiles'::regclass AND attname='company_id' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.profiles'::regclass AND attname='role' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.profiles'::regclass AND attname='permissions' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.profiles'::regclass AND attname='is_active' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.profiles'::regclass AND attname='is_deleted' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.profiles'::regclass AND attname='created_at' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.currency_master'::regclass AND attname='currency_code' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.currency_master'::regclass AND attname='is_active' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.company_currency_settings'::regclass AND attname='company_id' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.company_currency_settings'::regclass AND attname='functional_currency_code' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.grn'::regclass AND attname='purchase_id' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.grn'::regclass AND attname='company_id' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.ap_payments'::regclass AND attname='purchase_id' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.ap_payments'::regclass AND attname='company_id' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.purchase_shipment_costs'::regclass AND attname='purchase_id' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.purchase_shipment_costs'::regclass AND attname='company_id' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.ledger'::regclass AND attname='company_id' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.ledger'::regclass AND attname='ref_id' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.ledger'::regclass AND attname='entry_group_id' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.audit_events'::regclass AND attname='company_id' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.audit_events'::regclass AND attname='user_id' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.audit_events'::regclass AND attname='event_name' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.audit_events'::regclass AND attname='payload_json' AND NOT attisdropped)
     OR NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid='public.purchases'::regclass AND attname='ledger_entry_group_id' AND NOT attisdropped)
     OR to_regclass('public.purchase_currency_classification_requests') IS NOT NULL
     OR to_regclass('public.purchase_currency_write_authorizations') IS NOT NULL
     OR to_regprocedure('public.rpc_classify_legacy_purchase_currency_v1(uuid,text,text,text,uuid,text)') IS NOT NULL
     OR to_regprocedure('public.current_company_id()') IS NULL
     OR to_regprocedure('public.fn_assert_manual_permission(text[])') IS NULL
     OR to_regprocedure('extensions.digest(bytea,text)') IS NULL THEN
    RAISE EXCEPTION 'Purchase currency classification prerequisites are missing or partially applied';
  END IF;
END
$preflight$;

CREATE TABLE public.purchase_currency_classification_requests (
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  idempotency_key text NOT NULL CHECK (length(idempotency_key) BETWEEN 8 AND 128),
  request_hash text NOT NULL CHECK (request_hash ~ '^[0-9a-f]{64}$'),
  request_id uuid NOT NULL,
  response jsonb NOT NULL,
  -- Preserve the actor UUID even if the staff profile is later deleted.
  -- Company deletion is the only supported lifecycle removal for these records.
  created_by uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY(company_id,idempotency_key),
  UNIQUE(company_id,request_id)
);
ALTER TABLE public.purchase_currency_classification_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.purchase_currency_classification_requests FROM PUBLIC,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION public.fn_guard_purchase_currency_classification_request_immutable()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,public,pg_temp
AS $fn$
BEGIN
  -- The Owner company-deletion workflow deletes the parent company after its
  -- profiles. Permit only the resulting FK cascade; direct record deletion and
  -- every UPDATE remain blocked.
  IF TG_OP='DELETE'
     AND current_user='postgres'
     AND NOT EXISTS(SELECT 1 FROM public.companies c WHERE c.id=OLD.company_id) THEN
    RETURN OLD;
  END IF;
  RAISE EXCEPTION 'Purchase currency classification request records are immutable' USING ERRCODE='55000';
END
$fn$;
CREATE TRIGGER purchase_currency_classification_requests_immutable
BEFORE UPDATE OR DELETE ON public.purchase_currency_classification_requests
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_purchase_currency_classification_request_immutable();
REVOKE ALL ON FUNCTION public.fn_guard_purchase_currency_classification_request_immutable() FROM PUBLIC,anon,authenticated,service_role;

-- A caller-settable GUC is not an authorization boundary. Use a private,
-- transaction/backend/Purchase-scoped capability row written only by the
-- SECURITY DEFINER workflows. The caller has no table privileges.
CREATE TABLE public.purchase_currency_write_authorizations (
  transaction_id bigint NOT NULL,
  backend_pid integer NOT NULL,
  purchase_id uuid NOT NULL,
  PRIMARY KEY(transaction_id,backend_pid,purchase_id)
);
ALTER TABLE public.purchase_currency_write_authorizations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.purchase_currency_write_authorizations FROM PUBLIC,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION public.fn_guard_purchase_currency_classification_write()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
BEGIN
  IF NEW.purchase_currency_code IS DISTINCT FROM OLD.purchase_currency_code
     AND NOT EXISTS (
       SELECT 1 FROM public.purchase_currency_write_authorizations a
       WHERE a.transaction_id=txid_current()
         AND a.backend_pid=pg_backend_pid()
         AND a.purchase_id=NEW.id
     ) THEN
    RAISE EXCEPTION 'Purchase currency must be classified through the controlled classification workflow'
      USING ERRCODE='42501';
  END IF;
  RETURN NEW;
END
$fn$;
DROP TRIGGER IF EXISTS purchase_currency_classification_write_guard ON public.purchases;
CREATE TRIGGER purchase_currency_classification_write_guard
BEFORE UPDATE OF purchase_currency_code ON public.purchases
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_purchase_currency_classification_write();
REVOKE ALL ON FUNCTION public.fn_guard_purchase_currency_classification_write() FROM PUBLIC,anon,authenticated,service_role;
REVOKE UPDATE(purchase_currency_code) ON public.purchases FROM PUBLIC,anon,service_role;
REVOKE UPDATE(purchase_currency_code) ON public.purchases FROM authenticated;

-- All user-facing Purchase writes must pass through the SECURITY DEFINER RPC
-- boundary. The current UI uses controlled RPCs; trusted database routines
-- execute as postgres and retain the ability to write.
REVOKE INSERT, UPDATE, DELETE ON public.purchases FROM PUBLIC,anon,authenticated;
DO $purchase_column_acl$
DECLARE v_columns text;
BEGIN
  SELECT string_agg(format('%I',a.attname),',' ORDER BY a.attnum)
    INTO v_columns
  FROM pg_attribute a
  WHERE a.attrelid='public.purchases'::regclass AND a.attnum>0 AND NOT a.attisdropped;
  IF v_columns IS NULL THEN
    RAISE EXCEPTION 'Purchase columns are unavailable for ACL hardening';
  END IF;
  EXECUTE format(
    'REVOKE INSERT (%1$s), UPDATE (%1$s) ON public.purchases FROM PUBLIC,anon,authenticated',
    v_columns
  );
END
$purchase_column_acl$;

-- The existing draft-save wrapper may continue saving already-classified Purchases
-- and newly-created Purchases, but it must never classify a legacy NULL row or
-- change an already-assigned currency without the dedicated audited workflow.
-- Harden the ordinary draft-save wrapper: only new Purchase inserts may set currency here.
-- Legacy NULL rows must use the evidence-backed classification RPC; assigned currency is immutable.
CREATE OR REPLACE FUNCTION public.rpc_save_purchase_draft_currency_v1(
  p_purchase_id uuid,
  p_supplier_id uuid,
  p_items jsonb,
  p_amount_paid numeric,
  p_currency_code text
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,extensions,public,pg_temp
AS $fn$
DECLARE
  v_company uuid:=public.current_company_id();
  v_currency text:=upper(btrim(coalesce(p_currency_code,'')));
  v_functional text;
  v_result jsonb;
  v_purchase_id uuid;
  v_existing public.purchases%rowtype;
  v_actor uuid;
  v_previous_currency text;
BEGIN
  IF auth.uid() IS NULL OR v_company IS NULL THEN
    RAISE EXCEPTION 'Authenticated active company context required' USING ERRCODE='42501';
  END IF;
  PERFORM public.fn_assert_manual_permission(ARRAY['purchases']);
  SELECT p.id INTO v_actor
  FROM public.profiles p
  WHERE p.auth_user_id=auth.uid()::text AND p.company_id=v_company
    AND coalesce(p.is_active,true) AND NOT coalesce(p.is_deleted,false)
  ORDER BY p.created_at NULLS LAST,p.id LIMIT 1;
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Active staff profile not found' USING ERRCODE='42501';
  END IF;

  IF v_currency !~ '^[A-Z]{3}$'
     OR NOT EXISTS(SELECT 1 FROM public.currency_master c
                   WHERE c.currency_code=v_currency AND c.is_active) THEN
    RAISE EXCEPTION 'Purchase currency is unsupported or inactive' USING ERRCODE='22023';
  END IF;

  SELECT s.functional_currency_code INTO v_functional
  FROM public.company_currency_settings s WHERE s.company_id=v_company;

  -- The legacy supplier and cash/bank balances have no currency dimension.
  -- Until those subledgers exist, foreign-currency Purchase prepayments are
  -- rejected rather than being added to a scalar balance.
  IF v_currency<>'MMK' AND coalesce(p_amount_paid,0)<>0 THEN
    RAISE EXCEPTION 'Foreign-currency Purchase prepayment is disabled until currency-aware Cash/Bank and Supplier subledgers are available'
      USING ERRCODE='55000';
  END IF;
  IF v_currency<>'MMK' AND v_functional IS NULL THEN
    RAISE EXCEPTION 'Company functional currency must be configured before a foreign-currency Purchase can be saved'
      USING ERRCODE='55000';
  END IF;

  -- The legacy Purchase RPC initializes a newly-created Product's base_cost and
  -- selling_price from unit_price. Those fields are functional-currency values,
  -- so a foreign transaction price must never flow into that path.
  IF v_currency<>'MMK' AND EXISTS (
    SELECT 1 FROM jsonb_array_elements(coalesce(p_items,'[]'::jsonb)) item
    WHERE nullif(btrim(coalesce(item->>'product_id','')),'') IS NULL
      AND nullif(btrim(coalesce(item->>'new_name',item->>'newName','')),'') IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'Inline Product creation is disabled for foreign-currency Purchase until functional-currency product cost recognition is available'
      USING ERRCODE='55000';
  END IF;

  RAISE NOTICE 'currency wrapper input: purchase_id=% supplier_id=% company=% currency=%',
    p_purchase_id,p_supplier_id,v_company,v_currency;
  IF p_purchase_id IS NOT NULL THEN
    SELECT * INTO v_existing
    FROM public.purchases p
    WHERE p.id=p_purchase_id AND p.company_id=v_company
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Purchase not found in active company' USING ERRCODE='42501';
    END IF;
    v_previous_currency:=v_existing.purchase_currency_code;
    RAISE NOTICE 'currency wrapper existing: id=% previous_currency=% amount_paid=% prepaid_amount=%',
      v_existing.id,v_previous_currency,v_existing.amount_paid,v_existing.prepaid_amount;
    IF v_previous_currency IS NULL THEN
      RAISE EXCEPTION 'Legacy Purchase currency must use the controlled classification workflow with reason and source evidence'
        USING ERRCODE='55000';
    END IF;
    IF v_previous_currency IS DISTINCT FROM v_currency THEN
      RAISE EXCEPTION 'Purchase currency is immutable after initial assignment; use an approved reconciliation workflow'
        USING ERRCODE='55000';
    END IF;
    IF EXISTS(SELECT 1 FROM public.grn g WHERE g.purchase_id=p_purchase_id AND g.company_id=v_company)
       OR EXISTS(SELECT 1 FROM public.ap_payments ap WHERE ap.purchase_id=p_purchase_id AND ap.company_id=v_company)
       OR EXISTS(SELECT 1 FROM public.purchase_shipment_costs sc WHERE sc.purchase_id=p_purchase_id AND sc.company_id=v_company)
       OR EXISTS(
         SELECT 1 FROM public.ledger l
         WHERE l.company_id=v_company
           AND (l.ref_id=p_purchase_id
             OR (v_existing.ledger_entry_group_id IS NOT NULL
                 AND l.entry_group_id=v_existing.ledger_entry_group_id))
       ) THEN
      RAISE EXCEPTION 'Purchase currency and commercial terms are immutable after receipt, payment, shipment cost, or ledger activity'
        USING ERRCODE='55000';
    END IF;
    IF v_currency<>'MMK' AND coalesce(v_existing.amount_paid,0)<>0 THEN
      RAISE EXCEPTION 'A Purchase with an existing prepayment cannot be reclassified as foreign currency'
        USING ERRCODE='55000';
    END IF;
  END IF;

  IF p_purchase_id IS NOT NULL THEN
    UPDATE public.purchases p
    SET purchase_currency_code=v_currency
    WHERE p.id=p_purchase_id AND p.company_id=v_company;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Purchase currency could not be classified in the active company'
        USING ERRCODE='42501';
    END IF;
  END IF;

  v_result:=public.rpc_save_purchase_draft_v2(
    p_purchase_id,p_supplier_id,p_items,coalesce(p_amount_paid,0)
  );
  v_purchase_id:=nullif(v_result->>'purchase_id','')::uuid;
  IF v_purchase_id IS NULL OR coalesce((v_result->>'success')::boolean,false) IS NOT TRUE THEN
    RAISE EXCEPTION 'Purchase draft save was not confirmed' USING ERRCODE='55000';
  END IF;

  IF p_purchase_id IS NULL THEN
    INSERT INTO public.purchase_currency_write_authorizations(transaction_id,backend_pid,purchase_id)
    VALUES(txid_current(),pg_backend_pid(),v_purchase_id);
    UPDATE public.purchases p
    SET purchase_currency_code=v_currency
    WHERE p.id=v_purchase_id AND p.company_id=v_company
      AND NOT coalesce(p.is_received,false)
      AND NOT EXISTS(SELECT 1 FROM public.grn g WHERE g.purchase_id=p.id AND g.company_id=v_company)
      AND NOT EXISTS(SELECT 1 FROM public.ap_payments ap WHERE ap.purchase_id=p.id AND ap.company_id=v_company)
      AND NOT EXISTS(SELECT 1 FROM public.purchase_shipment_costs sc WHERE sc.purchase_id=p.id AND sc.company_id=v_company);
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Purchase currency cannot be changed after receiving or payment activity'
        USING ERRCODE='55000';
    END IF;
    DELETE FROM public.purchase_currency_write_authorizations
    WHERE transaction_id=txid_current() AND backend_pid=pg_backend_pid()
      AND purchase_id=v_purchase_id;
  END IF;

  INSERT INTO public.audit_events(company_id,user_id,event_name,payload_json)
  VALUES(v_company,v_actor,'purchase_currency_saved',jsonb_build_object(
    'purchase_id',v_purchase_id,
    'previous_currency_code',v_previous_currency,
    'purchase_currency_code',v_currency,
    'functional_currency_code',v_functional
  ));

  RETURN v_result || jsonb_build_object('purchase_currency_code',v_currency);
END
$fn$;

REVOKE ALL ON FUNCTION public.rpc_save_purchase_draft_currency_v1(uuid,uuid,jsonb,numeric,text) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.rpc_save_purchase_draft_currency_v1(uuid,uuid,jsonb,numeric,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.rpc_classify_legacy_purchase_currency_v1(
  p_purchase_id uuid,
  p_currency_code text,
  p_reason text,
  p_source_evidence text,
  p_request_id uuid,
  p_idempotency_key text
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,extensions,public,pg_temp
AS $fn$
DECLARE
  v_company uuid:=public.current_company_id();
  v_actor uuid;
  v_currency text:=upper(btrim(coalesce(p_currency_code,'')));
  v_reason text:=nullif(btrim(p_reason),'');
  v_evidence text:=nullif(btrim(p_source_evidence),'');
  v_key text:=btrim(coalesce(p_idempotency_key,''));
  v_hash text;
  v_old_hash text;
  v_response jsonb;
  v_functional_currency text;
  v_actor_role text;
  v_actor_permissions text[];
  v_actor_role_permissions jsonb;
  v_purchase public.purchases%rowtype;
BEGIN
  IF auth.uid() IS NULL OR v_company IS NULL THEN
    RAISE EXCEPTION 'Authenticated active company context required' USING ERRCODE='42501';
  END IF;
  SELECT p.id,lower(btrim(coalesce(p.role,''))),p.permissions,r.permissions
    INTO v_actor,v_actor_role,v_actor_permissions,v_actor_role_permissions
  FROM public.profiles p
  LEFT JOIN public.roles r ON r.id=p.role_id
    AND (r.company_id=p.company_id OR r.company_id IS NULL)
  WHERE p.auth_user_id=auth.uid()::text AND p.company_id=v_company
    AND coalesce(p.is_active,true) AND NOT coalesce(p.is_deleted,false)
  ORDER BY p.created_at NULLS LAST,p.id LIMIT 1;
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Active staff profile not found' USING ERRCODE='42501';
  END IF;
  -- Keep the shared permission/ceiling policy authoritative, and independently
  -- require this sensitive action grant for every non-Owner actor. This avoids
  -- accidental inheritance from a broad Purchase permission in any caller.
  PERFORM public.fn_assert_manual_permission(ARRAY['purchases']::text[]);
  PERFORM public.fn_assert_manual_permission(ARRAY['purchase_currency_classify']::text[]);
  IF v_actor_role IS DISTINCT FROM 'owner' THEN
    IF v_actor_permissions IS NOT NULL THEN
      IF NOT EXISTS (
        SELECT 1 FROM unnest(v_actor_permissions) AS granted(permission)
        WHERE lower(btrim(granted.permission)) IN ('all','purchase_currency_classify')
      ) THEN
        RAISE EXCEPTION 'Purchase currency classification permission is required' USING ERRCODE='42501';
      END IF;
    ELSE
      IF jsonb_typeof(v_actor_role_permissions) IS DISTINCT FROM 'array'
         OR NOT EXISTS (
           SELECT 1 FROM jsonb_array_elements_text(v_actor_role_permissions) AS granted(permission)
           WHERE lower(btrim(granted.permission)) IN ('all','purchase_currency_classify')
         ) THEN
        RAISE EXCEPTION 'Purchase currency classification permission is required' USING ERRCODE='42501';
      END IF;
    END IF;
  END IF;

  IF p_purchase_id IS NULL OR p_request_id IS NULL THEN
    RAISE EXCEPTION 'Purchase ID and request ID are required' USING ERRCODE='22023';
  END IF;
  IF v_currency !~ '^[A-Z]{3}$'
     OR NOT EXISTS(SELECT 1 FROM public.currency_master c
                   WHERE c.currency_code=v_currency AND c.is_active) THEN
    RAISE EXCEPTION 'Purchase currency is unsupported or inactive' USING ERRCODE='22023';
  END IF;
  IF v_reason IS NULL OR length(v_reason) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Classification reason must contain 1 to 500 characters' USING ERRCODE='22023';
  END IF;
  IF v_evidence IS NULL OR length(v_evidence) NOT BETWEEN 1 AND 1000 THEN
    RAISE EXCEPTION 'Source evidence reference must contain 1 to 1000 characters' USING ERRCODE='22023';
  END IF;
  IF v_key<>coalesce(p_idempotency_key,'') OR length(v_key) NOT BETWEEN 8 AND 128 THEN
    RAISE EXCEPTION 'A trimmed idempotency key of 8 to 128 characters is required' USING ERRCODE='22023';
  END IF;

  v_hash:=encode(extensions.digest(convert_to(jsonb_build_object(
    'purchase_id',p_purchase_id,
    'currency_code',v_currency,
    'reason',v_reason,
    'source_evidence',v_evidence,
    'request_id',p_request_id
  )::text,'UTF8'),'sha256'),'hex');

  -- Serializes same-company/same-key requests. Hash mismatch is never treated as replay.
  PERFORM pg_advisory_xact_lock(hashtextextended(
    v_company::text||':purchase-currency-classification:'||v_key,0));
  SELECT request_hash,response INTO v_old_hash,v_response
  FROM public.purchase_currency_classification_requests
  WHERE company_id=v_company AND idempotency_key=v_key;
  IF FOUND THEN
    IF v_old_hash<>v_hash THEN
      RAISE EXCEPTION 'Purchase currency classification idempotency key reused with different payload'
        USING ERRCODE='22023';
    END IF;
    RETURN v_response||jsonb_build_object('idempotent_replay',true);
  END IF;

  SELECT * INTO v_purchase
  FROM public.purchases p
  WHERE p.id=p_purchase_id AND p.company_id=v_company
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Purchase not found in active company' USING ERRCODE='42501';
  END IF;
  IF v_purchase.purchase_currency_code IS NOT NULL THEN
    RAISE EXCEPTION 'Purchase currency is already classified; normal reclassification is not allowed'
      USING ERRCODE='55000';
  END IF;
  IF coalesce(v_purchase.is_received,false)
     OR v_purchase.received_at IS NOT NULL
     OR EXISTS(SELECT 1 FROM public.grn g WHERE g.purchase_id=v_purchase.id AND g.company_id=v_company)
     OR EXISTS(SELECT 1 FROM public.purchase_items pi WHERE pi.purchase_id=v_purchase.id AND coalesce(pi.received_qty,0)>0)
     OR EXISTS(SELECT 1 FROM public.ap_payments ap WHERE ap.purchase_id=v_purchase.id AND ap.company_id=v_company)
     OR EXISTS(SELECT 1 FROM public.purchase_shipment_costs sc WHERE sc.purchase_id=v_purchase.id AND sc.company_id=v_company)
     OR EXISTS(
       SELECT 1 FROM public.ledger l
       WHERE l.company_id=v_company
         AND (l.ref_id=v_purchase.id
           OR (v_purchase.ledger_entry_group_id IS NOT NULL
               AND l.entry_group_id=v_purchase.ledger_entry_group_id))
     ) THEN
    RAISE EXCEPTION 'Purchase has receipt or historical accounting activity; reconciliation workflow is required'
      USING ERRCODE='55000';
  END IF;
  IF coalesce(v_purchase.amount_paid,0)<>0
     OR coalesce(v_purchase.prepaid_amount,0)<>0 THEN
    RAISE EXCEPTION 'Purchase has paid or prepaid value; reconciliation workflow is required'
      USING ERRCODE='55000';
  END IF;

  SELECT s.functional_currency_code INTO v_functional_currency
  FROM public.company_currency_settings s WHERE s.company_id=v_company;
  IF v_currency<>'MMK' AND v_functional_currency IS NULL THEN
    RAISE EXCEPTION 'Company functional currency must be configured before foreign Purchase classification'
      USING ERRCODE='55000';
  END IF;
  IF v_currency<>'MMK' AND coalesce(v_purchase.transport_fee,0)<>0 THEN
    RAISE EXCEPTION 'Foreign Purchase with legacy scalar transport fee requires reconciliation'
      USING ERRCODE='55000';
  END IF;

  INSERT INTO public.purchase_currency_write_authorizations(transaction_id,backend_pid,purchase_id)
  VALUES(txid_current(),pg_backend_pid(),v_purchase.id);
  UPDATE public.purchases
  SET purchase_currency_code=v_currency
  WHERE id=v_purchase.id AND company_id=v_company AND purchase_currency_code IS NULL;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Purchase currency classification lost its eligibility race' USING ERRCODE='40001';
  END IF;
  DELETE FROM public.purchase_currency_write_authorizations
  WHERE transaction_id=txid_current() AND backend_pid=pg_backend_pid()
    AND purchase_id=v_purchase.id;

  v_response:=jsonb_build_object(
    'success',true,
    'purchase_id',v_purchase.id,
    'previous_currency_code',NULL,
    'purchase_currency_code',v_currency,
    'request_id',p_request_id,
    'idempotent_replay',false
  );

  INSERT INTO public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  VALUES(v_company,v_actor,p_request_id,'purchase_currency_classified',jsonb_build_object(
    'purchase_id',v_purchase.id,
    'before',jsonb_build_object('purchase_currency_code',v_purchase.purchase_currency_code),
    'after',jsonb_build_object('purchase_currency_code',v_currency),
    'reason',v_reason,
    'source_evidence',v_evidence,
    'functional_currency_code',v_functional_currency,
    'idempotency_key',v_key
  ));

  INSERT INTO public.purchase_currency_classification_requests(
    company_id,idempotency_key,request_hash,request_id,response,created_by
  ) VALUES(v_company,v_key,v_hash,p_request_id,v_response,v_actor);

  RETURN v_response;
END
$fn$;

REVOKE ALL ON FUNCTION public.rpc_classify_legacy_purchase_currency_v1(uuid,text,text,text,uuid,text)
  FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.rpc_classify_legacy_purchase_currency_v1(uuid,text,text,text,uuid,text)
  TO authenticated;

COMMIT;
