-- Isolated fixture for the read-only Audit Trail RPC.
DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN; END IF;
END
$roles$;
CREATE SCHEMA IF NOT EXISTS auth;
CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE AS
$$ SELECT nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;

CREATE TABLE public.companies (id uuid primary key, accounting_timezone text not null);
INSERT INTO public.companies(id,accounting_timezone) VALUES
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Asia/Yangon'),
 ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','Asia/Yangon');
CREATE TABLE public.profiles (
  id uuid primary key,
  company_id uuid not null,
  full_name text not null,
  auth_user_id text,
  role text not null default 'staff'
);
CREATE TABLE public.audit_events (
  id uuid primary key,
  company_id uuid not null,
  user_id uuid,
  request_id uuid,
  event_name text not null,
  payload_json jsonb not null,
  created_at timestamptz not null
);
CREATE TABLE public.audit_event_archive (
  event_id uuid primary key,
  company_id uuid not null,
  user_id uuid,
  request_id uuid,
  event_name text not null,
  payload_json jsonb not null,
  created_at timestamptz not null,
  archived_at timestamptz not null,
  archived_by uuid,
  archive_reason text not null
);
CREATE OR REPLACE FUNCTION public.current_company_id()
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $$ SELECT nullif(current_setting('test.company_id',true),'')::uuid $$;
CREATE OR REPLACE FUNCTION public.fn_has_manual_permission(p_required_permissions text[])
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $$ SELECT coalesce(current_setting('test.audit_permission',true),'false')='true'
          AND p_required_permissions @> ARRAY['audit_trail']::text[] $$;

INSERT INTO public.profiles(id,company_id,full_name,auth_user_id,role) VALUES
 ('10000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Owner A','90000000-0000-4000-8000-000000000001','owner'),
 ('20000000-0000-4000-8000-000000000002','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','Owner B','90000000-0000-4000-8000-000000000002','owner');
INSERT INTO public.audit_events(id,company_id,user_id,request_id,event_name,payload_json,created_at) VALUES
 ('30000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','10000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000001','POS_SALE_POSTED','{"transaction_id":"TR-0001","total":2500,"actor_auth_user_id":"90000000-0000-4000-8000-000000000001"}'::jsonb,'2026-12-20T10:00:00Z'),
 ('30000000-0000-4000-8000-000000000002','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','20000000-0000-4000-8000-000000000002',null,'SECRET_COMPANY_B_EVENT','{"secret":"must not leak"}'::jsonb,'2026-12-20T11:00:00Z'),
 ('30000000-0000-4000-8000-000000000003','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',null,null,'LEGACY_POS_SALE_POSTED','{"transaction_id":"TR-LEGACY-1"}'::jsonb,'2026-12-18T10:00:00Z');
INSERT INTO public.audit_event_archive(event_id,company_id,user_id,request_id,event_name,payload_json,created_at,archived_at,archived_by,archive_reason) VALUES
 ('50000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','10000000-0000-4000-8000-000000000001',null,'manual_bank_account_updated','{"before":{"active":true},"after":{"active":false}}'::jsonb,'2026-12-19T09:00:00Z','2026-12-21T00:00:00Z',null,'retention');

ALTER TABLE public.audit_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.audit_event_archive ENABLE ROW LEVEL SECURITY;
GRANT SELECT ON public.audit_events, public.audit_event_archive TO authenticated;
CREATE POLICY audit_events_select ON public.audit_events
  FOR SELECT TO authenticated
  USING (company_id = public.current_company_id() AND public.fn_has_manual_permission(array['audit_trail']::text[]));
CREATE POLICY audit_event_archive_company_read ON public.audit_event_archive
  FOR SELECT TO authenticated
  USING (company_id = public.current_company_id() AND public.fn_has_manual_permission(array['audit_trail']::text[]));
