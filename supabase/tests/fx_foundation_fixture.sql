\set ON_ERROR_STOP on
DO $r$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
 IF NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
 IF NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN; END IF;
END $r$;
CREATE SCHEMA IF NOT EXISTS extensions;
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;
CREATE SCHEMA IF NOT EXISTS auth;
CREATE TABLE public.companies(id uuid PRIMARY KEY);
CREATE TABLE public.profiles(id uuid PRIMARY KEY,company_id uuid NOT NULL,auth_user_id text NOT NULL,role text NOT NULL DEFAULT 'staff',is_active boolean NOT NULL DEFAULT true,is_deleted boolean NOT NULL DEFAULT false,created_at timestamptz NOT NULL DEFAULT now());
CREATE TABLE public.audit_events(id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,company_id uuid NOT NULL,user_id uuid,event_name text NOT NULL,payload_json jsonb NOT NULL DEFAULT '{}'::jsonb);
CREATE OR REPLACE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $f$ SELECT nullif(current_setting('test.user_id',true),'')::uuid $f$;
CREATE OR REPLACE FUNCTION public.current_company_id() RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $f$ SELECT nullif(current_setting('test.company_id',true),'')::uuid $f$;
CREATE OR REPLACE FUNCTION public.fn_has_manual_permission(p_required_permissions text[]) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $f$ SELECT coalesce(current_setting('test.permissions',true),'')='all' OR EXISTS(SELECT 1 FROM unnest(string_to_array(coalesce(current_setting('test.permissions',true),''),',')) g(permission) WHERE lower(trim(g.permission))=ANY(SELECT lower(r.permission) FROM unnest(p_required_permissions) r(permission))) $f$;
