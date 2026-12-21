-- Additive dual-source identity foundation for Shipment Cost Lines.
-- Existing Trip/Cargo/Stage rows remain source_kind=trip_stage; no backfill or financial posting.
BEGIN;
DO $preflight$
BEGIN
  IF to_regclass('public.shipment_cost_lines') IS NULL
     OR to_regclass('public.shipments') IS NULL
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='shipments' AND column_name='id')
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='shipments' AND column_name='company_id')
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='shipments' AND column_name='status')
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='shipments' AND column_name='total_charge')
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='shipments' AND column_name='ref_type')
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='shipments' AND column_name='ref_id') THEN
    RAISE EXCEPTION 'Legacy Shipment source identity prerequisites are missing';
  END IF;
END;
$preflight$;

CREATE UNIQUE INDEX IF NOT EXISTS shipments_company_id_id_key ON public.shipments(company_id,id);
ALTER TABLE public.shipment_cost_lines
  ADD COLUMN IF NOT EXISTS source_kind text NOT NULL DEFAULT 'trip_stage',
  ADD COLUMN IF NOT EXISTS legacy_shipment_id uuid;
ALTER TABLE public.shipment_cost_lines ALTER COLUMN trip_id DROP NOT NULL;

DO $constraints$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='shipment_cost_lines_source_kind_check') THEN
    ALTER TABLE public.shipment_cost_lines ADD CONSTRAINT shipment_cost_lines_source_kind_check
      CHECK (source_kind IN ('trip_stage','legacy_shipment'));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='shipment_cost_lines_source_shape_check') THEN
    ALTER TABLE public.shipment_cost_lines ADD CONSTRAINT shipment_cost_lines_source_shape_check CHECK (
      (source_kind='trip_stage' AND trip_id IS NOT NULL AND legacy_shipment_id IS NULL)
      OR (source_kind='legacy_shipment' AND trip_id IS NULL AND legacy_shipment_id IS NOT NULL AND stage_id IS NULL)
    );
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='shipment_cost_lines_legacy_shipment_fk') THEN
    ALTER TABLE public.shipment_cost_lines ADD CONSTRAINT shipment_cost_lines_legacy_shipment_fk
      FOREIGN KEY(company_id,legacy_shipment_id)
      REFERENCES public.shipments(company_id,id) ON DELETE RESTRICT;
  END IF;
END;
$constraints$;
CREATE UNIQUE INDEX IF NOT EXISTS shipment_cost_lines_company_legacy_shipment_key
  ON public.shipment_cost_lines(company_id,legacy_shipment_id)
  WHERE legacy_shipment_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS shipment_cost_lines_company_source_kind_idx
  ON public.shipment_cost_lines(company_id,source_kind,created_at DESC);

CREATE OR REPLACE FUNCTION public.fn_validate_shipment_cost_foundation_links()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
DECLARE
  v_company uuid := NEW.company_id;
  v_trip_id uuid;
  v_stage_trip_id uuid;
  v_purchase_id uuid;
  v_product_id uuid;
  v_contact_type text;
  v_product_unit text;
  v_purchase_line_qty numeric;
  v_purchase_received_qty numeric;
  v_other_trip_cargo_qty numeric;
  v_trip_status text;
  v_stage_no integer;
  v_previous_unloaded_qty numeric;
  v_previous_stage_no integer;
  v_previous_stage_exists boolean;
  v_cost_line_amount numeric;
  v_allocated_total numeric;
  v_legacy_status text;
  v_legacy_total numeric;
  v_legacy_ref_type text;
  v_legacy_ref_id uuid;
BEGIN
  IF TG_TABLE_NAME='transport_trip_events' THEN
    IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id=NEW.actor_profile_id AND p.company_id=v_company) THEN
      RAISE EXCEPTION 'Transport event actor must belong to the same company' USING ERRCODE='42501';
    END IF;
    IF NEW.stage_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.transport_stages s WHERE s.id=NEW.stage_id AND s.company_id=v_company AND s.trip_id=NEW.trip_id) THEN
      RAISE EXCEPTION 'Transport event Stage must belong to the referenced Trip' USING ERRCODE='42501';
    END IF;
    IF NEW.trip_cargo_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.trip_cargo c WHERE c.id=NEW.trip_cargo_id AND c.company_id=v_company AND c.trip_id=NEW.trip_id) THEN
      RAISE EXCEPTION 'Transport event Cargo must belong to the referenced Trip' USING ERRCODE='42501';
    END IF;
    IF NEW.stage_cargo_id IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.stage_cargo sc JOIN public.transport_stages st ON st.id=sc.stage_id AND st.company_id=sc.company_id
      WHERE sc.id=NEW.stage_cargo_id AND sc.company_id=v_company AND st.trip_id=NEW.trip_id
    ) THEN
      RAISE EXCEPTION 'Transport event Stage Cargo must belong to the referenced Trip' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='shipment_cost_events' THEN
    IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id=NEW.actor_profile_id AND p.company_id=v_company) THEN
      RAISE EXCEPTION 'Shipment cost event actor must belong to the same company' USING ERRCODE='42501';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.shipment_cost_lines l WHERE l.id=NEW.cost_line_id AND l.company_id=v_company) THEN
      RAISE EXCEPTION 'Shipment cost event source must belong to the same company' USING ERRCODE='42501';
    END IF;
  ELSE
    IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id=NEW.created_by AND p.company_id=v_company) THEN
      RAISE EXCEPTION 'Shipment workflow actor must belong to the same company' USING ERRCODE='42501';
    END IF;
  END IF;
  -- Once operational children or audit evidence exist, a Stage cannot be
  -- reassigned or renumbered: doing so would invalidate Stage/Cargo lineage.
  IF TG_TABLE_NAME='transport_stages' AND TG_OP='UPDATE' THEN
    IF NEW.trip_id IS DISTINCT FROM OLD.trip_id OR NEW.stage_no IS DISTINCT FROM OLD.stage_no THEN
      IF EXISTS (SELECT 1 FROM public.stage_cargo sc WHERE sc.company_id=OLD.company_id AND sc.stage_id=OLD.id)
         OR EXISTS (SELECT 1 FROM public.transport_trip_events e WHERE e.company_id=OLD.company_id AND e.stage_id=OLD.id)
         OR EXISTS (SELECT 1 FROM public.shipment_cost_lines l WHERE l.company_id=OLD.company_id AND l.stage_id=OLD.id) THEN
        RAISE EXCEPTION 'A Stage with cargo, cost or audit history cannot be reassigned or renumbered' USING ERRCODE='55000';
      END IF;
    END IF;
  ELSIF TG_TABLE_NAME='trip_cargo' AND TG_OP='UPDATE' THEN
    IF NEW.trip_id IS DISTINCT FROM OLD.trip_id
       OR NEW.purchase_id IS DISTINCT FROM OLD.purchase_id
       OR NEW.purchase_line_id IS DISTINCT FROM OLD.purchase_line_id
       OR NEW.product_id IS DISTINCT FROM OLD.product_id
       OR NEW.planned_qty IS DISTINCT FROM OLD.planned_qty
       OR NEW.purchase_unit_snapshot IS DISTINCT FROM OLD.purchase_unit_snapshot
       OR NEW.stock_unit_snapshot IS DISTINCT FROM OLD.stock_unit_snapshot THEN
      IF EXISTS (SELECT 1 FROM public.stage_cargo sc WHERE sc.company_id=OLD.company_id AND sc.trip_cargo_id=OLD.id)
         OR EXISTS (SELECT 1 FROM public.transport_trip_events e WHERE e.company_id=OLD.company_id AND e.trip_cargo_id=OLD.id)
         OR EXISTS (SELECT 1 FROM public.shipment_cost_allocations a WHERE a.company_id=OLD.company_id AND a.trip_cargo_id=OLD.id) THEN
        RAISE EXCEPTION 'Trip Cargo with Stage, cost allocation or audit history cannot change its source identity or quantity' USING ERRCODE='55000';
      END IF;
    END IF;
  END IF;

  IF TG_TABLE_NAME='transport_carrier_profiles' THEN
    SELECT lower(c.contact_type) INTO v_contact_type
    FROM public.contacts c
    WHERE c.id=NEW.contact_id AND c.company_id=v_company AND NOT coalesce(c.is_deleted,false);
    IF v_contact_type IS DISTINCT FROM 'supplier' THEN
      RAISE EXCEPTION 'Carrier contact must be an active supplier in the same company' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='trip_cargo' THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(v_company::text||':trip-cargo:'||NEW.purchase_line_id::text,0));
    SELECT p.company_id, pr.unit, pi.purchase_id, pi.product_id,
           pi.qty, coalesce(pi.received_qty,0), t.status
      INTO v_purchase_id, v_product_unit, v_stage_trip_id, v_product_id,
           v_purchase_line_qty, v_purchase_received_qty, v_trip_status
    FROM public.purchases p
    JOIN public.contacts supplier ON supplier.id=p.supplier_id AND supplier.company_id=v_company
      AND lower(supplier.contact_type)='supplier' AND NOT coalesce(supplier.is_deleted,false)
    JOIN public.products pr ON pr.id=NEW.product_id AND pr.company_id=v_company
    JOIN public.purchase_items pi ON pi.id=NEW.purchase_line_id
      AND pi.purchase_id=p.id AND pi.product_id=NEW.product_id
    JOIN public.transport_trips t ON t.id=NEW.trip_id AND t.company_id=v_company
    WHERE p.id=NEW.purchase_id AND p.company_id=v_company
      AND NOT coalesce(pr.is_deleted,false)
    FOR UPDATE OF pi;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Trip cargo Purchase, Supplier, Purchase line and Product must belong to the same company and match' USING ERRCODE='42501';
    END IF;
    IF v_trip_status NOT IN ('draft','planned') THEN
      RAISE EXCEPTION 'Cargo membership can only change while a Trip is Draft or Planned' USING ERRCODE='22023';
    END IF;
    IF NEW.purchase_unit_snapshot IS DISTINCT FROM v_product_unit
       OR NEW.stock_unit_snapshot IS DISTINCT FROM v_product_unit THEN
      RAISE EXCEPTION 'Purchase and Stock units must match exactly until an approved unit-conversion foundation exists' USING ERRCODE='22023';
    END IF;
    SELECT coalesce(sum(c.planned_qty),0) INTO v_other_trip_cargo_qty
    FROM public.trip_cargo c
    JOIN public.transport_trips t ON t.id=c.trip_id AND t.company_id=c.company_id
      AND t.status<>'cancelled'
    WHERE c.company_id=v_company AND c.purchase_line_id=NEW.purchase_line_id
      AND c.id IS DISTINCT FROM NEW.id;
    IF NEW.planned_qty > greatest(0,v_purchase_line_qty-v_purchase_received_qty-v_other_trip_cargo_qty) THEN
      RAISE EXCEPTION 'Trip cargo quantity exceeds the unreceived Purchase line quantity across active Trips' USING ERRCODE='22023';
    END IF;
  ELSIF TG_TABLE_NAME='stage_cargo' THEN
    SELECT s.trip_id,s.stage_no INTO v_trip_id,v_stage_no FROM public.transport_stages s
    WHERE s.id=NEW.stage_id AND s.company_id=v_company;
    SELECT c.trip_id INTO v_stage_trip_id FROM public.trip_cargo c
    WHERE c.id=NEW.trip_cargo_id AND c.company_id=v_company;
    IF v_trip_id IS NULL OR v_stage_trip_id IS NULL OR v_trip_id IS DISTINCT FROM v_stage_trip_id THEN
      RAISE EXCEPTION 'Stage Cargo must reference a Stage and Cargo from the same Trip and company' USING ERRCODE='42501';
    END IF;
    IF NEW.planned_qty > (SELECT c.planned_qty FROM public.trip_cargo c WHERE c.id=NEW.trip_cargo_id AND c.company_id=v_company) THEN
      RAISE EXCEPTION 'Stage cargo quantity cannot exceed the Trip Cargo planned quantity' USING ERRCODE='22023';
    END IF;
    IF v_stage_no > 1 THEN
      SELECT ps.stage_no,psc.unloaded_qty INTO v_previous_stage_no,v_previous_unloaded_qty
      FROM public.transport_stages ps
      JOIN public.stage_cargo psc ON psc.stage_id=ps.id AND psc.company_id=ps.company_id
      WHERE ps.company_id=v_company AND ps.trip_id=v_trip_id
        AND ps.stage_no < v_stage_no AND psc.trip_cargo_id=NEW.trip_cargo_id
      ORDER BY ps.stage_no DESC LIMIT 1;
      IF v_previous_stage_no IS DISTINCT FROM v_stage_no-1 THEN
        RAISE EXCEPTION 'Cargo must have a verified record in the immediately preceding Stage' USING ERRCODE='22023';
      END IF;
      IF NEW.planned_qty > coalesce(v_previous_unloaded_qty,0) THEN
        RAISE EXCEPTION 'Later Stage quantity cannot exceed the previous Stage verified unloaded quantity' USING ERRCODE='22023';
      END IF;
    END IF;
    IF TG_OP='UPDATE' THEN
      IF NEW.planned_qty IS DISTINCT FROM OLD.planned_qty
         OR NEW.dispatched_qty < OLD.dispatched_qty
         OR NEW.received_qty < OLD.received_qty
         OR NEW.unloaded_qty < OLD.unloaded_qty THEN
        RAISE EXCEPTION 'Stage Cargo plan is fixed and movement quantities cannot move backwards' USING ERRCODE='22023';
      END IF;
    END IF;
  ELSIF TG_TABLE_NAME='shipment_cost_lines' THEN
    IF TG_OP='UPDATE' AND NEW.source_kind IS DISTINCT FROM OLD.source_kind THEN
      RAISE EXCEPTION 'Shipment Cost source kind is immutable after creation' USING ERRCODE='55000';
    END IF;
    IF TG_OP='UPDATE' AND OLD.source_kind='legacy_shipment'
       AND NEW.legacy_shipment_id IS DISTINCT FROM OLD.legacy_shipment_id THEN
      RAISE EXCEPTION 'Legacy Shipment source identity is immutable after creation' USING ERRCODE='55000';
    END IF;
    IF NEW.source_kind='trip_stage' THEN
      SELECT t.id INTO v_trip_id FROM public.transport_trips t
      WHERE t.id=NEW.trip_id AND t.company_id=v_company;
      IF v_trip_id IS NULL THEN
        RAISE EXCEPTION 'Shipment cost Trip is not in the active company' USING ERRCODE='42501';
      END IF;
      IF NEW.legacy_shipment_id IS NOT NULL THEN
        RAISE EXCEPTION 'Trip source cannot reference a Legacy Shipment' USING ERRCODE='22023';
      END IF;
      IF NEW.stage_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.transport_stages s
        WHERE s.id=NEW.stage_id AND s.company_id=v_company AND s.trip_id=NEW.trip_id
      ) THEN
        RAISE EXCEPTION 'Shipment cost Stage must belong to the selected Trip and company' USING ERRCODE='42501';
      END IF;
    ELSIF NEW.source_kind='legacy_shipment' THEN
      IF NEW.trip_id IS NOT NULL OR NEW.stage_id IS NOT NULL OR NEW.legacy_shipment_id IS NULL THEN
        RAISE EXCEPTION 'Legacy Shipment cost must have only a Legacy Shipment source' USING ERRCODE='22023';
      END IF;
      IF TG_OP='INSERT' AND (
        NEW.capitalization_class IS DISTINCT FROM 'pending_policy'
        OR NEW.approval_status IS DISTINCT FROM 'draft'
        OR NEW.posting_status IS DISTINCT FROM 'unposted'
        OR NEW.payee_contact_id IS NOT NULL
      ) THEN
        RAISE EXCEPTION 'New Legacy Shipment source must remain pending, draft, unposted and without an inferred payee' USING ERRCODE='22023';
      END IF;
      SELECT sh.status,sh.total_charge,sh.ref_type,sh.ref_id
        INTO v_legacy_status,v_legacy_total,v_legacy_ref_type,v_legacy_ref_id
      FROM public.shipments sh
      WHERE sh.id=NEW.legacy_shipment_id AND sh.company_id=v_company
      FOR UPDATE;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'Legacy Shipment source is not in the active company' USING ERRCODE='42501';
      END IF;
      IF v_legacy_status IS DISTINCT FROM 'delivered'
         OR v_legacy_total IS NULL OR v_legacy_total<=0
         OR NEW.amount IS DISTINCT FROM v_legacy_total THEN
        RAISE EXCEPTION 'Legacy Shipment cost must exactly match a Delivered positive-charge source' USING ERRCODE='22023';
      END IF;
      IF v_legacy_ref_type='purchase' AND NOT EXISTS (
        SELECT 1 FROM public.purchases p
        WHERE p.id=v_legacy_ref_id AND p.company_id=v_company
      ) THEN
        RAISE EXCEPTION 'Legacy Shipment Purchase must belong to the same company' USING ERRCODE='42501';
      END IF;
    ELSE
      RAISE EXCEPTION 'Unsupported Shipment Cost source kind' USING ERRCODE='22023';
    END IF;
    IF NEW.payee_contact_id IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.contacts c WHERE c.id=NEW.payee_contact_id
        AND c.company_id=v_company AND lower(c.contact_type)='supplier'
        AND NOT coalesce(c.is_deleted,false)
    ) THEN
      RAISE EXCEPTION 'Shipment cost payee must be an active supplier in the same company' USING ERRCODE='42501';
    END IF;
    IF TG_OP='UPDATE' AND (
      NEW.legacy_shipment_id IS DISTINCT FROM OLD.legacy_shipment_id
      OR NEW.trip_id IS DISTINCT FROM OLD.trip_id
      OR NEW.stage_id IS DISTINCT FROM OLD.stage_id
      OR NEW.payee_contact_id IS DISTINCT FROM OLD.payee_contact_id
      OR NEW.currency_code IS DISTINCT FROM OLD.currency_code
    ) THEN
      IF EXISTS (SELECT 1 FROM public.shipment_cost_allocations a WHERE a.company_id=OLD.company_id AND a.cost_line_id=OLD.id)
         OR EXISTS (SELECT 1 FROM public.shipment_cost_payables p WHERE p.company_id=OLD.company_id AND p.cost_line_id=OLD.id)
         OR EXISTS (SELECT 1 FROM public.shipment_cost_events e WHERE e.company_id=OLD.company_id AND e.cost_line_id=OLD.id) THEN
        RAISE EXCEPTION 'Shipment Cost Line with allocations, payable or audit history cannot change its source identity' USING ERRCODE='55000';
      END IF;
    END IF;
    IF TG_OP='UPDATE' AND NEW.amount < (
      SELECT coalesce(sum(a.allocated_amount),0)
      FROM public.shipment_cost_allocations a
      WHERE a.company_id=v_company AND a.cost_line_id=NEW.id
        AND a.allocation_status<>'reversed'
    ) THEN
      RAISE EXCEPTION 'Shipment cost amount cannot be reduced below its active allocations' USING ERRCODE='22023';
    END IF;
  ELSIF TG_TABLE_NAME='shipment_cost_allocations' THEN
    SELECT c.purchase_id,c.trip_id INTO v_purchase_id,v_trip_id
    FROM public.trip_cargo c WHERE c.id=NEW.trip_cargo_id AND c.company_id=v_company;
    IF v_purchase_id IS NULL OR v_purchase_id IS DISTINCT FROM NEW.purchase_id THEN
      RAISE EXCEPTION 'Cost allocation Purchase must match its Trip Cargo' USING ERRCODE='42501';
    END IF;
    -- Serialize allocations per source cost line so concurrent inserts cannot
    -- over-allocate the source amount.
    SELECT l.amount INTO v_cost_line_amount
    FROM public.shipment_cost_lines l
    WHERE l.id=NEW.cost_line_id AND l.company_id=v_company AND l.trip_id=v_trip_id
      AND l.approval_status='draft' AND l.posting_status='unposted'
      AND (l.stage_id IS NULL OR EXISTS (
        SELECT 1 FROM public.stage_cargo sc
        WHERE sc.company_id=v_company AND sc.stage_id=l.stage_id AND sc.trip_cargo_id=NEW.trip_cargo_id
      ))
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Cost allocation Cargo and Cost Line must belong to the same Trip and company' USING ERRCODE='42501';
    END IF;
    SELECT coalesce(sum(a.allocated_amount),0) INTO v_allocated_total
    FROM public.shipment_cost_allocations a
    WHERE a.company_id=v_company AND a.cost_line_id=NEW.cost_line_id
      AND a.allocation_status<>'reversed' AND a.id IS DISTINCT FROM NEW.id;
    IF NEW.allocation_status<>'reversed'
       AND v_allocated_total + NEW.allocated_amount > v_cost_line_amount THEN
      RAISE EXCEPTION 'Total shipment cost allocations cannot exceed the source cost line amount' USING ERRCODE='22023';
    END IF;
  ELSIF TG_TABLE_NAME='shipment_cost_payables' THEN
    IF NOT EXISTS (
      SELECT 1 FROM public.shipment_cost_lines l
      JOIN public.contacts c ON c.id=NEW.payee_contact_id
      WHERE l.id=NEW.cost_line_id AND l.company_id=v_company
        AND l.payee_contact_id=NEW.payee_contact_id
        AND l.currency_code=NEW.currency_code
        AND l.amount=NEW.recognized_amount
        AND l.approval_status='approved' AND l.posting_status='posted'
        AND l.functional_currency_code IS NOT NULL AND l.functional_amount IS NOT NULL
        AND l.capitalization_class<>'pending_policy'
        AND c.company_id=v_company AND lower(c.contact_type)='supplier'
        AND NOT coalesce(c.is_deleted,false)
    ) THEN
      RAISE EXCEPTION 'Shipment payable must match its source cost, currency and same-company payee' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='shipment_cost_settlements' THEN
    IF NOT EXISTS (
      SELECT 1 FROM public.shipment_cost_payables p
      WHERE p.id=NEW.payable_id AND p.company_id=v_company
    ) THEN
      RAISE EXCEPTION 'Shipment settlement payable is not in the active company' USING ERRCODE='42501';
    END IF;
    IF NEW.bank_account_id IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.bank_accounts b
      WHERE b.id=NEW.bank_account_id AND b.company_id=v_company
        AND b.is_active=true AND b.is_deleted=false
    ) THEN
      RAISE EXCEPTION 'Shipment settlement bank account is not active in the same company' USING ERRCODE='42501';
    END IF;
  END IF;
  RETURN NEW;
END;
$function$;


CREATE OR REPLACE FUNCTION public.fn_guard_legacy_shipment_cost_source_immutable()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
BEGIN
  IF NEW.company_id IS DISTINCT FROM OLD.company_id
     OR NEW.ref_type IS DISTINCT FROM OLD.ref_type
     OR NEW.ref_id IS DISTINCT FROM OLD.ref_id
     OR NEW.status IS DISTINCT FROM OLD.status
     OR NEW.total_charge IS DISTINCT FROM OLD.total_charge THEN
    IF EXISTS (
      SELECT 1 FROM public.shipment_cost_lines l
      WHERE l.company_id=OLD.company_id
        AND l.legacy_shipment_id=OLD.id
        AND l.source_kind='legacy_shipment'
    ) THEN
      RAISE EXCEPTION 'Legacy Shipment accounting source fields are immutable after cost capture; use a controlled reversal/replacement' USING ERRCODE='55000';
    END IF;
  END IF;
  RETURN NEW;
END
$function$;
REVOKE ALL ON FUNCTION public.fn_guard_legacy_shipment_cost_source_immutable() FROM PUBLIC,anon,authenticated,service_role;
DROP TRIGGER IF EXISTS shipments_legacy_cost_source_immutable ON public.shipments;
CREATE TRIGGER shipments_legacy_cost_source_immutable
BEFORE UPDATE OF company_id,ref_type,ref_id,status,total_charge ON public.shipments
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_legacy_shipment_cost_source_immutable();

REVOKE ALL ON FUNCTION public.fn_validate_shipment_cost_foundation_links() FROM PUBLIC,anon,authenticated,service_role;
NOTIFY pgrst,'reload schema';
COMMIT;
