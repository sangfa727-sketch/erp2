\set ON_ERROR_STOP on
CREATE SCHEMA IF NOT EXISTS extensions;
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;
CREATE SCHEMA IF NOT EXISTS auth;
\i supabase/tests/shipment_cost_foundation_fixture.sql
ALTER TABLE public.companies ADD COLUMN accounting_timezone text NOT NULL DEFAULT 'Asia/Yangon';
ALTER TABLE public.profiles ADD COLUMN auth_user_id text, ADD COLUMN role text NOT NULL DEFAULT 'staff',
 ADD COLUMN is_active boolean NOT NULL DEFAULT true, ADD COLUMN is_deleted boolean NOT NULL DEFAULT false,
 ADD COLUMN created_at timestamptz NOT NULL DEFAULT now();
CREATE TABLE public.audit_events(id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,company_id uuid NOT NULL,user_id uuid,event_name text NOT NULL,payload_json jsonb NOT NULL DEFAULT '{}'::jsonb);
CREATE OR REPLACE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $fn$
 SELECT nullif(current_setting('test.user_id',true),'')::uuid
$fn$;

CREATE OR REPLACE FUNCTION public.fn_transport_assert_access()
RETURNS TABLE(company_id uuid,user_id uuid)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
DECLARE v_company uuid:=public.current_company_id(); v_auth_user uuid:=auth.uid(); v_user uuid;
BEGIN
 IF v_company IS NULL OR v_auth_user IS NULL THEN
  RAISE EXCEPTION 'Shipment permission denied' USING ERRCODE='42501';
 END IF;
 SELECT p.id INTO v_user FROM public.profiles p
 WHERE p.auth_user_id=v_auth_user::text AND p.company_id=v_company
   AND coalesce(p.is_active,true)=true AND coalesce(p.is_deleted,false)=false
 ORDER BY p.created_at NULLS LAST,p.id LIMIT 1;
 IF v_user IS NULL OR NOT public.fn_has_manual_permission(ARRAY['shipments']) THEN
  RAISE EXCEPTION 'Shipment permission denied' USING ERRCODE='42501';
 END IF;
 RETURN QUERY SELECT v_company,v_user;
END
$fn$;
