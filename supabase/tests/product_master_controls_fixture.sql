\set ON_ERROR_STOP on
DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN; END IF;
END
$roles$;

CREATE SCHEMA IF NOT EXISTS auth;
GRANT USAGE ON SCHEMA auth TO authenticated;
CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE AS $fn$
  SELECT nullif(current_setting('test.user_id', true), '')::uuid
$fn$;

CREATE TABLE public.companies(id uuid PRIMARY KEY, name text NOT NULL);
CREATE TABLE public.profiles(
  id uuid PRIMARY KEY,
  auth_user_id text NOT NULL,
  company_id uuid NOT NULL REFERENCES public.companies(id),
  role text NOT NULL DEFAULT 'staff',
  permissions text[] NOT NULL DEFAULT '{}',
  is_active boolean NOT NULL DEFAULT true,
  is_deleted boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE OR REPLACE FUNCTION public.current_company_id()
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp AS $fn$
  SELECT p.company_id
  FROM public.profiles p
  WHERE p.auth_user_id=auth.uid()::text
    AND p.is_active AND NOT p.is_deleted
  ORDER BY p.created_at,p.id LIMIT 1
$fn$;
CREATE OR REPLACE FUNCTION public.fn_assert_manual_permission(p_required_permissions text[])
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp AS $fn$
BEGIN
  IF auth.uid() IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.auth_user_id=auth.uid()::text
      AND p.is_active AND NOT p.is_deleted
      AND (lower(p.role)='owner' OR p.permissions && p_required_permissions)
  ) THEN
    RAISE EXCEPTION 'Permission denied' USING ERRCODE='42501';
  END IF;
END
$fn$;

CREATE TABLE public.categories(
  id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  company_id uuid NOT NULL REFERENCES public.companies(id),
  name text NOT NULL
);
CREATE TABLE public.products(
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id),
  category_id integer,
  sku text NOT NULL,
  name text NOT NULL,
  base_cost numeric(18,4) NOT NULL DEFAULT 0,
  landing_cost numeric(18,4),
  selling_price numeric(18,2) NOT NULL DEFAULT 0,
  stock_qty numeric(18,2) NOT NULL DEFAULT 0,
  reorder_level numeric(18,2) NOT NULL DEFAULT 5,
  is_deleted boolean NOT NULL DEFAULT false,
  unit text DEFAULT 'ခု',
  min_selling_price numeric,
  max_selling_price numeric,
  ai_price_negotiable boolean NOT NULL DEFAULT false
);
CREATE TABLE public.audit_events(
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  company_id uuid NOT NULL,
  user_id uuid,
  event_name text NOT NULL,
  payload_json jsonb NOT NULL DEFAULT '{}',
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE public.purchases(
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL,
  is_received boolean NOT NULL DEFAULT false
);
CREATE TABLE public.purchase_items(
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  purchase_id uuid NOT NULL REFERENCES public.purchases(id),
  product_id uuid NOT NULL REFERENCES public.products(id),
  qty numeric(18,2) NOT NULL,
  received_qty numeric(18,2) NOT NULL DEFAULT 0
);
CREATE TABLE public.damaged_stock(
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  product_id uuid NOT NULL REFERENCES public.products(id),
  status text NOT NULL DEFAULT 'pending',
  qty numeric(18,2) NOT NULL,
  qty_remaining numeric(18,2)
);

GRANT USAGE ON SCHEMA public TO authenticated;
GRANT SELECT, UPDATE, DELETE ON public.products TO authenticated;
GRANT SELECT ON public.profiles, public.companies, public.categories, public.purchases,
  public.purchase_items, public.audit_events TO authenticated;
GRANT INSERT, UPDATE, DELETE ON public.audit_events TO authenticated;

INSERT INTO public.companies(id,name) VALUES
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Company A'),
 ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','Company B');
INSERT INTO public.profiles(id,auth_user_id,company_id,role,permissions) VALUES
 ('cccccccc-cccc-4ccc-8ccc-cccccccccccc','dddddddd-dddd-4ddd-8ddd-dddddddddddd',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','owner','{}'),
 ('cccccccc-cccc-4ccc-8ccc-cccccccccccd','ffffffff-ffff-4fff-8fff-ffffffffffff',
  'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','owner','{}'),
 ('cccccccc-cccc-4ccc-8ccc-ccccccccccce','eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','staff','{}');

INSERT INTO public.products(id,company_id,sku,name,base_cost,landing_cost,selling_price,stock_qty)
VALUES
 ('11111111-1111-4111-8111-111111111111','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','SKU-A1','Editable Product',100,125,200,0),
 ('22222222-2222-4222-8222-222222222222','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','SKU-B1','Tenant B Product',80,90,150,0),
 ('33333333-3333-4333-8333-333333333333','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','SKU-A2','Has Stock',50,60,100,5),
 ('44444444-4444-4444-8444-444444444444','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','SKU-A3','Pending Purchase',40,45,90,0),
 ('55555555-5555-4555-8555-555555555555','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','SKU-A4','Archive Me',25,30,70,0),
 ('77777777-7777-4777-8777-777777777777','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','SKU-A5','Pending Damage',25,30,70,0),
 ('66666666-6666-4666-8666-666666666667','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','SKU-A6','Legacy Null Unit',10,12,20,0); 
UPDATE public.products SET unit=NULL
WHERE id='66666666-6666-4666-8666-666666666667';
-- Legacy archived test fixtures model the user's confirmed non-live stock data.
-- Migration must preserve both the archive flag and exact quantities.
INSERT INTO public.products(id,company_id,sku,name,base_cost,landing_cost,selling_price,stock_qty,is_deleted)
VALUES
 ('99999999-9999-4999-8999-999999999991','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','LEGACY-ARCH-A','Legacy archived test stock A',10,12,20,228,true),
 ('99999999-9999-4999-8999-999999999992','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','LEGACY-ARCH-B','Legacy archived test stock B',10,12,20,20,true);
INSERT INTO public.purchases(id,company_id,is_received)
VALUES ('66666666-6666-4666-8666-666666666666','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
INSERT INTO public.purchase_items(purchase_id,product_id,qty,received_qty)
VALUES ('66666666-6666-4666-8666-666666666666',
        '44444444-4444-4444-8444-444444444444',10,0);
INSERT INTO public.damaged_stock(product_id,status,qty,qty_remaining)
VALUES ('77777777-7777-4777-8777-777777777777','pending',2,2);
