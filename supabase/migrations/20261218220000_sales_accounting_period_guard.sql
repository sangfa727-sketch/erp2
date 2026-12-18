-- Enforce company-local accounting-period locks at the Sales source-row boundary.
-- Trigger guards preserve canonical POS / Sales Return RPC bodies and their ACLs.
BEGIN;

DO $preflight$
BEGIN
  IF to_regclass('public.transactions') IS NULL
     OR to_regclass('public.sales_returns') IS NULL
     OR to_regclass('public.companies') IS NULL
     OR to_regclass('public.company_accounting_period_locks') IS NULL
     OR to_regprocedure('public.fn_company_accounting_date(uuid,timestamptz)') IS NULL
     OR to_regprocedure('public.fn_assert_accounting_period_open_date(uuid,date)') IS NULL
     OR to_regprocedure('public.rpc_post_pos_sale_from_draft(uuid,text,jsonb)') IS NULL
     OR to_regprocedure('public.rpc_post_pos_sale_from_draft_v2(uuid,text,jsonb)') IS NULL
     OR to_regprocedure('public.rpc_reverse_pos_sale(uuid,uuid,text)') IS NULL
     OR to_regprocedure('public.rpc_record_sales_return_v2(text,uuid,uuid,jsonb,numeric,text,uuid,text)') IS NULL THEN
    RAISE EXCEPTION 'Sales accounting-period migration prerequisites are missing';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='transactions'
      AND column_name IN ('company_id','created_at','is_posted','is_reversed')
    GROUP BY table_schema,table_name HAVING count(*)=4
  ) OR NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='sales_returns'
      AND column_name IN ('company_id','return_date','is_voided','created_at')
    GROUP BY table_schema,table_name HAVING count(*)=4
  ) THEN
    RAISE EXCEPTION 'Sales accounting-period source columns are missing';
  END IF;
END;
$preflight$;

CREATE OR REPLACE FUNCTION public.fn_guard_sales_transaction_period()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
DECLARE
  v_effective_date date;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF coalesce(NEW.is_posted,false) THEN
      v_effective_date := public.fn_company_accounting_date(NEW.company_id, NEW.created_at);
      PERFORM public.fn_assert_accounting_period_open_date(NEW.company_id, v_effective_date);
    END IF;
    RETURN NEW;
  END IF;

  IF NOT coalesce(OLD.is_posted,false) AND coalesce(NEW.is_posted,false) THEN
    v_effective_date := public.fn_company_accounting_date(NEW.company_id, NEW.created_at);
    PERFORM public.fn_assert_accounting_period_open_date(NEW.company_id, v_effective_date);
  END IF;

  -- Reversal journals are created now, not backdated to the original sale.
  IF NOT coalesce(OLD.is_reversed,false) AND coalesce(NEW.is_reversed,false) THEN
    v_effective_date := public.fn_company_accounting_date(NEW.company_id, NULL);
    PERFORM public.fn_assert_accounting_period_open_date(NEW.company_id, v_effective_date);
  END IF;

  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.fn_guard_sales_return_period()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
DECLARE
  v_effective_date date;
BEGIN
  IF TG_OP = 'INSERT' THEN
    v_effective_date := public.fn_company_accounting_date(
      NEW.company_id, coalesce(NEW.return_date, NEW.created_at)
    );
    PERFORM public.fn_assert_accounting_period_open_date(NEW.company_id, v_effective_date);
  ELSIF NOT coalesce(OLD.is_voided,false) AND coalesce(NEW.is_voided,false) THEN
    -- Voiding an existing return creates a current-period compensating entry.
    v_effective_date := public.fn_company_accounting_date(NEW.company_id, NULL);
    PERFORM public.fn_assert_accounting_period_open_date(NEW.company_id, v_effective_date);
  END IF;
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.fn_guard_sales_transaction_period()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_guard_sales_return_period()
  FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS transactions_sales_accounting_period_insert_guard ON public.transactions;
CREATE TRIGGER transactions_sales_accounting_period_insert_guard
BEFORE INSERT ON public.transactions
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_sales_transaction_period();

DROP TRIGGER IF EXISTS transactions_sales_accounting_period_update_guard ON public.transactions;
CREATE TRIGGER transactions_sales_accounting_period_update_guard
BEFORE UPDATE OF is_posted, is_reversed ON public.transactions
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_sales_transaction_period();

DROP TRIGGER IF EXISTS sales_returns_accounting_period_guard ON public.sales_returns;
CREATE TRIGGER sales_returns_accounting_period_guard
BEFORE INSERT OR UPDATE OF is_voided ON public.sales_returns
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_sales_return_period();

NOTIFY pgrst, 'reload schema';
COMMIT;
