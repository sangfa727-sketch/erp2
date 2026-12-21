-- Immutable allocation ledger foundation for approved Legacy Shipment freight consumed by GRNs.
-- Additive only: no existing GRN, stock, Expense, AP, or ledger rows are rewritten.
BEGIN;

DO $preflight$
BEGIN
  IF to_regclass('public.shipment_cost_lines') IS NULL
     OR to_regclass('public.shipments') IS NULL
     OR to_regclass('public.purchases') IS NULL
     OR to_regclass('public.grn') IS NULL
     OR to_regclass('public.shipment_cost_events') IS NULL
     OR to_regclass('public.ledger') IS NULL
     OR to_regprocedure('public.current_company_id()') IS NULL THEN
    RAISE EXCEPTION 'Legacy Shipment GRN allocation prerequisites are missing';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='grn' AND column_name='purchase_id')
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='grn' AND column_name='company_id')
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='purchases' AND column_name='company_id')
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='purchase_items' AND column_name IN ('purchase_id','qty','received_qty','unit_price') GROUP BY table_schema,table_name HAVING count(*)=4)
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='shipments' AND column_name='currency_code')
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='shipment_cost_events' AND column_name IN ('company_id','id','cost_line_id','actor_profile_id','event_type','after_snapshot') GROUP BY table_schema,table_name HAVING count(*)=6)
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='ledger' AND column_name IN ('company_id','ref_id','entry_group_id','debit','credit','account_code') GROUP BY table_schema,table_name HAVING count(*)=6) THEN
    RAISE EXCEPTION 'Legacy Shipment GRN allocation parent columns are missing';
  END IF;
END;
$preflight$;

-- Parent composite keys make tenant ownership enforceable by PostgreSQL FKs.
CREATE UNIQUE INDEX IF NOT EXISTS purchases_company_id_id_key
  ON public.purchases(company_id,id);
CREATE UNIQUE INDEX IF NOT EXISTS grn_company_id_id_key
  ON public.grn(company_id,id);

CREATE UNIQUE INDEX IF NOT EXISTS shipment_cost_events_company_id_id_key
  ON public.shipment_cost_events(company_id,id);

CREATE TABLE IF NOT EXISTS public.legacy_shipment_cost_grn_allocations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE RESTRICT,
  cost_line_id uuid NOT NULL,
  purchase_id uuid NOT NULL,
  grn_id uuid NOT NULL,
  source_event_id uuid NOT NULL,
  ledger_entry_group_id uuid NOT NULL,
  allocated_amount numeric(20,6) NOT NULL,
  functional_currency_code text NOT NULL,
  allocation_basis text NOT NULL DEFAULT 'purchase_value'
    CHECK (allocation_basis='purchase_value'),
  purchase_total_value_snapshot numeric(20,6) NOT NULL,
  cumulative_received_value_before numeric(20,6) NOT NULL,
  cumulative_received_value_after numeric(20,6) NOT NULL,
  rounding_adjustment numeric(20,6) NOT NULL DEFAULT 0,
  actor_profile_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  idempotency_key text NOT NULL,
  request_hash text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT legacy_shipment_cost_grn_allocations_company_id_id_key UNIQUE(company_id,id),
  CONSTRAINT legacy_shipment_cost_grn_allocations_source_grn_key UNIQUE(company_id,cost_line_id,grn_id),
  CONSTRAINT legacy_shipment_cost_grn_allocations_request_key UNIQUE(company_id,idempotency_key),
  CONSTRAINT legacy_shipment_cost_grn_allocations_cost_fk
    FOREIGN KEY(company_id,cost_line_id)
    REFERENCES public.shipment_cost_lines(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT legacy_shipment_cost_grn_allocations_purchase_fk
    FOREIGN KEY(company_id,purchase_id)
    REFERENCES public.purchases(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT legacy_shipment_cost_grn_allocations_grn_fk
    FOREIGN KEY(company_id,grn_id)
    REFERENCES public.grn(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT legacy_shipment_cost_grn_allocations_event_fk
    FOREIGN KEY(company_id,source_event_id)
    REFERENCES public.shipment_cost_events(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT legacy_shipment_cost_grn_allocations_event_key UNIQUE(company_id,source_event_id),
  CONSTRAINT legacy_shipment_cost_grn_allocations_amount_check CHECK (
    allocated_amount>0 AND allocated_amount::text NOT IN ('NaN','Infinity','-Infinity')
    AND rounding_adjustment::text NOT IN ('NaN','Infinity','-Infinity')
  ),
  CONSTRAINT legacy_shipment_cost_grn_allocations_currency_check CHECK (
    functional_currency_code ~ '^[A-Z]{3}$'
  ),
  CONSTRAINT legacy_shipment_cost_grn_allocations_basis_check CHECK (
    purchase_total_value_snapshot>0
    AND cumulative_received_value_before>=0
    AND cumulative_received_value_after>cumulative_received_value_before
    AND cumulative_received_value_after<=purchase_total_value_snapshot
    AND purchase_total_value_snapshot::text NOT IN ('NaN','Infinity','-Infinity')
    AND cumulative_received_value_before::text NOT IN ('NaN','Infinity','-Infinity')
    AND cumulative_received_value_after::text NOT IN ('NaN','Infinity','-Infinity')
  ),
  CONSTRAINT legacy_shipment_cost_grn_allocations_request_check CHECK (
    length(trim(idempotency_key)) BETWEEN 8 AND 128
    AND request_hash ~ '^[0-9a-f]{64}$'
  )
);

CREATE INDEX IF NOT EXISTS legacy_shipment_cost_grn_allocations_purchase_idx
  ON public.legacy_shipment_cost_grn_allocations(company_id,purchase_id,created_at);
CREATE INDEX IF NOT EXISTS legacy_shipment_cost_grn_allocations_grn_idx
  ON public.legacy_shipment_cost_grn_allocations(company_id,grn_id);

CREATE OR REPLACE FUNCTION public.fn_guard_legacy_shipment_cost_grn_allocation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $guard$
DECLARE
  v_cost public.shipment_cost_lines%rowtype;
  v_shipment public.shipments%rowtype;
  v_grn_purchase uuid;
  v_actor_company uuid;
  v_allocated numeric(20,6);
  v_previous_received_value numeric(20,6);
  v_expected_amount numeric(20,6);
  v_purchase_total_value numeric(20,6);
  v_cumulative_received_value numeric(20,6);
  v_event_cost_line uuid;
  v_event_actor uuid;
  v_event_type text;
  v_event_snapshot jsonb;
  v_journal_debits numeric(20,6);
  v_journal_credits numeric(20,6);
  v_inventory_debit numeric(20,6);
  v_freight_credit numeric(20,6);
BEGIN
  IF TG_OP<>'INSERT' THEN
    RAISE EXCEPTION 'Legacy Shipment GRN allocations are immutable; update/delete is blocked until atomic GRN reversal support is available'
      USING ERRCODE='55000';
  END IF;

  -- Match the GRN RPC's Purchase -> source-cost lock order.
  PERFORM 1 FROM public.purchases p
  WHERE p.id=NEW.purchase_id AND p.company_id=NEW.company_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Allocation Purchase must belong to the same company' USING ERRCODE='42501';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(
    NEW.company_id::text||':legacy-grn-cost:'||NEW.cost_line_id::text,0
  ));
  SELECT * INTO v_cost
  FROM public.shipment_cost_lines l
  WHERE l.id=NEW.cost_line_id AND l.company_id=NEW.company_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Allocation cost line must belong to the same company' USING ERRCODE='42501';
  END IF;

  SELECT * INTO v_shipment
  FROM public.shipments s
  WHERE s.id=v_cost.legacy_shipment_id AND s.company_id=NEW.company_id
  FOR SHARE;
  IF NOT FOUND
     OR v_cost.source_kind IS DISTINCT FROM 'legacy_shipment'
     OR v_cost.trip_id IS NOT NULL OR v_cost.stage_id IS NOT NULL
     OR v_cost.amount IS DISTINCT FROM v_shipment.total_charge
     OR v_shipment.status IS DISTINCT FROM 'delivered'
     OR v_shipment.ref_type IS DISTINCT FROM 'purchase'
     OR v_shipment.ref_id IS DISTINCT FROM NEW.purchase_id
     OR v_shipment.currency_code IS NULL
     OR v_cost.currency_code IS DISTINCT FROM v_shipment.currency_code THEN
    RAISE EXCEPTION 'GRN allocation must reference a delivered, same-company Purchase Shipment with matching transaction currency'
      USING ERRCODE='42501';
  END IF;

  IF v_cost.capitalization_class IS DISTINCT FROM 'capitalizable'
     OR v_cost.approval_status IS DISTINCT FROM 'approved'
     OR v_cost.posting_status IS DISTINCT FROM 'posted'
     OR v_cost.functional_amount IS NULL OR v_cost.functional_amount<=0
     OR v_cost.functional_currency_code IS NULL
     OR NEW.functional_currency_code IS DISTINCT FROM v_cost.functional_currency_code THEN
    RAISE EXCEPTION 'Only approved, posted, FX-verified capitalizable Legacy Shipment costs can be allocated to GRN'
      USING ERRCODE='55000';
  END IF;

  SELECT g.purchase_id INTO v_grn_purchase
  FROM public.grn g
  WHERE g.id=NEW.grn_id AND g.company_id=NEW.company_id
  FOR UPDATE;
  IF NOT FOUND OR v_grn_purchase IS DISTINCT FROM NEW.purchase_id THEN
    RAISE EXCEPTION 'GRN must belong to the same company and selected Purchase' USING ERRCODE='42501';
  END IF;

  PERFORM pi.id
  FROM public.purchase_items pi
  WHERE pi.purchase_id=NEW.purchase_id
  ORDER BY pi.id
  FOR UPDATE;
  SELECT coalesce(sum(pi.qty*pi.unit_price),0),
         coalesce(sum(pi.received_qty*pi.unit_price),0)
    INTO v_purchase_total_value,v_cumulative_received_value
  FROM public.purchase_items pi
  WHERE pi.purchase_id=NEW.purchase_id;
  IF v_purchase_total_value<=0
     OR NEW.purchase_total_value_snapshot IS DISTINCT FROM v_purchase_total_value
     OR NEW.cumulative_received_value_after IS DISTINCT FROM v_cumulative_received_value THEN
    RAISE EXCEPTION 'GRN allocation basis must match the locked Purchase item value and cumulative received value'
      USING ERRCODE='22023';
  END IF;

  SELECT p.company_id INTO v_actor_company
  FROM public.profiles p
  WHERE p.id=NEW.actor_profile_id;
  IF v_actor_company IS DISTINCT FROM NEW.company_id THEN
    RAISE EXCEPTION 'Allocation actor must belong to the same company' USING ERRCODE='42501';
  END IF;

  SELECT e.cost_line_id,e.actor_profile_id,e.event_type,e.after_snapshot
    INTO v_event_cost_line,v_event_actor,v_event_type,v_event_snapshot
  FROM public.shipment_cost_events e
  WHERE e.id=NEW.source_event_id AND e.company_id=NEW.company_id;
  IF NOT FOUND OR v_event_cost_line IS DISTINCT FROM NEW.cost_line_id
     OR v_event_actor IS DISTINCT FROM NEW.actor_profile_id
     OR v_event_type IS DISTINCT FROM 'legacy_grn_allocation_created'
     OR nullif(v_event_snapshot->>'grn_id','')::uuid IS DISTINCT FROM NEW.grn_id
     OR nullif(v_event_snapshot->>'allocated_amount','')::numeric IS DISTINCT FROM NEW.allocated_amount
     OR v_event_snapshot->>'ledger_entry_group_id' IS DISTINCT FROM NEW.ledger_entry_group_id::text THEN
    RAISE EXCEPTION 'Allocation must reference its immutable same-company source event' USING ERRCODE='42501';
  END IF;

  SELECT coalesce(sum(l.debit),0),coalesce(sum(l.credit),0),
         coalesce(sum(l.debit) FILTER (WHERE l.account_code='1200'),0),
         coalesce(sum(l.credit) FILTER (WHERE l.account_code='5200'),0)
    INTO v_journal_debits,v_journal_credits,v_inventory_debit,v_freight_credit
  FROM public.ledger l
  WHERE l.company_id=NEW.company_id
    AND l.ref_id=NEW.grn_id
    AND l.entry_group_id=NEW.ledger_entry_group_id;
  IF v_journal_debits<=0 OR v_journal_debits IS DISTINCT FROM v_journal_credits
     OR v_inventory_debit<NEW.allocated_amount OR v_freight_credit<NEW.allocated_amount
     OR NOT EXISTS (
       SELECT 1 FROM public.ledger l
       WHERE l.company_id=NEW.company_id AND l.ref_id=NEW.grn_id
         AND l.entry_group_id=NEW.ledger_entry_group_id
         AND l.account_code='1200' AND l.debit>0
     )
     OR NOT EXISTS (
       SELECT 1 FROM public.ledger l
       WHERE l.company_id=NEW.company_id AND l.ref_id=NEW.grn_id
         AND l.entry_group_id=NEW.ledger_entry_group_id
         AND l.account_code='5200' AND l.credit>0
     ) THEN
    RAISE EXCEPTION 'GRN allocation requires a balanced Inventory/Freight journal group' USING ERRCODE='55000';
  END IF;

  SELECT coalesce(sum(a.allocated_amount),0),
         coalesce(max(a.cumulative_received_value_after),0)
    INTO v_allocated,v_previous_received_value
  FROM public.legacy_shipment_cost_grn_allocations a
  WHERE a.company_id=NEW.company_id AND a.cost_line_id=NEW.cost_line_id;
  IF NEW.cumulative_received_value_before IS DISTINCT FROM v_previous_received_value THEN
    RAISE EXCEPTION 'GRN allocation must continue from the prior immutable receipt snapshot'
      USING ERRCODE='22023';
  END IF;
  IF NEW.cumulative_received_value_after=v_purchase_total_value THEN
    v_expected_amount:=v_cost.functional_amount-v_allocated;
  ELSE
    v_expected_amount:=round(
      v_cost.functional_amount
      *(NEW.cumulative_received_value_after-NEW.cumulative_received_value_before)
      /v_purchase_total_value,6
    );
  END IF;
  IF NEW.allocated_amount IS DISTINCT FROM v_expected_amount THEN
    RAISE EXCEPTION 'GRN allocation amount does not match proportional Purchase-value allocation and final remainder'
      USING ERRCODE='22023';
  END IF;
  IF v_allocated+NEW.allocated_amount>v_cost.functional_amount THEN
    RAISE EXCEPTION 'Total GRN allocations cannot exceed the recognized functional cost amount'
      USING ERRCODE='22023';
  END IF;

  RETURN NEW;
END
$guard$;

CREATE TRIGGER legacy_shipment_cost_grn_allocation_guard
BEFORE INSERT OR UPDATE OR DELETE ON public.legacy_shipment_cost_grn_allocations
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_legacy_shipment_cost_grn_allocation();

ALTER TABLE public.legacy_shipment_cost_grn_allocations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.legacy_shipment_cost_grn_allocations FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.fn_guard_legacy_shipment_cost_grn_allocation()
  FROM PUBLIC,anon,authenticated,service_role;

COMMIT;
