BEGIN;

DO $preflight$
BEGIN
  IF to_regclass('public.purchases') IS NULL
     OR to_regclass('public.grn') IS NULL
     OR to_regclass('public.ap_payments') IS NULL
     OR to_regclass('public.purchase_shipment_costs') IS NULL
     OR to_regclass('public.audit_events') IS NULL
     OR to_regclass('public.currency_master') IS NULL
     OR to_regclass('public.company_currency_settings') IS NULL
     OR to_regclass('public.fx_rates') IS NULL
     OR to_regprocedure('public.rpc_save_purchase_draft_v2(uuid,uuid,jsonb,numeric)') IS NULL
     OR to_regprocedure('public.current_company_id()') IS NULL
     OR to_regprocedure('public.fn_assert_manual_permission(text[])') IS NULL THEN
    RAISE EXCEPTION 'Purchase currency foundation prerequisites are missing';
  END IF;
END
$preflight$;

-- NULL is deliberately retained for historical rows whose currency was never
-- recorded. The default applies only to newly inserted rows.
ALTER TABLE public.purchases
  ADD COLUMN IF NOT EXISTS purchase_currency_code text;
ALTER TABLE public.purchases
  ALTER COLUMN purchase_currency_code SET DEFAULT 'MMK';

DO $constraints$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid='public.purchases'::regclass
      AND conname='purchases_currency_code_fk'
  ) THEN
    ALTER TABLE public.purchases
      ADD CONSTRAINT purchases_currency_code_fk
      FOREIGN KEY (purchase_currency_code)
      REFERENCES public.currency_master(currency_code)
      ON DELETE RESTRICT
      NOT VALID;
  END IF;
END
$constraints$;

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

  IF p_purchase_id IS NOT NULL THEN
    SELECT * INTO v_existing
    FROM public.purchases p
    WHERE p.id=p_purchase_id AND p.company_id=v_company
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Purchase not found in active company' USING ERRCODE='42501';
    END IF;
    v_previous_currency:=v_existing.purchase_currency_code;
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

REVOKE ALL ON FUNCTION public.rpc_save_purchase_draft_currency_v1(uuid,uuid,jsonb,numeric,text)
  FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.rpc_save_purchase_draft_currency_v1(uuid,uuid,jsonb,numeric,text)
  TO authenticated;

-- The current GRN posting engine writes purchase amounts directly to the
-- functional ledger and stock valuation. Fail closed for non-MMK until the
-- currency-aware GRN recognition engine replaces this path.
CREATE OR REPLACE FUNCTION public.fn_guard_purchase_currency_grn()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $guard$
DECLARE v_currency text;
BEGIN
  IF NEW.purchase_id IS NULL THEN RETURN NEW; END IF;
  SELECT p.purchase_currency_code INTO v_currency
  FROM public.purchases p
  WHERE p.id=NEW.purchase_id AND p.company_id=NEW.company_id;
  IF v_currency IS NULL THEN
    RAISE EXCEPTION 'Legacy Purchase currency is unclassified; confirm its source currency before GRN'
      USING ERRCODE='55000';
  END IF;
  IF v_currency<>'MMK' THEN
    RAISE EXCEPTION 'Foreign-currency Purchase GRN is disabled until functional-currency inventory/AP recognition is available'
      USING ERRCODE='55000';
  END IF;
  RETURN NEW;
END
$guard$;
DROP TRIGGER IF EXISTS purchase_currency_grn_guard ON public.grn;
CREATE TRIGGER purchase_currency_grn_guard
  BEFORE INSERT ON public.grn
  FOR EACH ROW EXECUTE FUNCTION public.fn_guard_purchase_currency_grn();

-- Legacy AP Payment RPCs mutate scalar Supplier/Cash-Bank balances. Reject
-- foreign-currency Purchase allocations at the database boundary as well.
CREATE OR REPLACE FUNCTION public.fn_guard_purchase_currency_ap_payment()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $guard$
DECLARE v_currency text;
BEGIN
  IF NEW.purchase_id IS NULL THEN RETURN NEW; END IF;
  SELECT p.purchase_currency_code INTO v_currency
  FROM public.purchases p
  WHERE p.id=NEW.purchase_id AND p.company_id=NEW.company_id;
  IF v_currency IS NULL THEN
    RAISE EXCEPTION 'Legacy Purchase currency is unclassified; AP settlement is blocked pending explicit review'
      USING ERRCODE='55000';
  END IF;
  IF v_currency<>'MMK' THEN
    RAISE EXCEPTION 'Foreign-currency Purchase settlement is disabled until currency-aware Supplier and Cash/Bank subledgers are available'
      USING ERRCODE='55000';
  END IF;
  RETURN NEW;
END
$guard$;
DROP TRIGGER IF EXISTS purchase_currency_ap_payment_guard ON public.ap_payments;
CREATE TRIGGER purchase_currency_ap_payment_guard
  BEFORE INSERT OR UPDATE OF purchase_id,company_id ON public.ap_payments
  FOR EACH ROW EXECUTE FUNCTION public.fn_guard_purchase_currency_ap_payment();

CREATE OR REPLACE FUNCTION public.fn_guard_purchase_currency_insert()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $guard$
BEGIN
  IF NEW.purchase_currency_code IS NULL THEN
    RAISE EXCEPTION 'New Purchase rows require an explicit transaction currency'
      USING ERRCODE='22023';
  END IF;
  IF NOT EXISTS(
    SELECT 1 FROM public.currency_master c
    WHERE c.currency_code=NEW.purchase_currency_code AND c.is_active
  ) THEN
    RAISE EXCEPTION 'Purchase currency is unsupported or inactive' USING ERRCODE='22023';
  END IF;
  IF NEW.purchase_currency_code<>'MMK' THEN
    IF coalesce(NEW.amount_paid,0)<>0 THEN
      RAISE EXCEPTION 'Foreign-currency Purchase cannot carry a legacy scalar prepayment'
        USING ERRCODE='55000';
    END IF;
    IF coalesce(NEW.transport_fee,0)<>0 THEN
      RAISE EXCEPTION 'Foreign-currency Purchase transport fee is disabled until transport-cost currency support is available'
        USING ERRCODE='55000';
    END IF;
    IF NOT EXISTS(SELECT 1 FROM public.company_currency_settings s WHERE s.company_id=NEW.company_id) THEN
      RAISE EXCEPTION 'Company functional currency must be configured before a foreign-currency Purchase can be saved'
        USING ERRCODE='55000';
    END IF;
  END IF;
  RETURN NEW;
END
$guard$;
DROP TRIGGER IF EXISTS purchase_currency_insert_guard ON public.purchases;
CREATE TRIGGER purchase_currency_insert_guard
  BEFORE INSERT ON public.purchases
  FOR EACH ROW EXECUTE FUNCTION public.fn_guard_purchase_currency_insert();

CREATE OR REPLACE FUNCTION public.fn_guard_purchase_currency_update()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $guard$
BEGIN
  IF NEW.purchase_currency_code IS NULL THEN
    RAISE EXCEPTION 'Purchase currency cannot be cleared; legacy currency requires explicit classification'
      USING ERRCODE='22023';
  END IF;
  IF NEW.purchase_currency_code IS DISTINCT FROM OLD.purchase_currency_code
     OR NEW.amount_paid IS DISTINCT FROM OLD.amount_paid
     OR NEW.transport_fee IS DISTINCT FROM OLD.transport_fee THEN
    IF NEW.purchase_currency_code IS DISTINCT FROM OLD.purchase_currency_code
       AND NEW.purchase_currency_code IS NOT NULL
       AND NOT EXISTS(SELECT 1 FROM public.currency_master c
         WHERE c.currency_code=NEW.purchase_currency_code AND c.is_active) THEN
      RAISE EXCEPTION 'Purchase currency is unsupported or inactive' USING ERRCODE='22023';
    END IF;
    IF EXISTS(SELECT 1 FROM public.grn g WHERE g.purchase_id=NEW.id AND g.company_id=NEW.company_id)
       OR EXISTS(SELECT 1 FROM public.ap_payments ap WHERE ap.purchase_id=NEW.id AND ap.company_id=NEW.company_id)
       OR EXISTS(SELECT 1 FROM public.purchase_shipment_costs sc WHERE sc.purchase_id=NEW.id AND sc.company_id=NEW.company_id)
       OR EXISTS(
         SELECT 1 FROM public.ledger l
         WHERE l.company_id=NEW.company_id
           AND (l.ref_id=NEW.id
             OR (OLD.ledger_entry_group_id IS NOT NULL
                 AND l.entry_group_id=OLD.ledger_entry_group_id)
             OR (NEW.ledger_entry_group_id IS NOT NULL
                 AND l.entry_group_id=NEW.ledger_entry_group_id))
       ) THEN
      RAISE EXCEPTION 'Purchase currency and prepayment are immutable after receipt, payment, shipment cost, or ledger activity'
        USING ERRCODE='55000';
    END IF;
    IF NEW.purchase_currency_code IS NOT NULL AND NEW.purchase_currency_code<>'MMK'
       AND coalesce(NEW.amount_paid,0)<>0 THEN
      RAISE EXCEPTION 'Foreign-currency Purchase cannot carry a legacy scalar prepayment'
        USING ERRCODE='55000';
    END IF;
    IF NEW.purchase_currency_code IS NOT NULL AND NEW.purchase_currency_code<>'MMK'
       AND coalesce(NEW.transport_fee,0)<>0 THEN
      RAISE EXCEPTION 'Foreign-currency Purchase transport fee is disabled until transport-cost currency support is available'
        USING ERRCODE='55000';
    END IF;
    IF NEW.purchase_currency_code IS NOT NULL AND NEW.purchase_currency_code<>'MMK'
       AND NOT EXISTS(SELECT 1 FROM public.company_currency_settings s WHERE s.company_id=NEW.company_id) THEN
      RAISE EXCEPTION 'Company functional currency must be configured before a foreign-currency Purchase can be saved'
        USING ERRCODE='55000';
    END IF;
  END IF;
  RETURN NEW;
END
$guard$;
DROP TRIGGER IF EXISTS purchase_currency_update_guard ON public.purchases;
CREATE TRIGGER purchase_currency_update_guard
  BEFORE UPDATE OF purchase_currency_code,amount_paid,transport_fee ON public.purchases
  FOR EACH ROW EXECUTE FUNCTION public.fn_guard_purchase_currency_update();

CREATE OR REPLACE FUNCTION public.fn_guard_purchase_currency_shipment_cost()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $guard$
DECLARE v_currency text;
BEGIN
  SELECT p.purchase_currency_code INTO v_currency
  FROM public.purchases p
  WHERE p.id=NEW.purchase_id AND p.company_id=NEW.company_id;
  IF v_currency IS NULL THEN
    RAISE EXCEPTION 'Legacy Purchase currency is unclassified; shipment costs are blocked pending explicit review'
      USING ERRCODE='55000';
  END IF;
  IF v_currency<>'MMK' THEN
    RAISE EXCEPTION 'Foreign-currency Purchase shipment costs are disabled until transport-cost currency support is available'
      USING ERRCODE='55000';
  END IF;
  RETURN NEW;
END
$guard$;
DROP TRIGGER IF EXISTS purchase_currency_shipment_cost_guard ON public.purchase_shipment_costs;
CREATE TRIGGER purchase_currency_shipment_cost_guard
  BEFORE INSERT OR UPDATE OF purchase_id,company_id,amount ON public.purchase_shipment_costs
  FOR EACH ROW EXECUTE FUNCTION public.fn_guard_purchase_currency_shipment_cost();

REVOKE ALL ON FUNCTION public.fn_guard_purchase_currency_grn() FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.fn_guard_purchase_currency_ap_payment() FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.fn_guard_purchase_currency_update() FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.fn_guard_purchase_currency_insert() FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.fn_guard_purchase_currency_shipment_cost() FROM PUBLIC,anon,authenticated,service_role;

COMMIT;
