\set ON_ERROR_STOP on
DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
END
$roles$;
CREATE SCHEMA IF NOT EXISTS auth;
CREATE SCHEMA IF NOT EXISTS extensions;
CREATE EXTENSION IF NOT EXISTS "uuid-ossp" WITH SCHEMA extensions;
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;
CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE AS $fn$
  SELECT nullif(current_setting('test.user_id',true),'')::uuid
$fn$;

CREATE TABLE public.profiles(
 id uuid PRIMARY KEY, auth_user_id text, company_id uuid, role text DEFAULT 'staff', permissions text[],
 is_active boolean DEFAULT true, is_deleted boolean DEFAULT false, created_at timestamptz DEFAULT now()
);
CREATE OR REPLACE FUNCTION public.current_company_id()
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $fn$
 SELECT p.company_id FROM public.profiles p
 WHERE p.auth_user_id=auth.uid()::text AND coalesce(p.is_active,true) AND NOT coalesce(p.is_deleted,false)
 ORDER BY p.created_at,p.id LIMIT 1
$fn$;
CREATE OR REPLACE FUNCTION public.fn_has_manual_permission(p_required_permissions text[])
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $fn$
DECLARE v_role text; v_permissions text[];
BEGIN
 IF auth.uid() IS NULL OR public.current_company_id() IS NULL OR p_required_permissions IS NULL THEN RETURN false; END IF;
 SELECT lower(btrim(coalesce(p.role,''))),p.permissions INTO v_role,v_permissions
 FROM public.profiles p
 WHERE p.auth_user_id=auth.uid()::text AND p.company_id=public.current_company_id()
   AND coalesce(p.is_active,true) AND NOT coalesce(p.is_deleted,false)
 ORDER BY p.created_at,p.id LIMIT 1;
 IF v_role='owner' THEN RETURN true; END IF;
 RETURN EXISTS (
   SELECT 1 FROM unnest(coalesce(v_permissions,array[]::text[])) granted(permission)
   JOIN unnest(p_required_permissions) required(permission)
     ON lower(granted.permission)=lower(required.permission) OR lower(granted.permission)='all'
 );
END
$fn$;
CREATE OR REPLACE FUNCTION public.fn_assert_manual_permission(p_modules text[])
RETURNS void LANGUAGE plpgsql STABLE AS $fn$
BEGIN
 IF NOT public.fn_has_manual_permission(p_modules) THEN
   RAISE EXCEPTION 'Permission denied' USING ERRCODE='42501';
 END IF;
END
$fn$;

CREATE TABLE public.contacts(
 id uuid PRIMARY KEY, company_id uuid NOT NULL, contact_type text DEFAULT 'supplier',
 is_deleted boolean DEFAULT false, current_balance numeric(18,2) DEFAULT 0
);
CREATE TABLE public.bank_accounts(
 id uuid PRIMARY KEY, company_id uuid NOT NULL, is_active boolean DEFAULT true,
 is_deleted boolean DEFAULT false, current_balance numeric(18,2) DEFAULT 0
);
CREATE TABLE public.damaged_stock(
 id uuid PRIMARY KEY, company_id uuid NOT NULL, supplier_id uuid,
 source_grn_id uuid, qty numeric(18,2) NOT NULL, qty_remaining numeric(18,2) NOT NULL,
 status text NOT NULL, disposition text NOT NULL
);
CREATE TABLE public.damaged_stock_dispositions(
 id uuid PRIMARY KEY, company_id uuid NOT NULL, damaged_stock_id uuid NOT NULL,
 action text NOT NULL, quantity numeric(18,2) NOT NULL,
 supplier_amount numeric(18,2) NOT NULL, freight_loss_amount numeric(18,2) NOT NULL,
 ledger_entry_group_id uuid, idempotency_key text NOT NULL, request_hash text NOT NULL,
 note text, created_by uuid NOT NULL
);
CREATE TABLE public.ledger(
 id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, company_id uuid NOT NULL,
 account_code text NOT NULL, debit numeric(18,2) NOT NULL DEFAULT 0,
 credit numeric(18,2) NOT NULL DEFAULT 0, ref_id uuid, entry_group_id uuid NOT NULL,
 description text, bank_account_id uuid, reversal_of_entry_group_id uuid, reversal_reason text
);
CREATE TABLE public.audit_events(
 id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, company_id uuid NOT NULL,
 user_id uuid, event_name text, payload_json jsonb
);

-- Seed a pre-existing Supplier Return before the lifecycle migration. The migration
-- must backfill it as legacy_review, never assume that its supplier credit is unsettled.
INSERT INTO public.profiles(id,auth_user_id,company_id,role,permissions,is_active,is_deleted)
VALUES ('cccccccc-cccc-4ccc-8ccc-cccccccccccc',
        'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','owner',NULL,true,false),
       ('cccccccc-cccc-4ccc-8ccc-ccccccccccce',
        'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbc',
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','staff',ARRAY['dashboard'],true,false);
INSERT INTO public.contacts(id,company_id,contact_type,current_balance)
VALUES ('dddddddd-dddd-4ddd-8ddd-dddddddddddd',
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','supplier',0);
INSERT INTO public.damaged_stock(
 id,company_id,supplier_id,source_grn_id,qty,qty_remaining,status,disposition
) VALUES (
 '99999999-9999-4999-8999-999999999999',
 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
 'dddddddd-dddd-4ddd-8ddd-dddddddddddd',
 'aaaaaaaa-9999-4999-8999-999999999999',
 5,3,'pending','partially_disposed'
);
INSERT INTO public.damaged_stock_dispositions(
 id,company_id,damaged_stock_id,action,quantity,supplier_amount,freight_loss_amount,
 ledger_entry_group_id,idempotency_key,request_hash,note,created_by
) VALUES (
 '99999999-9999-4999-8999-999999999998',
 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
 '99999999-9999-4999-8999-999999999999',
 'supplier_return',2,20,4,
 '99999999-9999-4999-8999-999999999997',
 'legacy-return-0001','legacy-hash','historical return',
 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'
);
