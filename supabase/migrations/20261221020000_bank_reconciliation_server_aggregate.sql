-- Server-side bank reconciliation snapshot: avoid PostgREST row-limit truncation.
BEGIN;

DO $preflight$
BEGIN
  IF to_regclass('public.bank_accounts') IS NULL
     OR to_regclass('public.ledger') IS NULL
     OR to_regprocedure('public.current_company_id()') IS NULL
     OR to_regprocedure('public.fn_assert_manual_permission(text[])') IS NULL THEN
    RAISE EXCEPTION 'Bank reconciliation snapshot prerequisites are missing';
  END IF;
END;
$preflight$;

CREATE OR REPLACE FUNCTION public.rpc_get_bank_reconciliation_v1()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid;
  v_result jsonb;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  v_company_id := public.current_company_id();
  IF v_company_id IS NULL THEN
    RAISE EXCEPTION 'Active company context required' USING ERRCODE = '42501';
  END IF;

  PERFORM public.fn_assert_manual_permission(ARRAY['bank_accounts']::text[]);

  -- Aggregate the tenant's ledger exactly once, then join the compact result.
  -- A correlated LATERAL aggregate can rescan ledger once per bank account.
  WITH bank_ledger AS (
    SELECT l.bank_account_id,
      sum(coalesce(l.debit, 0) - coalesce(l.credit, 0)) AS ledger_net
    FROM public.ledger l
    WHERE l.company_id = v_company_id
      AND l.bank_account_id IS NOT NULL
    GROUP BY l.bank_account_id
  )
  SELECT jsonb_build_object(
    'accounts',
    coalesce(
      jsonb_agg(
        jsonb_build_object(
          'id', b.id,
          'name', b.account_name,
          'opening', coalesce(b.opening_balance, 0),
          'current', coalesce(b.current_balance, 0),
          'ledgerNet', coalesce(m.ledger_net, 0),
          'expected', coalesce(b.opening_balance, 0) + coalesce(m.ledger_net, 0),
          'difference', coalesce(b.current_balance, 0)
            - (coalesce(b.opening_balance, 0) + coalesce(m.ledger_net, 0)),
          'status', CASE
            WHEN abs(coalesce(b.current_balance, 0)
              - (coalesce(b.opening_balance, 0) + coalesce(m.ledger_net, 0))) <= 0.005
            THEN 'reconciled' ELSE 'legacy' END
        ) ORDER BY b.account_name, b.id
      ),
      '[]'::jsonb
    )
  )
  INTO v_result
  FROM public.bank_accounts b
  LEFT JOIN bank_ledger m ON m.bank_account_id = b.id
  WHERE b.company_id = v_company_id
    AND coalesce(b.is_deleted, false) = false;

  RETURN v_result;
END;
$function$;

REVOKE ALL ON FUNCTION public.rpc_get_bank_reconciliation_v1() FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.rpc_get_bank_reconciliation_v1() TO authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
