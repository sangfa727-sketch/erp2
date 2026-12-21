\set ON_ERROR_STOP on
DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN; END IF;
END
$roles$;
CREATE EXTENSION IF NOT EXISTS pgcrypto;
CREATE TABLE public.companies(id uuid PRIMARY KEY);
CREATE TABLE public.profiles(id uuid PRIMARY KEY,company_id uuid NOT NULL);
CREATE TABLE public.contacts(
 id uuid PRIMARY KEY,company_id uuid NOT NULL,contact_type text NOT NULL,
 is_deleted boolean NOT NULL DEFAULT false,contact_name text NOT NULL DEFAULT ''
);
CREATE TABLE public.purchases(id uuid PRIMARY KEY,company_id uuid NOT NULL,supplier_id uuid NOT NULL,po_no text NOT NULL DEFAULT '');
CREATE TABLE public.products(
 id uuid PRIMARY KEY,company_id uuid NOT NULL,unit text NOT NULL,is_deleted boolean NOT NULL DEFAULT false
);
CREATE TABLE public.purchase_items(
 id uuid PRIMARY KEY,purchase_id uuid NOT NULL,product_id uuid NOT NULL,qty numeric NOT NULL,received_qty numeric NOT NULL DEFAULT 0,unit_price numeric NOT NULL DEFAULT 1
);
CREATE TABLE public.bank_accounts(
 id uuid PRIMARY KEY,company_id uuid NOT NULL,is_active boolean NOT NULL DEFAULT true,
 is_deleted boolean NOT NULL DEFAULT false
);
CREATE TABLE public.shipments(
 id uuid PRIMARY KEY,company_id uuid NOT NULL,ref_type text,ref_id uuid,
 status text NOT NULL,total_charge numeric(18,2) NOT NULL,currency_code text
);
CREATE TABLE public.grn(
 id uuid PRIMARY KEY,company_id uuid NOT NULL,purchase_id uuid NOT NULL,received_date date,
 UNIQUE(company_id,id)
);
CREATE TABLE public.ledger(
 id bigserial PRIMARY KEY,company_id uuid NOT NULL,account_code text NOT NULL,
 debit numeric NOT NULL DEFAULT 0,credit numeric NOT NULL DEFAULT 0,
 entry_group_id uuid NOT NULL,ref_id uuid NOT NULL,description text,
 created_at timestamptz NOT NULL DEFAULT now()
);
CREATE OR REPLACE FUNCTION public.current_company_id()
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp AS $fn$
 SELECT nullif(current_setting('test.company_id',true),'')::uuid
$fn$;
CREATE OR REPLACE FUNCTION public.fn_has_manual_permission(p_required_permissions text[])
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp AS $fn$
 SELECT coalesce(current_setting('test.permissions',true),'')='all'
   OR EXISTS(
     SELECT 1 FROM unnest(string_to_array(coalesce(current_setting('test.permissions',true),''),',')) AS granted(permission)
     WHERE lower(trim(granted.permission))=ANY(
       SELECT lower(required.permission) FROM unnest(p_required_permissions) AS required(permission)
     )
   )
$fn$;
-- Mirror the production assertion boundary: the predicate decides access;
-- the assertion converts denial into SQLSTATE 42501 for SECURITY DEFINER RPCs.
CREATE OR REPLACE FUNCTION public.fn_assert_manual_permission(p_required_permissions text[])
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp AS $fn$
BEGIN
  IF NOT public.fn_has_manual_permission(p_required_permissions) THEN
    RAISE EXCEPTION 'Permission denied' USING ERRCODE='42501';
  END IF;
END
$fn$;
