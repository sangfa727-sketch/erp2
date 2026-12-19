-- PR #131 foundation: consolidated multi-supplier transport and source-aware shipment costs.
-- Additive only. Legacy shipments, purchase_shipment_costs, ap_payments and GRN are untouched.
BEGIN;

DO $preflight$
BEGIN
  IF to_regclass('public.companies') IS NULL
     OR to_regclass('public.profiles') IS NULL
     OR to_regclass('public.contacts') IS NULL
     OR to_regclass('public.purchases') IS NULL
     OR to_regclass('public.purchase_items') IS NULL
     OR to_regclass('public.products') IS NULL
     OR to_regclass('public.bank_accounts') IS NULL
     OR to_regprocedure('public.current_company_id()') IS NULL
     OR to_regprocedure('public.fn_has_manual_permission(text[])') IS NULL THEN
    RAISE EXCEPTION 'Shipment cost foundation prerequisites are missing';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='purchases' AND column_name='supplier_id'
  ) OR NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='contacts' AND column_name='contact_type'
  ) OR NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='products' AND column_name='unit'
  ) OR NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='purchase_items'
      AND column_name IN ('purchase_id','product_id','qty','received_qty')
    GROUP BY table_schema,table_name HAVING count(*)=4
  ) THEN
    RAISE EXCEPTION 'Shipment cost foundation source columns do not match audited schema';
  END IF;
END;
$preflight$;

CREATE TABLE IF NOT EXISTS public.transport_carrier_profiles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  contact_id uuid NOT NULL REFERENCES public.contacts(id) ON DELETE RESTRICT,
  carrier_label text NOT NULL,
  is_active boolean NOT NULL DEFAULT true,
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT transport_carrier_profiles_company_id_id_key UNIQUE(company_id,id),
  CONSTRAINT transport_carrier_profiles_company_contact_key UNIQUE(company_id,contact_id),
  CONSTRAINT transport_carrier_profiles_label_check CHECK (length(trim(carrier_label)) BETWEEN 1 AND 160)
);

CREATE TABLE IF NOT EXISTS public.transport_trips (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  trip_reference text NOT NULL,
  status text NOT NULL DEFAULT 'draft'
    CHECK (status IN ('draft','planned','in_transit','completed','cancelled')),
  planned_start_at timestamptz,
  completed_at timestamptz,
  notes text,
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT transport_trips_company_id_id_key UNIQUE(company_id,id),
  CONSTRAINT transport_trips_company_reference_key UNIQUE(company_id,trip_reference),
  CONSTRAINT transport_trips_reference_check CHECK (length(trim(trip_reference)) BETWEEN 1 AND 80),
  CONSTRAINT transport_trips_completion_check CHECK (
    (status='completed' AND completed_at IS NOT NULL) OR status<>'completed'
  )
);

CREATE TABLE IF NOT EXISTS public.trip_cargo (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  trip_id uuid NOT NULL,
  purchase_id uuid NOT NULL REFERENCES public.purchases(id) ON DELETE RESTRICT,
  purchase_line_id uuid NOT NULL REFERENCES public.purchase_items(id) ON DELETE RESTRICT,
  product_id uuid NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  planned_qty numeric(20,6) NOT NULL,
  purchase_unit_snapshot text NOT NULL,
  stock_unit_snapshot text NOT NULL,
  unit_conversion_factor numeric(20,10) NOT NULL DEFAULT 1,
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT trip_cargo_company_id_id_key UNIQUE(company_id,id),
  CONSTRAINT trip_cargo_trip_purchase_line_key UNIQUE(company_id,trip_id,purchase_line_id),
  CONSTRAINT trip_cargo_qty_check CHECK (
    planned_qty > 0 AND planned_qty::text NOT IN ('NaN','Infinity','-Infinity')
  ),
  CONSTRAINT trip_cargo_unit_check CHECK (
    length(trim(purchase_unit_snapshot)) BETWEEN 1 AND 40
    AND length(trim(stock_unit_snapshot)) BETWEEN 1 AND 40
    AND unit_conversion_factor = 1
  ),
  CONSTRAINT trip_cargo_trip_fk FOREIGN KEY(company_id,trip_id)
    REFERENCES public.transport_trips(company_id,id) ON DELETE RESTRICT
);

CREATE TABLE IF NOT EXISTS public.transport_stages (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  trip_id uuid NOT NULL,
  stage_no integer NOT NULL,
  origin text NOT NULL,
  destination text NOT NULL,
  carrier_profile_id uuid,
  carrier_name_snapshot text NOT NULL,
  vehicle_number text,
  tracking_number text,
  planned_departure_at timestamptz,
  actual_departure_at timestamptz,
  actual_arrival_at timestamptz,
  status text NOT NULL DEFAULT 'planned'
    CHECK (status IN ('planned','in_transit','delivered','cancelled')),
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT transport_stages_company_id_id_key UNIQUE(company_id,id),
  CONSTRAINT transport_stages_company_trip_stage_key UNIQUE(company_id,trip_id,stage_no),
  CONSTRAINT transport_stages_trip_fk FOREIGN KEY(company_id,trip_id)
    REFERENCES public.transport_trips(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT transport_stages_profile_fk FOREIGN KEY(company_id,carrier_profile_id)
    REFERENCES public.transport_carrier_profiles(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT transport_stages_no_check CHECK (stage_no > 0),
  CONSTRAINT transport_stages_route_check CHECK (
    length(trim(origin)) BETWEEN 1 AND 160 AND length(trim(destination)) BETWEEN 1 AND 160
    AND length(trim(carrier_name_snapshot)) BETWEEN 1 AND 160
  ),
  CONSTRAINT transport_stages_arrival_check CHECK (
    actual_arrival_at IS NULL OR actual_departure_at IS NULL OR actual_arrival_at >= actual_departure_at
  )
);

CREATE TABLE IF NOT EXISTS public.stage_cargo (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  stage_id uuid NOT NULL,
  trip_cargo_id uuid NOT NULL,
  planned_qty numeric(20,6) NOT NULL,
  dispatched_qty numeric(20,6) NOT NULL DEFAULT 0,
  received_qty numeric(20,6) NOT NULL DEFAULT 0,
  unloaded_qty numeric(20,6) NOT NULL DEFAULT 0,
  status text NOT NULL DEFAULT 'planned'
    CHECK (status IN ('planned','dispatched','partially_received','received','cancelled')),
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT stage_cargo_company_id_id_key UNIQUE(company_id,id),
  CONSTRAINT stage_cargo_stage_cargo_key UNIQUE(company_id,stage_id,trip_cargo_id),
  CONSTRAINT stage_cargo_stage_fk FOREIGN KEY(company_id,stage_id)
    REFERENCES public.transport_stages(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT stage_cargo_trip_cargo_fk FOREIGN KEY(company_id,trip_cargo_id)
    REFERENCES public.trip_cargo(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT stage_cargo_qty_check CHECK (
    planned_qty > 0 AND dispatched_qty >= 0 AND received_qty >= 0 AND unloaded_qty >= 0
    AND planned_qty::text NOT IN ('NaN','Infinity','-Infinity')
    AND dispatched_qty::text NOT IN ('NaN','Infinity','-Infinity')
    AND received_qty::text NOT IN ('NaN','Infinity','-Infinity')
    AND unloaded_qty::text NOT IN ('NaN','Infinity','-Infinity')
    AND dispatched_qty <= planned_qty AND received_qty <= dispatched_qty AND unloaded_qty <= received_qty
  )
);

CREATE TABLE IF NOT EXISTS public.transport_trip_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  trip_id uuid NOT NULL,
  stage_id uuid,
  trip_cargo_id uuid,
  stage_cargo_id uuid,
  event_type text NOT NULL,
  actor_profile_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  reason text,
  before_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,
  after_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,
  evidence_sha256 text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT transport_trip_events_trip_fk FOREIGN KEY(company_id,trip_id)
    REFERENCES public.transport_trips(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT transport_trip_events_stage_fk FOREIGN KEY(company_id,stage_id)
    REFERENCES public.transport_stages(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT transport_trip_events_cargo_fk FOREIGN KEY(company_id,trip_cargo_id)
    REFERENCES public.trip_cargo(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT transport_trip_events_stage_cargo_fk FOREIGN KEY(company_id,stage_cargo_id)
    REFERENCES public.stage_cargo(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT transport_trip_events_hash_check CHECK (
    evidence_sha256 IS NULL OR (length(evidence_sha256)=64 AND evidence_sha256 !~ '[^0-9a-f]')
  )
);

CREATE TABLE IF NOT EXISTS public.shipment_cost_lines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  trip_id uuid NOT NULL,
  stage_id uuid,
  cost_code text NOT NULL
    CHECK (cost_code IN ('freight','loading','unloading','handling','storage','insurance','customs','other')),
  description text NOT NULL,
  amount numeric(20,6) NOT NULL,
  currency_code text NOT NULL,
  payee_contact_id uuid REFERENCES public.contacts(id) ON DELETE RESTRICT,
  incurred_at timestamptz NOT NULL,
  capitalization_class text NOT NULL DEFAULT 'pending_policy'
    CHECK (capitalization_class IN ('pending_policy','capitalizable','operating_expense')),
  approval_status text NOT NULL DEFAULT 'draft'
    CHECK (approval_status IN ('draft','submitted','approved','rejected')),
  posting_status text NOT NULL DEFAULT 'unposted'
    CHECK (posting_status IN ('unposted','posted','reversed')),
  functional_currency_code text,
  fx_rate numeric(24,12),
  functional_amount numeric(20,6),
  fx_rate_date date,
  fx_source text,
  evidence_uri text,
  evidence_sha256 text,
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_cost_lines_company_id_id_key UNIQUE(company_id,id),
  CONSTRAINT shipment_cost_lines_trip_fk FOREIGN KEY(company_id,trip_id)
    REFERENCES public.transport_trips(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_lines_stage_fk FOREIGN KEY(company_id,stage_id)
    REFERENCES public.transport_stages(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_lines_amount_check CHECK (
    amount > 0 AND amount::text NOT IN ('NaN','Infinity','-Infinity')
  ),
  CONSTRAINT shipment_cost_lines_currency_check CHECK (length(currency_code)=3 AND currency_code=upper(currency_code) AND currency_code !~ '[^A-Z]'),
  CONSTRAINT shipment_cost_lines_fx_snapshot_check CHECK (
    (functional_currency_code IS NULL AND fx_rate IS NULL AND functional_amount IS NULL AND fx_rate_date IS NULL)
    OR
    (functional_currency_code IS NOT NULL AND fx_rate IS NOT NULL AND functional_amount IS NOT NULL
      AND fx_rate_date IS NOT NULL AND length(functional_currency_code)=3
      AND functional_currency_code=upper(functional_currency_code)
      AND functional_currency_code !~ '[^A-Z]'
      AND fx_rate > 0 AND fx_rate::text NOT IN ('NaN','Infinity','-Infinity')
      AND functional_amount > 0 AND functional_amount::text NOT IN ('NaN','Infinity','-Infinity'))
  ),
  CONSTRAINT shipment_cost_lines_evidence_hash_check CHECK (
    evidence_sha256 IS NULL OR evidence_sha256 ~ '^[0-9a-f]{64}$'
  )
);

CREATE TABLE IF NOT EXISTS public.shipment_cost_allocations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  cost_line_id uuid NOT NULL,
  trip_cargo_id uuid NOT NULL,
  purchase_id uuid NOT NULL REFERENCES public.purchases(id) ON DELETE RESTRICT,
  allocated_amount numeric(20,6) NOT NULL,
  allocation_basis text NOT NULL
    CHECK (allocation_basis IN ('direct','manual','quantity','weight','volume','value')),
  basis_quantity numeric(20,6),
  basis_unit text,
  basis_value numeric(20,6),
  rounding_adjustment numeric(20,6) NOT NULL DEFAULT 0,
  allocation_status text NOT NULL DEFAULT 'draft' CHECK (allocation_status IN ('draft','locked','reversed')),
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_cost_allocations_company_id_id_key UNIQUE(company_id,id),
  CONSTRAINT shipment_cost_allocations_cost_cargo_key UNIQUE(company_id,cost_line_id,trip_cargo_id),
  CONSTRAINT shipment_cost_allocations_cost_fk FOREIGN KEY(company_id,cost_line_id)
    REFERENCES public.shipment_cost_lines(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_allocations_cargo_fk FOREIGN KEY(company_id,trip_cargo_id)
    REFERENCES public.trip_cargo(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_allocations_amount_check CHECK (
    allocated_amount > 0 AND allocated_amount::text NOT IN ('NaN','Infinity','-Infinity')
    AND rounding_adjustment::text NOT IN ('NaN','Infinity','-Infinity')
  ),
  CONSTRAINT shipment_cost_allocations_basis_check CHECK (
    (allocation_basis IN ('direct','manual') AND basis_quantity IS NULL AND basis_value IS NULL)
    OR (allocation_basis='quantity' AND basis_quantity > 0 AND basis_unit IS NOT NULL)
    OR (allocation_basis IN ('weight','volume') AND basis_quantity > 0 AND basis_unit IS NOT NULL)
    OR (allocation_basis='value' AND basis_value > 0)
  )
);

CREATE TABLE IF NOT EXISTS public.shipment_cost_payables (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  cost_line_id uuid NOT NULL,
  payee_contact_id uuid NOT NULL REFERENCES public.contacts(id) ON DELETE RESTRICT,
  currency_code text NOT NULL,
  recognized_amount numeric(20,6) NOT NULL,
  ledger_entry_group_id uuid,
  recognized_at timestamptz,
  status text NOT NULL DEFAULT 'open'
    CHECK (status IN ('open','partially_paid','paid','on_hold','reversed')),
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_cost_payables_company_id_id_key UNIQUE(company_id,id),
  CONSTRAINT shipment_cost_payables_cost_key UNIQUE(company_id,cost_line_id),
  CONSTRAINT shipment_cost_payables_cost_fk FOREIGN KEY(company_id,cost_line_id)
    REFERENCES public.shipment_cost_lines(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_payables_amount_check CHECK (
    recognized_amount > 0 AND recognized_amount::text NOT IN ('NaN','Infinity','-Infinity')
  ),
  CONSTRAINT shipment_cost_payables_currency_check CHECK (currency_code ~ '^[A-Z]{3}$'),
  CONSTRAINT shipment_cost_payables_recognition_check CHECK (
    ledger_entry_group_id IS NOT NULL AND recognized_at IS NOT NULL
  )
);

CREATE TABLE IF NOT EXISTS public.shipment_cost_settlements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  payable_id uuid NOT NULL,
  settlement_date date NOT NULL,
  amount numeric(20,6) NOT NULL,
  payment_method text NOT NULL CHECK (payment_method IN ('cash','bank')),
  bank_account_id uuid REFERENCES public.bank_accounts(id) ON DELETE RESTRICT,
  ledger_entry_group_id uuid NOT NULL,
  idempotency_key text NOT NULL,
  request_hash text NOT NULL,
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_cost_settlements_company_id_id_key UNIQUE(company_id,id),
  CONSTRAINT shipment_cost_settlements_payable_fk FOREIGN KEY(company_id,payable_id)
    REFERENCES public.shipment_cost_payables(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_settlements_request_key UNIQUE(company_id,idempotency_key),
  CONSTRAINT shipment_cost_settlements_amount_check CHECK (
    amount > 0 AND amount::text NOT IN ('NaN','Infinity','-Infinity')
  ),
  CONSTRAINT shipment_cost_settlements_bank_check CHECK (
    (payment_method='cash' AND bank_account_id IS NULL)
    OR (payment_method='bank' AND bank_account_id IS NOT NULL)
  ),
  CONSTRAINT shipment_cost_settlements_request_hash_check CHECK (length(request_hash)=64 AND request_hash !~ '[^0-9a-f]' )
);

CREATE TABLE IF NOT EXISTS public.shipment_cost_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  cost_line_id uuid NOT NULL,
  event_type text NOT NULL,
  actor_profile_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  reason text,
  before_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,
  after_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,
  evidence_sha256 text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_cost_events_cost_fk FOREIGN KEY(company_id,cost_line_id)
    REFERENCES public.shipment_cost_lines(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_events_hash_check CHECK (
    evidence_sha256 IS NULL OR evidence_sha256 ~ '^[0-9a-f]{64}$'
  )
);

-- Enforce tenant and parent consistency for legacy entities which do not yet
-- expose composite company-scoped foreign keys. These checks are DB-boundary guards.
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
  IF TG_TABLE_NAME='transport_carrier_profiles' THEN
    SELECT lower(c.contact_type) INTO v_contact_type
    FROM public.contacts c
    WHERE c.id=NEW.contact_id AND c.company_id=v_company AND NOT coalesce(c.is_deleted,false);
    IF v_contact_type IS DISTINCT FROM 'supplier' THEN
      RAISE EXCEPTION 'Carrier contact must be an active supplier in the same company' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='trip_cargo' THEN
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
    SELECT s.trip_id INTO v_trip_id FROM public.transport_stages s
    WHERE s.id=NEW.stage_id AND s.company_id=v_company;
    SELECT c.trip_id INTO v_stage_trip_id FROM public.trip_cargo c
    WHERE c.id=NEW.trip_cargo_id AND c.company_id=v_company;
    IF v_trip_id IS NULL OR v_stage_trip_id IS NULL OR v_trip_id IS DISTINCT FROM v_stage_trip_id THEN
      RAISE EXCEPTION 'Stage Cargo must reference a Stage and Cargo from the same Trip and company' USING ERRCODE='42501';
    END IF;
    IF NEW.planned_qty > (SELECT c.planned_qty FROM public.trip_cargo c WHERE c.id=NEW.trip_cargo_id AND c.company_id=v_company) THEN
      RAISE EXCEPTION 'Stage cargo quantity cannot exceed the Trip Cargo planned quantity' USING ERRCODE='22023';
    END IF;
  ELSIF TG_TABLE_NAME='shipment_cost_lines' THEN
    SELECT t.id INTO v_trip_id FROM public.transport_trips t
    WHERE t.id=NEW.trip_id AND t.company_id=v_company;
    IF v_trip_id IS NULL THEN
      RAISE EXCEPTION 'Shipment cost Trip is not in the active company' USING ERRCODE='42501';
    END IF;
    IF NEW.stage_id IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.transport_stages s
      WHERE s.id=NEW.stage_id AND s.company_id=v_company AND s.trip_id=NEW.trip_id
    ) THEN
      RAISE EXCEPTION 'Shipment cost Stage must belong to the selected Trip and company' USING ERRCODE='42501';
    END IF;
    IF NEW.payee_contact_id IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.contacts c WHERE c.id=NEW.payee_contact_id
        AND c.company_id=v_company AND lower(c.contact_type)='supplier'
        AND NOT coalesce(c.is_deleted,false)
    ) THEN
      RAISE EXCEPTION 'Shipment cost payee must be an active supplier in the same company' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='shipment_cost_allocations' THEN
    SELECT c.purchase_id,c.trip_id INTO v_purchase_id,v_trip_id
    FROM public.trip_cargo c WHERE c.id=NEW.trip_cargo_id AND c.company_id=v_company;
    IF v_purchase_id IS NULL OR v_purchase_id IS DISTINCT FROM NEW.purchase_id THEN
      RAISE EXCEPTION 'Cost allocation Purchase must match its Trip Cargo' USING ERRCODE='42501';
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM public.shipment_cost_lines l
      WHERE l.id=NEW.cost_line_id AND l.company_id=v_company AND l.trip_id=v_trip_id
        AND l.approval_status='draft' AND l.posting_status='unposted'
    ) THEN
      RAISE EXCEPTION 'Cost allocation Cargo and Cost Line must belong to the same Trip and company' USING ERRCODE='42501';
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

CREATE OR REPLACE FUNCTION public.fn_guard_shipment_cost_foundation_immutable()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
BEGIN
  IF TG_TABLE_NAME IN ('transport_trip_events','shipment_cost_payables','shipment_cost_settlements','shipment_cost_events') THEN
    RAISE EXCEPTION 'Shipment cost financial history is immutable; use a controlled reversal and replacement' USING ERRCODE='55000';
  END IF;
  IF TG_TABLE_NAME='shipment_cost_allocations' AND OLD.allocation_status<>'draft' THEN
    RAISE EXCEPTION 'Locked shipment cost allocations are immutable; use a controlled reversal and replacement' USING ERRCODE='55000';
  END IF;
  IF TG_TABLE_NAME='shipment_cost_lines' AND (OLD.approval_status<>'draft' OR OLD.posting_status<>'unposted') THEN
    RAISE EXCEPTION 'Posted shipment cost lines are immutable; use a controlled reversal and replacement' USING ERRCODE='55000';
  END IF;
  IF TG_OP='DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS transport_trips_company_guard ON public.transport_trips;
CREATE TRIGGER transport_trips_company_guard BEFORE INSERT OR UPDATE ON public.transport_trips
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS transport_stages_company_guard ON public.transport_stages;
CREATE TRIGGER transport_stages_company_guard BEFORE INSERT OR UPDATE ON public.transport_stages
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS transport_trip_events_company_guard ON public.transport_trip_events;
CREATE TRIGGER transport_trip_events_company_guard BEFORE INSERT OR UPDATE ON public.transport_trip_events
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_events_company_guard ON public.shipment_cost_events;
CREATE TRIGGER shipment_cost_events_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_events
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS transport_carrier_profiles_company_guard ON public.transport_carrier_profiles;
CREATE TRIGGER transport_carrier_profiles_company_guard BEFORE INSERT OR UPDATE ON public.transport_carrier_profiles
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS trip_cargo_company_guard ON public.trip_cargo;
CREATE TRIGGER trip_cargo_company_guard BEFORE INSERT OR UPDATE ON public.trip_cargo
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS stage_cargo_company_guard ON public.stage_cargo;
CREATE TRIGGER stage_cargo_company_guard BEFORE INSERT OR UPDATE ON public.stage_cargo
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_lines_company_guard ON public.shipment_cost_lines;
CREATE TRIGGER shipment_cost_lines_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_lines
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_allocations_company_guard ON public.shipment_cost_allocations;
CREATE TRIGGER shipment_cost_allocations_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_allocations
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_payables_company_guard ON public.shipment_cost_payables;
CREATE TRIGGER shipment_cost_payables_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_payables
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_settlements_company_guard ON public.shipment_cost_settlements;
CREATE TRIGGER shipment_cost_settlements_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_settlements
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();

DROP TRIGGER IF EXISTS shipment_cost_allocations_immutable ON public.shipment_cost_allocations;
CREATE TRIGGER shipment_cost_allocations_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_allocations
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_payables_immutable ON public.shipment_cost_payables;
CREATE TRIGGER shipment_cost_payables_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_payables
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_settlements_immutable ON public.shipment_cost_settlements;
CREATE TRIGGER shipment_cost_settlements_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_settlements
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS transport_trip_events_immutable ON public.transport_trip_events;
CREATE TRIGGER transport_trip_events_immutable BEFORE UPDATE OR DELETE ON public.transport_trip_events
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_events_immutable ON public.shipment_cost_events;
CREATE TRIGGER shipment_cost_events_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_events
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_lines_posted_immutable ON public.shipment_cost_lines;
CREATE TRIGGER shipment_cost_lines_posted_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_lines
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();

CREATE INDEX IF NOT EXISTS transport_trips_company_status_idx ON public.transport_trips(company_id,status,created_at DESC);
CREATE INDEX IF NOT EXISTS trip_cargo_company_purchase_idx ON public.trip_cargo(company_id,purchase_id);
CREATE INDEX IF NOT EXISTS transport_stages_company_trip_idx ON public.transport_stages(company_id,trip_id,stage_no);
CREATE INDEX IF NOT EXISTS stage_cargo_company_stage_idx ON public.stage_cargo(company_id,stage_id);
CREATE INDEX IF NOT EXISTS transport_trip_events_company_trip_idx ON public.transport_trip_events(company_id,trip_id,created_at DESC);
CREATE INDEX IF NOT EXISTS shipment_cost_lines_company_trip_idx ON public.shipment_cost_lines(company_id,trip_id,created_at DESC);
CREATE INDEX IF NOT EXISTS shipment_cost_lines_company_payee_idx ON public.shipment_cost_lines(company_id,payee_contact_id);
CREATE INDEX IF NOT EXISTS shipment_cost_allocations_company_purchase_idx ON public.shipment_cost_allocations(company_id,purchase_id);
CREATE INDEX IF NOT EXISTS shipment_cost_payables_company_payee_idx ON public.shipment_cost_payables(company_id,payee_contact_id,status);
CREATE INDEX IF NOT EXISTS shipment_cost_settlements_company_payable_idx ON public.shipment_cost_settlements(company_id,payable_id,settlement_date);

DO $rls$
DECLARE
  v_table text;
BEGIN
  FOREACH v_table IN ARRAY ARRAY[
    'transport_carrier_profiles','transport_trips','trip_cargo','transport_stages',
    'stage_cargo','transport_trip_events','shipment_cost_lines','shipment_cost_allocations',
    'shipment_cost_payables','shipment_cost_settlements','shipment_cost_events'
  ] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY',v_table);
    EXECUTE format('REVOKE ALL ON TABLE public.%I FROM PUBLIC, anon, authenticated, service_role',v_table);
    EXECUTE format('GRANT SELECT ON TABLE public.%I TO authenticated',v_table);
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I',v_table||'_company_read',v_table);
    IF v_table IN ('shipment_cost_payables','shipment_cost_settlements') THEN
      EXECUTE format(
        'CREATE POLICY %I ON public.%I FOR SELECT TO authenticated USING (company_id=public.current_company_id() AND public.fn_has_manual_permission(ARRAY[''ap'']))',
        v_table||'_company_read',v_table
      );
    ELSE
      EXECUTE format(
        'CREATE POLICY %I ON public.%I FOR SELECT TO authenticated USING (company_id=public.current_company_id() AND (public.fn_has_manual_permission(ARRAY[''shipments'']) OR public.fn_has_manual_permission(ARRAY[''ap''])))',
        v_table||'_company_read',v_table
      );
    END IF;
  END LOOP;
END;
$rls$;

REVOKE ALL ON FUNCTION public.fn_validate_shipment_cost_foundation_links() FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.fn_guard_shipment_cost_foundation_immutable() FROM PUBLIC,anon,authenticated,service_role;

NOTIFY pgrst,'reload schema';
COMMIT;

      AND fx_rate > 0 AND fx_rate::text NOT IN ('NaN','Infinity','-Infinity')
      AND functional_amount > 0 AND functional_amount::text NOT IN ('NaN','Infinity','-Infinity'))
  ),
  CONSTRAINT shipment_cost_lines_evidence_hash_check CHECK (
    evidence_sha256 IS NULL OR evidence_sha256 ~ '^[0-9a-f]{64}$'
  )
);

CREATE TABLE IF NOT EXISTS public.shipment_cost_allocations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  cost_line_id uuid NOT NULL,
  trip_cargo_id uuid NOT NULL,
  purchase_id uuid NOT NULL REFERENCES public.purchases(id) ON DELETE RESTRICT,
  allocated_amount numeric(20,6) NOT NULL,
  allocation_basis text NOT NULL
    CHECK (allocation_basis IN ('direct','manual','quantity','weight','volume','value')),
  basis_quantity numeric(20,6),
  basis_unit text,
  basis_value numeric(20,6),
  rounding_adjustment numeric(20,6) NOT NULL DEFAULT 0,
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_cost_allocations_company_id_id_key UNIQUE(company_id,id),
  CONSTRAINT shipment_cost_allocations_cost_fk FOREIGN KEY(company_id,cost_line_id)
    REFERENCES public.shipment_cost_lines(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_allocations_cargo_fk FOREIGN KEY(company_id,trip_cargo_id)
    REFERENCES public.trip_cargo(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_allocations_amount_check CHECK (
    allocated_amount > 0 AND allocated_amount::text NOT IN ('NaN','Infinity','-Infinity')
    AND rounding_adjustment::text NOT IN ('NaN','Infinity','-Infinity')
  ),
  CONSTRAINT shipment_cost_allocations_basis_check CHECK (
    (allocation_basis IN ('direct','manual') AND basis_quantity IS NULL AND basis_value IS NULL)
    OR (allocation_basis='quantity' AND basis_quantity > 0 AND basis_unit IS NOT NULL)
    OR (allocation_basis IN ('weight','volume') AND basis_quantity > 0 AND basis_unit IS NOT NULL)
    OR (allocation_basis='value' AND basis_value > 0)
  )
);

CREATE TABLE IF NOT EXISTS public.shipment_cost_payables (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  cost_line_id uuid NOT NULL,
  payee_contact_id uuid NOT NULL REFERENCES public.contacts(id) ON DELETE RESTRICT,
  currency_code text NOT NULL,
  recognized_amount numeric(20,6) NOT NULL,
  ledger_entry_group_id uuid,
  recognized_at timestamptz,
  status text NOT NULL DEFAULT 'open'
    CHECK (status IN ('open','partially_paid','paid','on_hold','reversed')),
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_cost_payables_company_id_id_key UNIQUE(company_id,id),
  CONSTRAINT shipment_cost_payables_cost_key UNIQUE(company_id,cost_line_id),
  CONSTRAINT shipment_cost_payables_cost_fk FOREIGN KEY(company_id,cost_line_id)
    REFERENCES public.shipment_cost_lines(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_payables_amount_check CHECK (
    recognized_amount > 0 AND recognized_amount::text NOT IN ('NaN','Infinity','-Infinity')
  ),
  CONSTRAINT shipment_cost_payables_currency_check CHECK (currency_code ~ '^[A-Z]{3}$'),
  CONSTRAINT shipment_cost_payables_recognition_check CHECK (
    (ledger_entry_group_id IS NULL AND recognized_at IS NULL)
    OR (ledger_entry_group_id IS NOT NULL AND recognized_at IS NOT NULL)
  )
);

CREATE TABLE IF NOT EXISTS public.shipment_cost_settlements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  payable_id uuid NOT NULL,
  settlement_date date NOT NULL,
  amount numeric(20,6) NOT NULL,
  payment_method text NOT NULL CHECK (payment_method IN ('cash','bank')),
  bank_account_id uuid REFERENCES public.bank_accounts(id) ON DELETE RESTRICT,
  ledger_entry_group_id uuid,
  idempotency_key text NOT NULL,
  request_hash text NOT NULL,
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_cost_settlements_company_id_id_key UNIQUE(company_id,id),
  CONSTRAINT shipment_cost_settlements_payable_fk FOREIGN KEY(company_id,payable_id)
    REFERENCES public.shipment_cost_payables(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_settlements_request_key UNIQUE(company_id,idempotency_key),
  CONSTRAINT shipment_cost_settlements_amount_check CHECK (
    amount > 0 AND amount::text NOT IN ('NaN','Infinity','-Infinity')
  ),
  CONSTRAINT shipment_cost_settlements_bank_check CHECK (
    (payment_method='cash' AND bank_account_id IS NULL)
    OR (payment_method='bank' AND bank_account_id IS NOT NULL)
  ),
  CONSTRAINT shipment_cost_settlements_request_hash_check CHECK (length(trim(request_hash)) BETWEEN 1 AND 128)
);

CREATE TABLE IF NOT EXISTS public.shipment_cost_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  cost_line_id uuid NOT NULL,
  event_type text NOT NULL,
  actor_profile_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  reason text,
  before_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,
  after_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,
  evidence_sha256 text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_cost_events_cost_fk FOREIGN KEY(company_id,cost_line_id)
    REFERENCES public.shipment_cost_lines(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_events_hash_check CHECK (
    evidence_sha256 IS NULL OR evidence_sha256 ~ '^[0-9a-f]{64}$'
  )
);

-- Enforce tenant and parent consistency for legacy entities which do not yet
-- expose composite company-scoped foreign keys. These checks are DB-boundary guards.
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
BEGIN
  IF TG_TABLE_NAME='transport_carrier_profiles' THEN
    SELECT lower(c.contact_type) INTO v_contact_type
    FROM public.contacts c
    WHERE c.id=NEW.contact_id AND c.company_id=v_company AND NOT coalesce(c.is_deleted,false);
    IF v_contact_type IS DISTINCT FROM 'supplier' THEN
      RAISE EXCEPTION 'Carrier contact must be an active supplier in the same company' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='trip_cargo' THEN
    SELECT p.company_id, pr.unit, pi.purchase_id, pi.product_id
      INTO v_purchase_id, v_product_unit, v_stage_trip_id, v_product_id
    FROM public.purchases p
    JOIN public.products pr ON pr.id=NEW.product_id AND pr.company_id=v_company
    LEFT JOIN public.purchase_items pi ON pi.id=NEW.purchase_line_id
    WHERE p.id=NEW.purchase_id AND p.company_id=v_company
      AND (NEW.purchase_line_id IS NULL OR (pi.purchase_id=NEW.purchase_id AND pi.product_id=NEW.product_id))
      AND NOT coalesce(pr.is_deleted,false);
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Trip cargo Purchase, Purchase line and Product must belong to the same company and match' USING ERRCODE='42501';
    END IF;
    IF NEW.purchase_unit_snapshot IS DISTINCT FROM v_product_unit
       OR NEW.stock_unit_snapshot IS DISTINCT FROM v_product_unit THEN
      RAISE EXCEPTION 'Purchase and Stock units must match exactly until an approved unit-conversion foundation exists' USING ERRCODE='22023';
    END IF;
  ELSIF TG_TABLE_NAME='stage_cargo' THEN
    SELECT s.trip_id INTO v_trip_id FROM public.transport_stages s
    WHERE s.id=NEW.stage_id AND s.company_id=v_company;
    SELECT c.trip_id INTO v_stage_trip_id FROM public.trip_cargo c
    WHERE c.id=NEW.trip_cargo_id AND c.company_id=v_company;
    IF v_trip_id IS NULL OR v_stage_trip_id IS NULL OR v_trip_id IS DISTINCT FROM v_stage_trip_id THEN
      RAISE EXCEPTION 'Stage Cargo must reference a Stage and Cargo from the same Trip and company' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='shipment_cost_lines' THEN
    SELECT t.id INTO v_trip_id FROM public.transport_trips t
    WHERE t.id=NEW.trip_id AND t.company_id=v_company;
    IF v_trip_id IS NULL THEN
      RAISE EXCEPTION 'Shipment cost Trip is not in the active company' USING ERRCODE='42501';
    END IF;
    IF NEW.stage_id IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.transport_stages s
      WHERE s.id=NEW.stage_id AND s.company_id=v_company AND s.trip_id=NEW.trip_id
    ) THEN
      RAISE EXCEPTION 'Shipment cost Stage must belong to the selected Trip and company' USING ERRCODE='42501';
    END IF;
    IF NEW.payee_contact_id IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.contacts c WHERE c.id=NEW.payee_contact_id
        AND c.company_id=v_company AND lower(c.contact_type)='supplier'
        AND NOT coalesce(c.is_deleted,false)
    ) THEN
      RAISE EXCEPTION 'Shipment cost payee must be an active supplier in the same company' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='shipment_cost_allocations' THEN
    SELECT c.purchase_id,c.trip_id INTO v_purchase_id,v_trip_id
    FROM public.trip_cargo c WHERE c.id=NEW.trip_cargo_id AND c.company_id=v_company;
    IF v_purchase_id IS NULL OR v_purchase_id IS DISTINCT FROM NEW.purchase_id THEN
      RAISE EXCEPTION 'Cost allocation Purchase must match its Trip Cargo' USING ERRCODE='42501';
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM public.shipment_cost_lines l
      WHERE l.id=NEW.cost_line_id AND l.company_id=v_company AND l.trip_id=v_trip_id
    ) THEN
      RAISE EXCEPTION 'Cost allocation Cargo and Cost Line must belong to the same Trip and company' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='shipment_cost_payables' THEN
    IF NOT EXISTS (
      SELECT 1 FROM public.shipment_cost_lines l
      JOIN public.contacts c ON c.id=NEW.payee_contact_id
      WHERE l.id=NEW.cost_line_id AND l.company_id=v_company
        AND l.payee_contact_id=NEW.payee_contact_id
        AND l.currency_code=NEW.currency_code
        AND l.amount=NEW.recognized_amount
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

CREATE OR REPLACE FUNCTION public.fn_guard_shipment_cost_foundation_immutable()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
BEGIN
  IF TG_TABLE_NAME IN ('shipment_cost_allocations','shipment_cost_payables','shipment_cost_settlements','shipment_cost_events') THEN
    RAISE EXCEPTION 'Shipment cost financial history is immutable; use a controlled reversal and replacement' USING ERRCODE='55000';
  END IF;
  IF TG_TABLE_NAME='shipment_cost_lines' AND OLD.posting_status<>'unposted' THEN
    RAISE EXCEPTION 'Posted shipment cost lines are immutable; use a controlled reversal and replacement' USING ERRCODE='55000';
  END IF;
  RETURN CASE WHEN TG_OP='DELETE' THEN OLD ELSE NEW END;
END;
$function$;

DROP TRIGGER IF EXISTS transport_carrier_profiles_company_guard ON public.transport_carrier_profiles;
CREATE TRIGGER transport_carrier_profiles_company_guard BEFORE INSERT OR UPDATE ON public.transport_carrier_profiles
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS trip_cargo_company_guard ON public.trip_cargo;
CREATE TRIGGER trip_cargo_company_guard BEFORE INSERT OR UPDATE ON public.trip_cargo
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS stage_cargo_company_guard ON public.stage_cargo;
CREATE TRIGGER stage_cargo_company_guard BEFORE INSERT OR UPDATE ON public.stage_cargo
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_lines_company_guard ON public.shipment_cost_lines;
CREATE TRIGGER shipment_cost_lines_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_lines
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_allocations_company_guard ON public.shipment_cost_allocations;
CREATE TRIGGER shipment_cost_allocations_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_allocations
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_payables_company_guard ON public.shipment_cost_payables;
CREATE TRIGGER shipment_cost_payables_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_payables
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_settlements_company_guard ON public.shipment_cost_settlements;
CREATE TRIGGER shipment_cost_settlements_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_settlements
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();

DROP TRIGGER IF EXISTS shipment_cost_allocations_immutable ON public.shipment_cost_allocations;
CREATE TRIGGER shipment_cost_allocations_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_allocations
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_payables_immutable ON public.shipment_cost_payables;
CREATE TRIGGER shipment_cost_payables_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_payables
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_settlements_immutable ON public.shipment_cost_settlements;
CREATE TRIGGER shipment_cost_settlements_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_settlements
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_events_immutable ON public.shipment_cost_events;
CREATE TRIGGER shipment_cost_events_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_events
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_lines_posted_immutable ON public.shipment_cost_lines;
CREATE TRIGGER shipment_cost_lines_posted_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_lines
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();

CREATE INDEX IF NOT EXISTS transport_trips_company_status_idx ON public.transport_trips(company_id,status,created_at DESC);
CREATE INDEX IF NOT EXISTS trip_cargo_company_purchase_idx ON public.trip_cargo(company_id,purchase_id);
CREATE INDEX IF NOT EXISTS transport_stages_company_trip_idx ON public.transport_stages(company_id,trip_id,stage_no);
CREATE INDEX IF NOT EXISTS stage_cargo_company_stage_idx ON public.stage_cargo(company_id,stage_id);
CREATE INDEX IF NOT EXISTS shipment_cost_lines_company_trip_idx ON public.shipment_cost_lines(company_id,trip_id,created_at DESC);
CREATE INDEX IF NOT EXISTS shipment_cost_lines_company_payee_idx ON public.shipment_cost_lines(company_id,payee_contact_id);
CREATE INDEX IF NOT EXISTS shipment_cost_allocations_company_purchase_idx ON public.shipment_cost_allocations(company_id,purchase_id);
CREATE INDEX IF NOT EXISTS shipment_cost_payables_company_payee_idx ON public.shipment_cost_payables(company_id,payee_contact_id,status);
CREATE INDEX IF NOT EXISTS shipment_cost_settlements_company_payable_idx ON public.shipment_cost_settlements(company_id,payable_id,settlement_date);

DO $rls$
DECLARE
  v_table text;
BEGIN
  FOREACH v_table IN ARRAY ARRAY[
    'transport_carrier_profiles','transport_trips','trip_cargo','transport_stages',
    'stage_cargo','shipment_cost_lines','shipment_cost_allocations',
    'shipment_cost_payables','shipment_cost_settlements','shipment_cost_events'
  ] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY',v_table);
    EXECUTE format('REVOKE ALL ON TABLE public.%I FROM PUBLIC, anon, authenticated, service_role',v_table);
    EXECUTE format('GRANT SELECT ON TABLE public.%I TO authenticated',v_table);
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I',v_table||'_company_read',v_table);
    IF v_table IN ('shipment_cost_payables','shipment_cost_settlements') THEN
      EXECUTE format(
        'CREATE POLICY %I ON public.%I FOR SELECT TO authenticated USING (company_id=public.current_company_id() AND public.fn_has_manual_permission(ARRAY[''ap'']))',
        v_table||'_company_read',v_table
      );
    ELSE
      EXECUTE format(
        'CREATE POLICY %I ON public.%I FOR SELECT TO authenticated USING (company_id=public.current_company_id() AND (public.fn_has_manual_permission(ARRAY[''shipments'']) OR public.fn_has_manual_permission(ARRAY[''ap''])))',
        v_table||'_company_read',v_table
      );
    END IF;
  END LOOP;
END;
$rls$;

REVOKE ALL ON FUNCTION public.fn_validate_shipment_cost_foundation_links() FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.fn_guard_shipment_cost_foundation_immutable() FROM PUBLIC,anon,authenticated,service_role;

NOTIFY pgrst,'reload schema';
COMMIT;
)
);

CREATE TABLE IF NOT EXISTS public.shipment_cost_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  cost_line_id uuid NOT NULL,
  event_type text NOT NULL,
  actor_profile_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  reason text,
  before_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,
  after_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,
  evidence_sha256 text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_cost_events_cost_fk FOREIGN KEY(company_id,cost_line_id)
    REFERENCES public.shipment_cost_lines(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_events_hash_check CHECK (
    evidence_sha256 IS NULL OR evidence_sha256 ~ '^[0-9a-f]{64}$'
  )
);

-- Enforce tenant and parent consistency for legacy entities which do not yet
-- expose composite company-scoped foreign keys. These checks are DB-boundary guards.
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
BEGIN
  IF TG_TABLE_NAME='shipment_cost_events' THEN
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
  IF TG_TABLE_NAME='transport_carrier_profiles' THEN
    SELECT lower(c.contact_type) INTO v_contact_type
    FROM public.contacts c
    WHERE c.id=NEW.contact_id AND c.company_id=v_company AND NOT coalesce(c.is_deleted,false);
    IF v_contact_type IS DISTINCT FROM 'supplier' THEN
      RAISE EXCEPTION 'Carrier contact must be an active supplier in the same company' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='trip_cargo' THEN
    SELECT p.company_id, pr.unit, pi.purchase_id, pi.product_id
      INTO v_purchase_id, v_product_unit, v_stage_trip_id, v_product_id
    FROM public.purchases p
    JOIN public.products pr ON pr.id=NEW.product_id AND pr.company_id=v_company
    LEFT JOIN public.purchase_items pi ON pi.id=NEW.purchase_line_id
    WHERE p.id=NEW.purchase_id AND p.company_id=v_company
      AND (NEW.purchase_line_id IS NULL OR (pi.purchase_id=NEW.purchase_id AND pi.product_id=NEW.product_id))
      AND NOT coalesce(pr.is_deleted,false);
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Trip cargo Purchase, Purchase line and Product must belong to the same company and match' USING ERRCODE='42501';
    END IF;
    IF NEW.purchase_unit_snapshot IS DISTINCT FROM v_product_unit
       OR NEW.stock_unit_snapshot IS DISTINCT FROM v_product_unit THEN
      RAISE EXCEPTION 'Purchase and Stock units must match exactly until an approved unit-conversion foundation exists' USING ERRCODE='22023';
    END IF;
  ELSIF TG_TABLE_NAME='stage_cargo' THEN
    SELECT s.trip_id INTO v_trip_id FROM public.transport_stages s
    WHERE s.id=NEW.stage_id AND s.company_id=v_company;
    SELECT c.trip_id INTO v_stage_trip_id FROM public.trip_cargo c
    WHERE c.id=NEW.trip_cargo_id AND c.company_id=v_company;
    IF v_trip_id IS NULL OR v_stage_trip_id IS NULL OR v_trip_id IS DISTINCT FROM v_stage_trip_id THEN
      RAISE EXCEPTION 'Stage Cargo must reference a Stage and Cargo from the same Trip and company' USING ERRCODE='42501';
    END IF;
    IF NEW.planned_qty > (SELECT c.planned_qty FROM public.trip_cargo c WHERE c.id=NEW.trip_cargo_id AND c.company_id=v_company) THEN
      RAISE EXCEPTION 'Stage cargo quantity cannot exceed the Trip Cargo planned quantity' USING ERRCODE='22023';
    END IF;
  ELSIF TG_TABLE_NAME='shipment_cost_lines' THEN
    SELECT t.id INTO v_trip_id FROM public.transport_trips t
    WHERE t.id=NEW.trip_id AND t.company_id=v_company;
    IF v_trip_id IS NULL THEN
      RAISE EXCEPTION 'Shipment cost Trip is not in the active company' USING ERRCODE='42501';
    END IF;
    IF NEW.stage_id IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.transport_stages s
      WHERE s.id=NEW.stage_id AND s.company_id=v_company AND s.trip_id=NEW.trip_id
    ) THEN
      RAISE EXCEPTION 'Shipment cost Stage must belong to the selected Trip and company' USING ERRCODE='42501';
    END IF;
    IF NEW.payee_contact_id IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.contacts c WHERE c.id=NEW.payee_contact_id
        AND c.company_id=v_company AND lower(c.contact_type)='supplier'
        AND NOT coalesce(c.is_deleted,false)
    ) THEN
      RAISE EXCEPTION 'Shipment cost payee must be an active supplier in the same company' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='shipment_cost_allocations' THEN
    SELECT c.purchase_id,c.trip_id INTO v_purchase_id,v_trip_id
    FROM public.trip_cargo c WHERE c.id=NEW.trip_cargo_id AND c.company_id=v_company;
    IF v_purchase_id IS NULL OR v_purchase_id IS DISTINCT FROM NEW.purchase_id THEN
      RAISE EXCEPTION 'Cost allocation Purchase must match its Trip Cargo' USING ERRCODE='42501';
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM public.shipment_cost_lines l
      WHERE l.id=NEW.cost_line_id AND l.company_id=v_company AND l.trip_id=v_trip_id
    ) THEN
      RAISE EXCEPTION 'Cost allocation Cargo and Cost Line must belong to the same Trip and company' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='shipment_cost_payables' THEN
    IF NOT EXISTS (
      SELECT 1 FROM public.shipment_cost_lines l
      JOIN public.contacts c ON c.id=NEW.payee_contact_id
      WHERE l.id=NEW.cost_line_id AND l.company_id=v_company
        AND l.payee_contact_id=NEW.payee_contact_id
        AND l.currency_code=NEW.currency_code
        AND l.amount=NEW.recognized_amount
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

CREATE OR REPLACE FUNCTION public.fn_guard_shipment_cost_foundation_immutable()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
BEGIN
  IF TG_TABLE_NAME IN ('shipment_cost_allocations','shipment_cost_payables','shipment_cost_settlements','shipment_cost_events') THEN
    RAISE EXCEPTION 'Shipment cost financial history is immutable; use a controlled reversal and replacement' USING ERRCODE='55000';
  END IF;
  IF TG_TABLE_NAME='shipment_cost_lines' AND OLD.posting_status<>'unposted' THEN
    RAISE EXCEPTION 'Posted shipment cost lines are immutable; use a controlled reversal and replacement' USING ERRCODE='55000';
  END IF;
  RETURN CASE WHEN TG_OP='DELETE' THEN OLD ELSE NEW END;
END;
$function$;

DROP TRIGGER IF EXISTS transport_trips_company_guard ON public.transport_trips;
CREATE TRIGGER transport_trips_company_guard BEFORE INSERT OR UPDATE ON public.transport_trips
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS transport_stages_company_guard ON public.transport_stages;
CREATE TRIGGER transport_stages_company_guard BEFORE INSERT OR UPDATE ON public.transport_stages
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_events_company_guard ON public.shipment_cost_events;
CREATE TRIGGER shipment_cost_events_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_events
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS transport_carrier_profiles_company_guard ON public.transport_carrier_profiles;
CREATE TRIGGER transport_carrier_profiles_company_guard BEFORE INSERT OR UPDATE ON public.transport_carrier_profiles
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS trip_cargo_company_guard ON public.trip_cargo;
CREATE TRIGGER trip_cargo_company_guard BEFORE INSERT OR UPDATE ON public.trip_cargo
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS stage_cargo_company_guard ON public.stage_cargo;
CREATE TRIGGER stage_cargo_company_guard BEFORE INSERT OR UPDATE ON public.stage_cargo
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_lines_company_guard ON public.shipment_cost_lines;
CREATE TRIGGER shipment_cost_lines_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_lines
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_allocations_company_guard ON public.shipment_cost_allocations;
CREATE TRIGGER shipment_cost_allocations_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_allocations
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_payables_company_guard ON public.shipment_cost_payables;
CREATE TRIGGER shipment_cost_payables_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_payables
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_settlements_company_guard ON public.shipment_cost_settlements;
CREATE TRIGGER shipment_cost_settlements_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_settlements
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();

DROP TRIGGER IF EXISTS shipment_cost_allocations_immutable ON public.shipment_cost_allocations;
CREATE TRIGGER shipment_cost_allocations_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_allocations
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_payables_immutable ON public.shipment_cost_payables;
CREATE TRIGGER shipment_cost_payables_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_payables
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_settlements_immutable ON public.shipment_cost_settlements;
CREATE TRIGGER shipment_cost_settlements_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_settlements
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_events_immutable ON public.shipment_cost_events;
CREATE TRIGGER shipment_cost_events_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_events
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_lines_posted_immutable ON public.shipment_cost_lines;
CREATE TRIGGER shipment_cost_lines_posted_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_lines
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();

CREATE INDEX IF NOT EXISTS transport_trips_company_status_idx ON public.transport_trips(company_id,status,created_at DESC);
CREATE INDEX IF NOT EXISTS trip_cargo_company_purchase_idx ON public.trip_cargo(company_id,purchase_id);
CREATE INDEX IF NOT EXISTS transport_stages_company_trip_idx ON public.transport_stages(company_id,trip_id,stage_no);
CREATE INDEX IF NOT EXISTS stage_cargo_company_stage_idx ON public.stage_cargo(company_id,stage_id);
CREATE INDEX IF NOT EXISTS shipment_cost_lines_company_trip_idx ON public.shipment_cost_lines(company_id,trip_id,created_at DESC);
CREATE INDEX IF NOT EXISTS shipment_cost_lines_company_payee_idx ON public.shipment_cost_lines(company_id,payee_contact_id);
CREATE INDEX IF NOT EXISTS shipment_cost_allocations_company_purchase_idx ON public.shipment_cost_allocations(company_id,purchase_id);
CREATE INDEX IF NOT EXISTS shipment_cost_payables_company_payee_idx ON public.shipment_cost_payables(company_id,payee_contact_id,status);
CREATE INDEX IF NOT EXISTS shipment_cost_settlements_company_payable_idx ON public.shipment_cost_settlements(company_id,payable_id,settlement_date);

DO $rls$
DECLARE
  v_table text;
BEGIN
  FOREACH v_table IN ARRAY ARRAY[
    'transport_carrier_profiles','transport_trips','trip_cargo','transport_stages',
    'stage_cargo','shipment_cost_lines','shipment_cost_allocations',
    'shipment_cost_payables','shipment_cost_settlements','shipment_cost_events'
  ] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY',v_table);
    EXECUTE format('REVOKE ALL ON TABLE public.%I FROM PUBLIC, anon, authenticated, service_role',v_table);
    EXECUTE format('GRANT SELECT ON TABLE public.%I TO authenticated',v_table);
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I',v_table||'_company_read',v_table);
    IF v_table IN ('shipment_cost_payables','shipment_cost_settlements') THEN
      EXECUTE format(
        'CREATE POLICY %I ON public.%I FOR SELECT TO authenticated USING (company_id=public.current_company_id() AND public.fn_has_manual_permission(ARRAY[''ap'']))',
        v_table||'_company_read',v_table
      );
    ELSE
      EXECUTE format(
        'CREATE POLICY %I ON public.%I FOR SELECT TO authenticated USING (company_id=public.current_company_id() AND (public.fn_has_manual_permission(ARRAY[''shipments'']) OR public.fn_has_manual_permission(ARRAY[''ap''])))',
        v_table||'_company_read',v_table
      );
    END IF;
  END LOOP;
END;
$rls$;

REVOKE ALL ON FUNCTION public.fn_validate_shipment_cost_foundation_links() FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.fn_guard_shipment_cost_foundation_immutable() FROM PUBLIC,anon,authenticated,service_role;

NOTIFY pgrst,'reload schema';
COMMIT;

      AND fx_rate > 0 AND fx_rate::text NOT IN ('NaN','Infinity','-Infinity')
      AND functional_amount > 0 AND functional_amount::text NOT IN ('NaN','Infinity','-Infinity'))
  ),
  CONSTRAINT shipment_cost_lines_evidence_hash_check CHECK (
    evidence_sha256 IS NULL OR evidence_sha256 ~ '^[0-9a-f]{64}$'
  )
);

CREATE TABLE IF NOT EXISTS public.shipment_cost_allocations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  cost_line_id uuid NOT NULL,
  trip_cargo_id uuid NOT NULL,
  purchase_id uuid NOT NULL REFERENCES public.purchases(id) ON DELETE RESTRICT,
  allocated_amount numeric(20,6) NOT NULL,
  allocation_basis text NOT NULL
    CHECK (allocation_basis IN ('direct','manual','quantity','weight','volume','value')),
  basis_quantity numeric(20,6),
  basis_unit text,
  basis_value numeric(20,6),
  rounding_adjustment numeric(20,6) NOT NULL DEFAULT 0,
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_cost_allocations_company_id_id_key UNIQUE(company_id,id),
  CONSTRAINT shipment_cost_allocations_cost_fk FOREIGN KEY(company_id,cost_line_id)
    REFERENCES public.shipment_cost_lines(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_allocations_cargo_fk FOREIGN KEY(company_id,trip_cargo_id)
    REFERENCES public.trip_cargo(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_allocations_amount_check CHECK (
    allocated_amount > 0 AND allocated_amount::text NOT IN ('NaN','Infinity','-Infinity')
    AND rounding_adjustment::text NOT IN ('NaN','Infinity','-Infinity')
  ),
  CONSTRAINT shipment_cost_allocations_basis_check CHECK (
    (allocation_basis IN ('direct','manual') AND basis_quantity IS NULL AND basis_value IS NULL)
    OR (allocation_basis='quantity' AND basis_quantity > 0 AND basis_unit IS NOT NULL)
    OR (allocation_basis IN ('weight','volume') AND basis_quantity > 0 AND basis_unit IS NOT NULL)
    OR (allocation_basis='value' AND basis_value > 0)
  )
);

CREATE TABLE IF NOT EXISTS public.shipment_cost_payables (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  cost_line_id uuid NOT NULL,
  payee_contact_id uuid NOT NULL REFERENCES public.contacts(id) ON DELETE RESTRICT,
  currency_code text NOT NULL,
  recognized_amount numeric(20,6) NOT NULL,
  ledger_entry_group_id uuid,
  recognized_at timestamptz,
  status text NOT NULL DEFAULT 'open'
    CHECK (status IN ('open','partially_paid','paid','on_hold','reversed')),
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_cost_payables_company_id_id_key UNIQUE(company_id,id),
  CONSTRAINT shipment_cost_payables_cost_key UNIQUE(company_id,cost_line_id),
  CONSTRAINT shipment_cost_payables_cost_fk FOREIGN KEY(company_id,cost_line_id)
    REFERENCES public.shipment_cost_lines(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_payables_amount_check CHECK (
    recognized_amount > 0 AND recognized_amount::text NOT IN ('NaN','Infinity','-Infinity')
  ),
  CONSTRAINT shipment_cost_payables_currency_check CHECK (currency_code ~ '^[A-Z]{3}$'),
  CONSTRAINT shipment_cost_payables_recognition_check CHECK (
    (ledger_entry_group_id IS NULL AND recognized_at IS NULL)
    OR (ledger_entry_group_id IS NOT NULL AND recognized_at IS NOT NULL)
  )
);

CREATE TABLE IF NOT EXISTS public.shipment_cost_settlements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  payable_id uuid NOT NULL,
  settlement_date date NOT NULL,
  amount numeric(20,6) NOT NULL,
  payment_method text NOT NULL CHECK (payment_method IN ('cash','bank')),
  bank_account_id uuid REFERENCES public.bank_accounts(id) ON DELETE RESTRICT,
  ledger_entry_group_id uuid,
  idempotency_key text NOT NULL,
  request_hash text NOT NULL,
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_cost_settlements_company_id_id_key UNIQUE(company_id,id),
  CONSTRAINT shipment_cost_settlements_payable_fk FOREIGN KEY(company_id,payable_id)
    REFERENCES public.shipment_cost_payables(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_settlements_request_key UNIQUE(company_id,idempotency_key),
  CONSTRAINT shipment_cost_settlements_amount_check CHECK (
    amount > 0 AND amount::text NOT IN ('NaN','Infinity','-Infinity')
  ),
  CONSTRAINT shipment_cost_settlements_bank_check CHECK (
    (payment_method='cash' AND bank_account_id IS NULL)
    OR (payment_method='bank' AND bank_account_id IS NOT NULL)
  ),
  CONSTRAINT shipment_cost_settlements_request_hash_check CHECK (length(trim(request_hash)) BETWEEN 1 AND 128)
);

CREATE TABLE IF NOT EXISTS public.shipment_cost_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  cost_line_id uuid NOT NULL,
  event_type text NOT NULL,
  actor_profile_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  reason text,
  before_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,
  after_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,
  evidence_sha256 text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_cost_events_cost_fk FOREIGN KEY(company_id,cost_line_id)
    REFERENCES public.shipment_cost_lines(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_events_hash_check CHECK (
    evidence_sha256 IS NULL OR evidence_sha256 ~ '^[0-9a-f]{64}$'
  )
);

-- Enforce tenant and parent consistency for legacy entities which do not yet
-- expose composite company-scoped foreign keys. These checks are DB-boundary guards.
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
BEGIN
  IF TG_TABLE_NAME='transport_carrier_profiles' THEN
    SELECT lower(c.contact_type) INTO v_contact_type
    FROM public.contacts c
    WHERE c.id=NEW.contact_id AND c.company_id=v_company AND NOT coalesce(c.is_deleted,false);
    IF v_contact_type IS DISTINCT FROM 'supplier' THEN
      RAISE EXCEPTION 'Carrier contact must be an active supplier in the same company' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='trip_cargo' THEN
    SELECT p.company_id, pr.unit, pi.purchase_id, pi.product_id
      INTO v_purchase_id, v_product_unit, v_stage_trip_id, v_product_id
    FROM public.purchases p
    JOIN public.products pr ON pr.id=NEW.product_id AND pr.company_id=v_company
    LEFT JOIN public.purchase_items pi ON pi.id=NEW.purchase_line_id
    WHERE p.id=NEW.purchase_id AND p.company_id=v_company
      AND (NEW.purchase_line_id IS NULL OR (pi.purchase_id=NEW.purchase_id AND pi.product_id=NEW.product_id))
      AND NOT coalesce(pr.is_deleted,false);
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Trip cargo Purchase, Purchase line and Product must belong to the same company and match' USING ERRCODE='42501';
    END IF;
    IF NEW.purchase_unit_snapshot IS DISTINCT FROM v_product_unit
       OR NEW.stock_unit_snapshot IS DISTINCT FROM v_product_unit THEN
      RAISE EXCEPTION 'Purchase and Stock units must match exactly until an approved unit-conversion foundation exists' USING ERRCODE='22023';
    END IF;
  ELSIF TG_TABLE_NAME='stage_cargo' THEN
    SELECT s.trip_id INTO v_trip_id FROM public.transport_stages s
    WHERE s.id=NEW.stage_id AND s.company_id=v_company;
    SELECT c.trip_id INTO v_stage_trip_id FROM public.trip_cargo c
    WHERE c.id=NEW.trip_cargo_id AND c.company_id=v_company;
    IF v_trip_id IS NULL OR v_stage_trip_id IS NULL OR v_trip_id IS DISTINCT FROM v_stage_trip_id THEN
      RAISE EXCEPTION 'Stage Cargo must reference a Stage and Cargo from the same Trip and company' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='shipment_cost_lines' THEN
    SELECT t.id INTO v_trip_id FROM public.transport_trips t
    WHERE t.id=NEW.trip_id AND t.company_id=v_company;
    IF v_trip_id IS NULL THEN
      RAISE EXCEPTION 'Shipment cost Trip is not in the active company' USING ERRCODE='42501';
    END IF;
    IF NEW.stage_id IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.transport_stages s
      WHERE s.id=NEW.stage_id AND s.company_id=v_company AND s.trip_id=NEW.trip_id
    ) THEN
      RAISE EXCEPTION 'Shipment cost Stage must belong to the selected Trip and company' USING ERRCODE='42501';
    END IF;
    IF NEW.payee_contact_id IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.contacts c WHERE c.id=NEW.payee_contact_id
        AND c.company_id=v_company AND lower(c.contact_type)='supplier'
        AND NOT coalesce(c.is_deleted,false)
    ) THEN
      RAISE EXCEPTION 'Shipment cost payee must be an active supplier in the same company' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='shipment_cost_allocations' THEN
    SELECT c.purchase_id,c.trip_id INTO v_purchase_id,v_trip_id
    FROM public.trip_cargo c WHERE c.id=NEW.trip_cargo_id AND c.company_id=v_company;
    IF v_purchase_id IS NULL OR v_purchase_id IS DISTINCT FROM NEW.purchase_id THEN
      RAISE EXCEPTION 'Cost allocation Purchase must match its Trip Cargo' USING ERRCODE='42501';
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM public.shipment_cost_lines l
      WHERE l.id=NEW.cost_line_id AND l.company_id=v_company AND l.trip_id=v_trip_id
    ) THEN
      RAISE EXCEPTION 'Cost allocation Cargo and Cost Line must belong to the same Trip and company' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='shipment_cost_payables' THEN
    IF NOT EXISTS (
      SELECT 1 FROM public.shipment_cost_lines l
      JOIN public.contacts c ON c.id=NEW.payee_contact_id
      WHERE l.id=NEW.cost_line_id AND l.company_id=v_company
        AND l.payee_contact_id=NEW.payee_contact_id
        AND l.currency_code=NEW.currency_code
        AND l.amount=NEW.recognized_amount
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

CREATE OR REPLACE FUNCTION public.fn_guard_shipment_cost_foundation_immutable()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
BEGIN
  IF TG_TABLE_NAME IN ('shipment_cost_allocations','shipment_cost_payables','shipment_cost_settlements','shipment_cost_events') THEN
    RAISE EXCEPTION 'Shipment cost financial history is immutable; use a controlled reversal and replacement' USING ERRCODE='55000';
  END IF;
  IF TG_TABLE_NAME='shipment_cost_lines' AND OLD.posting_status<>'unposted' THEN
    RAISE EXCEPTION 'Posted shipment cost lines are immutable; use a controlled reversal and replacement' USING ERRCODE='55000';
  END IF;
  RETURN CASE WHEN TG_OP='DELETE' THEN OLD ELSE NEW END;
END;
$function$;

DROP TRIGGER IF EXISTS transport_carrier_profiles_company_guard ON public.transport_carrier_profiles;
CREATE TRIGGER transport_carrier_profiles_company_guard BEFORE INSERT OR UPDATE ON public.transport_carrier_profiles
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS trip_cargo_company_guard ON public.trip_cargo;
CREATE TRIGGER trip_cargo_company_guard BEFORE INSERT OR UPDATE ON public.trip_cargo
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS stage_cargo_company_guard ON public.stage_cargo;
CREATE TRIGGER stage_cargo_company_guard BEFORE INSERT OR UPDATE ON public.stage_cargo
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_lines_company_guard ON public.shipment_cost_lines;
CREATE TRIGGER shipment_cost_lines_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_lines
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_allocations_company_guard ON public.shipment_cost_allocations;
CREATE TRIGGER shipment_cost_allocations_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_allocations
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_payables_company_guard ON public.shipment_cost_payables;
CREATE TRIGGER shipment_cost_payables_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_payables
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_settlements_company_guard ON public.shipment_cost_settlements;
CREATE TRIGGER shipment_cost_settlements_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_settlements
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();

DROP TRIGGER IF EXISTS shipment_cost_allocations_immutable ON public.shipment_cost_allocations;
CREATE TRIGGER shipment_cost_allocations_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_allocations
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_payables_immutable ON public.shipment_cost_payables;
CREATE TRIGGER shipment_cost_payables_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_payables
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_settlements_immutable ON public.shipment_cost_settlements;
CREATE TRIGGER shipment_cost_settlements_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_settlements
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_events_immutable ON public.shipment_cost_events;
CREATE TRIGGER shipment_cost_events_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_events
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_lines_posted_immutable ON public.shipment_cost_lines;
CREATE TRIGGER shipment_cost_lines_posted_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_lines
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();

CREATE INDEX IF NOT EXISTS transport_trips_company_status_idx ON public.transport_trips(company_id,status,created_at DESC);
CREATE INDEX IF NOT EXISTS trip_cargo_company_purchase_idx ON public.trip_cargo(company_id,purchase_id);
CREATE INDEX IF NOT EXISTS transport_stages_company_trip_idx ON public.transport_stages(company_id,trip_id,stage_no);
CREATE INDEX IF NOT EXISTS stage_cargo_company_stage_idx ON public.stage_cargo(company_id,stage_id);
CREATE INDEX IF NOT EXISTS shipment_cost_lines_company_trip_idx ON public.shipment_cost_lines(company_id,trip_id,created_at DESC);
CREATE INDEX IF NOT EXISTS shipment_cost_lines_company_payee_idx ON public.shipment_cost_lines(company_id,payee_contact_id);
CREATE INDEX IF NOT EXISTS shipment_cost_allocations_company_purchase_idx ON public.shipment_cost_allocations(company_id,purchase_id);
CREATE INDEX IF NOT EXISTS shipment_cost_payables_company_payee_idx ON public.shipment_cost_payables(company_id,payee_contact_id,status);
CREATE INDEX IF NOT EXISTS shipment_cost_settlements_company_payable_idx ON public.shipment_cost_settlements(company_id,payable_id,settlement_date);

DO $rls$
DECLARE
  v_table text;
BEGIN
  FOREACH v_table IN ARRAY ARRAY[
    'transport_carrier_profiles','transport_trips','trip_cargo','transport_stages',
    'stage_cargo','shipment_cost_lines','shipment_cost_allocations',
    'shipment_cost_payables','shipment_cost_settlements','shipment_cost_events'
  ] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY',v_table);
    EXECUTE format('REVOKE ALL ON TABLE public.%I FROM PUBLIC, anon, authenticated, service_role',v_table);
    EXECUTE format('GRANT SELECT ON TABLE public.%I TO authenticated',v_table);
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I',v_table||'_company_read',v_table);
    IF v_table IN ('shipment_cost_payables','shipment_cost_settlements') THEN
      EXECUTE format(
        'CREATE POLICY %I ON public.%I FOR SELECT TO authenticated USING (company_id=public.current_company_id() AND public.fn_has_manual_permission(ARRAY[''ap'']))',
        v_table||'_company_read',v_table
      );
    ELSE
      EXECUTE format(
        'CREATE POLICY %I ON public.%I FOR SELECT TO authenticated USING (company_id=public.current_company_id() AND (public.fn_has_manual_permission(ARRAY[''shipments'']) OR public.fn_has_manual_permission(ARRAY[''ap''])))',
        v_table||'_company_read',v_table
      );
    END IF;
  END LOOP;
END;
$rls$;

REVOKE ALL ON FUNCTION public.fn_validate_shipment_cost_foundation_links() FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.fn_guard_shipment_cost_foundation_immutable() FROM PUBLIC,anon,authenticated,service_role;

NOTIFY pgrst,'reload schema';
COMMIT;

      AND fx_rate > 0 AND fx_rate::text NOT IN ('NaN','Infinity','-Infinity')
      AND functional_amount > 0 AND functional_amount::text NOT IN ('NaN','Infinity','-Infinity'))
  ),
  CONSTRAINT shipment_cost_lines_evidence_hash_check CHECK (
    evidence_sha256 IS NULL OR evidence_sha256 ~ '^[0-9a-f]{64}$'
  )
);

CREATE TABLE IF NOT EXISTS public.shipment_cost_allocations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  cost_line_id uuid NOT NULL,
  trip_cargo_id uuid NOT NULL,
  purchase_id uuid NOT NULL REFERENCES public.purchases(id) ON DELETE RESTRICT,
  allocated_amount numeric(20,6) NOT NULL,
  allocation_basis text NOT NULL
    CHECK (allocation_basis IN ('direct','manual','quantity','weight','volume','value')),
  basis_quantity numeric(20,6),
  basis_unit text,
  basis_value numeric(20,6),
  rounding_adjustment numeric(20,6) NOT NULL DEFAULT 0,
  allocation_status text NOT NULL DEFAULT 'draft' CHECK (allocation_status IN ('draft','locked','reversed')),
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_cost_allocations_company_id_id_key UNIQUE(company_id,id),
  CONSTRAINT shipment_cost_allocations_cost_cargo_key UNIQUE(company_id,cost_line_id,trip_cargo_id),
  CONSTRAINT shipment_cost_allocations_cost_fk FOREIGN KEY(company_id,cost_line_id)
    REFERENCES public.shipment_cost_lines(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_allocations_cargo_fk FOREIGN KEY(company_id,trip_cargo_id)
    REFERENCES public.trip_cargo(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_allocations_amount_check CHECK (
    allocated_amount > 0 AND allocated_amount::text NOT IN ('NaN','Infinity','-Infinity')
    AND rounding_adjustment::text NOT IN ('NaN','Infinity','-Infinity')
  ),
  CONSTRAINT shipment_cost_allocations_basis_check CHECK (
    (allocation_basis IN ('direct','manual') AND basis_quantity IS NULL AND basis_value IS NULL)
    OR (allocation_basis='quantity' AND basis_quantity > 0 AND basis_unit IS NOT NULL)
    OR (allocation_basis IN ('weight','volume') AND basis_quantity > 0 AND basis_unit IS NOT NULL)
    OR (allocation_basis='value' AND basis_value > 0)
  )
);

CREATE TABLE IF NOT EXISTS public.shipment_cost_payables (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  cost_line_id uuid NOT NULL,
  payee_contact_id uuid NOT NULL REFERENCES public.contacts(id) ON DELETE RESTRICT,
  currency_code text NOT NULL,
  recognized_amount numeric(20,6) NOT NULL,
  ledger_entry_group_id uuid,
  recognized_at timestamptz,
  status text NOT NULL DEFAULT 'open'
    CHECK (status IN ('open','partially_paid','paid','on_hold','reversed')),
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_cost_payables_company_id_id_key UNIQUE(company_id,id),
  CONSTRAINT shipment_cost_payables_cost_key UNIQUE(company_id,cost_line_id),
  CONSTRAINT shipment_cost_payables_cost_fk FOREIGN KEY(company_id,cost_line_id)
    REFERENCES public.shipment_cost_lines(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_payables_amount_check CHECK (
    recognized_amount > 0 AND recognized_amount::text NOT IN ('NaN','Infinity','-Infinity')
  ),
  CONSTRAINT shipment_cost_payables_currency_check CHECK (currency_code ~ '^[A-Z]{3}$'),
  CONSTRAINT shipment_cost_payables_recognition_check CHECK (
    ledger_entry_group_id IS NOT NULL AND recognized_at IS NOT NULL
  )
);

CREATE TABLE IF NOT EXISTS public.shipment_cost_settlements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  payable_id uuid NOT NULL,
  settlement_date date NOT NULL,
  amount numeric(20,6) NOT NULL,
  payment_method text NOT NULL CHECK (payment_method IN ('cash','bank')),
  bank_account_id uuid REFERENCES public.bank_accounts(id) ON DELETE RESTRICT,
  ledger_entry_group_id uuid NOT NULL,
  idempotency_key text NOT NULL,
  request_hash text NOT NULL,
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_cost_settlements_company_id_id_key UNIQUE(company_id,id),
  CONSTRAINT shipment_cost_settlements_payable_fk FOREIGN KEY(company_id,payable_id)
    REFERENCES public.shipment_cost_payables(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_settlements_request_key UNIQUE(company_id,idempotency_key),
  CONSTRAINT shipment_cost_settlements_amount_check CHECK (
    amount > 0 AND amount::text NOT IN ('NaN','Infinity','-Infinity')
  ),
  CONSTRAINT shipment_cost_settlements_bank_check CHECK (
    (payment_method='cash' AND bank_account_id IS NULL)
    OR (payment_method='bank' AND bank_account_id IS NOT NULL)
  ),
  CONSTRAINT shipment_cost_settlements_request_hash_check CHECK (request_hash ~ '^[0-9a-f]{64}
);

CREATE TABLE IF NOT EXISTS public.shipment_cost_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  cost_line_id uuid NOT NULL,
  event_type text NOT NULL,
  actor_profile_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  reason text,
  before_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,
  after_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,
  evidence_sha256 text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_cost_events_cost_fk FOREIGN KEY(company_id,cost_line_id)
    REFERENCES public.shipment_cost_lines(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_events_hash_check CHECK (
    evidence_sha256 IS NULL OR evidence_sha256 ~ '^[0-9a-f]{64}$'
  )
);

-- Enforce tenant and parent consistency for legacy entities which do not yet
-- expose composite company-scoped foreign keys. These checks are DB-boundary guards.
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
BEGIN
  IF TG_TABLE_NAME='shipment_cost_events' THEN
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
  IF TG_TABLE_NAME='transport_carrier_profiles' THEN
    SELECT lower(c.contact_type) INTO v_contact_type
    FROM public.contacts c
    WHERE c.id=NEW.contact_id AND c.company_id=v_company AND NOT coalesce(c.is_deleted,false);
    IF v_contact_type IS DISTINCT FROM 'supplier' THEN
      RAISE EXCEPTION 'Carrier contact must be an active supplier in the same company' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='trip_cargo' THEN
    SELECT p.company_id, pr.unit, pi.purchase_id, pi.product_id
      INTO v_purchase_id, v_product_unit, v_stage_trip_id, v_product_id
    FROM public.purchases p
    JOIN public.products pr ON pr.id=NEW.product_id AND pr.company_id=v_company
    LEFT JOIN public.purchase_items pi ON pi.id=NEW.purchase_line_id
    WHERE p.id=NEW.purchase_id AND p.company_id=v_company
      AND (NEW.purchase_line_id IS NULL OR (pi.purchase_id=NEW.purchase_id AND pi.product_id=NEW.product_id))
      AND NOT coalesce(pr.is_deleted,false);
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Trip cargo Purchase, Purchase line and Product must belong to the same company and match' USING ERRCODE='42501';
    END IF;
    IF NEW.purchase_unit_snapshot IS DISTINCT FROM v_product_unit
       OR NEW.stock_unit_snapshot IS DISTINCT FROM v_product_unit THEN
      RAISE EXCEPTION 'Purchase and Stock units must match exactly until an approved unit-conversion foundation exists' USING ERRCODE='22023';
    END IF;
  ELSIF TG_TABLE_NAME='stage_cargo' THEN
    SELECT s.trip_id INTO v_trip_id FROM public.transport_stages s
    WHERE s.id=NEW.stage_id AND s.company_id=v_company;
    SELECT c.trip_id INTO v_stage_trip_id FROM public.trip_cargo c
    WHERE c.id=NEW.trip_cargo_id AND c.company_id=v_company;
    IF v_trip_id IS NULL OR v_stage_trip_id IS NULL OR v_trip_id IS DISTINCT FROM v_stage_trip_id THEN
      RAISE EXCEPTION 'Stage Cargo must reference a Stage and Cargo from the same Trip and company' USING ERRCODE='42501';
    END IF;
    IF NEW.planned_qty > (SELECT c.planned_qty FROM public.trip_cargo c WHERE c.id=NEW.trip_cargo_id AND c.company_id=v_company) THEN
      RAISE EXCEPTION 'Stage cargo quantity cannot exceed the Trip Cargo planned quantity' USING ERRCODE='22023';
    END IF;
  ELSIF TG_TABLE_NAME='shipment_cost_lines' THEN
    SELECT t.id INTO v_trip_id FROM public.transport_trips t
    WHERE t.id=NEW.trip_id AND t.company_id=v_company;
    IF v_trip_id IS NULL THEN
      RAISE EXCEPTION 'Shipment cost Trip is not in the active company' USING ERRCODE='42501';
    END IF;
    IF NEW.stage_id IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.transport_stages s
      WHERE s.id=NEW.stage_id AND s.company_id=v_company AND s.trip_id=NEW.trip_id
    ) THEN
      RAISE EXCEPTION 'Shipment cost Stage must belong to the selected Trip and company' USING ERRCODE='42501';
    END IF;
    IF NEW.payee_contact_id IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.contacts c WHERE c.id=NEW.payee_contact_id
        AND c.company_id=v_company AND lower(c.contact_type)='supplier'
        AND NOT coalesce(c.is_deleted,false)
    ) THEN
      RAISE EXCEPTION 'Shipment cost payee must be an active supplier in the same company' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='shipment_cost_allocations' THEN
    SELECT c.purchase_id,c.trip_id INTO v_purchase_id,v_trip_id
    FROM public.trip_cargo c WHERE c.id=NEW.trip_cargo_id AND c.company_id=v_company;
    IF v_purchase_id IS NULL OR v_purchase_id IS DISTINCT FROM NEW.purchase_id THEN
      RAISE EXCEPTION 'Cost allocation Purchase must match its Trip Cargo' USING ERRCODE='42501';
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM public.shipment_cost_lines l
      WHERE l.id=NEW.cost_line_id AND l.company_id=v_company AND l.trip_id=v_trip_id
        AND l.approval_status='draft' AND l.posting_status='unposted'
    ) THEN
      RAISE EXCEPTION 'Cost allocation Cargo and Cost Line must belong to the same Trip and company' USING ERRCODE='42501';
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

CREATE OR REPLACE FUNCTION public.fn_guard_shipment_cost_foundation_immutable()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
BEGIN
  IF TG_TABLE_NAME IN ('shipment_cost_payables','shipment_cost_settlements','shipment_cost_events') THEN
    RAISE EXCEPTION 'Shipment cost financial history is immutable; use a controlled reversal and replacement' USING ERRCODE='55000';
  END IF;
  IF TG_TABLE_NAME='shipment_cost_allocations' AND OLD.allocation_status<>'draft' THEN
    RAISE EXCEPTION 'Locked shipment cost allocations are immutable; use a controlled reversal and replacement' USING ERRCODE='55000';
  END IF;
  IF TG_TABLE_NAME='shipment_cost_lines' AND (OLD.approval_status<>'draft' OR OLD.posting_status<>'unposted') THEN
    RAISE EXCEPTION 'Posted shipment cost lines are immutable; use a controlled reversal and replacement' USING ERRCODE='55000';
  END IF;
  IF TG_OP='DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS transport_trips_company_guard ON public.transport_trips;
CREATE TRIGGER transport_trips_company_guard BEFORE INSERT OR UPDATE ON public.transport_trips
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS transport_stages_company_guard ON public.transport_stages;
CREATE TRIGGER transport_stages_company_guard BEFORE INSERT OR UPDATE ON public.transport_stages
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_events_company_guard ON public.shipment_cost_events;
CREATE TRIGGER shipment_cost_events_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_events
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS transport_carrier_profiles_company_guard ON public.transport_carrier_profiles;
CREATE TRIGGER transport_carrier_profiles_company_guard BEFORE INSERT OR UPDATE ON public.transport_carrier_profiles
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS trip_cargo_company_guard ON public.trip_cargo;
CREATE TRIGGER trip_cargo_company_guard BEFORE INSERT OR UPDATE ON public.trip_cargo
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS stage_cargo_company_guard ON public.stage_cargo;
CREATE TRIGGER stage_cargo_company_guard BEFORE INSERT OR UPDATE ON public.stage_cargo
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_lines_company_guard ON public.shipment_cost_lines;
CREATE TRIGGER shipment_cost_lines_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_lines
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_allocations_company_guard ON public.shipment_cost_allocations;
CREATE TRIGGER shipment_cost_allocations_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_allocations
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_payables_company_guard ON public.shipment_cost_payables;
CREATE TRIGGER shipment_cost_payables_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_payables
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_settlements_company_guard ON public.shipment_cost_settlements;
CREATE TRIGGER shipment_cost_settlements_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_settlements
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();

DROP TRIGGER IF EXISTS shipment_cost_allocations_immutable ON public.shipment_cost_allocations;
CREATE TRIGGER shipment_cost_allocations_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_allocations
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_payables_immutable ON public.shipment_cost_payables;
CREATE TRIGGER shipment_cost_payables_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_payables
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_settlements_immutable ON public.shipment_cost_settlements;
CREATE TRIGGER shipment_cost_settlements_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_settlements
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_events_immutable ON public.shipment_cost_events;
CREATE TRIGGER shipment_cost_events_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_events
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_lines_posted_immutable ON public.shipment_cost_lines;
CREATE TRIGGER shipment_cost_lines_posted_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_lines
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();

CREATE INDEX IF NOT EXISTS transport_trips_company_status_idx ON public.transport_trips(company_id,status,created_at DESC);
CREATE INDEX IF NOT EXISTS trip_cargo_company_purchase_idx ON public.trip_cargo(company_id,purchase_id);
CREATE INDEX IF NOT EXISTS transport_stages_company_trip_idx ON public.transport_stages(company_id,trip_id,stage_no);
CREATE INDEX IF NOT EXISTS stage_cargo_company_stage_idx ON public.stage_cargo(company_id,stage_id);
CREATE INDEX IF NOT EXISTS shipment_cost_lines_company_trip_idx ON public.shipment_cost_lines(company_id,trip_id,created_at DESC);
CREATE INDEX IF NOT EXISTS shipment_cost_lines_company_payee_idx ON public.shipment_cost_lines(company_id,payee_contact_id);
CREATE INDEX IF NOT EXISTS shipment_cost_allocations_company_purchase_idx ON public.shipment_cost_allocations(company_id,purchase_id);
CREATE INDEX IF NOT EXISTS shipment_cost_payables_company_payee_idx ON public.shipment_cost_payables(company_id,payee_contact_id,status);
CREATE INDEX IF NOT EXISTS shipment_cost_settlements_company_payable_idx ON public.shipment_cost_settlements(company_id,payable_id,settlement_date);

DO $rls$
DECLARE
  v_table text;
BEGIN
  FOREACH v_table IN ARRAY ARRAY[
    'transport_carrier_profiles','transport_trips','trip_cargo','transport_stages',
    'stage_cargo','shipment_cost_lines','shipment_cost_allocations',
    'shipment_cost_payables','shipment_cost_settlements','shipment_cost_events'
  ] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY',v_table);
    EXECUTE format('REVOKE ALL ON TABLE public.%I FROM PUBLIC, anon, authenticated, service_role',v_table);
    EXECUTE format('GRANT SELECT ON TABLE public.%I TO authenticated',v_table);
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I',v_table||'_company_read',v_table);
    IF v_table IN ('shipment_cost_payables','shipment_cost_settlements') THEN
      EXECUTE format(
        'CREATE POLICY %I ON public.%I FOR SELECT TO authenticated USING (company_id=public.current_company_id() AND public.fn_has_manual_permission(ARRAY[''ap'']))',
        v_table||'_company_read',v_table
      );
    ELSE
      EXECUTE format(
        'CREATE POLICY %I ON public.%I FOR SELECT TO authenticated USING (company_id=public.current_company_id() AND (public.fn_has_manual_permission(ARRAY[''shipments'']) OR public.fn_has_manual_permission(ARRAY[''ap''])))',
        v_table||'_company_read',v_table
      );
    END IF;
  END LOOP;
END;
$rls$;

REVOKE ALL ON FUNCTION public.fn_validate_shipment_cost_foundation_links() FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.fn_guard_shipment_cost_foundation_immutable() FROM PUBLIC,anon,authenticated,service_role;

NOTIFY pgrst,'reload schema';
COMMIT;

      AND fx_rate > 0 AND fx_rate::text NOT IN ('NaN','Infinity','-Infinity')
      AND functional_amount > 0 AND functional_amount::text NOT IN ('NaN','Infinity','-Infinity'))
  ),
  CONSTRAINT shipment_cost_lines_evidence_hash_check CHECK (
    evidence_sha256 IS NULL OR evidence_sha256 ~ '^[0-9a-f]{64}$'
  )
);

CREATE TABLE IF NOT EXISTS public.shipment_cost_allocations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  cost_line_id uuid NOT NULL,
  trip_cargo_id uuid NOT NULL,
  purchase_id uuid NOT NULL REFERENCES public.purchases(id) ON DELETE RESTRICT,
  allocated_amount numeric(20,6) NOT NULL,
  allocation_basis text NOT NULL
    CHECK (allocation_basis IN ('direct','manual','quantity','weight','volume','value')),
  basis_quantity numeric(20,6),
  basis_unit text,
  basis_value numeric(20,6),
  rounding_adjustment numeric(20,6) NOT NULL DEFAULT 0,
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_cost_allocations_company_id_id_key UNIQUE(company_id,id),
  CONSTRAINT shipment_cost_allocations_cost_fk FOREIGN KEY(company_id,cost_line_id)
    REFERENCES public.shipment_cost_lines(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_allocations_cargo_fk FOREIGN KEY(company_id,trip_cargo_id)
    REFERENCES public.trip_cargo(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_allocations_amount_check CHECK (
    allocated_amount > 0 AND allocated_amount::text NOT IN ('NaN','Infinity','-Infinity')
    AND rounding_adjustment::text NOT IN ('NaN','Infinity','-Infinity')
  ),
  CONSTRAINT shipment_cost_allocations_basis_check CHECK (
    (allocation_basis IN ('direct','manual') AND basis_quantity IS NULL AND basis_value IS NULL)
    OR (allocation_basis='quantity' AND basis_quantity > 0 AND basis_unit IS NOT NULL)
    OR (allocation_basis IN ('weight','volume') AND basis_quantity > 0 AND basis_unit IS NOT NULL)
    OR (allocation_basis='value' AND basis_value > 0)
  )
);

CREATE TABLE IF NOT EXISTS public.shipment_cost_payables (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  cost_line_id uuid NOT NULL,
  payee_contact_id uuid NOT NULL REFERENCES public.contacts(id) ON DELETE RESTRICT,
  currency_code text NOT NULL,
  recognized_amount numeric(20,6) NOT NULL,
  ledger_entry_group_id uuid,
  recognized_at timestamptz,
  status text NOT NULL DEFAULT 'open'
    CHECK (status IN ('open','partially_paid','paid','on_hold','reversed')),
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_cost_payables_company_id_id_key UNIQUE(company_id,id),
  CONSTRAINT shipment_cost_payables_cost_key UNIQUE(company_id,cost_line_id),
  CONSTRAINT shipment_cost_payables_cost_fk FOREIGN KEY(company_id,cost_line_id)
    REFERENCES public.shipment_cost_lines(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_payables_amount_check CHECK (
    recognized_amount > 0 AND recognized_amount::text NOT IN ('NaN','Infinity','-Infinity')
  ),
  CONSTRAINT shipment_cost_payables_currency_check CHECK (currency_code ~ '^[A-Z]{3}$'),
  CONSTRAINT shipment_cost_payables_recognition_check CHECK (
    (ledger_entry_group_id IS NULL AND recognized_at IS NULL)
    OR (ledger_entry_group_id IS NOT NULL AND recognized_at IS NOT NULL)
  )
);

CREATE TABLE IF NOT EXISTS public.shipment_cost_settlements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  payable_id uuid NOT NULL,
  settlement_date date NOT NULL,
  amount numeric(20,6) NOT NULL,
  payment_method text NOT NULL CHECK (payment_method IN ('cash','bank')),
  bank_account_id uuid REFERENCES public.bank_accounts(id) ON DELETE RESTRICT,
  ledger_entry_group_id uuid,
  idempotency_key text NOT NULL,
  request_hash text NOT NULL,
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_cost_settlements_company_id_id_key UNIQUE(company_id,id),
  CONSTRAINT shipment_cost_settlements_payable_fk FOREIGN KEY(company_id,payable_id)
    REFERENCES public.shipment_cost_payables(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_settlements_request_key UNIQUE(company_id,idempotency_key),
  CONSTRAINT shipment_cost_settlements_amount_check CHECK (
    amount > 0 AND amount::text NOT IN ('NaN','Infinity','-Infinity')
  ),
  CONSTRAINT shipment_cost_settlements_bank_check CHECK (
    (payment_method='cash' AND bank_account_id IS NULL)
    OR (payment_method='bank' AND bank_account_id IS NOT NULL)
  ),
  CONSTRAINT shipment_cost_settlements_request_hash_check CHECK (length(trim(request_hash)) BETWEEN 1 AND 128)
);

CREATE TABLE IF NOT EXISTS public.shipment_cost_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  cost_line_id uuid NOT NULL,
  event_type text NOT NULL,
  actor_profile_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  reason text,
  before_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,
  after_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,
  evidence_sha256 text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_cost_events_cost_fk FOREIGN KEY(company_id,cost_line_id)
    REFERENCES public.shipment_cost_lines(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_events_hash_check CHECK (
    evidence_sha256 IS NULL OR evidence_sha256 ~ '^[0-9a-f]{64}$'
  )
);

-- Enforce tenant and parent consistency for legacy entities which do not yet
-- expose composite company-scoped foreign keys. These checks are DB-boundary guards.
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
BEGIN
  IF TG_TABLE_NAME='transport_carrier_profiles' THEN
    SELECT lower(c.contact_type) INTO v_contact_type
    FROM public.contacts c
    WHERE c.id=NEW.contact_id AND c.company_id=v_company AND NOT coalesce(c.is_deleted,false);
    IF v_contact_type IS DISTINCT FROM 'supplier' THEN
      RAISE EXCEPTION 'Carrier contact must be an active supplier in the same company' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='trip_cargo' THEN
    SELECT p.company_id, pr.unit, pi.purchase_id, pi.product_id
      INTO v_purchase_id, v_product_unit, v_stage_trip_id, v_product_id
    FROM public.purchases p
    JOIN public.products pr ON pr.id=NEW.product_id AND pr.company_id=v_company
    LEFT JOIN public.purchase_items pi ON pi.id=NEW.purchase_line_id
    WHERE p.id=NEW.purchase_id AND p.company_id=v_company
      AND (NEW.purchase_line_id IS NULL OR (pi.purchase_id=NEW.purchase_id AND pi.product_id=NEW.product_id))
      AND NOT coalesce(pr.is_deleted,false);
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Trip cargo Purchase, Purchase line and Product must belong to the same company and match' USING ERRCODE='42501';
    END IF;
    IF NEW.purchase_unit_snapshot IS DISTINCT FROM v_product_unit
       OR NEW.stock_unit_snapshot IS DISTINCT FROM v_product_unit THEN
      RAISE EXCEPTION 'Purchase and Stock units must match exactly until an approved unit-conversion foundation exists' USING ERRCODE='22023';
    END IF;
  ELSIF TG_TABLE_NAME='stage_cargo' THEN
    SELECT s.trip_id INTO v_trip_id FROM public.transport_stages s
    WHERE s.id=NEW.stage_id AND s.company_id=v_company;
    SELECT c.trip_id INTO v_stage_trip_id FROM public.trip_cargo c
    WHERE c.id=NEW.trip_cargo_id AND c.company_id=v_company;
    IF v_trip_id IS NULL OR v_stage_trip_id IS NULL OR v_trip_id IS DISTINCT FROM v_stage_trip_id THEN
      RAISE EXCEPTION 'Stage Cargo must reference a Stage and Cargo from the same Trip and company' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='shipment_cost_lines' THEN
    SELECT t.id INTO v_trip_id FROM public.transport_trips t
    WHERE t.id=NEW.trip_id AND t.company_id=v_company;
    IF v_trip_id IS NULL THEN
      RAISE EXCEPTION 'Shipment cost Trip is not in the active company' USING ERRCODE='42501';
    END IF;
    IF NEW.stage_id IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.transport_stages s
      WHERE s.id=NEW.stage_id AND s.company_id=v_company AND s.trip_id=NEW.trip_id
    ) THEN
      RAISE EXCEPTION 'Shipment cost Stage must belong to the selected Trip and company' USING ERRCODE='42501';
    END IF;
    IF NEW.payee_contact_id IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.contacts c WHERE c.id=NEW.payee_contact_id
        AND c.company_id=v_company AND lower(c.contact_type)='supplier'
        AND NOT coalesce(c.is_deleted,false)
    ) THEN
      RAISE EXCEPTION 'Shipment cost payee must be an active supplier in the same company' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='shipment_cost_allocations' THEN
    SELECT c.purchase_id,c.trip_id INTO v_purchase_id,v_trip_id
    FROM public.trip_cargo c WHERE c.id=NEW.trip_cargo_id AND c.company_id=v_company;
    IF v_purchase_id IS NULL OR v_purchase_id IS DISTINCT FROM NEW.purchase_id THEN
      RAISE EXCEPTION 'Cost allocation Purchase must match its Trip Cargo' USING ERRCODE='42501';
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM public.shipment_cost_lines l
      WHERE l.id=NEW.cost_line_id AND l.company_id=v_company AND l.trip_id=v_trip_id
    ) THEN
      RAISE EXCEPTION 'Cost allocation Cargo and Cost Line must belong to the same Trip and company' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='shipment_cost_payables' THEN
    IF NOT EXISTS (
      SELECT 1 FROM public.shipment_cost_lines l
      JOIN public.contacts c ON c.id=NEW.payee_contact_id
      WHERE l.id=NEW.cost_line_id AND l.company_id=v_company
        AND l.payee_contact_id=NEW.payee_contact_id
        AND l.currency_code=NEW.currency_code
        AND l.amount=NEW.recognized_amount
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

CREATE OR REPLACE FUNCTION public.fn_guard_shipment_cost_foundation_immutable()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
BEGIN
  IF TG_TABLE_NAME IN ('shipment_cost_allocations','shipment_cost_payables','shipment_cost_settlements','shipment_cost_events') THEN
    RAISE EXCEPTION 'Shipment cost financial history is immutable; use a controlled reversal and replacement' USING ERRCODE='55000';
  END IF;
  IF TG_TABLE_NAME='shipment_cost_lines' AND OLD.posting_status<>'unposted' THEN
    RAISE EXCEPTION 'Posted shipment cost lines are immutable; use a controlled reversal and replacement' USING ERRCODE='55000';
  END IF;
  RETURN CASE WHEN TG_OP='DELETE' THEN OLD ELSE NEW END;
END;
$function$;

DROP TRIGGER IF EXISTS transport_carrier_profiles_company_guard ON public.transport_carrier_profiles;
CREATE TRIGGER transport_carrier_profiles_company_guard BEFORE INSERT OR UPDATE ON public.transport_carrier_profiles
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS trip_cargo_company_guard ON public.trip_cargo;
CREATE TRIGGER trip_cargo_company_guard BEFORE INSERT OR UPDATE ON public.trip_cargo
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS stage_cargo_company_guard ON public.stage_cargo;
CREATE TRIGGER stage_cargo_company_guard BEFORE INSERT OR UPDATE ON public.stage_cargo
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_lines_company_guard ON public.shipment_cost_lines;
CREATE TRIGGER shipment_cost_lines_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_lines
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_allocations_company_guard ON public.shipment_cost_allocations;
CREATE TRIGGER shipment_cost_allocations_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_allocations
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_payables_company_guard ON public.shipment_cost_payables;
CREATE TRIGGER shipment_cost_payables_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_payables
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_settlements_company_guard ON public.shipment_cost_settlements;
CREATE TRIGGER shipment_cost_settlements_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_settlements
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();

DROP TRIGGER IF EXISTS shipment_cost_allocations_immutable ON public.shipment_cost_allocations;
CREATE TRIGGER shipment_cost_allocations_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_allocations
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_payables_immutable ON public.shipment_cost_payables;
CREATE TRIGGER shipment_cost_payables_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_payables
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_settlements_immutable ON public.shipment_cost_settlements;
CREATE TRIGGER shipment_cost_settlements_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_settlements
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_events_immutable ON public.shipment_cost_events;
CREATE TRIGGER shipment_cost_events_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_events
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_lines_posted_immutable ON public.shipment_cost_lines;
CREATE TRIGGER shipment_cost_lines_posted_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_lines
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();

CREATE INDEX IF NOT EXISTS transport_trips_company_status_idx ON public.transport_trips(company_id,status,created_at DESC);
CREATE INDEX IF NOT EXISTS trip_cargo_company_purchase_idx ON public.trip_cargo(company_id,purchase_id);
CREATE INDEX IF NOT EXISTS transport_stages_company_trip_idx ON public.transport_stages(company_id,trip_id,stage_no);
CREATE INDEX IF NOT EXISTS stage_cargo_company_stage_idx ON public.stage_cargo(company_id,stage_id);
CREATE INDEX IF NOT EXISTS shipment_cost_lines_company_trip_idx ON public.shipment_cost_lines(company_id,trip_id,created_at DESC);
CREATE INDEX IF NOT EXISTS shipment_cost_lines_company_payee_idx ON public.shipment_cost_lines(company_id,payee_contact_id);
CREATE INDEX IF NOT EXISTS shipment_cost_allocations_company_purchase_idx ON public.shipment_cost_allocations(company_id,purchase_id);
CREATE INDEX IF NOT EXISTS shipment_cost_payables_company_payee_idx ON public.shipment_cost_payables(company_id,payee_contact_id,status);
CREATE INDEX IF NOT EXISTS shipment_cost_settlements_company_payable_idx ON public.shipment_cost_settlements(company_id,payable_id,settlement_date);

DO $rls$
DECLARE
  v_table text;
BEGIN
  FOREACH v_table IN ARRAY ARRAY[
    'transport_carrier_profiles','transport_trips','trip_cargo','transport_stages',
    'stage_cargo','shipment_cost_lines','shipment_cost_allocations',
    'shipment_cost_payables','shipment_cost_settlements','shipment_cost_events'
  ] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY',v_table);
    EXECUTE format('REVOKE ALL ON TABLE public.%I FROM PUBLIC, anon, authenticated, service_role',v_table);
    EXECUTE format('GRANT SELECT ON TABLE public.%I TO authenticated',v_table);
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I',v_table||'_company_read',v_table);
    IF v_table IN ('shipment_cost_payables','shipment_cost_settlements') THEN
      EXECUTE format(
        'CREATE POLICY %I ON public.%I FOR SELECT TO authenticated USING (company_id=public.current_company_id() AND public.fn_has_manual_permission(ARRAY[''ap'']))',
        v_table||'_company_read',v_table
      );
    ELSE
      EXECUTE format(
        'CREATE POLICY %I ON public.%I FOR SELECT TO authenticated USING (company_id=public.current_company_id() AND (public.fn_has_manual_permission(ARRAY[''shipments'']) OR public.fn_has_manual_permission(ARRAY[''ap''])))',
        v_table||'_company_read',v_table
      );
    END IF;
  END LOOP;
END;
$rls$;

REVOKE ALL ON FUNCTION public.fn_validate_shipment_cost_foundation_links() FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.fn_guard_shipment_cost_foundation_immutable() FROM PUBLIC,anon,authenticated,service_role;

NOTIFY pgrst,'reload schema';
COMMIT;
)
);

CREATE TABLE IF NOT EXISTS public.shipment_cost_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  cost_line_id uuid NOT NULL,
  event_type text NOT NULL,
  actor_profile_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  reason text,
  before_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,
  after_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,
  evidence_sha256 text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_cost_events_cost_fk FOREIGN KEY(company_id,cost_line_id)
    REFERENCES public.shipment_cost_lines(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_events_hash_check CHECK (
    evidence_sha256 IS NULL OR evidence_sha256 ~ '^[0-9a-f]{64}$'
  )
);

-- Enforce tenant and parent consistency for legacy entities which do not yet
-- expose composite company-scoped foreign keys. These checks are DB-boundary guards.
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
BEGIN
  IF TG_TABLE_NAME='shipment_cost_events' THEN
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
  IF TG_TABLE_NAME='transport_carrier_profiles' THEN
    SELECT lower(c.contact_type) INTO v_contact_type
    FROM public.contacts c
    WHERE c.id=NEW.contact_id AND c.company_id=v_company AND NOT coalesce(c.is_deleted,false);
    IF v_contact_type IS DISTINCT FROM 'supplier' THEN
      RAISE EXCEPTION 'Carrier contact must be an active supplier in the same company' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='trip_cargo' THEN
    SELECT p.company_id, pr.unit, pi.purchase_id, pi.product_id
      INTO v_purchase_id, v_product_unit, v_stage_trip_id, v_product_id
    FROM public.purchases p
    JOIN public.products pr ON pr.id=NEW.product_id AND pr.company_id=v_company
    LEFT JOIN public.purchase_items pi ON pi.id=NEW.purchase_line_id
    WHERE p.id=NEW.purchase_id AND p.company_id=v_company
      AND (NEW.purchase_line_id IS NULL OR (pi.purchase_id=NEW.purchase_id AND pi.product_id=NEW.product_id))
      AND NOT coalesce(pr.is_deleted,false);
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Trip cargo Purchase, Purchase line and Product must belong to the same company and match' USING ERRCODE='42501';
    END IF;
    IF NEW.purchase_unit_snapshot IS DISTINCT FROM v_product_unit
       OR NEW.stock_unit_snapshot IS DISTINCT FROM v_product_unit THEN
      RAISE EXCEPTION 'Purchase and Stock units must match exactly until an approved unit-conversion foundation exists' USING ERRCODE='22023';
    END IF;
  ELSIF TG_TABLE_NAME='stage_cargo' THEN
    SELECT s.trip_id INTO v_trip_id FROM public.transport_stages s
    WHERE s.id=NEW.stage_id AND s.company_id=v_company;
    SELECT c.trip_id INTO v_stage_trip_id FROM public.trip_cargo c
    WHERE c.id=NEW.trip_cargo_id AND c.company_id=v_company;
    IF v_trip_id IS NULL OR v_stage_trip_id IS NULL OR v_trip_id IS DISTINCT FROM v_stage_trip_id THEN
      RAISE EXCEPTION 'Stage Cargo must reference a Stage and Cargo from the same Trip and company' USING ERRCODE='42501';
    END IF;
    IF NEW.planned_qty > (SELECT c.planned_qty FROM public.trip_cargo c WHERE c.id=NEW.trip_cargo_id AND c.company_id=v_company) THEN
      RAISE EXCEPTION 'Stage cargo quantity cannot exceed the Trip Cargo planned quantity' USING ERRCODE='22023';
    END IF;
  ELSIF TG_TABLE_NAME='shipment_cost_lines' THEN
    SELECT t.id INTO v_trip_id FROM public.transport_trips t
    WHERE t.id=NEW.trip_id AND t.company_id=v_company;
    IF v_trip_id IS NULL THEN
      RAISE EXCEPTION 'Shipment cost Trip is not in the active company' USING ERRCODE='42501';
    END IF;
    IF NEW.stage_id IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.transport_stages s
      WHERE s.id=NEW.stage_id AND s.company_id=v_company AND s.trip_id=NEW.trip_id
    ) THEN
      RAISE EXCEPTION 'Shipment cost Stage must belong to the selected Trip and company' USING ERRCODE='42501';
    END IF;
    IF NEW.payee_contact_id IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.contacts c WHERE c.id=NEW.payee_contact_id
        AND c.company_id=v_company AND lower(c.contact_type)='supplier'
        AND NOT coalesce(c.is_deleted,false)
    ) THEN
      RAISE EXCEPTION 'Shipment cost payee must be an active supplier in the same company' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='shipment_cost_allocations' THEN
    SELECT c.purchase_id,c.trip_id INTO v_purchase_id,v_trip_id
    FROM public.trip_cargo c WHERE c.id=NEW.trip_cargo_id AND c.company_id=v_company;
    IF v_purchase_id IS NULL OR v_purchase_id IS DISTINCT FROM NEW.purchase_id THEN
      RAISE EXCEPTION 'Cost allocation Purchase must match its Trip Cargo' USING ERRCODE='42501';
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM public.shipment_cost_lines l
      WHERE l.id=NEW.cost_line_id AND l.company_id=v_company AND l.trip_id=v_trip_id
    ) THEN
      RAISE EXCEPTION 'Cost allocation Cargo and Cost Line must belong to the same Trip and company' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='shipment_cost_payables' THEN
    IF NOT EXISTS (
      SELECT 1 FROM public.shipment_cost_lines l
      JOIN public.contacts c ON c.id=NEW.payee_contact_id
      WHERE l.id=NEW.cost_line_id AND l.company_id=v_company
        AND l.payee_contact_id=NEW.payee_contact_id
        AND l.currency_code=NEW.currency_code
        AND l.amount=NEW.recognized_amount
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

CREATE OR REPLACE FUNCTION public.fn_guard_shipment_cost_foundation_immutable()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
BEGIN
  IF TG_TABLE_NAME IN ('shipment_cost_allocations','shipment_cost_payables','shipment_cost_settlements','shipment_cost_events') THEN
    RAISE EXCEPTION 'Shipment cost financial history is immutable; use a controlled reversal and replacement' USING ERRCODE='55000';
  END IF;
  IF TG_TABLE_NAME='shipment_cost_lines' AND OLD.posting_status<>'unposted' THEN
    RAISE EXCEPTION 'Posted shipment cost lines are immutable; use a controlled reversal and replacement' USING ERRCODE='55000';
  END IF;
  RETURN CASE WHEN TG_OP='DELETE' THEN OLD ELSE NEW END;
END;
$function$;

DROP TRIGGER IF EXISTS transport_trips_company_guard ON public.transport_trips;
CREATE TRIGGER transport_trips_company_guard BEFORE INSERT OR UPDATE ON public.transport_trips
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS transport_stages_company_guard ON public.transport_stages;
CREATE TRIGGER transport_stages_company_guard BEFORE INSERT OR UPDATE ON public.transport_stages
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_events_company_guard ON public.shipment_cost_events;
CREATE TRIGGER shipment_cost_events_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_events
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS transport_carrier_profiles_company_guard ON public.transport_carrier_profiles;
CREATE TRIGGER transport_carrier_profiles_company_guard BEFORE INSERT OR UPDATE ON public.transport_carrier_profiles
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS trip_cargo_company_guard ON public.trip_cargo;
CREATE TRIGGER trip_cargo_company_guard BEFORE INSERT OR UPDATE ON public.trip_cargo
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS stage_cargo_company_guard ON public.stage_cargo;
CREATE TRIGGER stage_cargo_company_guard BEFORE INSERT OR UPDATE ON public.stage_cargo
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_lines_company_guard ON public.shipment_cost_lines;
CREATE TRIGGER shipment_cost_lines_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_lines
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_allocations_company_guard ON public.shipment_cost_allocations;
CREATE TRIGGER shipment_cost_allocations_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_allocations
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_payables_company_guard ON public.shipment_cost_payables;
CREATE TRIGGER shipment_cost_payables_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_payables
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_settlements_company_guard ON public.shipment_cost_settlements;
CREATE TRIGGER shipment_cost_settlements_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_settlements
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();

DROP TRIGGER IF EXISTS shipment_cost_allocations_immutable ON public.shipment_cost_allocations;
CREATE TRIGGER shipment_cost_allocations_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_allocations
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_payables_immutable ON public.shipment_cost_payables;
CREATE TRIGGER shipment_cost_payables_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_payables
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_settlements_immutable ON public.shipment_cost_settlements;
CREATE TRIGGER shipment_cost_settlements_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_settlements
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_events_immutable ON public.shipment_cost_events;
CREATE TRIGGER shipment_cost_events_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_events
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_lines_posted_immutable ON public.shipment_cost_lines;
CREATE TRIGGER shipment_cost_lines_posted_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_lines
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();

CREATE INDEX IF NOT EXISTS transport_trips_company_status_idx ON public.transport_trips(company_id,status,created_at DESC);
CREATE INDEX IF NOT EXISTS trip_cargo_company_purchase_idx ON public.trip_cargo(company_id,purchase_id);
CREATE INDEX IF NOT EXISTS transport_stages_company_trip_idx ON public.transport_stages(company_id,trip_id,stage_no);
CREATE INDEX IF NOT EXISTS stage_cargo_company_stage_idx ON public.stage_cargo(company_id,stage_id);
CREATE INDEX IF NOT EXISTS shipment_cost_lines_company_trip_idx ON public.shipment_cost_lines(company_id,trip_id,created_at DESC);
CREATE INDEX IF NOT EXISTS shipment_cost_lines_company_payee_idx ON public.shipment_cost_lines(company_id,payee_contact_id);
CREATE INDEX IF NOT EXISTS shipment_cost_allocations_company_purchase_idx ON public.shipment_cost_allocations(company_id,purchase_id);
CREATE INDEX IF NOT EXISTS shipment_cost_payables_company_payee_idx ON public.shipment_cost_payables(company_id,payee_contact_id,status);
CREATE INDEX IF NOT EXISTS shipment_cost_settlements_company_payable_idx ON public.shipment_cost_settlements(company_id,payable_id,settlement_date);

DO $rls$
DECLARE
  v_table text;
BEGIN
  FOREACH v_table IN ARRAY ARRAY[
    'transport_carrier_profiles','transport_trips','trip_cargo','transport_stages',
    'stage_cargo','shipment_cost_lines','shipment_cost_allocations',
    'shipment_cost_payables','shipment_cost_settlements','shipment_cost_events'
  ] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY',v_table);
    EXECUTE format('REVOKE ALL ON TABLE public.%I FROM PUBLIC, anon, authenticated, service_role',v_table);
    EXECUTE format('GRANT SELECT ON TABLE public.%I TO authenticated',v_table);
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I',v_table||'_company_read',v_table);
    IF v_table IN ('shipment_cost_payables','shipment_cost_settlements') THEN
      EXECUTE format(
        'CREATE POLICY %I ON public.%I FOR SELECT TO authenticated USING (company_id=public.current_company_id() AND public.fn_has_manual_permission(ARRAY[''ap'']))',
        v_table||'_company_read',v_table
      );
    ELSE
      EXECUTE format(
        'CREATE POLICY %I ON public.%I FOR SELECT TO authenticated USING (company_id=public.current_company_id() AND (public.fn_has_manual_permission(ARRAY[''shipments'']) OR public.fn_has_manual_permission(ARRAY[''ap''])))',
        v_table||'_company_read',v_table
      );
    END IF;
  END LOOP;
END;
$rls$;

REVOKE ALL ON FUNCTION public.fn_validate_shipment_cost_foundation_links() FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.fn_guard_shipment_cost_foundation_immutable() FROM PUBLIC,anon,authenticated,service_role;

NOTIFY pgrst,'reload schema';
COMMIT;

      AND fx_rate > 0 AND fx_rate::text NOT IN ('NaN','Infinity','-Infinity')
      AND functional_amount > 0 AND functional_amount::text NOT IN ('NaN','Infinity','-Infinity'))
  ),
  CONSTRAINT shipment_cost_lines_evidence_hash_check CHECK (
    evidence_sha256 IS NULL OR evidence_sha256 ~ '^[0-9a-f]{64}$'
  )
);

CREATE TABLE IF NOT EXISTS public.shipment_cost_allocations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  cost_line_id uuid NOT NULL,
  trip_cargo_id uuid NOT NULL,
  purchase_id uuid NOT NULL REFERENCES public.purchases(id) ON DELETE RESTRICT,
  allocated_amount numeric(20,6) NOT NULL,
  allocation_basis text NOT NULL
    CHECK (allocation_basis IN ('direct','manual','quantity','weight','volume','value')),
  basis_quantity numeric(20,6),
  basis_unit text,
  basis_value numeric(20,6),
  rounding_adjustment numeric(20,6) NOT NULL DEFAULT 0,
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_cost_allocations_company_id_id_key UNIQUE(company_id,id),
  CONSTRAINT shipment_cost_allocations_cost_fk FOREIGN KEY(company_id,cost_line_id)
    REFERENCES public.shipment_cost_lines(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_allocations_cargo_fk FOREIGN KEY(company_id,trip_cargo_id)
    REFERENCES public.trip_cargo(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_allocations_amount_check CHECK (
    allocated_amount > 0 AND allocated_amount::text NOT IN ('NaN','Infinity','-Infinity')
    AND rounding_adjustment::text NOT IN ('NaN','Infinity','-Infinity')
  ),
  CONSTRAINT shipment_cost_allocations_basis_check CHECK (
    (allocation_basis IN ('direct','manual') AND basis_quantity IS NULL AND basis_value IS NULL)
    OR (allocation_basis='quantity' AND basis_quantity > 0 AND basis_unit IS NOT NULL)
    OR (allocation_basis IN ('weight','volume') AND basis_quantity > 0 AND basis_unit IS NOT NULL)
    OR (allocation_basis='value' AND basis_value > 0)
  )
);

CREATE TABLE IF NOT EXISTS public.shipment_cost_payables (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  cost_line_id uuid NOT NULL,
  payee_contact_id uuid NOT NULL REFERENCES public.contacts(id) ON DELETE RESTRICT,
  currency_code text NOT NULL,
  recognized_amount numeric(20,6) NOT NULL,
  ledger_entry_group_id uuid,
  recognized_at timestamptz,
  status text NOT NULL DEFAULT 'open'
    CHECK (status IN ('open','partially_paid','paid','on_hold','reversed')),
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_cost_payables_company_id_id_key UNIQUE(company_id,id),
  CONSTRAINT shipment_cost_payables_cost_key UNIQUE(company_id,cost_line_id),
  CONSTRAINT shipment_cost_payables_cost_fk FOREIGN KEY(company_id,cost_line_id)
    REFERENCES public.shipment_cost_lines(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_payables_amount_check CHECK (
    recognized_amount > 0 AND recognized_amount::text NOT IN ('NaN','Infinity','-Infinity')
  ),
  CONSTRAINT shipment_cost_payables_currency_check CHECK (currency_code ~ '^[A-Z]{3}$'),
  CONSTRAINT shipment_cost_payables_recognition_check CHECK (
    (ledger_entry_group_id IS NULL AND recognized_at IS NULL)
    OR (ledger_entry_group_id IS NOT NULL AND recognized_at IS NOT NULL)
  )
);

CREATE TABLE IF NOT EXISTS public.shipment_cost_settlements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  payable_id uuid NOT NULL,
  settlement_date date NOT NULL,
  amount numeric(20,6) NOT NULL,
  payment_method text NOT NULL CHECK (payment_method IN ('cash','bank')),
  bank_account_id uuid REFERENCES public.bank_accounts(id) ON DELETE RESTRICT,
  ledger_entry_group_id uuid,
  idempotency_key text NOT NULL,
  request_hash text NOT NULL,
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_cost_settlements_company_id_id_key UNIQUE(company_id,id),
  CONSTRAINT shipment_cost_settlements_payable_fk FOREIGN KEY(company_id,payable_id)
    REFERENCES public.shipment_cost_payables(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_settlements_request_key UNIQUE(company_id,idempotency_key),
  CONSTRAINT shipment_cost_settlements_amount_check CHECK (
    amount > 0 AND amount::text NOT IN ('NaN','Infinity','-Infinity')
  ),
  CONSTRAINT shipment_cost_settlements_bank_check CHECK (
    (payment_method='cash' AND bank_account_id IS NULL)
    OR (payment_method='bank' AND bank_account_id IS NOT NULL)
  ),
  CONSTRAINT shipment_cost_settlements_request_hash_check CHECK (length(trim(request_hash)) BETWEEN 1 AND 128)
);

CREATE TABLE IF NOT EXISTS public.shipment_cost_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  cost_line_id uuid NOT NULL,
  event_type text NOT NULL,
  actor_profile_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  reason text,
  before_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,
  after_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,
  evidence_sha256 text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shipment_cost_events_cost_fk FOREIGN KEY(company_id,cost_line_id)
    REFERENCES public.shipment_cost_lines(company_id,id) ON DELETE RESTRICT,
  CONSTRAINT shipment_cost_events_hash_check CHECK (
    evidence_sha256 IS NULL OR evidence_sha256 ~ '^[0-9a-f]{64}$'
  )
);

-- Enforce tenant and parent consistency for legacy entities which do not yet
-- expose composite company-scoped foreign keys. These checks are DB-boundary guards.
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
BEGIN
  IF TG_TABLE_NAME='transport_carrier_profiles' THEN
    SELECT lower(c.contact_type) INTO v_contact_type
    FROM public.contacts c
    WHERE c.id=NEW.contact_id AND c.company_id=v_company AND NOT coalesce(c.is_deleted,false);
    IF v_contact_type IS DISTINCT FROM 'supplier' THEN
      RAISE EXCEPTION 'Carrier contact must be an active supplier in the same company' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='trip_cargo' THEN
    SELECT p.company_id, pr.unit, pi.purchase_id, pi.product_id
      INTO v_purchase_id, v_product_unit, v_stage_trip_id, v_product_id
    FROM public.purchases p
    JOIN public.products pr ON pr.id=NEW.product_id AND pr.company_id=v_company
    LEFT JOIN public.purchase_items pi ON pi.id=NEW.purchase_line_id
    WHERE p.id=NEW.purchase_id AND p.company_id=v_company
      AND (NEW.purchase_line_id IS NULL OR (pi.purchase_id=NEW.purchase_id AND pi.product_id=NEW.product_id))
      AND NOT coalesce(pr.is_deleted,false);
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Trip cargo Purchase, Purchase line and Product must belong to the same company and match' USING ERRCODE='42501';
    END IF;
    IF NEW.purchase_unit_snapshot IS DISTINCT FROM v_product_unit
       OR NEW.stock_unit_snapshot IS DISTINCT FROM v_product_unit THEN
      RAISE EXCEPTION 'Purchase and Stock units must match exactly until an approved unit-conversion foundation exists' USING ERRCODE='22023';
    END IF;
  ELSIF TG_TABLE_NAME='stage_cargo' THEN
    SELECT s.trip_id INTO v_trip_id FROM public.transport_stages s
    WHERE s.id=NEW.stage_id AND s.company_id=v_company;
    SELECT c.trip_id INTO v_stage_trip_id FROM public.trip_cargo c
    WHERE c.id=NEW.trip_cargo_id AND c.company_id=v_company;
    IF v_trip_id IS NULL OR v_stage_trip_id IS NULL OR v_trip_id IS DISTINCT FROM v_stage_trip_id THEN
      RAISE EXCEPTION 'Stage Cargo must reference a Stage and Cargo from the same Trip and company' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='shipment_cost_lines' THEN
    SELECT t.id INTO v_trip_id FROM public.transport_trips t
    WHERE t.id=NEW.trip_id AND t.company_id=v_company;
    IF v_trip_id IS NULL THEN
      RAISE EXCEPTION 'Shipment cost Trip is not in the active company' USING ERRCODE='42501';
    END IF;
    IF NEW.stage_id IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.transport_stages s
      WHERE s.id=NEW.stage_id AND s.company_id=v_company AND s.trip_id=NEW.trip_id
    ) THEN
      RAISE EXCEPTION 'Shipment cost Stage must belong to the selected Trip and company' USING ERRCODE='42501';
    END IF;
    IF NEW.payee_contact_id IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.contacts c WHERE c.id=NEW.payee_contact_id
        AND c.company_id=v_company AND lower(c.contact_type)='supplier'
        AND NOT coalesce(c.is_deleted,false)
    ) THEN
      RAISE EXCEPTION 'Shipment cost payee must be an active supplier in the same company' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='shipment_cost_allocations' THEN
    SELECT c.purchase_id,c.trip_id INTO v_purchase_id,v_trip_id
    FROM public.trip_cargo c WHERE c.id=NEW.trip_cargo_id AND c.company_id=v_company;
    IF v_purchase_id IS NULL OR v_purchase_id IS DISTINCT FROM NEW.purchase_id THEN
      RAISE EXCEPTION 'Cost allocation Purchase must match its Trip Cargo' USING ERRCODE='42501';
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM public.shipment_cost_lines l
      WHERE l.id=NEW.cost_line_id AND l.company_id=v_company AND l.trip_id=v_trip_id
    ) THEN
      RAISE EXCEPTION 'Cost allocation Cargo and Cost Line must belong to the same Trip and company' USING ERRCODE='42501';
    END IF;
  ELSIF TG_TABLE_NAME='shipment_cost_payables' THEN
    IF NOT EXISTS (
      SELECT 1 FROM public.shipment_cost_lines l
      JOIN public.contacts c ON c.id=NEW.payee_contact_id
      WHERE l.id=NEW.cost_line_id AND l.company_id=v_company
        AND l.payee_contact_id=NEW.payee_contact_id
        AND l.currency_code=NEW.currency_code
        AND l.amount=NEW.recognized_amount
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

CREATE OR REPLACE FUNCTION public.fn_guard_shipment_cost_foundation_immutable()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
BEGIN
  IF TG_TABLE_NAME IN ('shipment_cost_allocations','shipment_cost_payables','shipment_cost_settlements','shipment_cost_events') THEN
    RAISE EXCEPTION 'Shipment cost financial history is immutable; use a controlled reversal and replacement' USING ERRCODE='55000';
  END IF;
  IF TG_TABLE_NAME='shipment_cost_lines' AND OLD.posting_status<>'unposted' THEN
    RAISE EXCEPTION 'Posted shipment cost lines are immutable; use a controlled reversal and replacement' USING ERRCODE='55000';
  END IF;
  RETURN CASE WHEN TG_OP='DELETE' THEN OLD ELSE NEW END;
END;
$function$;

DROP TRIGGER IF EXISTS transport_carrier_profiles_company_guard ON public.transport_carrier_profiles;
CREATE TRIGGER transport_carrier_profiles_company_guard BEFORE INSERT OR UPDATE ON public.transport_carrier_profiles
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS trip_cargo_company_guard ON public.trip_cargo;
CREATE TRIGGER trip_cargo_company_guard BEFORE INSERT OR UPDATE ON public.trip_cargo
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS stage_cargo_company_guard ON public.stage_cargo;
CREATE TRIGGER stage_cargo_company_guard BEFORE INSERT OR UPDATE ON public.stage_cargo
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_lines_company_guard ON public.shipment_cost_lines;
CREATE TRIGGER shipment_cost_lines_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_lines
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_allocations_company_guard ON public.shipment_cost_allocations;
CREATE TRIGGER shipment_cost_allocations_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_allocations
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_payables_company_guard ON public.shipment_cost_payables;
CREATE TRIGGER shipment_cost_payables_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_payables
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();
DROP TRIGGER IF EXISTS shipment_cost_settlements_company_guard ON public.shipment_cost_settlements;
CREATE TRIGGER shipment_cost_settlements_company_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_settlements
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_shipment_cost_foundation_links();

DROP TRIGGER IF EXISTS shipment_cost_allocations_immutable ON public.shipment_cost_allocations;
CREATE TRIGGER shipment_cost_allocations_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_allocations
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_payables_immutable ON public.shipment_cost_payables;
CREATE TRIGGER shipment_cost_payables_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_payables
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_settlements_immutable ON public.shipment_cost_settlements;
CREATE TRIGGER shipment_cost_settlements_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_settlements
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_events_immutable ON public.shipment_cost_events;
CREATE TRIGGER shipment_cost_events_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_events
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();
DROP TRIGGER IF EXISTS shipment_cost_lines_posted_immutable ON public.shipment_cost_lines;
CREATE TRIGGER shipment_cost_lines_posted_immutable BEFORE UPDATE OR DELETE ON public.shipment_cost_lines
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_foundation_immutable();

CREATE INDEX IF NOT EXISTS transport_trips_company_status_idx ON public.transport_trips(company_id,status,created_at DESC);
CREATE INDEX IF NOT EXISTS trip_cargo_company_purchase_idx ON public.trip_cargo(company_id,purchase_id);
CREATE INDEX IF NOT EXISTS transport_stages_company_trip_idx ON public.transport_stages(company_id,trip_id,stage_no);
CREATE INDEX IF NOT EXISTS stage_cargo_company_stage_idx ON public.stage_cargo(company_id,stage_id);
CREATE INDEX IF NOT EXISTS shipment_cost_lines_company_trip_idx ON public.shipment_cost_lines(company_id,trip_id,created_at DESC);
CREATE INDEX IF NOT EXISTS shipment_cost_lines_company_payee_idx ON public.shipment_cost_lines(company_id,payee_contact_id);
CREATE INDEX IF NOT EXISTS shipment_cost_allocations_company_purchase_idx ON public.shipment_cost_allocations(company_id,purchase_id);
CREATE INDEX IF NOT EXISTS shipment_cost_payables_company_payee_idx ON public.shipment_cost_payables(company_id,payee_contact_id,status);
CREATE INDEX IF NOT EXISTS shipment_cost_settlements_company_payable_idx ON public.shipment_cost_settlements(company_id,payable_id,settlement_date);

DO $rls$
DECLARE
  v_table text;
BEGIN
  FOREACH v_table IN ARRAY ARRAY[
    'transport_carrier_profiles','transport_trips','trip_cargo','transport_stages',
    'stage_cargo','shipment_cost_lines','shipment_cost_allocations',
    'shipment_cost_payables','shipment_cost_settlements','shipment_cost_events'
  ] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY',v_table);
    EXECUTE format('REVOKE ALL ON TABLE public.%I FROM PUBLIC, anon, authenticated, service_role',v_table);
    EXECUTE format('GRANT SELECT ON TABLE public.%I TO authenticated',v_table);
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I',v_table||'_company_read',v_table);
    IF v_table IN ('shipment_cost_payables','shipment_cost_settlements') THEN
      EXECUTE format(
        'CREATE POLICY %I ON public.%I FOR SELECT TO authenticated USING (company_id=public.current_company_id() AND public.fn_has_manual_permission(ARRAY[''ap'']))',
        v_table||'_company_read',v_table
      );
    ELSE
      EXECUTE format(
        'CREATE POLICY %I ON public.%I FOR SELECT TO authenticated USING (company_id=public.current_company_id() AND (public.fn_has_manual_permission(ARRAY[''shipments'']) OR public.fn_has_manual_permission(ARRAY[''ap''])))',
        v_table||'_company_read',v_table
      );
    END IF;
  END LOOP;
END;
$rls$;

REVOKE ALL ON FUNCTION public.fn_validate_shipment_cost_foundation_links() FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.fn_guard_shipment_cost_foundation_immutable() FROM PUBLIC,anon,authenticated,service_role;

NOTIFY pgrst,'reload schema';
COMMIT;
