-- Persistent discrepancy case register and immutable investigation history.
-- Additive only: existing reconciliation sources and balances are untouched.
BEGIN;

CREATE TABLE IF NOT EXISTS public.discrepancy_cases (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL,
  issue_key text NOT NULL CHECK (length(btrim(issue_key)) BETWEEN 1 AND 180),
  category text NOT NULL CHECK (category IN ('ledger','stock','cash_bank','ar','ap','source_mapping','evidence','other')),
  severity text NOT NULL CHECK (severity IN ('critical','high','warning','info')),
  status text NOT NULL DEFAULT 'open'
    CHECK (status IN ('open','investigating','awaiting_approval','resolved','verified','closed')),
  summary text NOT NULL CHECK (length(btrim(summary)) BETWEEN 1 AND 1000),
  source_refs jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(source_refs) = 'object'),
  before_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(before_snapshot) = 'object'),
  after_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(after_snapshot) = 'object'),
  root_cause text,
  assigned_to uuid,
  investigation_submitted_by uuid,
  resolved_by uuid,
  verified_by uuid,
  closed_by uuid,
  created_by uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (company_id, issue_key),
  UNIQUE (company_id, id)
);

CREATE TABLE IF NOT EXISTS public.discrepancy_evidence (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL,
  case_id uuid NOT NULL,
  evidence_type text NOT NULL CHECK (evidence_type IN ('document','image','note','external_reference','hash')),
  storage_uri text,
  content_sha256 text,
  caption text NOT NULL CHECK (length(btrim(caption)) BETWEEN 1 AND 1000),
  added_by uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CHECK (storage_uri IS NOT NULL OR content_sha256 IS NOT NULL),
  CHECK (content_sha256 IS NULL OR content_sha256 ~ '^[0-9a-f]{64}$'),
  FOREIGN KEY (company_id, case_id) REFERENCES public.discrepancy_cases(company_id, id) ON DELETE RESTRICT
);

CREATE TABLE IF NOT EXISTS public.discrepancy_case_events (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  company_id uuid NOT NULL,
  case_id uuid NOT NULL,
  event_type text NOT NULL,
  actor_id uuid NOT NULL,
  from_status text,
  to_status text,
  reason text,
  payload jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(payload) = 'object'),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  FOREIGN KEY (company_id, case_id) REFERENCES public.discrepancy_cases(company_id, id) ON DELETE RESTRICT
);

CREATE INDEX IF NOT EXISTS discrepancy_cases_company_status_updated_idx
  ON public.discrepancy_cases(company_id, status, updated_at DESC);
CREATE INDEX IF NOT EXISTS discrepancy_cases_company_severity_idx
  ON public.discrepancy_cases(company_id, severity, created_at DESC);
CREATE INDEX IF NOT EXISTS discrepancy_evidence_company_case_idx
  ON public.discrepancy_evidence(company_id, case_id, created_at);
CREATE INDEX IF NOT EXISTS discrepancy_case_events_company_case_idx
  ON public.discrepancy_case_events(company_id, case_id, created_at);

ALTER TABLE public.discrepancy_cases ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.discrepancy_evidence ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.discrepancy_case_events ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS discrepancy_cases_company_read ON public.discrepancy_cases;
CREATE POLICY discrepancy_cases_company_read ON public.discrepancy_cases
  FOR SELECT TO authenticated
  USING (company_id = public.current_company_id()
    AND public.fn_has_manual_permission(ARRAY['money_flow']::text[]));

DROP POLICY IF EXISTS discrepancy_evidence_company_read ON public.discrepancy_evidence;
CREATE POLICY discrepancy_evidence_company_read ON public.discrepancy_evidence
  FOR SELECT TO authenticated
  USING (company_id = public.current_company_id()
    AND public.fn_has_manual_permission(ARRAY['money_flow']::text[]));

DROP POLICY IF EXISTS discrepancy_case_events_company_read ON public.discrepancy_case_events;
CREATE POLICY discrepancy_case_events_company_read ON public.discrepancy_case_events
  FOR SELECT TO authenticated
  USING (company_id = public.current_company_id()
    AND public.fn_has_manual_permission(ARRAY['money_flow']::text[]));

REVOKE ALL ON public.discrepancy_cases, public.discrepancy_evidence, public.discrepancy_case_events
  FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON public.discrepancy_cases, public.discrepancy_evidence, public.discrepancy_case_events
  TO authenticated;

CREATE OR REPLACE FUNCTION public.fn_reject_discrepancy_history_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, public, pg_temp
AS $function$
BEGIN
  RAISE EXCEPTION 'Discrepancy history is append-only; record a new event instead'
    USING ERRCODE = '55000';
END;
$function$;

DROP TRIGGER IF EXISTS trg_discrepancy_case_events_immutable ON public.discrepancy_case_events;
CREATE TRIGGER trg_discrepancy_case_events_immutable
  BEFORE UPDATE OR DELETE ON public.discrepancy_case_events
  FOR EACH ROW EXECUTE FUNCTION public.fn_reject_discrepancy_history_mutation();
DROP TRIGGER IF EXISTS trg_discrepancy_case_events_no_truncate ON public.discrepancy_case_events;
CREATE TRIGGER trg_discrepancy_case_events_no_truncate
  BEFORE TRUNCATE ON public.discrepancy_case_events
  FOR EACH STATEMENT EXECUTE FUNCTION public.fn_reject_discrepancy_history_mutation();
DROP TRIGGER IF EXISTS trg_discrepancy_evidence_immutable ON public.discrepancy_evidence;
CREATE TRIGGER trg_discrepancy_evidence_immutable
  BEFORE UPDATE OR DELETE ON public.discrepancy_evidence
  FOR EACH ROW EXECUTE FUNCTION public.fn_reject_discrepancy_history_mutation();
DROP TRIGGER IF EXISTS trg_discrepancy_evidence_no_truncate ON public.discrepancy_evidence;
CREATE TRIGGER trg_discrepancy_evidence_no_truncate
  BEFORE TRUNCATE ON public.discrepancy_evidence
  FOR EACH STATEMENT EXECUTE FUNCTION public.fn_reject_discrepancy_history_mutation();

CREATE OR REPLACE FUNCTION public.rpc_create_discrepancy_case(
  p_issue_key text,
  p_category text,
  p_severity text,
  p_summary text,
  p_source_refs jsonb DEFAULT '{}'::jsonb,
  p_before_snapshot jsonb DEFAULT '{}'::jsonb,
  p_after_snapshot jsonb DEFAULT '{}'::jsonb
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid := public.current_company_id();
  v_actor uuid := auth.uid();
  v_case_id uuid;
  v_existing public.discrepancy_cases%ROWTYPE;
BEGIN
  IF v_actor IS NULL OR v_company_id IS NULL THEN
    RAISE EXCEPTION 'Authenticated company context required' USING ERRCODE = '42501';
  END IF;
  PERFORM public.fn_assert_manual_permission(ARRAY['money_flow']::text[]);
  IF p_issue_key IS NULL OR length(btrim(p_issue_key)) NOT BETWEEN 1 AND 180
     OR p_summary IS NULL OR length(btrim(p_summary)) NOT BETWEEN 1 AND 1000
     OR jsonb_typeof(coalesce(p_source_refs, '{}'::jsonb)) <> 'object'
     OR jsonb_typeof(coalesce(p_before_snapshot, '{}'::jsonb)) <> 'object'
     OR jsonb_typeof(coalesce(p_after_snapshot, '{}'::jsonb)) <> 'object' THEN
    RAISE EXCEPTION 'Invalid discrepancy case identity, summary, or source references'
      USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.discrepancy_cases(
    company_id, issue_key, category, severity, summary, source_refs,
    before_snapshot, after_snapshot, created_by
  ) VALUES (
    v_company_id, btrim(p_issue_key), p_category, p_severity, btrim(p_summary),
    coalesce(p_source_refs, '{}'::jsonb), coalesce(p_before_snapshot, '{}'::jsonb),
    coalesce(p_after_snapshot, '{}'::jsonb), v_actor
  )
  ON CONFLICT (company_id, issue_key) DO NOTHING
  RETURNING id INTO v_case_id;

  IF v_case_id IS NOT NULL THEN
    INSERT INTO public.discrepancy_case_events(
      company_id, case_id, event_type, actor_id, to_status, reason, payload
    ) VALUES (
      v_company_id, v_case_id, 'case_opened', v_actor, 'open',
      'Initial discrepancy registration',
      jsonb_build_object('category',p_category,'severity',p_severity,'source_refs',coalesce(p_source_refs,'{}'::jsonb),
        'before_snapshot',coalesce(p_before_snapshot,'{}'::jsonb),'after_snapshot',coalesce(p_after_snapshot,'{}'::jsonb))
    );
    RETURN v_case_id;
  END IF;

  SELECT * INTO v_existing
  FROM public.discrepancy_cases
  WHERE company_id = v_company_id AND issue_key = btrim(p_issue_key);
  v_case_id := v_existing.id;
  IF v_case_id IS NULL THEN
    RAISE EXCEPTION 'Discrepancy case registration conflicted; retry safely'
      USING ERRCODE = '40001';
  END IF;
  IF v_existing.category IS DISTINCT FROM p_category
     OR v_existing.severity IS DISTINCT FROM p_severity
     OR v_existing.summary IS DISTINCT FROM btrim(p_summary)
     OR v_existing.source_refs IS DISTINCT FROM coalesce(p_source_refs,'{}'::jsonb)
     OR v_existing.before_snapshot IS DISTINCT FROM coalesce(p_before_snapshot,'{}'::jsonb)
     OR v_existing.after_snapshot IS DISTINCT FROM coalesce(p_after_snapshot,'{}'::jsonb) THEN
    RAISE EXCEPTION 'Issue key already exists with different source evidence; refusing unsafe idempotent replay'
      USING ERRCODE = '22023';
  END IF;
  RETURN v_case_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.rpc_transition_discrepancy_case(
  p_case_id uuid,
  p_to_status text,
  p_reason text,
  p_root_cause text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid := public.current_company_id();
  v_actor uuid := auth.uid();
  v_case public.discrepancy_cases%ROWTYPE;
  v_allowed boolean := false;
  v_now timestamptz := clock_timestamp();
BEGIN
  IF v_actor IS NULL OR v_company_id IS NULL THEN
    RAISE EXCEPTION 'Authenticated company context required' USING ERRCODE = '42501';
  END IF;
  PERFORM public.fn_assert_manual_permission(ARRAY['money_flow']::text[]);
  IF p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 1000 THEN
    RAISE EXCEPTION 'A reason between 1 and 1000 characters is required' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_case FROM public.discrepancy_cases
  WHERE id = p_case_id AND company_id = v_company_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Discrepancy case not found in active company' USING ERRCODE = '42501';
  END IF;

  v_allowed := CASE
    WHEN v_case.status = 'open' AND p_to_status = 'investigating' THEN true
    WHEN v_case.status = 'investigating' AND p_to_status = 'awaiting_approval' THEN true
    WHEN v_case.status = 'awaiting_approval' AND p_to_status = 'resolved'
      AND v_case.investigation_submitted_by IS NOT NULL
      AND v_case.investigation_submitted_by <> v_actor THEN true
    WHEN v_case.status = 'resolved' AND p_to_status = 'verified'
      AND v_case.resolved_by IS NOT NULL AND v_case.resolved_by <> v_actor THEN true
    WHEN v_case.status = 'verified' AND p_to_status = 'closed'
      AND v_case.verified_by IS NOT NULL AND v_case.verified_by <> v_actor THEN true
    ELSE false
  END;
  IF NOT v_allowed THEN
    RAISE EXCEPTION 'Invalid discrepancy lifecycle transition or separation-of-duties violation'
      USING ERRCODE = '55000';
  END IF;
  IF p_to_status = 'resolved' AND (p_root_cause IS NULL OR length(btrim(p_root_cause)) NOT BETWEEN 1 AND 1000) THEN
    RAISE EXCEPTION 'Resolution requires a documented root cause; Unknown / Under Investigation is allowed'
      USING ERRCODE = '22023';
  END IF;

  UPDATE public.discrepancy_cases SET
    status = p_to_status,
    assigned_to = CASE WHEN p_to_status = 'investigating' THEN v_actor ELSE assigned_to END,
    investigation_submitted_by = CASE WHEN p_to_status = 'awaiting_approval' THEN v_actor ELSE investigation_submitted_by END,
    resolved_by = CASE WHEN p_to_status = 'resolved' THEN v_actor ELSE resolved_by END,
    verified_by = CASE WHEN p_to_status = 'verified' THEN v_actor ELSE verified_by END,
    closed_by = CASE WHEN p_to_status = 'closed' THEN v_actor ELSE closed_by END,
    root_cause = CASE WHEN p_to_status = 'resolved' THEN btrim(p_root_cause) ELSE root_cause END,
    updated_at = v_now
  WHERE id = p_case_id AND company_id = v_company_id;

  INSERT INTO public.discrepancy_case_events(
    company_id, case_id, event_type, actor_id, from_status, to_status, reason, payload
  ) VALUES (
    v_company_id, p_case_id, 'status_transition', v_actor, v_case.status, p_to_status,
    btrim(p_reason), jsonb_build_object('root_cause', CASE WHEN p_to_status='resolved' THEN btrim(p_root_cause) ELSE NULL END)
  );
  RETURN jsonb_build_object('case_id',p_case_id,'status',p_to_status,'updated_at',v_now);
END;
$function$;

CREATE OR REPLACE FUNCTION public.rpc_add_discrepancy_evidence(
  p_case_id uuid,
  p_evidence_type text,
  p_storage_uri text,
  p_content_sha256 text,
  p_caption text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid := public.current_company_id();
  v_actor uuid := auth.uid();
  v_evidence_id uuid;
BEGIN
  IF v_actor IS NULL OR v_company_id IS NULL THEN
    RAISE EXCEPTION 'Authenticated company context required' USING ERRCODE = '42501';
  END IF;
  PERFORM public.fn_assert_manual_permission(ARRAY['money_flow']::text[]);
  IF p_caption IS NULL OR length(btrim(p_caption)) NOT BETWEEN 1 AND 1000
     OR (p_storage_uri IS NULL AND p_content_sha256 IS NULL)
     OR (p_content_sha256 IS NOT NULL AND p_content_sha256 !~ '^[0-9a-f]{64}$') THEN
    RAISE EXCEPTION 'Evidence requires a caption and a storage reference or valid SHA-256 hash'
      USING ERRCODE = '22023';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.discrepancy_cases
    WHERE id = p_case_id AND company_id = v_company_id
  ) THEN
    RAISE EXCEPTION 'Discrepancy case not found in active company' USING ERRCODE = '42501';
  END IF;
  INSERT INTO public.discrepancy_evidence(
    company_id,case_id,evidence_type,storage_uri,content_sha256,caption,added_by
  ) VALUES (
    v_company_id,p_case_id,p_evidence_type,p_storage_uri,p_content_sha256,btrim(p_caption),v_actor
  ) RETURNING id INTO v_evidence_id;

  INSERT INTO public.discrepancy_case_events(
    company_id,case_id,event_type,actor_id,reason,payload
  ) VALUES (
    v_company_id,p_case_id,'evidence_added',v_actor,btrim(p_caption),
    jsonb_build_object('evidence_id',v_evidence_id,'evidence_type',p_evidence_type,'content_sha256',p_content_sha256)
  );
  RETURN v_evidence_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.fn_reject_discrepancy_history_mutation() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.rpc_create_discrepancy_case(text,text,text,text,jsonb,jsonb,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.rpc_transition_discrepancy_case(uuid,text,text,text) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.rpc_add_discrepancy_evidence(uuid,text,text,text,text) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.rpc_create_discrepancy_case(text,text,text,text,jsonb,jsonb,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_transition_discrepancy_case(uuid,text,text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_add_discrepancy_evidence(uuid,text,text,text,text) TO authenticated;

COMMIT;
),
  FOREIGN KEY (company_id, case_id) REFERENCES public.discrepancy_cases(company_id, id) ON DELETE RESTRICT
);

CREATE TABLE IF NOT EXISTS public.discrepancy_case_events (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  company_id uuid NOT NULL,
  case_id uuid NOT NULL REFERENCES public.discrepancy_cases(id) ON DELETE RESTRICT,
  event_type text NOT NULL,
  actor_id uuid NOT NULL,
  from_status text,
  to_status text,
  reason text,
  payload jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(payload) = 'object'),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE INDEX IF NOT EXISTS discrepancy_cases_company_status_updated_idx
  ON public.discrepancy_cases(company_id, status, updated_at DESC);
CREATE INDEX IF NOT EXISTS discrepancy_cases_company_severity_idx
  ON public.discrepancy_cases(company_id, severity, created_at DESC);
CREATE INDEX IF NOT EXISTS discrepancy_evidence_company_case_idx
  ON public.discrepancy_evidence(company_id, case_id, created_at);
CREATE INDEX IF NOT EXISTS discrepancy_case_events_company_case_idx
  ON public.discrepancy_case_events(company_id, case_id, created_at);

ALTER TABLE public.discrepancy_cases ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.discrepancy_evidence ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.discrepancy_case_events ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS discrepancy_cases_company_read ON public.discrepancy_cases;
CREATE POLICY discrepancy_cases_company_read ON public.discrepancy_cases
  FOR SELECT TO authenticated
  USING (company_id = public.current_company_id()
    AND public.fn_has_manual_permission(ARRAY['money_flow']::text[]));

DROP POLICY IF EXISTS discrepancy_evidence_company_read ON public.discrepancy_evidence;
CREATE POLICY discrepancy_evidence_company_read ON public.discrepancy_evidence
  FOR SELECT TO authenticated
  USING (company_id = public.current_company_id()
    AND public.fn_has_manual_permission(ARRAY['money_flow']::text[]));

DROP POLICY IF EXISTS discrepancy_case_events_company_read ON public.discrepancy_case_events;
CREATE POLICY discrepancy_case_events_company_read ON public.discrepancy_case_events
  FOR SELECT TO authenticated
  USING (company_id = public.current_company_id()
    AND public.fn_has_manual_permission(ARRAY['money_flow']::text[]));

REVOKE ALL ON public.discrepancy_cases, public.discrepancy_evidence, public.discrepancy_case_events
  FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON public.discrepancy_cases, public.discrepancy_evidence, public.discrepancy_case_events
  TO authenticated;

CREATE OR REPLACE FUNCTION public.fn_reject_discrepancy_history_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, public, pg_temp
AS $function$
BEGIN
  RAISE EXCEPTION 'Discrepancy history is append-only; record a new event instead'
    USING ERRCODE = '55000';
END;
$function$;

DROP TRIGGER IF EXISTS trg_discrepancy_case_events_immutable ON public.discrepancy_case_events;
CREATE TRIGGER trg_discrepancy_case_events_immutable
  BEFORE UPDATE OR DELETE ON public.discrepancy_case_events
  FOR EACH ROW EXECUTE FUNCTION public.fn_reject_discrepancy_history_mutation();
DROP TRIGGER IF EXISTS trg_discrepancy_case_events_no_truncate ON public.discrepancy_case_events;
CREATE TRIGGER trg_discrepancy_case_events_no_truncate
  BEFORE TRUNCATE ON public.discrepancy_case_events
  FOR EACH STATEMENT EXECUTE FUNCTION public.fn_reject_discrepancy_history_mutation();

CREATE OR REPLACE FUNCTION public.rpc_create_discrepancy_case(
  p_issue_key text,
  p_category text,
  p_severity text,
  p_summary text,
  p_source_refs jsonb DEFAULT '{}'::jsonb,
  p_before_snapshot jsonb DEFAULT '{}'::jsonb,
  p_after_snapshot jsonb DEFAULT '{}'::jsonb
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid := public.current_company_id();
  v_actor uuid := auth.uid();
  v_case_id uuid;
  v_existing public.discrepancy_cases%ROWTYPE;
BEGIN
  IF v_actor IS NULL OR v_company_id IS NULL THEN
    RAISE EXCEPTION 'Authenticated company context required' USING ERRCODE = '42501';
  END IF;
  PERFORM public.fn_assert_manual_permission(ARRAY['money_flow']::text[]);
  IF p_issue_key IS NULL OR length(btrim(p_issue_key)) NOT BETWEEN 1 AND 180
     OR p_summary IS NULL OR length(btrim(p_summary)) NOT BETWEEN 1 AND 1000
     OR jsonb_typeof(coalesce(p_source_refs, '{}'::jsonb)) <> 'object'
     OR jsonb_typeof(coalesce(p_before_snapshot, '{}'::jsonb)) <> 'object'
     OR jsonb_typeof(coalesce(p_after_snapshot, '{}'::jsonb)) <> 'object' THEN
    RAISE EXCEPTION 'Invalid discrepancy case identity, summary, or source references'
      USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.discrepancy_cases(
    company_id, issue_key, category, severity, summary, source_refs,
    before_snapshot, after_snapshot, created_by
  ) VALUES (
    v_company_id, btrim(p_issue_key), p_category, p_severity, btrim(p_summary),
    coalesce(p_source_refs, '{}'::jsonb), coalesce(p_before_snapshot, '{}'::jsonb),
    coalesce(p_after_snapshot, '{}'::jsonb), v_actor
  )
  ON CONFLICT (company_id, issue_key) DO NOTHING
  RETURNING id INTO v_case_id;

  IF v_case_id IS NOT NULL THEN
    INSERT INTO public.discrepancy_case_events(
      company_id, case_id, event_type, actor_id, to_status, reason, payload
    ) VALUES (
      v_company_id, v_case_id, 'case_opened', v_actor, 'open',
      'Initial discrepancy registration',
      jsonb_build_object('category',p_category,'severity',p_severity,'source_refs',coalesce(p_source_refs,'{}'::jsonb),
        'before_snapshot',coalesce(p_before_snapshot,'{}'::jsonb),'after_snapshot',coalesce(p_after_snapshot,'{}'::jsonb))
    );
    RETURN v_case_id;
  END IF;

  SELECT * INTO v_existing
  FROM public.discrepancy_cases
  WHERE company_id = v_company_id AND issue_key = btrim(p_issue_key);
  v_case_id := v_existing.id;
  IF v_case_id IS NULL THEN
    RAISE EXCEPTION 'Discrepancy case registration conflicted; retry safely'
      USING ERRCODE = '40001';
  END IF;
  IF v_existing.category IS DISTINCT FROM p_category
     OR v_existing.severity IS DISTINCT FROM p_severity
     OR v_existing.summary IS DISTINCT FROM btrim(p_summary)
     OR v_existing.source_refs IS DISTINCT FROM coalesce(p_source_refs,'{}'::jsonb)
     OR v_existing.before_snapshot IS DISTINCT FROM coalesce(p_before_snapshot,'{}'::jsonb)
     OR v_existing.after_snapshot IS DISTINCT FROM coalesce(p_after_snapshot,'{}'::jsonb) THEN
    RAISE EXCEPTION 'Issue key already exists with different source evidence; refusing unsafe idempotent replay'
      USING ERRCODE = '22023';
  END IF;
  RETURN v_case_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.rpc_transition_discrepancy_case(
  p_case_id uuid,
  p_to_status text,
  p_reason text,
  p_root_cause text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid := public.current_company_id();
  v_actor uuid := auth.uid();
  v_case public.discrepancy_cases%ROWTYPE;
  v_allowed boolean := false;
  v_now timestamptz := clock_timestamp();
BEGIN
  IF v_actor IS NULL OR v_company_id IS NULL THEN
    RAISE EXCEPTION 'Authenticated company context required' USING ERRCODE = '42501';
  END IF;
  PERFORM public.fn_assert_manual_permission(ARRAY['money_flow']::text[]);
  IF p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 1000 THEN
    RAISE EXCEPTION 'A reason between 1 and 1000 characters is required' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_case FROM public.discrepancy_cases
  WHERE id = p_case_id AND company_id = v_company_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Discrepancy case not found in active company' USING ERRCODE = '42501';
  END IF;

  v_allowed := CASE
    WHEN v_case.status = 'open' AND p_to_status = 'investigating' THEN true
    WHEN v_case.status = 'investigating' AND p_to_status = 'awaiting_approval' THEN true
    WHEN v_case.status = 'awaiting_approval' AND p_to_status = 'resolved'
      AND v_case.investigation_submitted_by IS NOT NULL
      AND v_case.investigation_submitted_by <> v_actor THEN true
    WHEN v_case.status = 'resolved' AND p_to_status = 'verified'
      AND v_case.resolved_by IS NOT NULL AND v_case.resolved_by <> v_actor THEN true
    WHEN v_case.status = 'verified' AND p_to_status = 'closed'
      AND v_case.verified_by IS NOT NULL AND v_case.verified_by <> v_actor THEN true
    ELSE false
  END;
  IF NOT v_allowed THEN
    RAISE EXCEPTION 'Invalid discrepancy lifecycle transition or separation-of-duties violation'
      USING ERRCODE = '55000';
  END IF;
  IF p_to_status = 'resolved' AND (p_root_cause IS NULL OR length(btrim(p_root_cause)) NOT BETWEEN 1 AND 1000) THEN
    RAISE EXCEPTION 'Resolution requires a documented root cause; Unknown / Under Investigation is allowed'
      USING ERRCODE = '22023';
  END IF;

  UPDATE public.discrepancy_cases SET
    status = p_to_status,
    assigned_to = CASE WHEN p_to_status = 'investigating' THEN v_actor ELSE assigned_to END,
    investigation_submitted_by = CASE WHEN p_to_status = 'awaiting_approval' THEN v_actor ELSE investigation_submitted_by END,
    resolved_by = CASE WHEN p_to_status = 'resolved' THEN v_actor ELSE resolved_by END,
    verified_by = CASE WHEN p_to_status = 'verified' THEN v_actor ELSE verified_by END,
    closed_by = CASE WHEN p_to_status = 'closed' THEN v_actor ELSE closed_by END,
    root_cause = CASE WHEN p_to_status = 'resolved' THEN btrim(p_root_cause) ELSE root_cause END,
    updated_at = v_now
  WHERE id = p_case_id AND company_id = v_company_id;

  INSERT INTO public.discrepancy_case_events(
    company_id, case_id, event_type, actor_id, from_status, to_status, reason, payload
  ) VALUES (
    v_company_id, p_case_id, 'status_transition', v_actor, v_case.status, p_to_status,
    btrim(p_reason), jsonb_build_object('root_cause', CASE WHEN p_to_status='resolved' THEN btrim(p_root_cause) ELSE NULL END)
  );
  RETURN jsonb_build_object('case_id',p_case_id,'status',p_to_status,'updated_at',v_now);
END;
$function$;

CREATE OR REPLACE FUNCTION public.rpc_add_discrepancy_evidence(
  p_case_id uuid,
  p_evidence_type text,
  p_storage_uri text,
  p_content_sha256 text,
  p_caption text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid := public.current_company_id();
  v_actor uuid := auth.uid();
  v_evidence_id uuid;
BEGIN
  IF v_actor IS NULL OR v_company_id IS NULL THEN
    RAISE EXCEPTION 'Authenticated company context required' USING ERRCODE = '42501';
  END IF;
  PERFORM public.fn_assert_manual_permission(ARRAY['money_flow']::text[]);
  IF p_caption IS NULL OR length(btrim(p_caption)) NOT BETWEEN 1 AND 1000
     OR (p_storage_uri IS NULL AND p_content_sha256 IS NULL)
     OR (p_content_sha256 IS NOT NULL AND p_content_sha256 !~ '^[0-9a-f]{64}$') THEN
    RAISE EXCEPTION 'Evidence requires a caption and a storage reference or valid SHA-256 hash'
      USING ERRCODE = '22023';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.discrepancy_cases
    WHERE id = p_case_id AND company_id = v_company_id
  ) THEN
    RAISE EXCEPTION 'Discrepancy case not found in active company' USING ERRCODE = '42501';
  END IF;
  INSERT INTO public.discrepancy_evidence(
    company_id,case_id,evidence_type,storage_uri,content_sha256,caption,added_by
  ) VALUES (
    v_company_id,p_case_id,p_evidence_type,p_storage_uri,p_content_sha256,btrim(p_caption),v_actor
  ) RETURNING id INTO v_evidence_id;

  INSERT INTO public.discrepancy_case_events(
    company_id,case_id,event_type,actor_id,reason,payload
  ) VALUES (
    v_company_id,p_case_id,'evidence_added',v_actor,btrim(p_caption),
    jsonb_build_object('evidence_id',v_evidence_id,'evidence_type',p_evidence_type,'content_sha256',p_content_sha256)
  );
  RETURN v_evidence_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.fn_reject_discrepancy_history_mutation() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.rpc_create_discrepancy_case(text,text,text,text,jsonb,jsonb,jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.rpc_transition_discrepancy_case(uuid,text,text,text) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.rpc_add_discrepancy_evidence(uuid,text,text,text,text) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.rpc_create_discrepancy_case(text,text,text,text,jsonb,jsonb,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_transition_discrepancy_case(uuid,text,text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_add_discrepancy_evidence(uuid,text,text,text,text) TO authenticated;

COMMIT;
