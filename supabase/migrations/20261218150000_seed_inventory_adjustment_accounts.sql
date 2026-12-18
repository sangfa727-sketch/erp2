-- Add distinct equity, inventory-surplus, and shrinkage accounts.
-- Existing damage-loss account 5100 remains unchanged.
BEGIN;

-- Serialize company creation with this backfill. Without this lock, a company
-- inserted after the backfill statement's snapshot could run the existing seed
-- trigger before these uncommitted global accounts are visible, then commit
-- without the three mappings. New company inserts wait until this transaction
-- commits; their trigger then sees and seeds all global accounts.
LOCK TABLE public.companies IN SHARE ROW EXCLUSIVE MODE;

DO $preflight$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.chart_of_accounts
    WHERE (code='3000' AND (name IS DISTINCT FROM 'Opening Balance Equity' OR account_type IS DISTINCT FROM 'Equity'))
       OR (code='4100' AND (name IS DISTINCT FROM 'Inventory Adjustment Gain' OR account_type IS DISTINCT FROM 'Revenue'))
       OR (code='5110' AND (name IS DISTINCT FROM 'Inventory Shrinkage Loss' OR account_type IS DISTINCT FROM 'Expense'))
  ) THEN
    RAISE EXCEPTION 'COA seed conflict: target global account code already has a different definition';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.company_chart_of_accounts
    WHERE (code='3000' AND (name IS DISTINCT FROM 'Opening Balance Equity' OR account_type IS DISTINCT FROM 'Equity' OR is_active IS DISTINCT FROM true))
       OR (code='4100' AND (name IS DISTINCT FROM 'Inventory Adjustment Gain' OR account_type IS DISTINCT FROM 'Revenue' OR is_active IS DISTINCT FROM true))
       OR (code='5110' AND (name IS DISTINCT FROM 'Inventory Shrinkage Loss' OR account_type IS DISTINCT FROM 'Expense' OR is_active IS DISTINCT FROM true))
  ) THEN
    RAISE EXCEPTION 'COA seed conflict: a company already uses a target code with a different definition or inactive status';
  END IF;
END
$preflight$;

INSERT INTO public.chart_of_accounts(code, name, account_type)
VALUES
  ('3000', 'Opening Balance Equity', 'Equity'),
  ('4100', 'Inventory Adjustment Gain', 'Revenue'),
  ('5110', 'Inventory Shrinkage Loss', 'Expense')
ON CONFLICT (code) DO NOTHING;

-- Backfill every existing company. Future companies receive these accounts
-- through fn_seed_company_chart_accounts(), which selects the global COA.
INSERT INTO public.company_chart_of_accounts(company_id, code, name, account_type)
SELECT c.id, a.code, a.name, a.account_type
FROM public.companies c
CROSS JOIN public.chart_of_accounts a
WHERE a.code IN ('3000', '4100', '5110')
ON CONFLICT (company_id, code) DO NOTHING;

DO $verify$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM public.companies c
    CROSS JOIN (VALUES
      ('3000','Opening Balance Equity','Equity'),
      ('4100','Inventory Adjustment Gain','Revenue'),
      ('5110','Inventory Shrinkage Loss','Expense')
    ) required(code,name,account_type)
    WHERE NOT EXISTS (
      SELECT 1 FROM public.company_chart_of_accounts coa
      WHERE coa.company_id=c.id AND coa.code=required.code
        AND coa.name=required.name AND coa.account_type=required.account_type AND coa.is_active IS TRUE
    )
  ) THEN
    RAISE EXCEPTION 'COA seed verification failed: one or more companies lack required inventory accounting accounts';
  END IF;
END
$verify$;

COMMIT;
