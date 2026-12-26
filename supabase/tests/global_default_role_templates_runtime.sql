\set ON_ERROR_STOP on
-- Re-running the seed is safe and must not duplicate shared templates.
\ir ../migrations/20261227050000_seed_global_default_role_templates.sql

DO $assertions$
DECLARE
  v_global_count integer;
  v_tenant_count integer;
BEGIN
  SELECT count(*) INTO v_global_count
  FROM public.roles
  WHERE company_id IS NULL
    AND lower(name) IN ('sales', 'accountant', 'cashier', 'stock');

  IF v_global_count <> 4 THEN
    RAISE EXCEPTION 'Expected exactly four global templates (Sales, Accountant, Cashier, Stock), got %', v_global_count;
  END IF;

  SELECT count(*) INTO v_tenant_count
  FROM public.roles
  WHERE company_id = '11111111-1111-4111-8111-111111111111'
    AND lower(name) IN ('accountant', 'cashier');

  IF v_tenant_count <> 2 THEN
    RAISE EXCEPTION 'Existing tenant-owned templates were changed or removed';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.roles
    WHERE company_id IS NULL AND name = 'Accountant'
      AND permissions = '["dashboard","purchases","expenses","reports","customers","suppliers"]'::jsonb
  ) THEN
    RAISE EXCEPTION 'Global Accountant template permissions are incorrect';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.roles
    WHERE company_id IS NULL AND name = 'Cashier'
      AND permissions = '["dashboard","pos","customers"]'::jsonb
  ) THEN
    RAISE EXCEPTION 'Global Cashier template permissions are incorrect';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.roles
    WHERE company_id IS NULL AND name = 'Stock'
      AND permissions = '["dashboard","products","inventory","grn","shipments"]'::jsonb
  ) THEN
    RAISE EXCEPTION 'Global Stock template permissions are incorrect';
  END IF;

  IF EXISTS (SELECT 1 FROM public.roles WHERE company_id IS NULL AND lower(name) = 'admin') THEN
    RAISE EXCEPTION 'Admin must remain a reserved system role, not a selectable template';
  END IF;
END;
$assertions$;

SELECT 'PASS global default role templates runtime' AS result;
