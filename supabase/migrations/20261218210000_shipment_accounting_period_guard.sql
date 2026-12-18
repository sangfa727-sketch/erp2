-- Enforce company accounting-period locks when a Shipment first becomes Delivered.
-- This is additive: existing Shipment rows and the legacy RPC signature are unchanged.
BEGIN;

DO $preflight$
BEGIN
  IF to_regclass('public.shipments') IS NULL
     OR to_regclass('public.companies') IS NULL
     OR to_regclass('public.company_accounting_period_locks') IS NULL
     OR to_regprocedure('public.fn_company_accounting_date(uuid,timestamptz)') IS NULL
     OR to_regprocedure('public.fn_assert_accounting_period_open_date(uuid,date)') IS NULL THEN
    RAISE EXCEPTION 'Shipment period-lock guard prerequisites are missing';
  END IF;
END;
$preflight$;

CREATE OR REPLACE FUNCTION public.fn_guard_shipment_delivery_period()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
DECLARE
  v_effective_date date;
BEGIN
  -- Logistics drafts and in-transit updates do not post financial cost.
  -- Guard only the first transition into Delivered, which triggers the legacy
  -- shipment expense / Purchase landed-cost recognition path.
  IF NEW.status = 'delivered'
     AND (TG_OP = 'INSERT' OR OLD.status IS DISTINCT FROM 'delivered') THEN
    IF NEW.company_id IS NULL THEN
      RAISE EXCEPTION 'Shipment company is required' USING ERRCODE='22023';
    END IF;

    -- Lock the company row via the accounting-date helper before checking
    -- the period. This serializes the effective date against Owner timezone
    -- changes for the remainder of this transaction.
    v_effective_date := coalesce(
      NEW.shipment_date,
      public.fn_company_accounting_date(NEW.company_id, NULL)
    );
    PERFORM public.fn_assert_accounting_period_open_date(
      NEW.company_id,
      v_effective_date
    );
  END IF;

  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS shipments_accounting_period_delivery_guard ON public.shipments;
CREATE TRIGGER shipments_accounting_period_delivery_guard
BEFORE INSERT OR UPDATE OF status ON public.shipments
FOR EACH ROW
EXECUTE FUNCTION public.fn_guard_shipment_delivery_period();

REVOKE ALL ON FUNCTION public.fn_guard_shipment_delivery_period()
  FROM PUBLIC, anon, authenticated, service_role;

NOTIFY pgrst, 'reload schema';
COMMIT;
