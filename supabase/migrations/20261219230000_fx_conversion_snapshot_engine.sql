BEGIN;
DO $preflight$
BEGIN
  IF to_regclass('public.companies') IS NULL
     OR to_regclass('public.profiles') IS NULL
     OR to_regclass('public.audit_events') IS NULL
     OR to_regclass('public.currency_master') IS NULL
     OR to_regclass('public.company_currency_settings') IS NULL
     OR to_regclass('public.fx_rates') IS NULL
     OR to_regprocedure('public.current_company_id()') IS NULL
     OR to_regprocedure('public.fn_has_manual_permission(text[])') IS NULL
     OR to_regprocedure('public.fn_fx_active_profile(uuid)') IS NULL THEN
    RAISE EXCEPTION 'FX conversion prerequisites are missing';
  END IF;
END
$preflight$;

-- Reject precision that would be silently rounded by fx_rates.rate numeric(24,12).
-- Keep the submitted value, stored rate, and immutable submission event identical.
CREATE OR REPLACE FUNCTION public.rpc_submit_fx_rate(
  p_source_currency_code text,
  p_effective_date date,
  p_rate numeric,
  p_rate_source text,
  p_source_reference text,
  p_idempotency_key text
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fx$
DECLARE
  v_company uuid:=public.current_company_id();
  v_profile uuid;
  v_functional text;
  v_source_code text:=upper(btrim(coalesce(p_source_currency_code,'')));
  v_source text:=nullif(btrim(p_rate_source),'');
  v_ref text:=nullif(btrim(p_source_reference),'');
  v_key text:=btrim(coalesce(p_idempotency_key,''));
  v_hash text;
  v_existing public.fx_rates%rowtype;
  v_id uuid:=gen_random_uuid();
BEGIN
  IF auth.uid() IS NULL OR v_company IS NULL THEN
    RAISE EXCEPTION 'Authenticated active company context required' USING ERRCODE='42501';
  END IF;
  IF NOT public.fn_has_manual_permission(ARRAY['finance']) THEN
    RAISE EXCEPTION 'Finance permission required' USING ERRCODE='42501';
  END IF;
  v_profile:=public.fn_fx_active_profile(v_company);
  IF v_profile IS NULL THEN
    RAISE EXCEPTION 'Active company profile not found' USING ERRCODE='42501';
  END IF;
  SELECT s.functional_currency_code INTO v_functional
  FROM public.company_currency_settings s WHERE s.company_id=v_company;
  IF v_functional IS NULL THEN
    RAISE EXCEPTION 'Owner must configure functional currency before FX rates' USING ERRCODE='55000';
  END IF;
  IF v_source_code=v_functional THEN
    RAISE EXCEPTION 'Same-currency transactions do not require an FX rate' USING ERRCODE='22023';
  END IF;
  IF NOT EXISTS(
    SELECT 1 FROM public.currency_master c
    WHERE c.currency_code=v_source_code AND c.is_active
  ) THEN
    RAISE EXCEPTION 'Source currency unsupported or inactive' USING ERRCODE='22023';
  END IF;
  IF p_effective_date IS NULL OR p_rate IS NULL OR p_rate<=0
     OR p_rate::text IN('NaN','Infinity','-Infinity')
     OR p_rate>=1000000000000
     OR p_rate<>round(p_rate,12)
     OR v_source IS NULL OR length(v_source)>120
     OR length(v_key) NOT BETWEEN 8 AND 128 THEN
    RAISE EXCEPTION 'Valid effective date, finite positive rate (<=12 decimal places), source and idempotency key required'
      USING ERRCODE='22023';
  END IF;
  IF v_ref IS NOT NULL AND length(v_ref)>240 THEN
    RAISE EXCEPTION 'Source reference too long' USING ERRCODE='22023';
  END IF;
  v_hash:=encode(extensions.digest(jsonb_build_object(
    'currency',v_source_code,'functional',v_functional,'date',p_effective_date,
    'rate',p_rate,'source',v_source,'reference',v_ref
  )::text,'sha256'),'hex');
  PERFORM pg_advisory_xact_lock(
    hashtextextended(v_company::text||':fx-rate:'||v_key,0)
  );
  SELECT * INTO v_existing FROM public.fx_rates
  WHERE company_id=v_company AND idempotency_key=v_key FOR UPDATE;
  IF FOUND THEN
    IF v_existing.request_hash<>v_hash THEN
      RAISE EXCEPTION 'FX idempotency key reused with different payload' USING ERRCODE='22023';
    END IF;
    RETURN jsonb_build_object(
      'success',true,'fx_rate_id',v_existing.id,'status',v_existing.status,
      'idempotent_replay',true
    );
  END IF;
  INSERT INTO public.fx_rates(
    id,company_id,source_currency_code,functional_currency_code,effective_date,
    rate,rate_source,source_reference,submitted_by,idempotency_key,request_hash
  ) VALUES(
    v_id,v_company,v_source_code,v_functional,p_effective_date,
    p_rate,v_source,v_ref,v_profile,v_key,v_hash
  );
  INSERT INTO public.fx_rate_events(
    company_id,fx_rate_id,event_type,actor_profile_id,reason,snapshot
  ) VALUES(
    v_company,v_id,'submitted',v_profile,'FX rate submitted',
    jsonb_build_object(
      'source_currency_code',v_source_code,
      'functional_currency_code',v_functional,
      'effective_date',p_effective_date,'rate',p_rate,
      'rate_source',v_source,'source_reference',v_ref
    )
  );
  RETURN jsonb_build_object(
    'success',true,'fx_rate_id',v_id,'status','pending','idempotent_replay',false
  );
END
$fx$;
REVOKE ALL ON FUNCTION public.rpc_submit_fx_rate(text,date,numeric,text,text,text)
  FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.rpc_submit_fx_rate(text,date,numeric,text,text,text)
  TO authenticated;

CREATE TABLE public.fx_conversion_snapshots (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE RESTRICT,
  source_type text NOT NULL,
  source_id text NOT NULL,
  source_amount numeric(24,8) NOT NULL,
  source_currency_code text NOT NULL REFERENCES public.currency_master(currency_code) ON DELETE RESTRICT,
  functional_amount numeric(30,8) NOT NULL,
  functional_currency_code text NOT NULL REFERENCES public.currency_master(currency_code) ON DELETE RESTRICT,
  fx_rate_id uuid,
  fx_rate numeric(24,12) NOT NULL,
  fx_rate_date date NOT NULL,
  fx_rate_source text NOT NULL,
  fx_source_reference text,
  minor_unit smallint NOT NULL,
  rounding_rule text NOT NULL DEFAULT 'postgres_numeric_round_ties_away_from_zero',
  transaction_date date NOT NULL,
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  idempotency_key text NOT NULL,
  request_hash text NOT NULL,
  UNIQUE(company_id,id),
  UNIQUE(company_id,idempotency_key),
  FOREIGN KEY(company_id,fx_rate_id) REFERENCES public.fx_rates(company_id,id) ON DELETE RESTRICT,
  CHECK(source_type ~ '^[a-z][a-z0-9_]{1,63}$'),
  CHECK(length(btrim(source_id)) BETWEEN 1 AND 200),
  CHECK(source_amount <> 0 AND source_amount::text NOT IN ('NaN','Infinity','-Infinity')),
  CHECK(functional_amount::text NOT IN ('NaN','Infinity','-Infinity')),
  CHECK(fx_rate > 0 AND fx_rate::text NOT IN ('NaN','Infinity','-Infinity')),
  CHECK(minor_unit BETWEEN 0 AND 6),
  CHECK(round(functional_amount,minor_unit)=functional_amount),
  CHECK(round(source_amount,8)=source_amount),
  CHECK(length(btrim(idempotency_key)) BETWEEN 8 AND 128),
  CHECK(length(request_hash)=64 AND request_hash !~ '[^0-9a-f]'),
  CHECK(length(btrim(fx_rate_source)) BETWEEN 2 AND 120),
  CHECK(fx_source_reference IS NULL OR length(fx_source_reference)<=240),
  CHECK((source_currency_code=functional_currency_code AND fx_rate_id IS NULL AND fx_rate=1)
     OR (source_currency_code<>functional_currency_code AND fx_rate_id IS NOT NULL))
);

CREATE INDEX fx_conversion_snapshots_source_idx
  ON public.fx_conversion_snapshots(company_id,source_type,source_id,created_at DESC);
CREATE INDEX fx_conversion_snapshots_rate_idx
  ON public.fx_conversion_snapshots(company_id,fx_rate_id)
  WHERE fx_rate_id IS NOT NULL;

CREATE TABLE public.fx_conversion_snapshot_events (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE RESTRICT,
  snapshot_id uuid NOT NULL,
  event_type text NOT NULL CHECK(event_type='created'),
  actor_profile_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  snapshot jsonb NOT NULL CHECK(jsonb_typeof(snapshot)='object'),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  FOREIGN KEY(company_id,snapshot_id)
    REFERENCES public.fx_conversion_snapshots(company_id,id) ON DELETE RESTRICT
);

CREATE OR REPLACE FUNCTION public.fn_fx_conversion_reject_mutation()
RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,public,pg_temp
AS $fn$
BEGIN
  RAISE EXCEPTION 'FX conversion snapshots and events are immutable'
    USING ERRCODE='55000';
END
$fn$;

CREATE TRIGGER fx_conversion_snapshots_immutable
  BEFORE UPDATE OR DELETE ON public.fx_conversion_snapshots
  FOR EACH ROW EXECUTE FUNCTION public.fn_fx_conversion_reject_mutation();
CREATE TRIGGER fx_conversion_snapshot_events_immutable
  BEFORE UPDATE OR DELETE ON public.fx_conversion_snapshot_events
  FOR EACH ROW EXECUTE FUNCTION public.fn_fx_conversion_reject_mutation();

CREATE TRIGGER fx_conversion_snapshots_no_truncate
  BEFORE TRUNCATE ON public.fx_conversion_snapshots
  FOR EACH STATEMENT EXECUTE FUNCTION public.fn_fx_conversion_reject_mutation();
CREATE TRIGGER fx_conversion_snapshot_events_no_truncate
  BEFORE TRUNCATE ON public.fx_conversion_snapshot_events
  FOR EACH STATEMENT EXECUTE FUNCTION public.fn_fx_conversion_reject_mutation();

CREATE OR REPLACE FUNCTION public.fn_create_fx_conversion_snapshot_internal(
  p_source_type text,
  p_source_id text,
  p_source_amount numeric,
  p_source_currency_code text,
  p_transaction_date date,
  p_fx_rate_id uuid,
  p_idempotency_key text
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
DECLARE
  v_company uuid := public.current_company_id();
  v_actor uuid;
  v_functional text;
  v_source text := upper(btrim(coalesce(p_source_currency_code,'')));
  v_source_type text := lower(btrim(coalesce(p_source_type,'')));
  v_source_id text := nullif(btrim(p_source_id),'');
  v_key text := btrim(coalesce(p_idempotency_key,''));
  v_minor smallint;
  v_source_minor smallint;
  v_rate numeric(24,12) := 1;
  v_rate_date date;
  v_rate_source text := 'functional currency identity';
  v_rate_reference text;
  v_rate_id uuid;
  v_functional_amount numeric(30,8);
  v_hash text;
  v_existing public.fx_conversion_snapshots%rowtype;
  v_new_id uuid := gen_random_uuid();
BEGIN
  IF auth.uid() IS NULL OR v_company IS NULL THEN
    RAISE EXCEPTION 'Authenticated active company context required' USING ERRCODE='42501';
  END IF;
  IF NOT public.fn_has_manual_permission(ARRAY['finance']) THEN
    RAISE EXCEPTION 'Finance permission required' USING ERRCODE='42501';
  END IF;
  v_actor := public.fn_fx_active_profile(v_company);
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Active company profile not found' USING ERRCODE='42501';
  END IF;
  SELECT s.functional_currency_code INTO v_functional
  FROM public.company_currency_settings s WHERE s.company_id=v_company;
  IF v_functional IS NULL THEN
    RAISE EXCEPTION 'Functional currency is not configured' USING ERRCODE='55000';
  END IF;
  SELECT c.minor_unit INTO v_minor
  FROM public.currency_master c
  WHERE c.currency_code=v_functional AND c.is_active;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Functional currency is unsupported or inactive' USING ERRCODE='22023';
  END IF;
  SELECT c.minor_unit INTO v_source_minor
  FROM public.currency_master c
  WHERE c.currency_code=v_source AND c.is_active;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Source currency is unsupported or inactive' USING ERRCODE='22023';
  END IF;
  IF v_source_type !~ '^[a-z][a-z0-9_]{1,63}$'
     OR v_source_id IS NULL OR length(v_source_id)>200
     OR p_transaction_date IS NULL
     OR p_source_amount IS NULL
     OR p_source_amount=0
     OR p_source_amount::text IN ('NaN','Infinity','-Infinity')
     OR abs(p_source_amount)>=10000000000000000
     OR p_source_amount<>round(p_source_amount,v_source_minor)
     OR length(v_key) NOT BETWEEN 8 AND 128 THEN
    RAISE EXCEPTION 'Invalid source identity, amount precision, transaction date or idempotency key'
      USING ERRCODE='22023';
  END IF;

  IF v_source=v_functional THEN
    IF p_fx_rate_id IS NOT NULL THEN
      RAISE EXCEPTION 'Same-currency conversion must not reference an FX rate row' USING ERRCODE='22023';
    END IF;
  ELSE
    IF p_fx_rate_id IS NULL THEN
      RAISE EXCEPTION 'Exact approved fx_rate_id is required for foreign currency conversion' USING ERRCODE='22023';
    END IF;
    SELECT r.id,r.rate,r.effective_date,r.rate_source,r.source_reference
      INTO v_rate_id,v_rate,v_rate_date,v_rate_source,v_rate_reference
    FROM public.fx_rates r
    WHERE r.id=p_fx_rate_id
      AND r.company_id=v_company
      AND r.source_currency_code=v_source
      AND r.functional_currency_code=v_functional
      AND r.status='approved';
    IF NOT FOUND THEN
      RAISE EXCEPTION 'FX rate must be approved and match company and currency pair' USING ERRCODE='22023';
    END IF;
    IF v_rate_date>p_transaction_date THEN
      RAISE EXCEPTION 'FX rate effective date cannot be after transaction date' USING ERRCODE='22023';
    END IF;
    IF p_transaction_date-v_rate_date NOT BETWEEN 0 AND 3 THEN
      RAISE EXCEPTION 'Approved FX rate is stale; maximum age is 3 calendar days' USING ERRCODE='22023';
    END IF;
  END IF;

  v_hash := encode(extensions.digest(jsonb_build_object(
    'source_type',v_source_type,
    'source_id',v_source_id,
    'source_amount',p_source_amount,
    'source_currency',v_source,
    'functional_currency',v_functional,
    'transaction_date',p_transaction_date,
    'fx_rate_id',p_fx_rate_id
  )::text,'sha256'),'hex');

  PERFORM pg_advisory_xact_lock(
    hashtextextended(v_company::text||':fx-conversion:'||v_key,0)
  );
  SELECT * INTO v_existing
  FROM public.fx_conversion_snapshots
  WHERE company_id=v_company AND idempotency_key=v_key
  FOR UPDATE;
  IF FOUND THEN
    IF v_existing.request_hash<>v_hash THEN
      RAISE EXCEPTION 'FX conversion idempotency key reused with different payload'
        USING ERRCODE='22023';
    END IF;
    RETURN jsonb_build_object(
      'success',true,'snapshot_id',v_existing.id,
      'functional_amount',v_existing.functional_amount,
      'functional_currency_code',v_existing.functional_currency_code,
      'fx_rate_id',v_existing.fx_rate_id,'idempotent_replay',true
    );
  END IF;

  v_functional_amount := round(p_source_amount*v_rate,v_minor);
  IF v_source=v_functional THEN
    v_rate_date := p_transaction_date;
  END IF;

  INSERT INTO public.fx_conversion_snapshots(
    id,company_id,source_type,source_id,source_amount,source_currency_code,
    functional_amount,functional_currency_code,fx_rate_id,fx_rate,fx_rate_date,
    fx_rate_source,fx_source_reference,minor_unit,transaction_date,created_by,
    idempotency_key,request_hash
  ) VALUES (
    v_new_id,v_company,v_source_type,v_source_id,p_source_amount,v_source,
    v_functional_amount,v_functional,v_rate_id,v_rate,v_rate_date,
    v_rate_source,v_rate_reference,v_minor,p_transaction_date,v_actor,
    v_key,v_hash
  );

  INSERT INTO public.fx_conversion_snapshot_events(
    company_id,snapshot_id,event_type,actor_profile_id,snapshot
  ) VALUES (
    v_company,v_new_id,'created',v_actor,
    jsonb_build_object(
      'source_type',v_source_type,'source_id',v_source_id,
      'source_amount',p_source_amount,'source_currency_code',v_source,
      'functional_amount',v_functional_amount,
      'functional_currency_code',v_functional,
      'fx_rate_id',v_rate_id,'fx_rate',v_rate,
      'fx_rate_date',v_rate_date,'fx_rate_source',v_rate_source,
      'fx_source_reference',v_rate_reference,'minor_unit',v_minor,
      'rounding_rule','postgres_numeric_round_ties_away_from_zero',
      'transaction_date',p_transaction_date
    )
  );
  INSERT INTO public.audit_events(company_id,user_id,event_name,payload_json)
  VALUES(v_company,v_actor,'fx_conversion_snapshot_created',
    jsonb_build_object('snapshot_id',v_new_id,'source_type',v_source_type,
      'source_id',v_source_id,'fx_rate_id',v_rate_id));

  RETURN jsonb_build_object(
    'success',true,'snapshot_id',v_new_id,
    'functional_amount',v_functional_amount,
    'functional_currency_code',v_functional,
    'fx_rate_id',v_rate_id,'idempotent_replay',false
  );
END
$fn$;

REVOKE ALL ON FUNCTION public.fn_create_fx_conversion_snapshot_internal(text,text,numeric,text,date,uuid,text) FROM PUBLIC,anon,authenticated,service_role;
COMMENT ON FUNCTION public.fn_create_fx_conversion_snapshot_internal(text,text,numeric,text,date,uuid,text)
  IS 'Internal accounting primitive; trusted source-specific backend wrappers must validate authoritative source rows before calling.';

ALTER TABLE public.fx_conversion_snapshots ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.fx_conversion_snapshot_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.fx_conversion_snapshots,public.fx_conversion_snapshot_events
  FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON public.fx_conversion_snapshots,public.fx_conversion_snapshot_events TO authenticated;
CREATE POLICY fx_conversion_snapshots_finance_read
  ON public.fx_conversion_snapshots FOR SELECT TO authenticated
  USING(company_id=(SELECT public.current_company_id())
    AND (SELECT public.fn_has_manual_permission(ARRAY['finance'])));
CREATE POLICY fx_conversion_snapshot_events_finance_read
  ON public.fx_conversion_snapshot_events FOR SELECT TO authenticated
  USING(company_id=(SELECT public.current_company_id())
    AND (SELECT public.fn_has_manual_permission(ARRAY['finance'])));

NOTIFY pgrst,'reload schema';
COMMIT;
