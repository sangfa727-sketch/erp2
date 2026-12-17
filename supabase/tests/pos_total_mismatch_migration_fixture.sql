\set ON_ERROR_STOP on

DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN; END IF;
END
$roles$;

CREATE SCHEMA IF NOT EXISTS auth;
CREATE SCHEMA IF NOT EXISTS extensions;

CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid
LANGUAGE sql
STABLE
AS $function$
  SELECT nullif(current_setting('test.user_id', true), '')::uuid;
$function$;

CREATE TABLE public.profiles (
  id uuid PRIMARY KEY,
  auth_user_id text
);

CREATE TABLE public.audit_events (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  company_id uuid NOT NULL,
  user_id uuid,
  request_id uuid,
  event_name text NOT NULL,
  payload_json jsonb NOT NULL DEFAULT '{}'::jsonb
);

-- This is the exact pre-migration audit-only block expected by the forward
-- migration. The fixture is synthetic and isolated from Production.
CREATE OR REPLACE FUNCTION public.rpc_post_pos_sale_from_draft(
  p_request_id uuid,
  p_idempotency_key text,
  p_draft jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  v_items_total numeric(18,2) := coalesce(nullif(p_draft->>'items_total','')::numeric(18,2), 0);
  v_grand_total numeric(18,2) := coalesce(nullif(p_draft->>'grand_total','')::numeric(18,2), 0);
  v_external_ref text := nullif(p_draft->>'external_ref','');
BEGIN
  IF abs(v_items_total - v_grand_total) > 0.05 THEN
    INSERT INTO public.audit_events(company_id, user_id, request_id, event_name, payload_json)
    VALUES (
      v_company_id,
      (SELECT id FROM public.profiles WHERE auth_user_id = auth.uid()::text LIMIT 1),
      p_request_id,
      'POS_SALE_TOTAL_MISMATCH',
      jsonb_build_object('items_total', v_items_total, 'grand_total', v_grand_total, 'external_ref', v_external_ref)
    );
  END IF;

  RETURN jsonb_build_object('status','POSTED');
END;
$function$;

-- Simulate the broad historical grants that the migration must narrow.
GRANT EXECUTE ON FUNCTION public.rpc_post_pos_sale_from_draft(uuid,text,jsonb)
  TO PUBLIC, anon, authenticated, service_role;
