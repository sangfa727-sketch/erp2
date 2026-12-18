-- Opening stock posting and reusable company accounting-period locks.
-- Opening inventory is posted once per product; later changes use stock adjustment / GRN workflows.
BEGIN;

DO $preflight$
BEGIN
  IF to_regclass('public.ledger_reversal_claims') IS NULL THEN
    RAISE EXCEPTION 'Opening stock reversal requires the Ledger reversal-claims foundation';
  END IF;
  IF to_regprocedure('public.fn_assert_manual_permission(text[])') IS NULL
     OR to_regprocedure('public.fn_claim_idempotency(uuid,text,text,uuid)') IS NULL
     OR to_regprocedure('public.current_company_id()') IS NULL THEN
    RAISE EXCEPTION 'Opening stock migration prerequisites are missing';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='products'
      AND column_name='category_id' AND data_type='integer'
  ) OR NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='categories'
      AND column_name='id' AND data_type='integer'
  ) THEN
    RAISE EXCEPTION 'Product/category integer-key contract does not match this migration';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='ledger'
      AND column_name='reversal_of_entry_group_id'
  ) OR NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='ledger'
      AND column_name='reversal_reason'
  ) THEN
    RAISE EXCEPTION 'Ledger reversal columns are required before Opening Stock reversal';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger t
    WHERE t.tgrelid = 'public.ledger'::regclass
      AND t.tgname = 'trg_guard_ledger_insert_integrity'
      AND NOT t.tgisinternal AND t.tgenabled IN ('O','A')
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_trigger t
    WHERE t.tgrelid = 'public.ledger'::regclass
      AND t.tgname = 'trg_validate_ledger_reversal_group'
      AND NOT t.tgisinternal AND t.tgenabled IN ('O','A')
      AND t.tgdeferrable AND t.tginitdeferred
  ) THEN
    RAISE EXCEPTION 'Active Ledger insert and deferred reversal integrity triggers are required';
  END IF;
END;
$preflight$;

CREATE TABLE IF NOT EXISTS public.company_accounting_period_locks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  period_start date NOT NULL,
  period_end date NOT NULL,
  reason text NOT NULL,
  is_locked boolean NOT NULL DEFAULT true,
  locked_by uuid NOT NULL REFERENCES public.profiles(id),
  locked_at timestamptz NOT NULL DEFAULT now(),
  unlocked_by uuid REFERENCES public.profiles(id),
  unlocked_at timestamptz,
  CONSTRAINT company_accounting_period_locks_dates_check CHECK (period_start <= period_end),
  CONSTRAINT company_accounting_period_locks_unlock_check CHECK (
    (is_locked AND unlocked_by IS NULL AND unlocked_at IS NULL)
    OR (NOT is_locked AND unlocked_by IS NOT NULL AND unlocked_at IS NOT NULL)
  )
);
CREATE UNIQUE INDEX IF NOT EXISTS company_accounting_period_locks_active_exact_key
  ON public.company_accounting_period_locks(company_id, period_start, period_end)
  WHERE is_locked;
CREATE INDEX IF NOT EXISTS company_accounting_period_locks_active_range_idx
  ON public.company_accounting_period_locks(company_id, period_start, period_end)
  WHERE is_locked;
ALTER TABLE public.company_accounting_period_locks ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.company_accounting_period_locks FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.company_accounting_period_locks TO authenticated;
DROP POLICY IF EXISTS company_accounting_period_locks_company_read ON public.company_accounting_period_locks;
CREATE POLICY company_accounting_period_locks_company_read ON public.company_accounting_period_locks
  FOR SELECT TO authenticated USING (company_id = public.current_company_id());

CREATE TABLE IF NOT EXISTS public.opening_stock_entries (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  product_id uuid NOT NULL REFERENCES public.products(id),
  quantity numeric NOT NULL CHECK (quantity > 0),
  landing_unit_cost numeric NOT NULL CHECK (landing_unit_cost > 0),
  total_cost numeric NOT NULL CHECK (total_cost > 0),
  occurred_at timestamptz NOT NULL,
  journal_entry_group_id uuid NOT NULL UNIQUE,
  request_id uuid NOT NULL,
  created_by uuid NOT NULL REFERENCES public.profiles(id),
  previous_stock_qty numeric NOT NULL DEFAULT 0,
  previous_landing_cost numeric,
  reversed_at timestamptz,
  reversal_entry_group_id uuid,
  reversal_request_id uuid,
  reversal_reason text,
  reversed_by uuid REFERENCES public.profiles(id),
  notes text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT opening_stock_entries_company_id_id_key UNIQUE(company_id, id),
  CONSTRAINT opening_stock_entries_reversal_metadata_check CHECK (
    (reversed_at IS NULL AND reversal_entry_group_id IS NULL
      AND reversal_request_id IS NULL AND reversal_reason IS NULL AND reversed_by IS NULL)
    OR
    (reversed_at IS NOT NULL AND reversal_entry_group_id IS NOT NULL
      AND reversal_request_id IS NOT NULL AND reversal_reason IS NOT NULL AND reversed_by IS NOT NULL)
  ),
  CONSTRAINT opening_stock_entries_reversal_group_key UNIQUE(company_id, reversal_entry_group_id),
  CONSTRAINT opening_stock_entries_reversal_request_key UNIQUE(company_id, reversal_request_id)
);
CREATE UNIQUE INDEX IF NOT EXISTS opening_stock_entries_one_active_product_idx
  ON public.opening_stock_entries(company_id, product_id)
  WHERE reversed_at IS NULL;
-- Index the history probes so opening eligibility remains bounded as transaction volume grows.
CREATE UNIQUE INDEX IF NOT EXISTS opening_stock_entries_company_request_uidx
  ON public.opening_stock_entries(company_id, request_id);
CREATE INDEX IF NOT EXISTS purchase_items_product_history_idx ON public.purchase_items(product_id);
CREATE INDEX IF NOT EXISTS grn_items_product_history_idx ON public.grn_items(product_id);
CREATE INDEX IF NOT EXISTS transaction_items_product_history_idx ON public.transaction_items(product_id);
CREATE INDEX IF NOT EXISTS damage_inventory_product_history_idx ON public.damage_inventory(product_id);
CREATE INDEX IF NOT EXISTS damaged_stock_product_history_idx ON public.damaged_stock(product_id);
CREATE INDEX IF NOT EXISTS grn_product_cost_snapshots_product_history_idx
  ON public.grn_product_cost_snapshots(product_id);
CREATE INDEX IF NOT EXISTS audit_events_manual_stock_product_history_idx
  ON public.audit_events((payload_json->>'product_id'))
  WHERE event_name = 'manual_stock_adjustment';

ALTER TABLE public.opening_stock_entries ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.opening_stock_entries FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.opening_stock_entries TO authenticated;
DROP POLICY IF EXISTS opening_stock_entries_company_read ON public.opening_stock_entries;
CREATE POLICY opening_stock_entries_company_read ON public.opening_stock_entries
  FOR SELECT TO authenticated USING (company_id = public.current_company_id());

CREATE OR REPLACE FUNCTION public.fn_assert_accounting_period_open(
  p_company_id uuid,
  p_effective_at timestamptz
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
BEGIN
  IF p_company_id IS NULL OR p_effective_at IS NULL THEN
    RAISE EXCEPTION 'Company and accounting date are required' USING ERRCODE = '22023';
  END IF;

  -- Shared company-row lock serializes posting with period lock/unlock operations.
  PERFORM 1 FROM public.companies c WHERE c.id = p_company_id FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Company does not exist' USING ERRCODE = '23503';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.company_accounting_period_locks l
    WHERE l.company_id = p_company_id
      AND l.is_locked
      AND p_effective_at::date BETWEEN l.period_start AND l.period_end
  ) THEN
    RAISE EXCEPTION 'Accounting period is locked for the selected transaction date'
      USING ERRCODE = '55000';
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION public.rpc_lock_accounting_period(
  p_period_start date,
  p_period_end date,
  p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid := public.current_company_id();
  v_profile_id uuid;
  v_lock_id uuid;
  v_reason text := nullif(btrim(p_reason), '');
BEGIN
  PERFORM public.fn_assert_manual_permission(ARRAY['settings']);
  IF v_company_id IS NULL THEN
    RAISE EXCEPTION 'No company context' USING ERRCODE = '42501';
  END IF;
  IF p_period_start IS NULL OR p_period_end IS NULL OR p_period_start > p_period_end
     OR v_reason IS NULL OR length(v_reason) > 500 THEN
    RAISE EXCEPTION 'Valid period dates and a reason (max 500 characters) are required'
      USING ERRCODE = '22023';
  END IF;

  PERFORM 1 FROM public.companies c WHERE c.id = v_company_id FOR UPDATE;
  SELECT p.id INTO v_profile_id
  FROM public.profiles p
  WHERE p.auth_user_id = auth.uid()::text
    AND p.company_id = v_company_id
    AND coalesce(p.is_active, true)
    AND NOT coalesce(p.is_deleted, false)
  ORDER BY p.created_at NULLS LAST, p.id
  LIMIT 1;
  IF v_profile_id IS NULL THEN
    RAISE EXCEPTION 'Active staff profile not found' USING ERRCODE = '42501';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.company_accounting_period_locks l
    WHERE l.company_id = v_company_id AND l.is_locked
      AND daterange(l.period_start, l.period_end, '[]') &&
          daterange(p_period_start, p_period_end, '[]')
  ) THEN
    RAISE EXCEPTION 'Requested period overlaps an existing active accounting lock'
      USING ERRCODE = '23P01';
  END IF;

  INSERT INTO public.company_accounting_period_locks(
    company_id, period_start, period_end, reason, locked_by
  ) VALUES (v_company_id, p_period_start, p_period_end, v_reason, v_profile_id)
  RETURNING id INTO v_lock_id;

  INSERT INTO public.audit_events(company_id, user_id, event_name, payload_json)
  VALUES (v_company_id, v_profile_id, 'accounting_period_locked', jsonb_build_object(
    'lock_id', v_lock_id, 'period_start', p_period_start, 'period_end', p_period_end,
    'reason', v_reason, 'is_locked', true
  ));
  RETURN jsonb_build_object('success', true, 'lock_id', v_lock_id);
END;
$function$;

CREATE OR REPLACE FUNCTION public.rpc_unlock_accounting_period(
  p_lock_id uuid,
  p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid := public.current_company_id();
  v_profile_id uuid;
  v_before public.company_accounting_period_locks%ROWTYPE;
  v_reason text := nullif(btrim(p_reason), '');
BEGIN
  PERFORM public.fn_assert_manual_permission(ARRAY['settings']);
  IF v_company_id IS NULL THEN
    RAISE EXCEPTION 'No company context' USING ERRCODE = '42501';
  END IF;
  IF p_lock_id IS NULL OR v_reason IS NULL OR length(v_reason) > 500 THEN
    RAISE EXCEPTION 'Lock id and unlock reason (max 500 characters) are required'
      USING ERRCODE = '22023';
  END IF;

  PERFORM 1 FROM public.companies c WHERE c.id = v_company_id FOR UPDATE;
  SELECT p.id INTO v_profile_id
  FROM public.profiles p
  WHERE p.auth_user_id = auth.uid()::text
    AND p.company_id = v_company_id
    AND coalesce(p.is_active, true)
    AND NOT coalesce(p.is_deleted, false)
  ORDER BY p.created_at NULLS LAST, p.id
  LIMIT 1;
  IF v_profile_id IS NULL THEN
    RAISE EXCEPTION 'Active staff profile not found' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_before
  FROM public.company_accounting_period_locks l
  WHERE l.id = p_lock_id AND l.company_id = v_company_id
  FOR UPDATE;
  IF NOT FOUND OR NOT v_before.is_locked THEN
    RAISE EXCEPTION 'Active accounting period lock not found in current company'
      USING ERRCODE = '42501';
  END IF;

  UPDATE public.company_accounting_period_locks
  SET is_locked = false, unlocked_by = v_profile_id, unlocked_at = now()
  WHERE id = p_lock_id AND company_id = v_company_id;

  INSERT INTO public.audit_events(company_id, user_id, event_name, payload_json)
  VALUES (v_company_id, v_profile_id, 'accounting_period_unlocked', jsonb_build_object(
    'lock_id', p_lock_id, 'period_start', v_before.period_start,
    'period_end', v_before.period_end, 'previous_reason', v_before.reason,
    'unlock_reason', v_reason, 'is_locked_before', true, 'is_locked_after', false
  ));
  RETURN jsonb_build_object('success', true, 'lock_id', p_lock_id, 'is_locked', false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.rpc_post_opening_stock(
  p_request_id uuid,
  p_idempotency_key text,
  p_product_id uuid,
  p_quantity numeric,
  p_landing_unit_cost numeric,
  p_occurred_at timestamptz DEFAULT now(),
  p_notes text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid := public.current_company_id();
  v_profile_id uuid;
  v_old_qty numeric;
  v_old_landing_cost numeric;
  v_total_cost numeric;
  v_opening_id uuid := gen_random_uuid();
  v_entry_group_id uuid := gen_random_uuid();
  v_product_name text;
  v_sku text;
  v_existing_request_id uuid;
  v_existing_opening public.opening_stock_entries%ROWTYPE;
  v_notes text := nullif(btrim(p_notes), '');
BEGIN
  PERFORM public.fn_assert_manual_permission(ARRAY['products', 'inventory', 'grn']);
  IF v_company_id IS NULL THEN
    RAISE EXCEPTION 'No company context' USING ERRCODE = '42501';
  END IF;
  IF p_request_id IS NULL OR p_idempotency_key IS NULL
     OR length(btrim(p_idempotency_key)) < 8 OR length(p_idempotency_key) > 200 THEN
    RAISE EXCEPTION 'A request id and valid idempotency key are required' USING ERRCODE = '22023';
  END IF;
  IF p_product_id IS NULL OR p_quantity IS NULL OR p_landing_unit_cost IS NULL
     OR p_quantity <= 0 OR p_landing_unit_cost <= 0
     OR p_quantity::text IN ('NaN','Infinity','-Infinity')
     OR p_landing_unit_cost::text IN ('NaN','Infinity','-Infinity')
     OR p_occurred_at IS NULL THEN
    RAISE EXCEPTION 'Opening quantity, finite positive landed unit cost and accounting date are required'
      USING ERRCODE = '22023';
  END IF;
  IF p_notes IS NOT NULL AND length(p_notes) > 1000 THEN
    RAISE EXCEPTION 'Notes must be 1000 characters or fewer' USING ERRCODE = '22023';
  END IF;

  SELECT p.id INTO v_profile_id
  FROM public.profiles p
  WHERE p.auth_user_id = auth.uid()::text
    AND p.company_id = v_company_id
    AND coalesce(p.is_active, true)
    AND NOT coalesce(p.is_deleted, false)
  ORDER BY p.created_at NULLS LAST, p.id
  LIMIT 1;
  IF v_profile_id IS NULL THEN
    RAISE EXCEPTION 'Active staff profile not found' USING ERRCODE = '42501';
  END IF;

  -- A replay is accepted only when both request identity and payload match
  -- the already-committed source record. Reusing a key with changed data fails closed.
  IF NOT public.fn_claim_idempotency(v_company_id, 'OPENING_STOCK_POST', p_idempotency_key, p_request_id) THEN
    SELECT k.first_request_id INTO v_existing_request_id
    FROM public.idempotency_keys k
    WHERE k.company_id = v_company_id
      AND k.scope = 'OPENING_STOCK_POST'
      AND k.key = p_idempotency_key
    FOR UPDATE;

    IF v_existing_request_id IS DISTINCT FROM p_request_id THEN
      RAISE EXCEPTION 'Opening stock idempotency key was reused with a different request id'
        USING ERRCODE = '23505';
    END IF;

    SELECT e.* INTO v_existing_opening
    FROM public.opening_stock_entries e
    WHERE e.company_id = v_company_id AND e.request_id = p_request_id;
    IF NOT FOUND
       OR v_existing_opening.product_id IS DISTINCT FROM p_product_id
       OR v_existing_opening.quantity IS DISTINCT FROM p_quantity
       OR v_existing_opening.landing_unit_cost IS DISTINCT FROM p_landing_unit_cost
       OR v_existing_opening.occurred_at IS DISTINCT FROM p_occurred_at
       OR v_existing_opening.notes IS DISTINCT FROM v_notes THEN
      RAISE EXCEPTION 'Opening stock idempotency key was reused with a different payload'
        USING ERRCODE = '23505';
    END IF;

    RETURN jsonb_build_object('success', true, 'status', 'DUPLICATE',
      'request_id', p_request_id, 'opening_stock_id', v_existing_opening.id,
      'product_id', v_existing_opening.product_id,
      'quantity', v_existing_opening.quantity,
      'total_cost', v_existing_opening.total_cost,
      'journal_entry_group_id', v_existing_opening.journal_entry_group_id);
  END IF;

  PERFORM public.fn_assert_accounting_period_open(v_company_id, p_occurred_at);

  SELECT p.stock_qty, p.landing_cost, p.name, p.sku
  INTO v_old_qty, v_old_landing_cost, v_product_name, v_sku
  FROM public.products p
  WHERE p.id = p_product_id
    AND p.company_id = v_company_id
    AND coalesce(p.is_deleted, false) = false
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Product not found in current company' USING ERRCODE = '42501';
  END IF;
  IF coalesce(v_old_qty, 0) <> 0 THEN
    RAISE EXCEPTION 'Opening stock can only be posted to a product with zero stock'
      USING ERRCODE = '23514';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.opening_stock_entries e
    WHERE e.company_id = v_company_id AND e.product_id = p_product_id
      AND e.reversed_at IS NULL
  ) THEN
    RAISE EXCEPTION 'Opening stock has already been posted for this product'
      USING ERRCODE = '23505';
  END IF;

  -- Opening balances are only for products with no prior inventory lifecycle.
  -- A zero current balance after earlier purchases/sales/adjustments is not a
  -- new opening balance and must use the appropriate source workflow.
  IF EXISTS (SELECT 1 FROM public.purchase_items i WHERE i.product_id = p_product_id)
     OR EXISTS (SELECT 1 FROM public.grn_items i WHERE i.product_id = p_product_id)
     OR EXISTS (SELECT 1 FROM public.transaction_items i WHERE i.product_id = p_product_id)
     OR EXISTS (SELECT 1 FROM public.damage_inventory i WHERE i.product_id = p_product_id)
     OR EXISTS (SELECT 1 FROM public.damaged_stock i WHERE i.product_id = p_product_id)
     OR EXISTS (SELECT 1 FROM public.grn_product_cost_snapshots i WHERE i.product_id = p_product_id)
     OR EXISTS (
       SELECT 1 FROM public.audit_events a
       WHERE a.event_name = 'manual_stock_adjustment'
         AND a.payload_json->>'product_id' = p_product_id::text
     ) THEN
    RAISE EXCEPTION 'Opening stock is only available before any prior inventory activity; use the source transaction workflow'
      USING ERRCODE = '23514';
  END IF;

  v_total_cost := round(p_quantity * p_landing_unit_cost, 2);
  IF v_total_cost <= 0 OR v_total_cost::text IN ('NaN','Infinity','-Infinity') THEN
    RAISE EXCEPTION 'Opening stock total cost must be a finite positive amount after currency rounding'
      USING ERRCODE = '22023';
  END IF;

  -- Ledger insert guard validates tenant mapping, active COA and debit/credit shape.
  UPDATE public.products
  SET stock_qty = p_quantity, landing_cost = p_landing_unit_cost
  WHERE id = p_product_id AND company_id = v_company_id;

  INSERT INTO public.opening_stock_entries(
    id, company_id, product_id, quantity, landing_unit_cost, total_cost,
    occurred_at, journal_entry_group_id, request_id, created_by,
    previous_stock_qty, previous_landing_cost, notes
  ) VALUES (
    v_opening_id, v_company_id, p_product_id, p_quantity, p_landing_unit_cost,
    v_total_cost, p_occurred_at, v_entry_group_id, p_request_id, v_profile_id,
    coalesce(v_old_qty,0), v_old_landing_cost, v_notes
  );

  INSERT INTO public.ledger(company_id, account_code, debit, credit, entry_group_id, ref_id, description)
  VALUES
    (v_company_id, '1200', v_total_cost, 0, v_entry_group_id, v_opening_id,
      'Opening stock - ' || v_sku || ' - ' || v_product_name),
    (v_company_id, '3000', 0, v_total_cost, v_entry_group_id, v_opening_id,
      'Opening balance equity - ' || v_sku || ' - ' || v_product_name);

  INSERT INTO public.audit_events(company_id, user_id, request_id, event_name, payload_json)
  VALUES (v_company_id, v_profile_id, p_request_id, 'opening_stock_posted', jsonb_build_object(
    'opening_stock_id', v_opening_id, 'product_id', p_product_id, 'sku', v_sku,
    'product_name', v_product_name, 'quantity_before', v_old_qty,
    'quantity_after', p_quantity, 'landing_cost_before', v_old_landing_cost,
    'landing_unit_cost_after', p_landing_unit_cost, 'total_cost', v_total_cost,
    'journal_entry_group_id', v_entry_group_id, 'occurred_at', p_occurred_at,
    'notes', v_notes
  ));

  RETURN jsonb_build_object('success', true, 'status', 'POSTED',
    'opening_stock_id', v_opening_id, 'product_id', p_product_id,
    'quantity', p_quantity, 'landing_unit_cost', p_landing_unit_cost,
    'total_cost', v_total_cost, 'journal_entry_group_id', v_entry_group_id);
END;
$function$;


-- Reverse an Opening Stock posting only while no downstream stock movement has
-- occurred. The reversal and restored product valuation are atomic.
CREATE OR REPLACE FUNCTION public.rpc_reverse_opening_stock(
  p_request_id uuid,
  p_idempotency_key text,
  p_opening_stock_id uuid,
  p_reason text,
  p_occurred_at timestamptz DEFAULT now()
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid := public.current_company_id();
  v_profile_id uuid;
  v_product_id uuid;
  v_opening public.opening_stock_entries%ROWTYPE;
  v_existing_request_id uuid;
  v_existing_reversal public.opening_stock_entries%ROWTYPE;
  v_existing_reversal_group_id uuid;
  v_current_qty numeric;
  v_current_landing_cost numeric;
  v_reversal_group_id uuid := gen_random_uuid();
  v_reason text := nullif(btrim(p_reason), '');
BEGIN
  PERFORM public.fn_assert_manual_permission(ARRAY['settings']);
  IF v_company_id IS NULL THEN
    RAISE EXCEPTION 'No company context' USING ERRCODE = '42501';
  END IF;
  IF p_request_id IS NULL OR p_idempotency_key IS NULL
     OR length(btrim(p_idempotency_key)) < 8 OR length(p_idempotency_key) > 200
     OR p_opening_stock_id IS NULL OR v_reason IS NULL OR length(v_reason) > 500
     OR p_occurred_at IS NULL THEN
    RAISE EXCEPTION 'Request, idempotency key, opening-stock id, reason and reversal date are required'
      USING ERRCODE = '22023';
  END IF;

  SELECT p.id INTO v_profile_id
  FROM public.profiles p
  WHERE p.auth_user_id = auth.uid()::text
    AND p.company_id = v_company_id
    AND coalesce(p.is_active, true)
    AND NOT coalesce(p.is_deleted, false)
  ORDER BY p.created_at NULLS LAST, p.id
  LIMIT 1;
  IF v_profile_id IS NULL THEN
    RAISE EXCEPTION 'Active staff profile not found' USING ERRCODE = '42501';
  END IF;

  IF NOT public.fn_claim_idempotency(v_company_id, 'OPENING_STOCK_REVERSE', p_idempotency_key, p_request_id) THEN
    SELECT k.first_request_id INTO v_existing_request_id
    FROM public.idempotency_keys k
    WHERE k.company_id = v_company_id
      AND k.scope = 'OPENING_STOCK_REVERSE'
      AND k.key = p_idempotency_key
    FOR UPDATE;
    IF v_existing_request_id IS DISTINCT FROM p_request_id THEN
      RAISE EXCEPTION 'Opening stock reversal idempotency key was reused with a different request id'
        USING ERRCODE = '23505';
    END IF;

    SELECT e.* INTO v_existing_reversal
    FROM public.opening_stock_entries e
    WHERE e.company_id = v_company_id AND e.reversal_request_id = p_request_id;
    IF NOT FOUND
       OR v_existing_reversal.id IS DISTINCT FROM p_opening_stock_id
       OR v_existing_reversal.reversal_reason IS DISTINCT FROM v_reason
       OR v_existing_reversal.reversed_at IS DISTINCT FROM p_occurred_at THEN
      RAISE EXCEPTION 'Opening stock reversal idempotency key was reused with a different payload'
        USING ERRCODE = '23505';
    END IF;
    RETURN jsonb_build_object('success', true, 'status', 'DUPLICATE',
      'opening_stock_id', v_existing_reversal.id,
      'reversal_entry_group_id', v_existing_reversal.reversal_entry_group_id,
      'reversed_at', v_existing_reversal.reversed_at);
  END IF;

  PERFORM public.fn_assert_accounting_period_open(v_company_id, p_occurred_at);

  -- Read product id first, then lock product before source row to preserve the
  -- same product -> opening-source lock order as the posting RPC.
  SELECT e.product_id INTO v_product_id
  FROM public.opening_stock_entries e
  WHERE e.id = p_opening_stock_id AND e.company_id = v_company_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Opening stock entry not found in current company' USING ERRCODE = '42501';
  END IF;

  SELECT p.stock_qty, p.landing_cost
  INTO v_current_qty, v_current_landing_cost
  FROM public.products p
  WHERE p.id = v_product_id AND p.company_id = v_company_id
    AND coalesce(p.is_deleted, false) = false
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Opening stock product not found or deleted' USING ERRCODE = '42501';
  END IF;

  SELECT e.* INTO v_opening
  FROM public.opening_stock_entries e
  WHERE e.id = p_opening_stock_id AND e.company_id = v_company_id
  FOR UPDATE;
  IF NOT FOUND OR v_opening.reversed_at IS NOT NULL THEN
    RAISE EXCEPTION 'Opening stock entry is already reversed or unavailable'
      USING ERRCODE = '23505';
  END IF;

  IF coalesce(v_current_qty, 0) IS DISTINCT FROM v_opening.quantity
     OR v_current_landing_cost IS DISTINCT FROM v_opening.landing_unit_cost THEN
    RAISE EXCEPTION 'Opening stock cannot be reversed because current stock or landed cost has changed'
      USING ERRCODE = '23514';
  END IF;

  -- A reversal is safe only before any downstream movement. Never infer a
  -- compensating quantity from a later stock balance.
  IF EXISTS (SELECT 1 FROM public.purchase_items i WHERE i.product_id = v_product_id)
     OR EXISTS (SELECT 1 FROM public.grn_items i WHERE i.product_id = v_product_id)
     OR EXISTS (SELECT 1 FROM public.transaction_items i WHERE i.product_id = v_product_id)
     OR EXISTS (SELECT 1 FROM public.damage_inventory i WHERE i.product_id = v_product_id)
     OR EXISTS (SELECT 1 FROM public.damaged_stock i WHERE i.product_id = v_product_id)
     OR EXISTS (SELECT 1 FROM public.grn_product_cost_snapshots i WHERE i.product_id = v_product_id)
     OR EXISTS (
       SELECT 1 FROM public.audit_events a
       WHERE a.event_name = 'manual_stock_adjustment'
         AND a.payload_json->>'product_id' = v_product_id::text
     ) THEN
    RAISE EXCEPTION 'Opening stock cannot be reversed after downstream inventory activity; use a reviewed source correction'
      USING ERRCODE = '23514';
  END IF;

  SELECT c.reversal_entry_group_id INTO v_existing_reversal_group_id
  FROM public.ledger_reversal_claims c
  WHERE c.company_id = v_company_id
    AND c.original_entry_group_id = v_opening.journal_entry_group_id
  FOR UPDATE;
  IF NOT FOUND OR v_existing_reversal_group_id IS NOT NULL THEN
    RAISE EXCEPTION 'Opening stock journal is already reversed or missing its reversal claim'
      USING ERRCODE = '23505';
  END IF;

  -- Ledger reversal guard validates exact swapped lines and claims this original group.
  INSERT INTO public.ledger(
    company_id, account_code, debit, credit, entry_group_id, ref_id,
    description, reversal_of_entry_group_id, reversal_reason
  )
  VALUES
    (v_company_id, '3000', v_opening.total_cost, 0, v_reversal_group_id,
      v_opening.id, 'Opening stock reversal - ' || v_opening.product_id,
      v_opening.journal_entry_group_id, v_reason),
    (v_company_id, '1200', 0, v_opening.total_cost, v_reversal_group_id,
      v_opening.id, 'Inventory opening reversal - ' || v_opening.product_id,
      v_opening.journal_entry_group_id, v_reason);

  UPDATE public.products
  SET stock_qty = v_opening.previous_stock_qty,
      landing_cost = v_opening.previous_landing_cost
  WHERE id = v_product_id AND company_id = v_company_id;

  UPDATE public.opening_stock_entries
  SET reversed_at = p_occurred_at,
      reversal_entry_group_id = v_reversal_group_id,
      reversal_request_id = p_request_id,
      reversal_reason = v_reason,
      reversed_by = v_profile_id
  WHERE id = v_opening.id AND company_id = v_company_id
    AND reversed_at IS NULL;

  INSERT INTO public.audit_events(company_id, user_id, request_id, event_name, payload_json)
  VALUES (v_company_id, v_profile_id, p_request_id, 'opening_stock_reversed', jsonb_build_object(
    'opening_stock_id', v_opening.id, 'product_id', v_product_id,
    'quantity_reversed', v_opening.quantity, 'landing_unit_cost_reversed', v_opening.landing_unit_cost,
    'total_cost_reversed', v_opening.total_cost,
    'quantity_restored', v_opening.previous_stock_qty,
    'landing_cost_restored', v_opening.previous_landing_cost,
    'original_entry_group_id', v_opening.journal_entry_group_id,
    'reversal_entry_group_id', v_reversal_group_id,
    'reason', v_reason, 'reversed_at', p_occurred_at
  ));

  RETURN jsonb_build_object('success', true, 'status', 'REVERSED',
    'opening_stock_id', v_opening.id, 'product_id', v_product_id,
    'reversal_entry_group_id', v_reversal_group_id,
    'quantity_restored', v_opening.previous_stock_qty,
    'landing_cost_restored', v_opening.previous_landing_cost);
END;
$function$;

-- Preserve the existing Product Creation API signature, but prohibit stock/cost
-- initialization outside the reviewed opening-stock workflow.
CREATE OR REPLACE FUNCTION public.rpc_create_product(
  p_company_id uuid,
  p_name text,
  p_unit text DEFAULT 'ခု',
  p_sku text DEFAULT NULL,
  p_selling_price numeric DEFAULT 0,
  p_base_cost numeric DEFAULT 0,
  p_stock_qty numeric DEFAULT 0,
  p_reorder_level numeric DEFAULT 5
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_product_id uuid := gen_random_uuid();
  v_sku text;
  v_existing_id uuid;
  v_sku_collision_check uuid;
  v_random_suffix text;
BEGIN
  -- This legacy RPC is intentionally server-only. Its API route pins company_id;
  -- never broaden it to authenticated clients.
  IF auth.jwt() ->> 'role' IS DISTINCT FROM 'service_role' THEN
    RAISE EXCEPTION 'Service role required' USING ERRCODE = '42501';
  END IF;
  IF p_company_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.companies c WHERE c.id = p_company_id
  ) THEN
    RAISE EXCEPTION 'Valid company_id is required' USING ERRCODE = '22023';
  END IF;
  IF p_name IS NULL OR length(btrim(p_name)) = 0 THEN
    RAISE EXCEPTION 'Product name is required' USING ERRCODE = '22023';
  END IF;
  IF p_stock_qty IS NOT NULL AND (p_stock_qty <> 0 OR p_stock_qty::text IN ('NaN','Infinity','-Infinity')) THEN
    RAISE EXCEPTION 'New products must start with zero stock; use the opening-stock workflow'
      USING ERRCODE = '23514';
  END IF;
  IF coalesce(p_selling_price, 0) < 0 OR coalesce(p_base_cost, 0) < 0
     OR coalesce(p_reorder_level, 5) < 0
     OR coalesce(p_selling_price, 0)::text IN ('NaN','Infinity','-Infinity')
     OR coalesce(p_base_cost, 0)::text IN ('NaN','Infinity','-Infinity')
     OR coalesce(p_reorder_level, 5)::text IN ('NaN','Infinity','-Infinity') THEN
    RAISE EXCEPTION 'Product prices, costs and reorder level must be finite and non-negative'
      USING ERRCODE = '22023';
  END IF;

  SELECT id INTO v_existing_id
  FROM public.products
  WHERE company_id = p_company_id
    AND lower(trim(name)) = lower(trim(p_name))
    AND coalesce(is_deleted, false) = false
  LIMIT 1;
  IF v_existing_id IS NOT NULL THEN
    RAISE EXCEPTION 'Product "%" already exists', p_name;
  END IF;

  IF p_sku IS NULL OR length(trim(p_sku)) = 0 THEN
    v_random_suffix := upper(substr(md5(random()::text || clock_timestamp()::text), 1, 4));
    v_sku := 'AUTO-' || to_char(now(), 'YYYYMMDD') || '-' || v_random_suffix;
    SELECT id INTO v_sku_collision_check
    FROM public.products WHERE company_id = p_company_id AND sku = v_sku LIMIT 1;
    IF v_sku_collision_check IS NOT NULL THEN
      v_random_suffix := upper(substr(md5(random()::text || clock_timestamp()::text || 'retry'), 1, 6));
      v_sku := 'AUTO-' || to_char(now(), 'YYYYMMDD') || '-' || v_random_suffix;
    END IF;
  ELSE
    v_sku := trim(p_sku);
    SELECT id INTO v_sku_collision_check
    FROM public.products
    WHERE company_id = p_company_id AND sku = v_sku
      AND coalesce(is_deleted, false) = false
    LIMIT 1;
    IF v_sku_collision_check IS NOT NULL THEN
      RAISE EXCEPTION 'SKU "%" already exists', v_sku;
    END IF;
  END IF;

  INSERT INTO public.products(
    id, company_id, sku, name, unit, selling_price, base_cost,
    landing_cost, stock_qty, reorder_level, is_deleted
  ) VALUES (
    v_product_id, p_company_id, v_sku, trim(p_name),
    coalesce(nullif(trim(p_unit), ''), 'ခု'),
    coalesce(p_selling_price, 0), coalesce(p_base_cost, 0),
    NULL, 0, coalesce(p_reorder_level, 5), false
  );

  RETURN jsonb_build_object('success', true, 'product_id', v_product_id,
    'product_name', trim(p_name), 'sku', v_sku,
    'unit', coalesce(nullif(trim(p_unit), ''), 'ခု'),
    'selling_price', coalesce(p_selling_price, 0), 'stock_qty', 0);
END;
$function$;


-- Manual Product Management must use an authenticated, tenant-scoped RPC.
-- The legacy rpc_create_product remains service-role-only for its existing API route.
CREATE OR REPLACE FUNCTION public.rpc_create_product_manual(
  p_name text,
  p_unit text DEFAULT 'ခု',
  p_sku text DEFAULT NULL,
  p_selling_price numeric DEFAULT 0,
  p_base_cost numeric DEFAULT 0,
  p_reorder_level numeric DEFAULT 5,
  p_category_id integer DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid := public.current_company_id();
  v_profile_id uuid;
  v_product_id uuid := gen_random_uuid();
  v_sku text;
  v_attempt integer;
BEGIN
  PERFORM public.fn_assert_manual_permission(ARRAY['products']);
  IF v_company_id IS NULL THEN
    RAISE EXCEPTION 'No company context' USING ERRCODE = '42501';
  END IF;
  IF p_name IS NULL OR length(btrim(p_name)) = 0 OR length(p_name) > 200
     OR p_unit IS NOT NULL AND length(p_unit) > 40 THEN
    RAISE EXCEPTION 'Product name is required (max 200 characters)' USING ERRCODE = '22023';
  END IF;
  IF coalesce(p_selling_price,0) <= 0 OR coalesce(p_base_cost,0) < 0
     OR coalesce(p_reorder_level,5) < 0
     OR coalesce(p_selling_price,0)::text IN ('NaN','Infinity','-Infinity')
     OR coalesce(p_base_cost,0)::text IN ('NaN','Infinity','-Infinity')
     OR coalesce(p_reorder_level,5)::text IN ('NaN','Infinity','-Infinity') THEN
    RAISE EXCEPTION 'Product prices and reorder level must be finite and valid'
      USING ERRCODE = '22023';
  END IF;
  IF p_category_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.categories c
    WHERE c.id = p_category_id AND c.company_id = v_company_id
  ) THEN
    RAISE EXCEPTION 'Product category does not belong to the current company'
      USING ERRCODE = '42501';
  END IF;

  SELECT p.id INTO v_profile_id
  FROM public.profiles p
  WHERE p.auth_user_id = auth.uid()::text AND p.company_id = v_company_id
    AND coalesce(p.is_active,true) AND NOT coalesce(p.is_deleted,false)
  ORDER BY p.created_at NULLS LAST,p.id LIMIT 1;
  IF v_profile_id IS NULL THEN
    RAISE EXCEPTION 'Active staff profile not found' USING ERRCODE = '42501';
  END IF;

  -- Serialize duplicate-name checks for concurrent product creation in one tenant.
  PERFORM pg_advisory_xact_lock(hashtextextended(
    v_company_id::text || '|product-name|' || lower(btrim(p_name)), 0
  ));
  IF EXISTS (
    SELECT 1 FROM public.products p
    WHERE p.company_id = v_company_id
      AND lower(btrim(p.name)) = lower(btrim(p_name))
      AND coalesce(p.is_deleted,false) = false
  ) THEN
    RAISE EXCEPTION 'Product "%" already exists', p_name USING ERRCODE = '23505';
  END IF;

  IF p_sku IS NOT NULL AND length(btrim(p_sku)) > 0 THEN
    v_sku := btrim(p_sku);
  ELSE
    FOR v_attempt IN 1..5 LOOP
      v_sku := 'AUTO-' || to_char(now(),'YYYYMMDD') || '-' ||
        upper(substr(md5(random()::text || clock_timestamp()::text),1,6));
      EXIT WHEN NOT EXISTS (
        SELECT 1 FROM public.products p
        WHERE p.company_id = v_company_id AND p.sku = v_sku
      );
    END LOOP;
    IF v_sku IS NULL THEN
      RAISE EXCEPTION 'Unable to allocate a unique product SKU; retry'
        USING ERRCODE = '23505';
    END IF;
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(
    v_company_id::text || '|product-sku|' || lower(v_sku), 0
  ));
  IF EXISTS (
    SELECT 1 FROM public.products p
    WHERE p.company_id = v_company_id AND p.sku = v_sku
      AND coalesce(p.is_deleted,false) = false
  ) THEN
    RAISE EXCEPTION 'SKU "%" already exists', v_sku USING ERRCODE = '23505';
  END IF;

  INSERT INTO public.products(
    id,company_id,category_id,sku,name,unit,selling_price,base_cost,
    landing_cost,stock_qty,reorder_level,is_deleted
  ) VALUES (
    v_product_id,v_company_id,p_category_id,v_sku,btrim(p_name),
    coalesce(nullif(btrim(p_unit),''),'ခု'),coalesce(p_selling_price,0),
    coalesce(p_base_cost,0),NULL,0,coalesce(p_reorder_level,5),false
  );

  INSERT INTO public.audit_events(company_id,user_id,event_name,payload_json)
  VALUES (v_company_id,v_profile_id,'product_created',jsonb_build_object(
    'product_id',v_product_id,'sku',v_sku,'name',btrim(p_name),
    'stock_qty',0,'landing_cost',NULL,'base_cost',coalesce(p_base_cost,0),
    'category_id',p_category_id
  ));

  RETURN jsonb_build_object('success',true,'product_id',v_product_id,
    'product_name',btrim(p_name),'sku',v_sku,'stock_qty',0,'landing_cost',NULL);
END;
$function$;

REVOKE ALL ON FUNCTION public.fn_assert_accounting_period_open(uuid,timestamptz) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.rpc_create_product_manual(text,text,text,numeric,numeric,numeric,integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rpc_create_product_manual(text,text,text,numeric,numeric,numeric,integer) TO authenticated;
REVOKE ALL ON FUNCTION public.rpc_lock_accounting_period(date,date,text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.rpc_unlock_accounting_period(uuid,text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.rpc_post_opening_stock(uuid,text,uuid,numeric,numeric,timestamptz,text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.rpc_reverse_opening_stock(uuid,text,uuid,text,timestamptz) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rpc_lock_accounting_period(date,date,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_unlock_accounting_period(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_post_opening_stock(uuid,text,uuid,numeric,numeric,timestamptz,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_reverse_opening_stock(uuid,text,uuid,text,timestamptz) TO authenticated;
REVOKE ALL ON FUNCTION public.rpc_create_product(uuid,text,text,text,numeric,numeric,numeric,numeric) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_create_product(uuid,text,text,text,numeric,numeric,numeric,numeric) TO service_role;

COMMIT;
