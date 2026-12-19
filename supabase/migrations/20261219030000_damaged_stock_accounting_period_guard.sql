-- Enforce company-local accounting periods for Damaged Stock inventory movements
-- and Supplier Return financial settlement. Trigger checks run in the same
-- transaction as source/ledger mutations, so a rejection rolls back every side effect.
BEGIN;

CREATE OR REPLACE FUNCTION public.fn_guard_damaged_stock_accounting_period()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
DECLARE
  v_timezone text;
  v_effective_date date;
BEGIN
  IF TG_TABLE_NAME = 'damaged_stock_dispositions' THEN
    IF NEW.action NOT IN ('supplier_return','discounted_resale') THEN
      RETURN NEW;
    END IF;
  ELSIF TG_TABLE_NAME = 'damaged_stock_supplier_return_events' THEN
    IF NEW.action NOT IN (
      'credit_note_confirmed','refund_recorded','offset_recorded',
      'physical_return_received'
    ) THEN
      RETURN NEW;
    END IF;
  ELSE
    RAISE EXCEPTION 'Unsupported Damaged Stock period-guard table'
      USING ERRCODE = '22023';
  END IF;

  SELECT c.accounting_timezone
    INTO v_timezone
  FROM public.companies c
  WHERE c.id = NEW.company_id
  FOR SHARE;

  IF NOT FOUND OR v_timezone IS NULL OR btrim(v_timezone) = '' THEN
    RAISE EXCEPTION 'Company accounting timezone is unavailable'
      USING ERRCODE = '23503';
  END IF;

  v_effective_date := (statement_timestamp() AT TIME ZONE v_timezone)::date;
  PERFORM public.fn_assert_accounting_period_open_date(NEW.company_id, v_effective_date);
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS damaged_stock_disposition_accounting_period_guard
  ON public.damaged_stock_dispositions;
CREATE TRIGGER damaged_stock_disposition_accounting_period_guard
BEFORE INSERT ON public.damaged_stock_dispositions
FOR EACH ROW
EXECUTE FUNCTION public.fn_guard_damaged_stock_accounting_period();

DROP TRIGGER IF EXISTS damaged_supplier_return_event_accounting_period_guard
  ON public.damaged_stock_supplier_return_events;
CREATE TRIGGER damaged_supplier_return_event_accounting_period_guard
BEFORE INSERT ON public.damaged_stock_supplier_return_events
FOR EACH ROW
EXECUTE FUNCTION public.fn_guard_damaged_stock_accounting_period();

REVOKE ALL ON FUNCTION public.fn_guard_damaged_stock_accounting_period()
  FROM PUBLIC, anon, authenticated, service_role;

COMMIT;
