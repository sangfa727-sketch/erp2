-- Post manual inventory adjustments to stock and GL atomically.
-- Positive deltas are inventory surplus; negative deltas are shrinkage.
BEGIN;

DO $preflight$
BEGIN
  IF to_regclass('public.opening_stock_entries') IS NULL
     OR to_regclass('public.company_accounting_period_locks') IS NULL
     OR to_regclass('public.ledger_reversal_claims') IS NULL
     OR to_regprocedure('public.fn_assert_accounting_period_open(uuid,timestamp with time zone)') IS NULL
     OR to_regprocedure('public.fn_claim_idempotency(uuid,text,text,uuid)') IS NULL THEN
    RAISE EXCEPTION 'Inventory adjustment requires Opening Stock, period-lock and idempotency foundations';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger
    WHERE tgrelid='public.ledger'::regclass
      AND tgname='trg_guard_ledger_insert_integrity'
      AND NOT tgisinternal AND tgenabled IN ('O','A')
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_trigger
    WHERE tgrelid='public.ledger'::regclass
      AND tgname='trg_validate_ledger_reversal_group'
      AND NOT tgisinternal AND tgenabled IN ('O','A')
      AND tgdeferrable AND tginitdeferred
  ) THEN
    RAISE EXCEPTION 'Active Ledger insert and deferred reversal integrity guards are required';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.chart_of_accounts
    WHERE code='1200' AND account_type='Asset'
  ) OR NOT EXISTS (
    SELECT 1 FROM public.chart_of_accounts
    WHERE code='4100' AND account_type='Revenue'
  ) OR NOT EXISTS (
    SELECT 1 FROM public.chart_of_accounts
    WHERE code='5110' AND account_type='Expense'
  ) THEN
    RAISE EXCEPTION 'Inventory adjustment COA definitions are missing or have unexpected types';
  END IF;
END
$preflight$;

CREATE TABLE IF NOT EXISTS public.inventory_adjustment_entries (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  product_id uuid NOT NULL REFERENCES public.products(id),
  quantity_delta numeric NOT NULL,
  previous_quantity numeric NOT NULL,
  new_quantity numeric NOT NULL,
  landed_unit_cost numeric NOT NULL,
  adjustment_value numeric NOT NULL,
  occurred_at timestamptz NOT NULL,
  reason text NOT NULL,
  journal_entry_group_id uuid NOT NULL UNIQUE,
  request_id uuid NOT NULL,
  created_by uuid NOT NULL REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  reversed_at timestamptz,
  reversal_entry_group_id uuid,
  reversal_request_id uuid,
  reversal_reason text,
  reversed_by uuid REFERENCES public.profiles(id),
  CONSTRAINT inventory_adjustment_delta_check CHECK (
    quantity_delta <> 0 AND quantity_delta::text NOT IN ('NaN','Infinity','-Infinity')
  ),
  CONSTRAINT inventory_adjustment_quantities_check CHECK (
    previous_quantity >= 0 AND new_quantity >= 0
  ),
  CONSTRAINT inventory_adjustment_cost_check CHECK (
    landed_unit_cost > 0 AND landed_unit_cost::text NOT IN ('NaN','Infinity','-Infinity')
    AND adjustment_value > 0 AND adjustment_value::text NOT IN ('NaN','Infinity','-Infinity')
  ),
  CONSTRAINT inventory_adjustment_reversal_check CHECK (
    (reversed_at IS NULL AND reversal_entry_group_id IS NULL AND reversal_request_id IS NULL
      AND reversal_reason IS NULL AND reversed_by IS NULL)
    OR
    (reversed_at IS NOT NULL AND reversal_entry_group_id IS NOT NULL AND reversal_request_id IS NOT NULL
      AND reversal_reason IS NOT NULL AND reversed_by IS NOT NULL)
  ),
  CONSTRAINT inventory_adjustment_request_unique UNIQUE(company_id,request_id),
  CONSTRAINT inventory_adjustment_reversal_request_unique UNIQUE(company_id,reversal_request_id),
  CONSTRAINT inventory_adjustment_reversal_group_unique UNIQUE(company_id,reversal_entry_group_id)
);

CREATE INDEX IF NOT EXISTS inventory_adjustment_product_history_idx
  ON public.inventory_adjustment_entries(company_id,product_id,created_at DESC);
CREATE INDEX IF NOT EXISTS inventory_adjustment_company_date_idx
  ON public.inventory_adjustment_entries(company_id,occurred_at DESC);

ALTER TABLE public.inventory_adjustment_entries ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.inventory_adjustment_entries FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON TABLE public.inventory_adjustment_entries TO authenticated;
DROP POLICY IF EXISTS inventory_adjustment_entries_company_read ON public.inventory_adjustment_entries;
CREATE POLICY inventory_adjustment_entries_company_read
  ON public.inventory_adjustment_entries
  FOR SELECT TO authenticated
  USING (company_id=public.current_company_id() AND public.fn_has_manual_permission(ARRAY['products','inventory','grn']));

-- Retire the former quantity-only RPC so it cannot bypass journal and period controls.
DO $legacy_acl$
BEGIN
  IF to_regprocedure('public.rpc_adjust_product_stock_v2(uuid,numeric,text)') IS NOT NULL THEN
    REVOKE ALL ON FUNCTION public.rpc_adjust_product_stock_v2(uuid,numeric,text)
      FROM PUBLIC,anon,authenticated,service_role;
  END IF;
END
$legacy_acl$;

CREATE OR REPLACE FUNCTION public.rpc_post_inventory_adjustment(
  p_request_id uuid,
  p_idempotency_key text,
  p_product_id uuid,
  p_delta numeric,
  p_occurred_at timestamptz,
  p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog,extensions,public,pg_temp
AS $function$
DECLARE
  v_company_id uuid := public.current_company_id();
  v_profile_id uuid;
  v_product_name text;
  v_sku text;
  v_previous_quantity numeric;
  v_new_quantity numeric;
  v_landed_unit_cost numeric;
  v_adjustment_value numeric;
  v_reason text := nullif(btrim(p_reason),'');
  v_existing_request_id uuid;
  v_existing public.inventory_adjustment_entries%ROWTYPE;
  v_entry_id uuid := gen_random_uuid();
  v_entry_group_id uuid := gen_random_uuid();
  v_inventory_debit numeric := 0;
  v_inventory_credit numeric := 0;
  v_gain_credit numeric := 0;
  v_shrinkage_debit numeric := 0;
BEGIN
  PERFORM public.fn_assert_manual_permission(ARRAY['products','inventory','grn']);
  IF v_company_id IS NULL THEN
    RAISE EXCEPTION 'No company context' USING ERRCODE='42501';
  END IF;
  IF p_request_id IS NULL OR p_product_id IS NULL OR p_occurred_at IS NULL
     OR p_idempotency_key IS NULL OR length(btrim(p_idempotency_key)) < 8
     OR length(p_idempotency_key) > 200
     OR p_delta IS NULL OR p_delta=0
     OR p_delta::text IN ('NaN','Infinity','-Infinity')
     OR v_reason IS NULL OR length(v_reason)>500 THEN
    RAISE EXCEPTION 'Request, idempotency key, product, finite non-zero quantity and reason are required'
      USING ERRCODE='22023';
  END IF;

  SELECT p.id INTO v_profile_id
  FROM public.profiles p
  WHERE p.auth_user_id=auth.uid()::text AND p.company_id=v_company_id
    AND coalesce(p.is_active,true) AND NOT coalesce(p.is_deleted,false)
  ORDER BY p.created_at NULLS LAST,p.id LIMIT 1;
  IF v_profile_id IS NULL THEN
    RAISE EXCEPTION 'Active staff profile not found' USING ERRCODE='42501';
  END IF;

  IF NOT public.fn_claim_idempotency(v_company_id,'INVENTORY_ADJUSTMENT_POST',p_idempotency_key,p_request_id) THEN
    SELECT k.first_request_id INTO v_existing_request_id
    FROM public.idempotency_keys k
    WHERE k.company_id=v_company_id AND k.scope='INVENTORY_ADJUSTMENT_POST'
      AND k.key=p_idempotency_key FOR UPDATE;
    IF v_existing_request_id IS DISTINCT FROM p_request_id THEN
      RAISE EXCEPTION 'Inventory adjustment idempotency key reused with a different request id'
        USING ERRCODE='23505';
    END IF;
    SELECT e.* INTO v_existing
    FROM public.inventory_adjustment_entries e
    WHERE e.company_id=v_company_id AND e.request_id=p_request_id;
    IF NOT FOUND OR v_existing.product_id IS DISTINCT FROM p_product_id
       OR v_existing.quantity_delta IS DISTINCT FROM p_delta
       OR v_existing.occurred_at IS DISTINCT FROM p_occurred_at
       OR v_existing.reason IS DISTINCT FROM v_reason THEN
      RAISE EXCEPTION 'Inventory adjustment idempotency key reused with a different payload'
        USING ERRCODE='23505';
    END IF;
    RETURN jsonb_build_object('success',true,'status','DUPLICATE',
      'adjustment_id',v_existing.id,'product_id',v_existing.product_id,
      'quantity_delta',v_existing.quantity_delta,'adjustment_value',v_existing.adjustment_value,
      'journal_entry_group_id',v_existing.journal_entry_group_id);
  END IF;

  PERFORM public.fn_assert_accounting_period_open(v_company_id,p_occurred_at);

  SELECT p.name,p.sku,coalesce(p.stock_qty,0),p.landing_cost
  INTO v_product_name,v_sku,v_previous_quantity,v_landed_unit_cost
  FROM public.products p
  WHERE p.id=p_product_id AND p.company_id=v_company_id
    AND NOT coalesce(p.is_deleted,false)
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Product not found in current company' USING ERRCODE='42501';
  END IF;

  IF v_previous_quantity<0 OR v_previous_quantity::text IN ('NaN','Infinity','-Infinity') THEN
    RAISE EXCEPTION 'Existing stock quantity is invalid; reconcile stock before adjustment'
      USING ERRCODE='23514';
  END IF;
  IF v_landed_unit_cost IS NULL OR v_landed_unit_cost<=0
     OR v_landed_unit_cost::text IN ('NaN','Infinity','-Infinity') THEN
    RAISE EXCEPTION 'Verified landed cost is missing; reconcile product cost before inventory adjustment'
      USING ERRCODE='23514';
  END IF;

  v_new_quantity:=v_previous_quantity+p_delta;
  IF v_new_quantity<0 OR v_new_quantity::text IN ('NaN','Infinity','-Infinity') THEN
    RAISE EXCEPTION 'Inventory adjustment cannot make stock negative or non-finite'
      USING ERRCODE='22023';
  END IF;
  v_adjustment_value:=round(abs(p_delta)*v_landed_unit_cost,2);
  IF v_adjustment_value<=0 OR v_adjustment_value::text IN ('NaN','Infinity','-Infinity') THEN
    RAISE EXCEPTION 'Inventory adjustment value must be positive after currency rounding'
      USING ERRCODE='22023';
  END IF;

  IF p_delta>0 THEN
    v_inventory_debit:=v_adjustment_value;
    v_gain_credit:=v_adjustment_value;
  ELSE
    v_shrinkage_debit:=v_adjustment_value;
    v_inventory_credit:=v_adjustment_value;
  END IF;

  UPDATE public.products SET stock_qty=v_new_quantity
  WHERE id=p_product_id AND company_id=v_company_id;

  INSERT INTO public.inventory_adjustment_entries(
    id,company_id,product_id,quantity_delta,previous_quantity,new_quantity,
    landed_unit_cost,adjustment_value,occurred_at,reason,journal_entry_group_id,
    request_id,created_by
  ) VALUES (
    v_entry_id,v_company_id,p_product_id,p_delta,v_previous_quantity,v_new_quantity,
    v_landed_unit_cost,v_adjustment_value,p_occurred_at,v_reason,v_entry_group_id,
    p_request_id,v_profile_id
  );

  IF p_delta>0 THEN
    INSERT INTO public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description)
    VALUES
      (v_company_id,'1200',v_inventory_debit,0,v_entry_group_id,v_entry_id,
       'Inventory surplus - '||v_sku||' - '||v_product_name),
      (v_company_id,'4100',0,v_gain_credit,v_entry_group_id,v_entry_id,
       'Inventory adjustment gain - '||v_sku||' - '||v_product_name);
  ELSE
    INSERT INTO public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description)
    VALUES
      (v_company_id,'5110',v_shrinkage_debit,0,v_entry_group_id,v_entry_id,
       'Inventory shrinkage - '||v_sku||' - '||v_product_name),
      (v_company_id,'1200',0,v_inventory_credit,v_entry_group_id,v_entry_id,
       'Inventory asset reduction - '||v_sku||' - '||v_product_name);
  END IF;

  INSERT INTO public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  VALUES(v_company_id,v_profile_id,p_request_id,'inventory_adjustment_posted',jsonb_build_object(
    'adjustment_id',v_entry_id,'product_id',p_product_id,'sku',v_sku,'product_name',v_product_name,
    'previous_quantity',v_previous_quantity,'quantity_delta',p_delta,'new_quantity',v_new_quantity,
    'landed_unit_cost',v_landed_unit_cost,'adjustment_value',v_adjustment_value,
    'occurred_at',p_occurred_at,'reason',v_reason,'journal_entry_group_id',v_entry_group_id,
    'debit_account',CASE WHEN p_delta>0 THEN '1200' ELSE '5110' END,
    'credit_account',CASE WHEN p_delta>0 THEN '4100' ELSE '1200' END
  ));

  RETURN jsonb_build_object('success',true,'status','POSTED','adjustment_id',v_entry_id,
    'product_id',p_product_id,'previous_quantity',v_previous_quantity,
    'quantity_delta',p_delta,'new_quantity',v_new_quantity,
    'landed_unit_cost',v_landed_unit_cost,'adjustment_value',v_adjustment_value,
    'journal_entry_group_id',v_entry_group_id);
END;
$function$;

CREATE OR REPLACE FUNCTION public.rpc_reverse_inventory_adjustment(
  p_request_id uuid,
  p_idempotency_key text,
  p_adjustment_id uuid,
  p_occurred_at timestamptz,
  p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog,extensions,public,pg_temp
AS $function$
DECLARE
  v_company_id uuid := public.current_company_id();
  v_profile_id uuid;
  v_product_id uuid;
  v_entry public.inventory_adjustment_entries%ROWTYPE;
  v_existing_request_id uuid;
  v_existing public.inventory_adjustment_entries%ROWTYPE;
  v_current_quantity numeric;
  v_current_landed_cost numeric;
  v_reversal_group_id uuid:=gen_random_uuid();
  v_reason text:=nullif(btrim(p_reason),'');
BEGIN
  PERFORM public.fn_assert_manual_permission(ARRAY['settings']);
  IF v_company_id IS NULL THEN
    RAISE EXCEPTION 'No company context' USING ERRCODE='42501';
  END IF;
  IF p_request_id IS NULL OR p_adjustment_id IS NULL OR p_occurred_at IS NULL
     OR p_idempotency_key IS NULL OR length(btrim(p_idempotency_key))<8
     OR length(p_idempotency_key)>200 OR v_reason IS NULL OR length(v_reason)>500 THEN
    RAISE EXCEPTION 'Request, idempotency key, adjustment, reversal date and reason are required'
      USING ERRCODE='22023';
  END IF;

  SELECT p.id INTO v_profile_id
  FROM public.profiles p
  WHERE p.auth_user_id=auth.uid()::text AND p.company_id=v_company_id
    AND coalesce(p.is_active,true) AND NOT coalesce(p.is_deleted,false)
  ORDER BY p.created_at NULLS LAST,p.id LIMIT 1;
  IF v_profile_id IS NULL THEN
    RAISE EXCEPTION 'Active staff profile not found' USING ERRCODE='42501';
  END IF;

  IF NOT public.fn_claim_idempotency(v_company_id,'INVENTORY_ADJUSTMENT_REVERSE',p_idempotency_key,p_request_id) THEN
    SELECT k.first_request_id INTO v_existing_request_id
    FROM public.idempotency_keys k
    WHERE k.company_id=v_company_id AND k.scope='INVENTORY_ADJUSTMENT_REVERSE'
      AND k.key=p_idempotency_key FOR UPDATE;
    IF v_existing_request_id IS DISTINCT FROM p_request_id THEN
      RAISE EXCEPTION 'Inventory adjustment reversal key reused with a different request id'
        USING ERRCODE='23505';
    END IF;
    SELECT e.* INTO v_existing
    FROM public.inventory_adjustment_entries e
    WHERE e.company_id=v_company_id AND e.reversal_request_id=p_request_id;
    IF NOT FOUND OR v_existing.id IS DISTINCT FROM p_adjustment_id
       OR v_existing.reversal_reason IS DISTINCT FROM v_reason
       OR v_existing.reversed_at IS DISTINCT FROM p_occurred_at THEN
      RAISE EXCEPTION 'Inventory adjustment reversal key reused with a different payload'
        USING ERRCODE='23505';
    END IF;
    RETURN jsonb_build_object('success',true,'status','DUPLICATE',
      'adjustment_id',v_existing.id,'reversal_entry_group_id',v_existing.reversal_entry_group_id);
  END IF;

  PERFORM public.fn_assert_accounting_period_open(v_company_id,p_occurred_at);

  SELECT e.product_id INTO v_product_id
  FROM public.inventory_adjustment_entries e
  WHERE e.id=p_adjustment_id AND e.company_id=v_company_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Inventory adjustment not found in current company' USING ERRCODE='42501';
  END IF;

  SELECT coalesce(p.stock_qty,0),p.landing_cost
  INTO v_current_quantity,v_current_landed_cost
  FROM public.products p
  WHERE p.id=v_product_id AND p.company_id=v_company_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Inventory adjustment product no longer exists' USING ERRCODE='23503';
  END IF;

  SELECT e.* INTO v_entry
  FROM public.inventory_adjustment_entries e
  WHERE e.id=p_adjustment_id AND e.company_id=v_company_id
  FOR UPDATE;
  IF NOT FOUND OR v_entry.reversed_at IS NOT NULL THEN
    RAISE EXCEPTION 'Active inventory adjustment not found' USING ERRCODE='23505';
  END IF;
  IF p_occurred_at < v_entry.occurred_at THEN
    RAISE EXCEPTION 'Reversal date cannot precede the original inventory adjustment date'
      USING ERRCODE='22023';
  END IF;
  IF v_current_quantity IS DISTINCT FROM v_entry.new_quantity
     OR v_current_landed_cost IS DISTINCT FROM v_entry.landed_unit_cost THEN
    RAISE EXCEPTION 'Inventory adjustment cannot be reversed after stock or landed cost has changed'
      USING ERRCODE='23514';
  END IF;

  -- Any later stock-affecting source blocks reversal, even if quantities later net to the same value.
  IF EXISTS (
    SELECT 1 FROM public.grn_items gi JOIN public.grn g ON g.id=gi.grn_id
    WHERE gi.product_id=v_product_id AND g.company_id=v_company_id
      AND coalesce(gi.created_at,g.created_at) > v_entry.created_at
  ) OR EXISTS (
    SELECT 1 FROM public.purchase_items pi JOIN public.purchases pu ON pu.id=pi.purchase_id
    WHERE pi.product_id=v_product_id AND pu.company_id=v_company_id
      AND pu.created_at > v_entry.created_at
  ) OR EXISTS (
    SELECT 1 FROM public.transaction_items ti JOIN public.transactions tr ON tr.id=ti.transaction_id
    WHERE ti.product_id=v_product_id AND tr.company_id=v_company_id
      AND tr.created_at > v_entry.created_at
  ) OR EXISTS (
    SELECT 1 FROM public.damage_inventory di
    WHERE di.product_id=v_product_id AND di.company_id=v_company_id
      AND di.created_at > v_entry.created_at
  ) OR EXISTS (
    SELECT 1 FROM public.damaged_stock ds
    WHERE ds.product_id=v_product_id AND ds.company_id=v_company_id
      AND ds.created_at > v_entry.created_at
  ) OR EXISTS (
    SELECT 1 FROM public.opening_stock_entries os
    WHERE os.product_id=v_product_id AND os.company_id=v_company_id
      AND os.created_at > v_entry.created_at
  ) OR EXISTS (
    SELECT 1 FROM public.inventory_adjustment_entries later
    WHERE later.product_id=v_product_id AND later.company_id=v_company_id
      AND later.created_at > v_entry.created_at
  ) OR EXISTS (
    SELECT 1 FROM public.audit_events a
    WHERE a.company_id=v_company_id
      AND a.payload_json->>'product_id'=v_product_id::text
      AND a.created_at > v_entry.created_at
      AND a.event_name IN ('manual_stock_adjustment','inventory_adjustment_posted','opening_stock_posted')
  ) THEN
    RAISE EXCEPTION 'Inventory adjustment cannot be reversed after downstream inventory activity'
      USING ERRCODE='23514';
  END IF;

  INSERT INTO public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,
    description,reversal_of_entry_group_id,reversal_reason)
  SELECT l.company_id,l.account_code,l.credit,l.debit,v_reversal_group_id,v_entry.id,
    'Reversal: '||coalesce(l.description,'Inventory adjustment'),v_entry.journal_entry_group_id,v_reason
  FROM public.ledger l
  WHERE l.company_id=v_company_id AND l.entry_group_id=v_entry.journal_entry_group_id
  ORDER BY l.account_code,l.id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Original inventory adjustment journal is missing' USING ERRCODE='23514';
  END IF;

  UPDATE public.products SET stock_qty=v_entry.previous_quantity
  WHERE id=v_product_id AND company_id=v_company_id;

  UPDATE public.inventory_adjustment_entries
  SET reversed_at=p_occurred_at,reversal_entry_group_id=v_reversal_group_id,
      reversal_request_id=p_request_id,reversal_reason=v_reason,reversed_by=v_profile_id
  WHERE id=v_entry.id AND company_id=v_company_id;

  INSERT INTO public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  VALUES(v_company_id,v_profile_id,p_request_id,'inventory_adjustment_reversed',jsonb_build_object(
    'adjustment_id',v_entry.id,'product_id',v_product_id,
    'previous_quantity',v_entry.new_quantity,'restored_quantity',v_entry.previous_quantity,
    'adjustment_value',v_entry.adjustment_value,'original_journal_entry_group_id',v_entry.journal_entry_group_id,
    'reversal_entry_group_id',v_reversal_group_id,'reason',v_reason,'occurred_at',p_occurred_at
  ));

  RETURN jsonb_build_object('success',true,'status','REVERSED',
    'adjustment_id',v_entry.id,'reversal_entry_group_id',v_reversal_group_id,
    'restored_quantity',v_entry.previous_quantity);
END;
$function$;

REVOKE ALL ON FUNCTION public.rpc_post_inventory_adjustment(uuid,text,uuid,numeric,timestamptz,text)
  FROM PUBLIC,anon,service_role;
REVOKE ALL ON FUNCTION public.rpc_reverse_inventory_adjustment(uuid,text,uuid,timestamptz,text)
  FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.rpc_post_inventory_adjustment(uuid,text,uuid,numeric,timestamptz,text)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_reverse_inventory_adjustment(uuid,text,uuid,timestamptz,text)
  TO authenticated;

COMMIT;
