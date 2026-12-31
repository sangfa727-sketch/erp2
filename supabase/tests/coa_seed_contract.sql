\set ON_ERROR_STOP on
DO $existing_company_backfill$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.company_chart_of_accounts
    WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
      AND code='3000' AND name='Opening Balance Equity' AND account_type='Equity' AND is_active IS TRUE
  ) OR NOT EXISTS (
    SELECT 1 FROM public.company_chart_of_accounts
    WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
      AND code='4100' AND name='Inventory Adjustment Gain' AND account_type='Revenue' AND is_active IS TRUE
  ) OR NOT EXISTS (
    SELECT 1 FROM public.company_chart_of_accounts
    WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
      AND code='5110' AND name='Inventory Shrinkage Loss' AND account_type='Expense' AND is_active IS TRUE
  ) THEN
    RAISE EXCEPTION 'Existing company was not backfilled with all three accounting accounts';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.company_chart_of_accounts
    WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
      AND code='7000' AND name='Synthetic Custom Account'
  ) THEN
    RAISE EXCEPTION 'Migration removed or changed a custom company COA mapping';
  END IF;
  IF (SELECT count(*) FROM public.chart_of_accounts WHERE code IN ('3000','4100','5110')) <> 3 THEN
    RAISE EXCEPTION 'Global COA did not contain exactly the three required new accounts';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.chart_of_accounts WHERE code='5100'
      AND name='Damage Loss' AND account_type='Expense'
  ) THEN
    RAISE EXCEPTION 'Existing Damage Loss account 5100 was changed';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.chart_of_accounts WHERE code='5200'
      AND name='Operating Expenses' AND account_type='Expense'
  ) THEN
    RAISE EXCEPTION 'Global COA is missing canonical 5200 Operating Expenses';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.company_chart_of_accounts
    WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
      AND code='5200' AND name='Operating Expenses'
      AND account_type='Expense' AND is_active IS TRUE
  ) THEN
    RAISE EXCEPTION 'Existing company lost its valid 5200 Operating Expenses mapping';
  END IF;
END
$existing_company_backfill$;

INSERT INTO public.companies(id,name)
VALUES ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','New synthetic company');

DO $new_company_seed$
BEGIN
  IF (SELECT count(*) FROM public.company_chart_of_accounts
      WHERE company_id='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
        AND code IN ('3000','4100','5110')) <> 3 THEN
    RAISE EXCEPTION 'New company trigger did not seed all three accounting accounts';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.company_chart_of_accounts
    WHERE company_id='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
      AND code='3000' AND account_type='Equity'
  ) OR NOT EXISTS (
    SELECT 1 FROM public.company_chart_of_accounts
    WHERE company_id='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
      AND code='4100' AND account_type='Revenue'
  ) OR NOT EXISTS (
    SELECT 1 FROM public.company_chart_of_accounts
    WHERE company_id='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
      AND code='5110' AND account_type='Expense'
  ) THEN
    RAISE EXCEPTION 'New company received an incorrect account type';
  END IF;
END
$new_company_seed$;

DO $global_5200_new_company$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.company_chart_of_accounts
    WHERE company_id='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
      AND code='5200' AND name='Operating Expenses'
      AND account_type='Expense' AND is_active IS TRUE
  ) THEN
    RAISE EXCEPTION 'New company seed did not include canonical global 5200 Operating Expenses';
  END IF;
END
$global_5200_new_company$;
