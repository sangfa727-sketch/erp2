-- Controlled operational lifecycle for the additive Trip / Cargo / Stage model.
-- Logistics only: no expense, AP, ledger, bank, inventory or GRN side effects.
BEGIN;

DO $preflight$
BEGIN
  IF to_regclass('public.transport_trips') IS NULL
     OR to_regclass('public.trip_cargo') IS NULL
     OR to_regclass('public.transport_stages') IS NULL
     OR to_regclass('public.stage_cargo') IS NULL
     OR to_regclass('public.transport_trip_events') IS NULL
     OR to_regclass('public.shipment_cost_lines') IS NULL
     OR to_regprocedure('public.current_company_id()') IS NULL
     OR to_regprocedure('public.fn_has_manual_permission(text[])') IS NULL
     OR to_regprocedure('auth.uid()') IS NULL
     OR to_regprocedure('extensions.digest(bytea,text)') IS NULL THEN
    RAISE EXCEPTION 'Shipment operational RPC prerequisites are missing; apply the Trip / Cargo / Stage foundation first';
  END IF;
END;
$preflight$;

CREATE TABLE IF NOT EXISTS public.transport_trip_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  request_type text NOT NULL,
  idempotency_key text NOT NULL,
  request_hash text NOT NULL,
  response jsonb NOT NULL,
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT transport_trip_requests_company_request_key
    UNIQUE(company_id,request_type,idempotency_key),
  CONSTRAINT transport_trip_requests_key_check
    CHECK (length(trim(idempotency_key)) BETWEEN 8 AND 128),
  CONSTRAINT transport_trip_requests_hash_check
    CHECK (request_hash ~ '^[0-9a-f]{64}$')
);

ALTER TABLE public.transport_trip_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.transport_trip_requests FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.fn_transport_trip_request_immutable()
RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,public,pg_temp
AS $fn$
BEGIN
  RAISE EXCEPTION 'Transport request idempotency records are immutable'
    USING ERRCODE='55000';
END;
$fn$;
DROP TRIGGER IF EXISTS transport_trip_requests_immutable ON public.transport_trip_requests;
CREATE TRIGGER transport_trip_requests_immutable
BEFORE UPDATE OR DELETE ON public.transport_trip_requests
FOR EACH ROW EXECUTE FUNCTION public.fn_transport_trip_request_immutable();

CREATE OR REPLACE FUNCTION public.fn_transport_validate_request_actor()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.id=NEW.created_by AND p.company_id=NEW.company_id
  ) THEN
    RAISE EXCEPTION 'Transport request actor must belong to the same company'
      USING ERRCODE='42501';
  END IF;
  RETURN NEW;
END;
$fn$;
DROP TRIGGER IF EXISTS transport_trip_requests_actor_guard ON public.transport_trip_requests;
CREATE TRIGGER transport_trip_requests_actor_guard
BEFORE INSERT ON public.transport_trip_requests
FOR EACH ROW EXECUTE FUNCTION public.fn_transport_validate_request_actor();

CREATE OR REPLACE FUNCTION public.fn_transport_assert_access()
RETURNS TABLE(company_id uuid, user_id uuid)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
DECLARE
  v_company uuid := public.current_company_id();
  v_user uuid := auth.uid();
BEGIN
  IF v_company IS NULL OR v_user IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM public.profiles p
       WHERE p.id=v_user AND p.company_id=v_company
     )
     OR NOT public.fn_has_manual_permission(ARRAY['shipments']) THEN
    RAISE EXCEPTION 'Shipment permission denied' USING ERRCODE='42501';
  END IF;
  RETURN QUERY SELECT v_company,v_user;
END;
$fn$;

CREATE OR REPLACE FUNCTION public.fn_transport_request_replay(
  p_company_id uuid,p_request_type text,p_idempotency_key text,p_payload jsonb
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
DECLARE
  v_hash text := encode(extensions.digest(convert_to(p_payload::text,'UTF8'),'sha256'),'hex');
  v_existing_hash text;
  v_response jsonb;
BEGIN
  IF p_idempotency_key IS NULL OR length(trim(p_idempotency_key)) NOT BETWEEN 8 AND 128 THEN
    RAISE EXCEPTION 'A valid idempotency key is required' USING ERRCODE='22023';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(
    p_company_id::text||':transport:'||p_request_type||':'||trim(p_idempotency_key),0
  ));
  SELECT r.request_hash,r.response INTO v_existing_hash,v_response
  FROM public.transport_trip_requests r
  WHERE r.company_id=p_company_id AND r.request_type=p_request_type
    AND r.idempotency_key=trim(p_idempotency_key);
  IF FOUND THEN
    IF v_existing_hash<>v_hash THEN
      RAISE EXCEPTION 'Idempotency key was already used with a different request'
        USING ERRCODE='22023';
    END IF;
    RETURN v_response || jsonb_build_object('idempotent_replay',true);
  END IF;
  RETURN NULL;
END;
$fn$;

CREATE OR REPLACE FUNCTION public.fn_transport_store_request(
  p_company_id uuid,p_user_id uuid,p_request_type text,p_idempotency_key text,
  p_payload jsonb,p_response jsonb
)
RETURNS void
LANGUAGE sql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
  INSERT INTO public.transport_trip_requests(
    company_id,request_type,idempotency_key,request_hash,response,created_by
  )
  VALUES(
    p_company_id,p_request_type,trim(p_idempotency_key),
    encode(extensions.digest(convert_to(p_payload::text,'UTF8'),'sha256'),'hex'),
    p_response,p_user_id
  );
$fn$;

CREATE OR REPLACE FUNCTION public.rpc_create_transport_trip_v1(
  p_trip_reference text,p_planned_start_at timestamptz,p_notes text,p_idempotency_key text
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
DECLARE
  v_company uuid; v_user uuid; v_replay jsonb; v_payload jsonb;
  v_trip public.transport_trips%ROWTYPE; v_response jsonb;
BEGIN
  SELECT a.company_id,a.user_id INTO v_company,v_user FROM public.fn_transport_assert_access() a;
  IF p_trip_reference IS NULL OR length(trim(p_trip_reference)) NOT BETWEEN 1 AND 80
     OR length(coalesce(p_notes,''))>4000 THEN
    RAISE EXCEPTION 'Invalid Trip reference or notes' USING ERRCODE='22023';
  END IF;
  v_payload:=jsonb_build_object('trip_reference',trim(p_trip_reference),
    'planned_start_at',p_planned_start_at,'notes',p_notes);
  v_replay:=public.fn_transport_request_replay(v_company,'create_trip',p_idempotency_key,v_payload);
  IF v_replay IS NOT NULL THEN RETURN v_replay; END IF;
  INSERT INTO public.transport_trips(company_id,trip_reference,planned_start_at,notes,created_by)
  VALUES(v_company,trim(p_trip_reference),p_planned_start_at,nullif(trim(coalesce(p_notes,'')),''),v_user)
  RETURNING * INTO v_trip;
  INSERT INTO public.transport_trip_events(company_id,trip_id,event_type,actor_profile_id,after_snapshot)
  VALUES(v_company,v_trip.id,'trip_created',v_user,
    jsonb_build_object('trip_reference',v_trip.trip_reference,'status',v_trip.status));
  v_response:=jsonb_build_object('trip_id',v_trip.id,'trip_reference',v_trip.trip_reference,
    'status',v_trip.status,'idempotent_replay',false);
  PERFORM public.fn_transport_store_request(v_company,v_user,'create_trip',p_idempotency_key,v_payload,v_response);
  RETURN v_response;
END;
$fn$;

CREATE OR REPLACE FUNCTION public.rpc_add_trip_cargo_v1(
  p_trip_id uuid,p_purchase_id uuid,p_purchase_line_id uuid,p_planned_qty numeric,p_idempotency_key text
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
DECLARE
  v_company uuid; v_user uuid; v_replay jsonb; v_payload jsonb;
  v_trip public.transport_trips%ROWTYPE; v_cargo public.trip_cargo%ROWTYPE; v_response jsonb;
BEGIN
  SELECT a.company_id,a.user_id INTO v_company,v_user FROM public.fn_transport_assert_access() a;
  IF p_planned_qty IS NULL OR p_planned_qty<=0
     OR p_planned_qty::text IN ('NaN','Infinity','-Infinity')
     OR p_planned_qty<>trunc(p_planned_qty,6) THEN
    RAISE EXCEPTION 'Cargo quantity must be finite and greater than zero' USING ERRCODE='22023';
  END IF;
  v_payload:=jsonb_build_object('trip_id',p_trip_id,'purchase_id',p_purchase_id,
    'purchase_line_id',p_purchase_line_id,'planned_qty',p_planned_qty);
  v_replay:=public.fn_transport_request_replay(v_company,'add_trip_cargo',p_idempotency_key,v_payload);
  IF v_replay IS NOT NULL THEN RETURN v_replay; END IF;
  SELECT * INTO v_trip FROM public.transport_trips t
  WHERE t.id=p_trip_id AND t.company_id=v_company FOR UPDATE;
  IF NOT FOUND OR v_trip.status<>'draft' THEN
    RAISE EXCEPTION 'Trip is unavailable or no longer accepts Cargo' USING ERRCODE='22023';
  END IF;
  INSERT INTO public.trip_cargo(
    company_id,trip_id,purchase_id,purchase_line_id,product_id,planned_qty,
    purchase_unit_snapshot,stock_unit_snapshot,unit_conversion_factor,created_by
  )
  SELECT v_company,p_trip_id,p.id,pi.id,pi.product_id,p_planned_qty,pr.unit,pr.unit,1,v_user
  FROM public.purchases p
  JOIN public.contacts s ON s.id=p.supplier_id AND s.company_id=v_company
    AND lower(s.contact_type)='supplier' AND NOT coalesce(s.is_deleted,false)
  JOIN public.purchase_items pi ON pi.purchase_id=p.id AND pi.id=p_purchase_line_id
  JOIN public.products pr ON pr.id=pi.product_id AND pr.company_id=v_company
    AND NOT coalesce(pr.is_deleted,false)
  WHERE p.id=p_purchase_id AND p.company_id=v_company
  RETURNING * INTO v_cargo;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Purchase, Supplier, Purchase line and Product must belong to this company'
      USING ERRCODE='42501';
  END IF;
  INSERT INTO public.transport_trip_events(company_id,trip_id,trip_cargo_id,event_type,actor_profile_id,after_snapshot)
  VALUES(v_company,p_trip_id,v_cargo.id,'trip_cargo_added',v_user,
    jsonb_build_object('purchase_id',v_cargo.purchase_id,'purchase_line_id',v_cargo.purchase_line_id,
      'product_id',v_cargo.product_id,'planned_qty',v_cargo.planned_qty,'unit',v_cargo.stock_unit_snapshot));
  v_response:=jsonb_build_object('trip_cargo_id',v_cargo.id,'trip_id',p_trip_id,
    'planned_qty',v_cargo.planned_qty,'unit',v_cargo.stock_unit_snapshot,'idempotent_replay',false);
  PERFORM public.fn_transport_store_request(v_company,v_user,'add_trip_cargo',p_idempotency_key,v_payload,v_response);
  RETURN v_response;
END;
$fn$;

CREATE OR REPLACE FUNCTION public.rpc_add_transport_stage_v1(
  p_trip_id uuid,p_stage_no integer,p_origin text,p_destination text,p_carrier_name_snapshot text,
  p_carrier_profile_id uuid,p_vehicle_number text,p_tracking_number text,
  p_planned_departure_at timestamptz,p_idempotency_key text
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
DECLARE
  v_company uuid; v_user uuid; v_replay jsonb; v_payload jsonb;
  v_trip public.transport_trips%ROWTYPE; v_stage public.transport_stages%ROWTYPE; v_response jsonb;
  v_next integer;
BEGIN
  SELECT a.company_id,a.user_id INTO v_company,v_user FROM public.fn_transport_assert_access() a;
  IF p_stage_no IS NULL OR p_stage_no<=0
     OR length(trim(coalesce(p_origin,''))) NOT BETWEEN 1 AND 160
     OR length(trim(coalesce(p_destination,''))) NOT BETWEEN 1 AND 160
     OR length(trim(coalesce(p_carrier_name_snapshot,''))) NOT BETWEEN 1 AND 160
     OR length(coalesce(p_vehicle_number,''))>80 OR length(coalesce(p_tracking_number,''))>120 THEN
    RAISE EXCEPTION 'Invalid Stage number, route, carrier or tracking details' USING ERRCODE='22023';
  END IF;
  v_payload:=jsonb_build_object('trip_id',p_trip_id,'stage_no',p_stage_no,
    'origin',trim(p_origin),'destination',trim(p_destination),
    'carrier_name_snapshot',trim(p_carrier_name_snapshot),'carrier_profile_id',p_carrier_profile_id,
    'vehicle_number',p_vehicle_number,'tracking_number',p_tracking_number,
    'planned_departure_at',p_planned_departure_at);
  v_replay:=public.fn_transport_request_replay(v_company,'add_stage',p_idempotency_key,v_payload);
  IF v_replay IS NOT NULL THEN RETURN v_replay; END IF;
  SELECT * INTO v_trip FROM public.transport_trips t
  WHERE t.id=p_trip_id AND t.company_id=v_company FOR UPDATE;
  IF NOT FOUND OR v_trip.status<>'draft' THEN
    RAISE EXCEPTION 'Trip is unavailable or no longer accepts new Stages' USING ERRCODE='22023';
  END IF;
  SELECT coalesce(max(s.stage_no),0)+1 INTO v_next
  FROM public.transport_stages s WHERE s.company_id=v_company AND s.trip_id=p_trip_id;
  IF p_stage_no<>v_next THEN
    RAISE EXCEPTION 'Stages must be added sequentially; expected Stage %',v_next USING ERRCODE='22023';
  END IF;
  INSERT INTO public.transport_stages(
    company_id,trip_id,stage_no,origin,destination,carrier_profile_id,carrier_name_snapshot,
    vehicle_number,tracking_number,planned_departure_at,created_by
  ) VALUES(v_company,p_trip_id,p_stage_no,trim(p_origin),trim(p_destination),p_carrier_profile_id,
    trim(p_carrier_name_snapshot),nullif(trim(coalesce(p_vehicle_number,'')), ''),
    nullif(trim(coalesce(p_tracking_number,'')),''),p_planned_departure_at,v_user)
  RETURNING * INTO v_stage;
  INSERT INTO public.transport_trip_events(company_id,trip_id,stage_id,event_type,actor_profile_id,after_snapshot)
  VALUES(v_company,p_trip_id,v_stage.id,'stage_created',v_user,
    jsonb_build_object('stage_no',v_stage.stage_no,'origin',v_stage.origin,
      'destination',v_stage.destination,'carrier',v_stage.carrier_name_snapshot,'status',v_stage.status));
  v_response:=jsonb_build_object('stage_id',v_stage.id,'trip_id',p_trip_id,
    'stage_no',v_stage.stage_no,'status',v_stage.status,'idempotent_replay',false);
  PERFORM public.fn_transport_store_request(v_company,v_user,'add_stage',p_idempotency_key,v_payload,v_response);
  RETURN v_response;
END;
$fn$;

CREATE OR REPLACE FUNCTION public.rpc_add_stage_cargo_v1(
  p_stage_id uuid,p_trip_cargo_id uuid,p_planned_qty numeric,p_idempotency_key text
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
DECLARE
  v_company uuid; v_user uuid; v_replay jsonb; v_payload jsonb;
  v_stage public.transport_stages%ROWTYPE; v_trip public.transport_trips%ROWTYPE;
  v_stage_cargo public.stage_cargo%ROWTYPE; v_response jsonb;
BEGIN
  SELECT a.company_id,a.user_id INTO v_company,v_user FROM public.fn_transport_assert_access() a;
  IF p_planned_qty IS NULL OR p_planned_qty<=0
     OR p_planned_qty::text IN ('NaN','Infinity','-Infinity')
     OR p_planned_qty<>trunc(p_planned_qty,6) THEN
    RAISE EXCEPTION 'Stage Cargo quantity must be finite, greater than zero, and have at most six decimal places' USING ERRCODE='22023';
  END IF;
  v_payload:=jsonb_build_object('stage_id',p_stage_id,'trip_cargo_id',p_trip_cargo_id,'planned_qty',p_planned_qty);
  v_replay:=public.fn_transport_request_replay(v_company,'add_stage_cargo',p_idempotency_key,v_payload);
  IF v_replay IS NOT NULL THEN RETURN v_replay; END IF;
  SELECT * INTO v_stage FROM public.transport_stages s
  WHERE s.id=p_stage_id AND s.company_id=v_company FOR UPDATE;
  IF NOT FOUND OR v_stage.status<>'planned' THEN
    RAISE EXCEPTION 'Stage is unavailable or has already started' USING ERRCODE='22023';
  END IF;
  SELECT * INTO v_trip FROM public.transport_trips t
  WHERE t.id=v_stage.trip_id AND t.company_id=v_company FOR UPDATE;
  IF (v_stage.stage_no=1 AND v_trip.status<>'draft')
     OR (v_stage.stage_no>1 AND v_trip.status<>'in_transit') THEN
    RAISE EXCEPTION 'Stage Cargo must be assigned before planning on Stage 1 or after prior-stage unloading on later Stages' USING ERRCODE='22023';
  END IF;
  INSERT INTO public.stage_cargo(company_id,stage_id,trip_cargo_id,planned_qty,created_by)
  SELECT v_company,p_stage_id,c.id,p_planned_qty,v_user
  FROM public.trip_cargo c
  WHERE c.id=p_trip_cargo_id AND c.company_id=v_company AND c.trip_id=v_stage.trip_id
  RETURNING * INTO v_stage_cargo;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Trip Cargo must belong to the same Trip and company as the Stage'
      USING ERRCODE='42501';
  END IF;
  INSERT INTO public.transport_trip_events(company_id,trip_id,stage_id,trip_cargo_id,stage_cargo_id,
    event_type,actor_profile_id,after_snapshot)
  VALUES(v_company,v_stage.trip_id,p_stage_id,p_trip_cargo_id,v_stage_cargo.id,
    'stage_cargo_added',v_user,jsonb_build_object('planned_qty',p_planned_qty));
  v_response:=jsonb_build_object('stage_cargo_id',v_stage_cargo.id,'stage_id',p_stage_id,
    'trip_cargo_id',p_trip_cargo_id,'planned_qty',v_stage_cargo.planned_qty,'idempotent_replay',false);
  PERFORM public.fn_transport_store_request(v_company,v_user,'add_stage_cargo',p_idempotency_key,v_payload,v_response);
  RETURN v_response;
END;
$fn$;

CREATE OR REPLACE FUNCTION public.rpc_record_stage_cargo_movement_v1(
  p_stage_cargo_id uuid,p_movement text,p_quantity numeric,p_idempotency_key text
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
DECLARE
  v_company uuid; v_user uuid; v_replay jsonb; v_payload jsonb;
  v_sc public.stage_cargo%ROWTYPE; v_stage public.transport_stages%ROWTYPE;
  v_trip public.transport_trips%ROWTYPE; v_response jsonb;
  v_before jsonb; v_new_dispatched numeric; v_new_received numeric; v_new_unloaded numeric;
BEGIN
  SELECT a.company_id,a.user_id INTO v_company,v_user FROM public.fn_transport_assert_access() a;
  IF p_movement IS NULL OR p_movement NOT IN ('dispatched','received','unloaded')
     OR p_quantity IS NULL OR p_quantity<=0
     OR p_quantity::text IN ('NaN','Infinity','-Infinity')
     OR p_quantity<>trunc(p_quantity,6) THEN
    RAISE EXCEPTION 'Invalid movement or quantity' USING ERRCODE='22023';
  END IF;
  v_payload:=jsonb_build_object('stage_cargo_id',p_stage_cargo_id,'movement',p_movement,'quantity',p_quantity);
  v_replay:=public.fn_transport_request_replay(v_company,'stage_cargo_movement',p_idempotency_key,v_payload);
  IF v_replay IS NOT NULL THEN RETURN v_replay; END IF;
  SELECT * INTO v_sc FROM public.stage_cargo sc
  WHERE sc.id=p_stage_cargo_id AND sc.company_id=v_company FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Stage Cargo not found in active company' USING ERRCODE='42501'; END IF;
  SELECT * INTO v_stage FROM public.transport_stages s
  WHERE s.id=v_sc.stage_id AND s.company_id=v_company FOR UPDATE;
  SELECT * INTO v_trip FROM public.transport_trips t
  WHERE t.id=v_stage.trip_id AND t.company_id=v_company FOR UPDATE;
  IF v_stage.status IN ('delivered','cancelled') OR v_trip.status NOT IN ('planned','in_transit') THEN
    RAISE EXCEPTION 'Movement is not allowed after Stage or Trip completion' USING ERRCODE='22023';
  END IF;
  v_before:=jsonb_build_object('dispatched_qty',v_sc.dispatched_qty,
    'received_qty',v_sc.received_qty,'unloaded_qty',v_sc.unloaded_qty,'status',v_sc.status);
  v_new_dispatched:=v_sc.dispatched_qty;
  v_new_received:=v_sc.received_qty;
  v_new_unloaded:=v_sc.unloaded_qty;
  IF p_movement='dispatched' THEN
    v_new_dispatched:=v_sc.dispatched_qty+p_quantity;
  ELSIF p_movement='received' THEN
    IF v_sc.dispatched_qty-v_sc.received_qty<p_quantity THEN
      RAISE EXCEPTION 'Received quantity cannot exceed outstanding dispatched quantity' USING ERRCODE='22023';
    END IF;
    v_new_received:=v_sc.received_qty+p_quantity;
  ELSE
    IF v_sc.received_qty-v_sc.unloaded_qty<p_quantity THEN
      RAISE EXCEPTION 'Unloaded quantity cannot exceed outstanding received quantity' USING ERRCODE='22023';
    END IF;
    v_new_unloaded:=v_sc.unloaded_qty+p_quantity;
  END IF;
  UPDATE public.stage_cargo
  SET dispatched_qty=v_new_dispatched,received_qty=v_new_received,unloaded_qty=v_new_unloaded,
    status=CASE
      WHEN v_new_dispatched=0 THEN 'planned'
      WHEN v_new_received=0 THEN 'dispatched'
      WHEN v_new_received<v_new_dispatched THEN 'partially_received'
      ELSE 'received'
    END
  WHERE id=v_sc.id AND company_id=v_company
  RETURNING * INTO v_sc;
  IF p_movement='dispatched' THEN
    UPDATE public.transport_stages SET status='in_transit',
      actual_departure_at=coalesce(actual_departure_at,now())
    WHERE id=v_stage.id AND company_id=v_company AND status='planned';
    UPDATE public.transport_trips SET status='in_transit',updated_at=now()
    WHERE id=v_trip.id AND company_id=v_company AND status IN ('draft','planned');
  ELSIF p_movement='unloaded' AND NOT EXISTS (
    SELECT 1 FROM public.stage_cargo x
    WHERE x.company_id=v_company AND x.stage_id=v_stage.id AND x.unloaded_qty<x.planned_qty
  ) THEN
    UPDATE public.transport_stages SET status='delivered',
      actual_arrival_at=coalesce(actual_arrival_at,now())
    WHERE id=v_stage.id AND company_id=v_company AND status='in_transit';
  END IF;
  INSERT INTO public.transport_trip_events(company_id,trip_id,stage_id,trip_cargo_id,stage_cargo_id,
    event_type,actor_profile_id,before_snapshot,after_snapshot)
  VALUES(v_company,v_stage.trip_id,v_stage.id,v_sc.trip_cargo_id,v_sc.id,
    'stage_cargo_'||p_movement,v_user,v_before,
    jsonb_build_object('dispatched_qty',v_sc.dispatched_qty,'received_qty',v_sc.received_qty,
      'unloaded_qty',v_sc.unloaded_qty,'status',v_sc.status,'quantity_delta',p_quantity));
  v_response:=jsonb_build_object('stage_cargo_id',v_sc.id,'movement',p_movement,
    'dispatched_qty',v_sc.dispatched_qty,'received_qty',v_sc.received_qty,
    'unloaded_qty',v_sc.unloaded_qty,'status',v_sc.status,'idempotent_replay',false);
  PERFORM public.fn_transport_store_request(v_company,v_user,'stage_cargo_movement',p_idempotency_key,v_payload,v_response);
  RETURN v_response;
END;
$fn$;

CREATE OR REPLACE FUNCTION public.rpc_transition_transport_stage_v1(
  p_stage_id uuid,p_target_status text,p_reason text,p_idempotency_key text
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
DECLARE
  v_company uuid; v_user uuid; v_replay jsonb; v_payload jsonb;
  v_stage public.transport_stages%ROWTYPE; v_trip public.transport_trips%ROWTYPE; v_response jsonb;
BEGIN
  SELECT a.company_id,a.user_id INTO v_company,v_user FROM public.fn_transport_assert_access() a;
  IF p_target_status IS DISTINCT FROM 'cancelled' OR length(trim(coalesce(p_reason,''))) NOT BETWEEN 3 AND 1000 THEN
    RAISE EXCEPTION 'Only a reasoned Stage cancellation is supported by this transition RPC'
      USING ERRCODE='22023';
  END IF;
  v_payload:=jsonb_build_object('stage_id',p_stage_id,'target_status',p_target_status,'reason',trim(p_reason));
  v_replay:=public.fn_transport_request_replay(v_company,'transition_stage',p_idempotency_key,v_payload);
  IF v_replay IS NOT NULL THEN RETURN v_replay; END IF;
  SELECT * INTO v_stage FROM public.transport_stages s
  WHERE s.id=p_stage_id AND s.company_id=v_company FOR UPDATE;
  IF NOT FOUND OR v_stage.status<>'planned' THEN
    RAISE EXCEPTION 'Only a planned Stage can be cancelled' USING ERRCODE='22023';
  END IF;
  SELECT * INTO v_trip FROM public.transport_trips t
  WHERE t.id=v_stage.trip_id AND t.company_id=v_company FOR UPDATE;
  IF v_trip.status<>'draft' THEN
    RAISE EXCEPTION 'Stage can only be cancelled while the Trip is still a Draft' USING ERRCODE='22023';
  END IF;
  IF EXISTS (SELECT 1 FROM public.stage_cargo sc
    WHERE sc.company_id=v_company AND sc.stage_id=p_stage_id
      AND (sc.dispatched_qty>0 OR sc.received_qty>0 OR sc.unloaded_qty>0))
     OR EXISTS (SELECT 1 FROM public.shipment_cost_lines l
       WHERE l.company_id=v_company AND l.stage_id=p_stage_id
         AND (l.approval_status<>'draft' OR l.posting_status<>'unposted')) THEN
    RAISE EXCEPTION 'Stage with movement or finance history cannot be cancelled' USING ERRCODE='22023';
  END IF;
  UPDATE public.transport_stages SET status='cancelled' WHERE id=p_stage_id AND company_id=v_company;
  INSERT INTO public.transport_trip_events(company_id,trip_id,stage_id,event_type,actor_profile_id,reason,
    before_snapshot,after_snapshot)
  VALUES(v_company,v_trip.id,p_stage_id,'stage_cancelled',v_user,trim(p_reason),
    jsonb_build_object('status',v_stage.status),jsonb_build_object('status','cancelled'));
  v_response:=jsonb_build_object('stage_id',p_stage_id,'status','cancelled','idempotent_replay',false);
  PERFORM public.fn_transport_store_request(v_company,v_user,'transition_stage',p_idempotency_key,v_payload,v_response);
  RETURN v_response;
END;
$fn$;

CREATE OR REPLACE FUNCTION public.rpc_transition_transport_trip_v1(
  p_trip_id uuid,p_target_status text,p_reason text,p_idempotency_key text
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
DECLARE
  v_company uuid; v_user uuid; v_replay jsonb; v_payload jsonb;
  v_trip public.transport_trips%ROWTYPE; v_response jsonb; v_before jsonb;
BEGIN
  SELECT a.company_id,a.user_id INTO v_company,v_user FROM public.fn_transport_assert_access() a;
  IF p_target_status IS NULL OR p_target_status NOT IN ('planned','completed','cancelled') THEN
    RAISE EXCEPTION 'Unsupported Trip transition' USING ERRCODE='22023';
  END IF;
  IF p_target_status='cancelled' AND length(trim(coalesce(p_reason,''))) NOT BETWEEN 3 AND 1000 THEN
    RAISE EXCEPTION 'Trip cancellation requires a reason' USING ERRCODE='22023';
  END IF;
  v_payload:=jsonb_build_object('trip_id',p_trip_id,'target_status',p_target_status,'reason',p_reason);
  v_replay:=public.fn_transport_request_replay(v_company,'transition_trip',p_idempotency_key,v_payload);
  IF v_replay IS NOT NULL THEN RETURN v_replay; END IF;
  SELECT * INTO v_trip FROM public.transport_trips t
  WHERE t.id=p_trip_id AND t.company_id=v_company FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Trip not found in active company' USING ERRCODE='42501'; END IF;
  v_before:=jsonb_build_object('status',v_trip.status);
  IF p_target_status='planned' THEN
    IF v_trip.status<>'draft'
       OR NOT EXISTS (SELECT 1 FROM public.trip_cargo c WHERE c.company_id=v_company AND c.trip_id=p_trip_id)
       OR NOT EXISTS (SELECT 1 FROM public.transport_stages s
         WHERE s.company_id=v_company AND s.trip_id=p_trip_id AND s.stage_no=1 AND s.status='planned')
       OR EXISTS (SELECT 1 FROM public.transport_stages s
         WHERE s.company_id=v_company AND s.trip_id=p_trip_id AND s.status<>'planned')
       OR EXISTS (
         SELECT 1 FROM public.trip_cargo c
         WHERE c.company_id=v_company AND c.trip_id=p_trip_id
           AND NOT EXISTS (
             SELECT 1 FROM public.stage_cargo sc
             JOIN public.transport_stages s ON s.id=sc.stage_id AND s.company_id=sc.company_id
             WHERE sc.company_id=v_company AND sc.trip_cargo_id=c.id
               AND s.trip_id=p_trip_id AND s.stage_no=1
               AND sc.planned_qty=c.planned_qty
           )
       ) THEN
      RAISE EXCEPTION 'A Draft Trip needs every Cargo fully assigned to Stage 1 and at least one Stage before planning' USING ERRCODE='22023';
    END IF;
    UPDATE public.transport_trips SET status='planned',updated_at=now()
    WHERE id=p_trip_id AND company_id=v_company;
  ELSIF p_target_status='completed' THEN
    IF v_trip.status<>'in_transit'
       OR NOT EXISTS (SELECT 1 FROM public.transport_stages s WHERE s.company_id=v_company AND s.trip_id=p_trip_id)
       OR EXISTS (SELECT 1 FROM public.transport_stages s
         WHERE s.company_id=v_company AND s.trip_id=p_trip_id AND s.status NOT IN ('delivered','cancelled'))
       OR EXISTS (
         SELECT 1 FROM public.trip_cargo c
         WHERE c.company_id=v_company AND c.trip_id=p_trip_id
           AND NOT EXISTS (
             SELECT 1
             FROM public.stage_cargo sc
             JOIN public.transport_stages st ON st.id=sc.stage_id AND st.company_id=sc.company_id
             WHERE sc.company_id=v_company AND sc.trip_cargo_id=c.id
               AND st.stage_no=(
                 SELECT max(st2.stage_no)
                 FROM public.transport_stages st2
                 WHERE st2.company_id=v_company AND st2.trip_id=p_trip_id
               )
               AND sc.planned_qty=c.planned_qty
               AND sc.unloaded_qty=c.planned_qty
           )
       ) THEN
      RAISE EXCEPTION 'Every Stage must be closed and all Trip Cargo must reach its final Stage in full' USING ERRCODE='22023';
    END IF;
    UPDATE public.transport_trips SET status='completed',completed_at=now(),updated_at=now()
    WHERE id=p_trip_id AND company_id=v_company;
  ELSE
    IF v_trip.status NOT IN ('draft','planned')
       OR EXISTS (SELECT 1 FROM public.stage_cargo sc
         JOIN public.transport_stages s ON s.id=sc.stage_id AND s.company_id=sc.company_id
         WHERE sc.company_id=v_company AND s.trip_id=p_trip_id
           AND (sc.dispatched_qty>0 OR sc.received_qty>0 OR sc.unloaded_qty>0))
       OR EXISTS (SELECT 1 FROM public.shipment_cost_lines l
         WHERE l.company_id=v_company AND l.trip_id=p_trip_id
           AND (l.approval_status<>'draft' OR l.posting_status<>'unposted')) THEN
      RAISE EXCEPTION 'Trip cannot be cancelled after cargo movement begins' USING ERRCODE='22023';
    END IF;
    UPDATE public.transport_trips SET status='cancelled',updated_at=now()
    WHERE id=p_trip_id AND company_id=v_company;
  END IF;
  INSERT INTO public.transport_trip_events(company_id,trip_id,event_type,actor_profile_id,reason,
    before_snapshot,after_snapshot)
  VALUES(v_company,p_trip_id,'trip_'||p_target_status,v_user,
    nullif(trim(coalesce(p_reason,'')),''),v_before,jsonb_build_object('status',p_target_status));
  v_response:=jsonb_build_object('trip_id',p_trip_id,'status',p_target_status,'idempotent_replay',false);
  PERFORM public.fn_transport_store_request(v_company,v_user,'transition_trip',p_idempotency_key,v_payload,v_response);
  RETURN v_response;
END;
$fn$;

REVOKE ALL ON FUNCTION public.fn_transport_trip_request_immutable() FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.fn_transport_validate_request_actor() FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.fn_transport_assert_access() FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.fn_transport_request_replay(uuid,text,text,jsonb) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.fn_transport_store_request(uuid,uuid,text,text,jsonb,jsonb) FROM PUBLIC,anon,authenticated,service_role;

REVOKE ALL ON FUNCTION public.rpc_create_transport_trip_v1(text,timestamptz,text,text) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.rpc_add_trip_cargo_v1(uuid,uuid,uuid,numeric,text) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.rpc_add_transport_stage_v1(uuid,integer,text,text,text,uuid,text,text,timestamptz,text) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.rpc_add_stage_cargo_v1(uuid,uuid,numeric,text) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.rpc_record_stage_cargo_movement_v1(uuid,text,numeric,text) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.rpc_transition_transport_stage_v1(uuid,text,text,text) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.rpc_transition_transport_trip_v1(uuid,text,text,text) FROM PUBLIC,anon,authenticated,service_role;

GRANT EXECUTE ON FUNCTION public.rpc_create_transport_trip_v1(text,timestamptz,text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_add_trip_cargo_v1(uuid,uuid,uuid,numeric,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_add_transport_stage_v1(uuid,integer,text,text,text,uuid,text,text,timestamptz,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_add_stage_cargo_v1(uuid,uuid,numeric,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_record_stage_cargo_movement_v1(uuid,text,numeric,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_transition_transport_stage_v1(uuid,text,text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_transition_transport_trip_v1(uuid,text,text,text) TO authenticated;

NOTIFY pgrst,'reload schema';
COMMIT;
