BEGIN;
DO $p$ BEGIN
 IF to_regclass('public.shipment_cost_lines') IS NULL OR to_regclass('public.fx_conversion_snapshots') IS NULL
 OR to_regclass('public.fx_rates') IS NULL OR to_regprocedure('public.fn_transport_assert_access()') IS NULL
 OR to_regprocedure('public.fn_create_fx_conversion_snapshot_internal(text,text,numeric,text,date,uuid,text)') IS NULL
 OR NOT EXISTS(SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='companies' AND column_name='accounting_timezone')
 THEN RAISE EXCEPTION 'Shipment Cost FX integration prerequisites are missing'; END IF;
END $p$;
ALTER TABLE public.shipment_cost_lines ADD COLUMN IF NOT EXISTS fx_rate_id uuid,
 ADD COLUMN IF NOT EXISTS fx_conversion_snapshot_id uuid,
 ADD COLUMN IF NOT EXISTS idempotency_key text, ADD COLUMN IF NOT EXISTS request_hash text;
DO $c$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM pg_constraint WHERE conname='shipment_cost_lines_fx_rate_fk') THEN
  ALTER TABLE public.shipment_cost_lines ADD CONSTRAINT shipment_cost_lines_fx_rate_fk
  FOREIGN KEY(company_id,fx_rate_id) REFERENCES public.fx_rates(company_id,id);
 END IF;
 IF NOT EXISTS(SELECT 1 FROM pg_constraint WHERE conname='shipment_cost_lines_fx_snapshot_fk') THEN
  ALTER TABLE public.shipment_cost_lines ADD CONSTRAINT shipment_cost_lines_fx_snapshot_fk
  FOREIGN KEY(company_id,fx_conversion_snapshot_id) REFERENCES public.fx_conversion_snapshots(company_id,id);
 END IF;
 IF NOT EXISTS(SELECT 1 FROM pg_constraint WHERE conname='shipment_cost_lines_fx_snapshot_pair_check') THEN
  ALTER TABLE public.shipment_cost_lines ADD CONSTRAINT shipment_cost_lines_fx_snapshot_pair_check CHECK(
   (fx_conversion_snapshot_id IS NULL AND fx_rate_id IS NULL AND functional_currency_code IS NULL AND fx_rate IS NULL AND functional_amount IS NULL AND fx_rate_date IS NULL AND fx_source IS NULL)
   OR (fx_conversion_snapshot_id IS NOT NULL AND functional_currency_code IS NOT NULL AND fx_rate IS NOT NULL AND functional_amount IS NOT NULL AND fx_rate_date IS NOT NULL AND fx_source IS NOT NULL));
 END IF;
 IF NOT EXISTS(SELECT 1 FROM pg_constraint WHERE conname='shipment_cost_lines_idempotency_key_check') THEN
  ALTER TABLE public.shipment_cost_lines ADD CONSTRAINT shipment_cost_lines_idempotency_key_check CHECK(idempotency_key IS NULL OR length(trim(idempotency_key)) BETWEEN 8 AND 128);
 END IF;
 IF NOT EXISTS(SELECT 1 FROM pg_constraint WHERE conname='shipment_cost_lines_request_hash_check') THEN
  ALTER TABLE public.shipment_cost_lines ADD CONSTRAINT shipment_cost_lines_request_hash_check CHECK(request_hash IS NULL OR request_hash ~ '^[0-9a-f]{64}$');
 END IF;
END $c$;
CREATE UNIQUE INDEX IF NOT EXISTS shipment_cost_lines_company_idempotency_key ON public.shipment_cost_lines(company_id,idempotency_key) WHERE idempotency_key IS NOT NULL;

CREATE OR REPLACE FUNCTION public.fn_guard_shipment_cost_fx_snapshot()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $fn$
DECLARE s public.fx_conversion_snapshots%ROWTYPE; tz text;
BEGIN
 IF TG_OP='UPDATE' AND OLD.fx_conversion_snapshot_id IS NOT NULL AND
  (NEW.fx_conversion_snapshot_id IS DISTINCT FROM OLD.fx_conversion_snapshot_id OR NEW.fx_rate_id IS DISTINCT FROM OLD.fx_rate_id
   OR NEW.functional_currency_code IS DISTINCT FROM OLD.functional_currency_code OR NEW.fx_rate IS DISTINCT FROM OLD.fx_rate
   OR NEW.functional_amount IS DISTINCT FROM OLD.functional_amount OR NEW.fx_rate_date IS DISTINCT FROM OLD.fx_rate_date
   OR NEW.fx_source IS DISTINCT FROM OLD.fx_source)
 THEN RAISE EXCEPTION 'Shipment cost FX snapshot is immutable; use controlled reversal and replacement' USING ERRCODE='55000'; END IF;
 IF NEW.fx_conversion_snapshot_id IS NOT NULL THEN
  SELECT accounting_timezone INTO tz FROM public.companies WHERE id=NEW.company_id;
  SELECT * INTO s FROM public.fx_conversion_snapshots WHERE company_id=NEW.company_id AND id=NEW.fx_conversion_snapshot_id;
  IF NOT FOUND OR s.source_type<>'shipment_cost_line' OR s.source_id<>NEW.id::text
   OR s.source_amount<>NEW.amount OR s.source_currency_code<>NEW.currency_code
   OR s.transaction_date<>(NEW.incurred_at AT TIME ZONE tz)::date
   OR s.fx_rate_id IS DISTINCT FROM NEW.fx_rate_id OR s.functional_amount IS DISTINCT FROM NEW.functional_amount
   OR s.functional_currency_code IS DISTINCT FROM NEW.functional_currency_code OR s.fx_rate IS DISTINCT FROM NEW.fx_rate
   OR s.fx_rate_date IS DISTINCT FROM NEW.fx_rate_date OR s.fx_rate_source IS DISTINCT FROM NEW.fx_source
  THEN RAISE EXCEPTION 'Shipment cost FX fields must exactly match immutable source-bound snapshot' USING ERRCODE='22023'; END IF;
 END IF;
 RETURN NEW;
END $fn$;
DROP TRIGGER IF EXISTS shipment_cost_fx_snapshot_guard ON public.shipment_cost_lines;
CREATE TRIGGER shipment_cost_fx_snapshot_guard BEFORE INSERT OR UPDATE ON public.shipment_cost_lines
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_shipment_cost_fx_snapshot();

CREATE OR REPLACE FUNCTION public.rpc_create_shipment_cost_line_with_fx_v1(
 p_trip_id uuid,p_stage_id uuid,p_cost_code text,p_description text,p_amount numeric,p_currency_code text,
 p_payee_contact_id uuid,p_incurred_at timestamptz,p_capitalization_class text,p_fx_rate_id uuid,p_idempotency_key text
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $fn$
DECLARE
 co uuid; actor uuid; trip public.transport_trips%ROWTYPE; cost public.shipment_cost_lines%ROWTYPE;
 old_cost public.shipment_cost_lines%ROWTYPE; currency text:=upper(btrim(coalesce(p_currency_code,'')));
 payload jsonb; req_hash text; tx_date date; snap jsonb; snap_row public.fx_conversion_snapshots%ROWTYPE;
BEGIN
 SELECT a.company_id,a.user_id INTO co,actor FROM public.fn_transport_assert_access() a;
 IF auth.uid() IS NULL OR co IS NULL OR actor IS NULL THEN RAISE EXCEPTION 'Authenticated active company context required' USING ERRCODE='42501'; END IF;
 IF NOT public.fn_has_manual_permission(ARRAY['finance']) THEN RAISE EXCEPTION 'Finance permission required' USING ERRCODE='42501'; END IF;
 IF p_trip_id IS NULL OR p_cost_code IS NULL OR p_cost_code NOT IN('freight','loading','unloading','handling','storage','insurance','customs','other')
  OR p_description IS NULL OR length(trim(p_description)) NOT BETWEEN 1 AND 500
  OR p_amount IS NULL OR p_amount<=0 OR p_amount::text IN('NaN','Infinity','-Infinity') OR p_amount>=100000000000000 OR p_amount<>round(p_amount,6)
  OR currency !~ '^[A-Z]{3}$' OR p_incurred_at IS NULL
  OR p_capitalization_class IS NULL OR p_capitalization_class NOT IN('pending_policy','capitalizable','operating_expense')
  OR length(trim(coalesce(p_idempotency_key,''))) NOT BETWEEN 8 AND 114
 THEN RAISE EXCEPTION 'Invalid shipment cost request' USING ERRCODE='22023'; END IF;
 SELECT * INTO trip FROM public.transport_trips WHERE id=p_trip_id AND company_id=co FOR UPDATE;
 IF NOT FOUND OR trip.status='cancelled' THEN RAISE EXCEPTION 'Trip must exist in active company and not be cancelled' USING ERRCODE='42501'; END IF;
 IF p_stage_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.transport_stages WHERE id=p_stage_id AND company_id=co AND trip_id=p_trip_id)
 THEN RAISE EXCEPTION 'Stage must belong to selected Trip and company' USING ERRCODE='42501'; END IF;
 IF p_payee_contact_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.contacts WHERE id=p_payee_contact_id AND company_id=co AND lower(contact_type)='supplier' AND NOT coalesce(is_deleted,false))
 THEN RAISE EXCEPTION 'Payee must be active supplier in active company' USING ERRCODE='42501'; END IF;
 SELECT (p_incurred_at AT TIME ZONE accounting_timezone)::date INTO tx_date FROM public.companies WHERE id=co;
 IF tx_date IS NULL THEN RAISE EXCEPTION 'Company accounting timezone unavailable' USING ERRCODE='55000'; END IF;
 payload:=jsonb_build_object('trip_id',p_trip_id,'stage_id',p_stage_id,'cost_code',p_cost_code,'description',btrim(p_description),
  'amount',p_amount,'currency_code',currency,'payee_contact_id',p_payee_contact_id,'incurred_at',p_incurred_at,
  'transaction_date',tx_date,'capitalization_class',p_capitalization_class,'fx_rate_id',p_fx_rate_id);
 req_hash:=encode(extensions.digest(payload::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended(co::text||':shipment-cost-create:'||btrim(p_idempotency_key),0));
 SELECT * INTO old_cost FROM public.shipment_cost_lines WHERE company_id=co AND idempotency_key=btrim(p_idempotency_key) FOR UPDATE;
 IF FOUND THEN
  IF old_cost.request_hash<>req_hash THEN RAISE EXCEPTION 'Shipment Cost idempotency key reused with different payload' USING ERRCODE='22023'; END IF;
  SELECT * INTO snap_row FROM public.fx_conversion_snapshots WHERE company_id=co AND id=old_cost.fx_conversion_snapshot_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Existing Shipment Cost is missing immutable FX snapshot' USING ERRCODE='55000'; END IF;
  RETURN jsonb_build_object('success',true,'cost_line_id',old_cost.id,'snapshot_id',snap_row.id,
   'functional_amount',snap_row.functional_amount,'functional_currency_code',snap_row.functional_currency_code,'idempotent_replay',true);
 END IF;
 INSERT INTO public.shipment_cost_lines(company_id,trip_id,stage_id,cost_code,description,amount,currency_code,payee_contact_id,
  incurred_at,capitalization_class,created_by,idempotency_key,request_hash)
 VALUES(co,p_trip_id,p_stage_id,p_cost_code,btrim(p_description),p_amount,currency,p_payee_contact_id,p_incurred_at,
  p_capitalization_class,actor,btrim(p_idempotency_key),req_hash) RETURNING * INTO cost;
 snap:=public.fn_create_fx_conversion_snapshot_internal('shipment_cost_line',cost.id::text,cost.amount,cost.currency_code,
  tx_date,p_fx_rate_id,'shipment-cost:'||btrim(p_idempotency_key));
 SELECT * INTO STRICT snap_row FROM public.fx_conversion_snapshots WHERE company_id=co AND id=(snap->>'snapshot_id')::uuid;
 UPDATE public.shipment_cost_lines SET fx_rate_id=snap_row.fx_rate_id,fx_conversion_snapshot_id=snap_row.id,
  functional_currency_code=snap_row.functional_currency_code,fx_rate=snap_row.fx_rate,functional_amount=snap_row.functional_amount,
  fx_rate_date=snap_row.fx_rate_date,fx_source=snap_row.fx_rate_source,updated_at=now()
 WHERE company_id=co AND id=cost.id RETURNING * INTO cost;
 INSERT INTO public.shipment_cost_events(company_id,cost_line_id,event_type,actor_profile_id,after_snapshot,evidence_sha256)
 VALUES(co,cost.id,'fx_snapshot_created',actor,jsonb_build_object('cost_line_id',cost.id,'trip_id',cost.trip_id,
  'stage_id',cost.stage_id,'amount',cost.amount,'currency_code',cost.currency_code,'functional_amount',cost.functional_amount,
  'functional_currency_code',cost.functional_currency_code,'fx_rate_id',cost.fx_rate_id,
  'fx_conversion_snapshot_id',cost.fx_conversion_snapshot_id,'transaction_date',tx_date),snap_row.request_hash);
 RETURN jsonb_build_object('success',true,'cost_line_id',cost.id,'snapshot_id',snap_row.id,
  'functional_amount',snap_row.functional_amount,'functional_currency_code',snap_row.functional_currency_code,'idempotent_replay',false);
END $fn$;
REVOKE ALL ON FUNCTION public.fn_guard_shipment_cost_fx_snapshot() FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.rpc_create_shipment_cost_line_with_fx_v1(uuid,uuid,text,text,numeric,text,uuid,timestamptz,text,uuid,text) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.rpc_create_shipment_cost_line_with_fx_v1(uuid,uuid,text,text,numeric,text,uuid,timestamptz,text,uuid,text) TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;