-- Retain audit evidence when a company is deleted and prevent API roles
-- from mutating or truncating the audit store.
-- This migration is additive: existing audit_events rows remain untouched.

CREATE TABLE IF NOT EXISTS public.audit_event_archive (
  event_id uuid PRIMARY KEY,
  company_id uuid NOT NULL,
  user_id uuid,
  request_id uuid,
  event_name text NOT NULL,
  payload_json jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL,
  archived_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  archived_by uuid,
  archive_reason text NOT NULL DEFAULT 'source_row_deleted'
);

CREATE INDEX IF NOT EXISTS audit_event_archive_company_created_idx
  ON public.audit_event_archive (company_id, created_at DESC);

ALTER TABLE public.audit_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.audit_event_archive ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS audit_event_archive_company_read
  ON public.audit_event_archive;
CREATE POLICY audit_event_archive_company_read
  ON public.audit_event_archive
  FOR SELECT TO authenticated
  USING (company_id = public.get_my_company_id());

CREATE OR REPLACE FUNCTION public.fn_archive_audit_event_before_delete()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
BEGIN
  INSERT INTO public.audit_event_archive (
    event_id, company_id, user_id, request_id,
    event_name, payload_json, created_at, archived_by, archive_reason
  )
  VALUES (
    OLD.id, OLD.company_id, OLD.user_id, OLD.request_id,
    OLD.event_name, OLD.payload_json, OLD.created_at, auth.uid(),
    coalesce(nullif(current_setting('app.audit_archive_reason', true), ''), 'source_row_deleted')
  )
  ON CONFLICT (event_id) DO NOTHING;

  RETURN OLD;
END;
$function$;

CREATE OR REPLACE FUNCTION public.fn_reject_audit_event_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, public, pg_temp
AS $function$
BEGIN
  RAISE EXCEPTION 'Audit history is immutable; create a corrective event instead'
    USING ERRCODE = '55000';
END;
$function$;

CREATE OR REPLACE FUNCTION public.fn_reject_audit_event_truncate()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, public, pg_temp
AS $function$
BEGIN
  RAISE EXCEPTION 'Audit history cannot be truncated'
    USING ERRCODE = '55000';
END;
$function$;

DROP TRIGGER IF EXISTS trg_audit_events_archive_before_delete
  ON public.audit_events;
CREATE TRIGGER trg_audit_events_archive_before_delete
BEFORE DELETE ON public.audit_events
FOR EACH ROW EXECUTE FUNCTION public.fn_archive_audit_event_before_delete();

DROP TRIGGER IF EXISTS trg_audit_events_reject_update
  ON public.audit_events;
CREATE TRIGGER trg_audit_events_reject_update
BEFORE UPDATE ON public.audit_events
FOR EACH ROW EXECUTE FUNCTION public.fn_reject_audit_event_mutation();

DROP TRIGGER IF EXISTS trg_audit_events_reject_truncate
  ON public.audit_events;
CREATE TRIGGER trg_audit_events_reject_truncate
BEFORE TRUNCATE ON public.audit_events
FOR EACH STATEMENT EXECUTE FUNCTION public.fn_reject_audit_event_truncate();

DROP TRIGGER IF EXISTS trg_audit_event_archive_reject_update
  ON public.audit_event_archive;
CREATE TRIGGER trg_audit_event_archive_reject_update
BEFORE UPDATE ON public.audit_event_archive
FOR EACH ROW EXECUTE FUNCTION public.fn_reject_audit_event_mutation();

DROP TRIGGER IF EXISTS trg_audit_event_archive_reject_delete
  ON public.audit_event_archive;
CREATE TRIGGER trg_audit_event_archive_reject_delete
BEFORE DELETE ON public.audit_event_archive
FOR EACH ROW EXECUTE FUNCTION public.fn_reject_audit_event_mutation();

DROP TRIGGER IF EXISTS trg_audit_event_archive_reject_truncate
  ON public.audit_event_archive;
CREATE TRIGGER trg_audit_event_archive_reject_truncate
BEFORE TRUNCATE ON public.audit_event_archive
FOR EACH STATEMENT EXECUTE FUNCTION public.fn_reject_audit_event_truncate();

-- Trusted SECURITY DEFINER RPCs owned by the database owner continue to write
-- audit_events. Browser and service API roles receive read-only access.
REVOKE ALL ON TABLE public.audit_events
  FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.audit_events TO authenticated, service_role;

REVOKE ALL ON TABLE public.audit_event_archive
  FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.audit_event_archive TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.fn_archive_audit_event_before_delete()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_reject_audit_event_mutation()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_reject_audit_event_truncate()
  FROM PUBLIC, anon, authenticated, service_role;

-- Preserve the existing active-tenant Owner authorization while marking all
-- events archived by the destructive workflow with an explicit reason.
CREATE OR REPLACE FUNCTION public.fn_delete_own_account()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  v_company_id := public.current_company_id();
  IF v_company_id IS NULL THEN
    RAISE EXCEPTION 'Active company profile not found' USING ERRCODE = '42501';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.auth_user_id = auth.uid()::text
      AND p.company_id = v_company_id
      AND lower(btrim(coalesce(p.role, ''))) = 'owner'
      AND coalesce(p.is_active, true) = true
      AND coalesce(p.is_deleted, false) = false
  ) THEN
    RAISE EXCEPTION 'Only the active Owner of this company can delete the company account'
      USING ERRCODE = '42501';
  END IF;

  PERFORM set_config('app.audit_archive_reason', 'company_deletion', true);
  PERFORM public.fn_delete_own_account_legacy();
END;
$function$;

REVOKE ALL ON FUNCTION public.fn_delete_own_account() FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.fn_delete_own_account() TO authenticated;
