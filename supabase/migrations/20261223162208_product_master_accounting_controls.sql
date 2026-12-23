BEGIN;

-- Preserve existing archived Product rows and their balances exactly as found.
-- Fail closed only for unresolved operational work that could still be acted on.
DO $existing_archive_preflight$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM public.products p
    JOIN public.purchase_items pi ON pi.product_id = p.id
    JOIN public.purchases po ON po.id = pi.purchase_id
    WHERE coalesce(p.is_deleted, false)
      AND coalesce(pi.qty, 0) > coalesce(pi.received_qty, 0)
  ) THEN
    RAISE EXCEPTION 'Product control migration blocked: archived Products have outstanding Purchase quantities';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.products p
    JOIN public.damaged_stock ds ON ds.product_id = p.id
    WHERE coalesce(p.is_deleted, false)
      AND lower(coalesce(ds.status, 'pending')) = 'pending'
      AND coalesce(ds.qty_remaining, ds.qty, 0) > 0
  ) THEN
    RAISE EXCEPTION 'Product control migration blocked: archived Products have unresolved damaged stock';
  END IF;
END;
$existing_archive_preflight$;

-- Product Master edits are limited to non-valuation metadata and selling price.
-- Cost basis, landed valuation, and stock quantity remain controlled by
-- purchase/GRN, opening-stock, and inventory-adjustment posting workflows.
CREATE OR REPLACE FUNCTION public.rpc_update_product_manual(
  p_product_id uuid,
  p_name text,
  p_selling_price numeric,
  p_reorder_level numeric,
  p_category_id integer DEFAULT NULL,
  p_unit text DEFAULT 'ခု',
  p_reason text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid := public.current_company_id();
  v_profile_id uuid;
  v_product public.products%ROWTYPE;
  v_before jsonb;
  v_after jsonb;
BEGIN
  PERFORM public.fn_assert_manual_permission(ARRAY['products']);

  IF p_reason IS NULL OR length(btrim(p_reason)) = 0 OR length(p_reason) > 500 THEN
    RAISE EXCEPTION 'Product update reason is required (1-500 characters)' USING ERRCODE = '22023';
  END IF;

  IF auth.uid() IS NULL OR v_company_id IS NULL THEN
    RAISE EXCEPTION 'Active company context is required' USING ERRCODE = '42501';
  END IF;

  IF p_product_id IS NULL
     OR p_name IS NULL OR length(btrim(p_name)) = 0 OR length(p_name) > 200
     OR p_unit IS NULL OR length(btrim(p_unit)) = 0 OR length(p_unit) > 40
     OR p_selling_price IS NULL OR p_selling_price <= 0
     OR p_selling_price::text IN ('NaN','Infinity','-Infinity')
     OR p_reorder_level IS NULL OR p_reorder_level < 0
     OR p_reorder_level::text IN ('NaN','Infinity','-Infinity') THEN
    RAISE EXCEPTION 'Product metadata and selling price are invalid' USING ERRCODE = '22023';
  END IF;

  IF p_category_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.categories c
    WHERE c.id = p_category_id AND c.company_id = v_company_id
  ) THEN
    RAISE EXCEPTION 'Product category does not belong to the current company'
      USING ERRCODE = '42501';
  END IF;

  SELECT p.* INTO v_product
  FROM public.products p
  WHERE p.id = p_product_id
    AND p.company_id = v_company_id
    AND NOT coalesce(p.is_deleted, false)
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Product not found or unavailable' USING ERRCODE = '42501';
  END IF;

  -- Product unit is part of the historical quantity interpretation. Purchase,
  -- GRN and Sales lines do not snapshot a separate unit, so changing it here
  -- would silently relabel historical quantities. Keep it immutable until a
  -- dedicated, audited unit-conversion workflow exists.
  IF coalesce(nullif(btrim(p_unit), ''), 'ခု')
       IS DISTINCT FROM coalesce(nullif(btrim(v_product.unit), ''), 'ခု') THEN
    RAISE EXCEPTION 'Product unit cannot be changed from Product Master; use an approved unit-conversion workflow'
      USING ERRCODE = '22023';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(
    v_company_id::text || '|product-name|' || lower(btrim(p_name)), 0
  ));

  IF EXISTS (
    SELECT 1 FROM public.products p
    WHERE p.company_id = v_company_id
      AND p.id <> p_product_id
      AND lower(btrim(p.name)) = lower(btrim(p_name))
      AND NOT coalesce(p.is_deleted, false)
  ) THEN
    RAISE EXCEPTION 'Product name already exists' USING ERRCODE = '23505';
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

  v_before := jsonb_build_object(
    'name', v_product.name,
    'category_id', v_product.category_id,
    'selling_price', v_product.selling_price,
    'reorder_level', v_product.reorder_level,
    'unit', v_product.unit,
    'base_cost', v_product.base_cost,
    'landing_cost', v_product.landing_cost,
    'stock_qty', v_product.stock_qty
  );

  UPDATE public.products
  SET name = btrim(p_name),
      category_id = p_category_id,
      selling_price = p_selling_price,
      reorder_level = p_reorder_level,
      unit = v_product.unit
  WHERE id = p_product_id
    AND company_id = v_company_id
    AND NOT coalesce(is_deleted, false)
  RETURNING * INTO v_product;

  v_after := jsonb_build_object(
    'name', v_product.name,
    'category_id', v_product.category_id,
    'selling_price', v_product.selling_price,
    'reorder_level', v_product.reorder_level,
    'unit', v_product.unit,
    'base_cost', v_product.base_cost,
    'landing_cost', v_product.landing_cost,
    'stock_qty', v_product.stock_qty
  );

  INSERT INTO public.audit_events(company_id, user_id, event_name, payload_json)
  VALUES (
    v_company_id, v_profile_id, 'product_updated',
    jsonb_build_object('product_id', p_product_id, 'reason', btrim(p_reason), 'before', v_before, 'after', v_after)
  );

  RETURN jsonb_build_object('success', true, 'product_id', p_product_id, 'product', v_after);
END;
$function$;

-- Archiving is reversible only through a separately authorized workflow. It
-- never deletes a Product row or any transaction history.
CREATE OR REPLACE FUNCTION public.rpc_archive_product_manual(
  p_product_id uuid,
  p_reason text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid := public.current_company_id();
  v_profile_id uuid;
  v_product public.products%ROWTYPE;
BEGIN
  PERFORM public.fn_assert_manual_permission(ARRAY['products']);

  IF p_reason IS NULL OR length(btrim(p_reason)) = 0 OR length(p_reason) > 500 THEN
    RAISE EXCEPTION 'Product archive reason is required (1-500 characters)' USING ERRCODE = '22023';
  END IF;

  IF auth.uid() IS NULL OR v_company_id IS NULL OR p_product_id IS NULL THEN
    RAISE EXCEPTION 'Active company context and Product are required'
      USING ERRCODE = '42501';
  END IF;

  SELECT p.* INTO v_product
  FROM public.products p
  WHERE p.id = p_product_id
    AND p.company_id = v_company_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Product not found or unavailable' USING ERRCODE = '42501';
  END IF;

  IF coalesce(v_product.is_deleted, false) THEN
    RETURN jsonb_build_object('success', true, 'product_id', p_product_id, 'already_archived', true);
  END IF;

  IF coalesce(v_product.stock_qty, 0) <> 0 THEN
    RAISE EXCEPTION 'Product with non-zero stock cannot be archived; reconcile stock first'
      USING ERRCODE = '23514';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.purchase_items pi
    JOIN public.purchases po ON po.id = pi.purchase_id
    WHERE pi.product_id = p_product_id
      AND coalesce(pi.qty, 0) > coalesce(pi.received_qty, 0)
  ) THEN
    RAISE EXCEPTION 'Product has outstanding purchase quantity and cannot be archived'
      USING ERRCODE = '23514';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.damaged_stock ds
    WHERE ds.product_id = p_product_id
      AND lower(coalesce(ds.status, 'pending')) = 'pending'
      AND coalesce(ds.qty_remaining, ds.qty, 0) > 0
  ) THEN
    RAISE EXCEPTION 'Product has unresolved damaged stock and cannot be archived'
      USING ERRCODE = '23514';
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

  UPDATE public.products
  SET is_deleted = true
  WHERE id = p_product_id
    AND company_id = v_company_id
    AND NOT coalesce(is_deleted, false);

  INSERT INTO public.audit_events(company_id, user_id, event_name, payload_json)
  VALUES (
    v_company_id, v_profile_id, 'product_archived',
    jsonb_build_object(
      'product_id', p_product_id,
      'reason', btrim(p_reason),
      'sku', v_product.sku,
      'name', v_product.name,
      'stock_qty', v_product.stock_qty,
      'base_cost', v_product.base_cost,
      'landing_cost', v_product.landing_cost
    )
  );

  RETURN jsonb_build_object('success', true, 'product_id', p_product_id, 'archived', true);
END;
$function$;

-- A Purchase draft can inspect a Product before taking its key-share lock.
-- This trigger rechecks the Product after that lock is acquired, closing the
-- race where an archive could commit between the draft's initial lookup and
-- purchase_items insertion. It also prevents linking an archived/cross-tenant
-- Product through any trusted Purchase writer.
CREATE OR REPLACE FUNCTION public.fn_guard_purchase_item_active_product()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_purchase_company_id uuid;
  v_product_company_id uuid;
  v_product_archived boolean;
BEGIN
  SELECT p.company_id INTO v_purchase_company_id
  FROM public.purchases p
  WHERE p.id = NEW.purchase_id;

  IF v_purchase_company_id IS NULL THEN
    RAISE EXCEPTION 'Purchase not found for Product link' USING ERRCODE = '23503';
  END IF;

  SELECT p.company_id, coalesce(p.is_deleted, false)
  INTO v_product_company_id, v_product_archived
  FROM public.products p
  WHERE p.id = NEW.product_id
  FOR KEY SHARE;

  IF v_product_company_id IS NULL
     OR v_product_company_id IS DISTINCT FROM v_purchase_company_id
     OR v_product_archived THEN
    RAISE EXCEPTION 'Purchase Product must be active and belong to the Purchase company'
      USING ERRCODE = '23514';
  END IF;

  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trg_guard_purchase_item_active_product ON public.purchase_items;
CREATE TRIGGER trg_guard_purchase_item_active_product
BEFORE INSERT OR UPDATE OF purchase_id, product_id, qty ON public.purchase_items
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_purchase_item_active_product();

REVOKE ALL ON FUNCTION public.fn_guard_purchase_item_active_product()
  FROM PUBLIC, anon, authenticated, service_role;

-- No direct authenticated UPDATE path may alter Product master fields,
-- valuation fields, or archive state. Trusted SECURITY DEFINER posting RPCs
-- continue to update the fields they own.
REVOKE UPDATE ON TABLE public.products FROM PUBLIC, anon, authenticated;
DO $revoke_product_column_updates$
DECLARE
  v_column text;
BEGIN
  FOR v_column IN
    SELECT a.attname
    FROM pg_attribute a
    WHERE a.attrelid = 'public.products'::regclass
      AND a.attnum > 0
      AND NOT a.attisdropped
  LOOP
    EXECUTE format(
      'REVOKE UPDATE (%I) ON TABLE public.products FROM PUBLIC, anon, authenticated',
      v_column
    );
  END LOOP;
END;
$revoke_product_column_updates$;
REVOKE DELETE ON TABLE public.products FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.rpc_update_product_manual(uuid,text,numeric,numeric,integer,text,text)
  FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.rpc_update_product_manual(uuid,text,numeric,numeric,integer,text,text)
  TO authenticated;

REVOKE ALL ON FUNCTION public.rpc_archive_product_manual(uuid,text)
  FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.rpc_archive_product_manual(uuid,text)
  TO authenticated;

COMMENT ON FUNCTION public.rpc_update_product_manual(uuid,text,numeric,numeric,integer,text,text)
  IS 'Tenant-scoped audited Product metadata and selling-price update; never changes stock or cost basis.';
COMMENT ON FUNCTION public.rpc_archive_product_manual(uuid,text)
  IS 'Tenant-scoped audited soft archive; rejects non-zero stock, outstanding purchases, and unresolved damaged stock.';

COMMIT;
