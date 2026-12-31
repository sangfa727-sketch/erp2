-- Restore the canonical global 5200 Operating Expenses account used by
-- Shipment Cost operating-expense AP recognition.
-- Existing company mappings already use 5200 as Expense; do not repurpose it.
BEGIN;

-- Serialize with company creation so every company is either backfilled here
-- or created after the corrected global COA/seed trigger becomes visible.
LOCK TABLE public.companies IN SHARE ROW EXCLUSIVE MODE;

DO $preflight$
BEGIN
  IF to_regclass('public.chart_of_accounts') IS NULL
     OR to_regclass('public.company_chart_of_accounts') IS NULL
     OR to_regclass('public.companies') IS NULL
     OR to_regprocedure('public.fn_seed_company_chart_accounts()') IS NULL THEN
    RAISE EXCEPTION 'Global Operating Expenses COA seed prerequisites are missing';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.chart_of_accounts
    WHERE code='5200'
      AND (name IS DISTINCT FROM 'Operating Expenses'
        OR account_type IS DISTINCT FROM 'Expense')
  ) THEN
    RAISE EXCEPTION 'Global COA conflict: account 5200 already has a different definition';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.company_chart_of_accounts
    WHERE code='5200'
      AND (name IS DISTINCT FROM 'Operating Expenses'
        OR account_type IS DISTINCT FROM 'Expense'
        OR is_active IS DISTINCT FROM true)
  ) THEN
    RAISE EXCEPTION 'Company COA conflict: account 5200 is inconsistent or inactive; no mapping was changed';
  END IF;
END
$preflight$;

-- Remove the 5200 hard-coded fallback before inserting it globally. Keeping
-- both sources with UNION ALL would produce duplicate (company_id,code)
-- candidates during future company creation.
CREATE OR REPLACE FUNCTION public.fn_seed_company_chart_accounts()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
BEGIN
  INSERT INTO public.company_chart_of_accounts(company_id, code, name, account_type)
  SELECT NEW.id, defaults.code, defaults.name, defaults.account_type
  FROM (
    SELECT code, name, account_type FROM public.chart_of_accounts
    UNION ALL
    VALUES ('6000'::text, 'Operating Expenses'::text, 'Expense'::text)
  ) AS defaults(code, name, account_type)
  ON CONFLICT (company_id, code) DO NOTHING;
  RETURN NEW;
END;
$function$;

INSERT INTO public.chart_of_accounts(code, name, account_type)
VALUES ('5200', 'Operating Expenses', 'Expense')
ON CONFLICT (code) DO NOTHING;

-- Backfill only missing company mappings. Existing valid mappings and custom
-- accounts remain untouched.
INSERT INTO public.company_chart_of_accounts(company_id, code, name, account_type)
SELECT c.id, '5200', 'Operating Expenses', 'Expense'
FROM public.companies c
ON CONFLICT (company_id, code) DO NOTHING;

DO $verify$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.chart_of_accounts
    WHERE code='5200' AND name='Operating Expenses' AND account_type='Expense'
  ) THEN
    RAISE EXCEPTION 'Global COA verification failed for 5200 Operating Expenses';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.companies c
    WHERE NOT EXISTS (
      SELECT 1 FROM public.company_chart_of_accounts coa
      WHERE coa.company_id=c.id AND coa.code='5200'
        AND coa.name='Operating Expenses' AND coa.account_type='Expense'
        AND coa.is_active IS TRUE
    )
  ) THEN
    RAISE EXCEPTION 'Company COA verification failed for 5200 Operating Expenses';
  END IF;
END
$verify$;

COMMIT;
