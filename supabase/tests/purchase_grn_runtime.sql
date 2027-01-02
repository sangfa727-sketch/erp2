\set ON_ERROR_STOP on
-- Disposable PostgreSQL 17 runtime fixture. Never run against Production.
DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN; END IF;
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

CREATE TABLE public.companies(
 id uuid PRIMARY KEY, name text DEFAULT 'Synthetic', accounting_timezone text NOT NULL DEFAULT 'Asia/Yangon',
 allow_negative_stock boolean DEFAULT false, is_active boolean DEFAULT true, created_at timestamptz DEFAULT now(),
 receipt_header text DEFAULT '', receipt_footer text DEFAULT '', show_logo boolean DEFAULT true,
 printer_paper text DEFAULT 'thermal80', printer_connection text DEFAULT 'browser', printer_ip text DEFAULT '',
 printer_auto_print boolean DEFAULT false, allow_price_edit boolean DEFAULT false, address text, phone text,
 email text, logo_url text, admin_permission_ceiling text[] NOT NULL DEFAULT '{}'
);
CREATE TABLE public.roles(
 id uuid PRIMARY KEY, company_id uuid, name text NOT NULL, permissions jsonb NOT NULL DEFAULT '[]'::jsonb,
 created_at timestamptz DEFAULT now()
);
CREATE TABLE public.profiles(
 id uuid PRIMARY KEY, auth_user_id text NOT NULL, company_id uuid NOT NULL, role text DEFAULT 'staff',
 permissions text[] DEFAULT '{}', role_id uuid, is_active boolean DEFAULT true, is_deleted boolean DEFAULT false,
 created_at timestamptz DEFAULT now(), full_name text
);
CREATE OR REPLACE FUNCTION public.current_company_id()
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $fn$
 SELECT p.company_id FROM public.profiles p
 WHERE p.auth_user_id=auth.uid()::text AND coalesce(p.is_active,true) AND NOT coalesce(p.is_deleted,false)
 ORDER BY p.created_at,p.id LIMIT 1
$fn$;
CREATE OR REPLACE FUNCTION public.fn_assert_manual_permission(p_required_permissions text[])
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $fn$
BEGIN
 IF auth.uid() IS NULL OR public.current_company_id() IS NULL OR NOT EXISTS(
   SELECT 1
   FROM public.profiles p
   LEFT JOIN public.roles r ON r.id=p.role_id AND (r.company_id=p.company_id OR r.company_id IS NULL)
   WHERE p.auth_user_id=auth.uid()::text AND p.company_id=public.current_company_id()
     AND coalesce(p.is_active,true) AND NOT coalesce(p.is_deleted,false)
     AND (
       lower(coalesce(p.role,''))='owner'
       OR (p.permissions IS NOT NULL AND EXISTS(
         SELECT 1 FROM unnest(p.permissions) granted(permission)
         JOIN unnest(p_required_permissions) required(permission)
           ON lower(granted.permission)=lower(required.permission) OR lower(granted.permission)='all'
       ))
       OR (p.permissions IS NULL AND jsonb_typeof(r.permissions)='array' AND EXISTS(
         SELECT 1 FROM jsonb_array_elements_text(r.permissions) granted(permission)
         JOIN unnest(p_required_permissions) required(permission)
           ON lower(granted.permission)=lower(required.permission) OR lower(granted.permission)='all'
       ))
     )
 ) THEN RAISE EXCEPTION 'Permission denied' USING ERRCODE='42501'; END IF;
END
$fn$;
CREATE TABLE public.company_accounting_period_locks(
 company_id uuid NOT NULL, period_start date NOT NULL, period_end date NOT NULL,
 is_locked boolean NOT NULL DEFAULT true, CHECK(period_start<=period_end)
);
CREATE TABLE public.audit_events(
 id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, company_id uuid NOT NULL, user_id uuid,
 event_name text NOT NULL, payload_json jsonb NOT NULL DEFAULT '{}', created_at timestamptz DEFAULT now(), request_id uuid
);
CREATE TABLE public.contacts(
 id uuid PRIMARY KEY, company_id uuid NOT NULL, contact_type text, is_deleted boolean DEFAULT false,
 current_balance numeric(18,2) DEFAULT 0
);
CREATE TABLE public.products(
 id uuid PRIMARY KEY DEFAULT extensions.uuid_generate_v4(), company_id uuid NOT NULL,
 name text NOT NULL, base_cost numeric(18,4) DEFAULT 0, landing_cost numeric(18,4),
 selling_price numeric(18,2) DEFAULT 0, stock_qty numeric(18,2) DEFAULT 0,
 unit text DEFAULT 'ခု', reorder_level numeric DEFAULT 5, is_deleted boolean DEFAULT false
);
CREATE TABLE public.purchases(
 id uuid PRIMARY KEY DEFAULT extensions.uuid_generate_v4(), company_id uuid NOT NULL, supplier_id uuid,
 po_no text, items_total numeric(18,2) NOT NULL DEFAULT 0, amount_paid numeric(18,2) DEFAULT 0,
 prepaid_amount numeric(18,2) DEFAULT 0, transport_fee numeric(18,2) DEFAULT 0,
 grand_total numeric(18,2) GENERATED ALWAYS AS (items_total+transport_fee) STORED,
 is_received boolean NOT NULL DEFAULT false, received_at timestamptz, received_by text,
 ledger_entry_group_id uuid, recorded_by uuid
);
-- Simulate the existing broad and column-level grants found in Production;
-- the classification migration must remove both before user-facing writes.
GRANT INSERT, UPDATE, DELETE ON public.purchases TO authenticated;
GRANT INSERT(id), UPDATE(id) ON public.purchases TO authenticated;
-- Synthetic legacy Purchase inserted before the currency migration; its currency must remain NULL.
INSERT INTO public.purchases(id,company_id,supplier_id,items_total,amount_paid,prepaid_amount,transport_fee,is_received)
VALUES('77777777-7777-4777-8777-777777777777',
       'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
       'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',10,0,0,0,false);
-- A second pre-migration legacy Purchase is reserved for ledger-link immutability.
INSERT INTO public.purchases(id,company_id,supplier_id,items_total,amount_paid,prepaid_amount,transport_fee,is_received)
VALUES('88888888-8888-4888-8888-888888888888',
       'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
       'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',100,0,0,0,false);
-- A third pre-migration row has journal entries linked only by entry_group_id.
INSERT INTO public.purchases(id,company_id,supplier_id,items_total,amount_paid,prepaid_amount,transport_fee,is_received)
VALUES('99999999-9999-4999-8999-999999999999',
       'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
       'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',200,0,0,0,false);
CREATE TABLE public.currency_master(
 currency_code text PRIMARY KEY, currency_name text NOT NULL, minor_unit smallint NOT NULL,
 is_active boolean NOT NULL DEFAULT true
);
INSERT INTO public.currency_master(currency_code,currency_name,minor_unit)
VALUES('MMK','Myanmar Kyat',2),('USD','US Dollar',2),('THB','Thai Baht',2),('CNY','Chinese Yuan',2);
CREATE TABLE public.company_currency_settings(
 company_id uuid PRIMARY KEY, functional_currency_code text NOT NULL
);
CREATE TABLE public.fx_rates(id uuid,company_id uuid);
CREATE TABLE public.purchase_items(
 id uuid PRIMARY KEY DEFAULT extensions.uuid_generate_v4(), purchase_id uuid NOT NULL REFERENCES public.purchases(id),
 product_id uuid NOT NULL REFERENCES public.products(id), qty numeric(18,2) NOT NULL,
 unit_price numeric(18,2) NOT NULL, received_qty numeric(18,2) NOT NULL DEFAULT 0
);
CREATE TABLE public.ap_payments(
 id uuid PRIMARY KEY DEFAULT extensions.uuid_generate_v4(), company_id uuid NOT NULL,
 purchase_id uuid, contact_id uuid, amount numeric(18,2) NOT NULL DEFAULT 0,
 created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE public.grn(
 id uuid PRIMARY KEY, company_id uuid NOT NULL, grn_no text NOT NULL, supplier_id uuid,
 purchase_id uuid, received_date date NOT NULL, received_by text, vehicle_no text, carrier_name text,
 notes text, request_hash text, created_at timestamptz DEFAULT now(), ledger_entry_group_id uuid,
 accounting_total numeric(18,2) NOT NULL DEFAULT 0, accounting_paid numeric(18,2) NOT NULL DEFAULT 0,
 accounting_shipment_transport_fee numeric(18,2) NOT NULL DEFAULT 0,
 UNIQUE(company_id,grn_no)
);
CREATE TABLE public.grn_items(
 id uuid PRIMARY KEY DEFAULT extensions.uuid_generate_v4(), grn_id uuid NOT NULL REFERENCES public.grn(id),
 product_id uuid NOT NULL, purchase_item_id uuid, batch_no text, qty_received numeric(18,2) NOT NULL,
 qty_good numeric(18,2) NOT NULL, qty_damaged numeric(18,2) NOT NULL, unit_cost numeric(18,2) NOT NULL,
 CONSTRAINT grn_items_good_damaged_qty_check CHECK(qty_received=qty_good+qty_damaged)
);
CREATE TABLE public.damaged_stock(
 id uuid PRIMARY KEY DEFAULT extensions.uuid_generate_v4(), company_id uuid NOT NULL, product_id uuid NOT NULL,
 supplier_id uuid, qty numeric(18,2) NOT NULL, unit_cost numeric(18,2) NOT NULL,
 total_cost numeric(18,2) GENERATED ALWAYS AS (qty*unit_cost) STORED,
 note text, status text DEFAULT 'pending', ap_posted boolean DEFAULT false, created_by uuid,
 source_grn_id uuid REFERENCES public.grn(id) ON DELETE RESTRICT,
 source_grn_item_id uuid REFERENCES public.grn_items(id) ON DELETE RESTRICT,
 disposition text DEFAULT 'quarantine',
 landed_unit_cost numeric(18,4), qty_remaining numeric(18,2)
);
CREATE TABLE public.grn_receipt_tombstones(
 company_id uuid NOT NULL, grn_no text NOT NULL, request_hash text, deleted_at timestamptz DEFAULT now(),
 deleted_by uuid, PRIMARY KEY(company_id,grn_no)
);
CREATE TABLE public.grn_product_cost_snapshots(
 company_id uuid NOT NULL, grn_id uuid NOT NULL REFERENCES public.grn(id) ON DELETE CASCADE,
 product_id uuid NOT NULL REFERENCES public.products(id), previous_stock_qty numeric NOT NULL,
 previous_base_cost numeric NOT NULL, previous_landing_cost numeric NOT NULL,
 resulting_stock_qty numeric NOT NULL, resulting_base_cost numeric NOT NULL,
 resulting_landing_cost numeric NOT NULL, PRIMARY KEY(grn_id,product_id)
);
CREATE TABLE public.shipments(
 id uuid PRIMARY KEY, company_id uuid NOT NULL, ref_type text, ref_id uuid, status text
);
CREATE TABLE public.purchase_shipment_costs(
 id uuid PRIMARY KEY DEFAULT extensions.uuid_generate_v4(), company_id uuid NOT NULL,
 purchase_id uuid NOT NULL, amount numeric(18,2) NOT NULL
);
CREATE TABLE public.ledger(
 id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, company_id uuid NOT NULL, account_code text NOT NULL,
 debit numeric(18,2) NOT NULL DEFAULT 0, credit numeric(18,2) NOT NULL DEFAULT 0,
 ref_id uuid, entry_group_id uuid NOT NULL, description text, created_at timestamptz DEFAULT now(),
 bank_account_id uuid, reversal_of_entry_group_id uuid, reversal_reason text
);

-- The canonical Purchase Draft RPC and GRN posting RPC are loaded from migrations.
CREATE OR REPLACE FUNCTION public.rpc_create_grn_v2(
 p_grn_no text,p_supplier_id uuid,p_received_date date,p_vehicle_no text,p_carrier_name text,
 p_notes text,p_items jsonb,p_purchase_id uuid DEFAULT NULL
) RETURNS jsonb LANGUAGE sql SECURITY DEFINER
SET search_path=pg_catalog,extensions,public,pg_temp AS $stub$ SELECT '{}'::jsonb $stub$;
CREATE OR REPLACE FUNCTION public.rpc_delete_grn_v2(p_grn_id uuid)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER
SET search_path=pg_catalog,extensions,public,pg_temp AS $stub$ SELECT '{}'::jsonb $stub$;

\ir ../migrations/20261208144531_allow_purchase_permission_for_inline_products.sql
\ir ../migrations/20261218193000_grn_accounting_period_enforcement.sql
\ir ../migrations/20261218200000_company_accounting_timezone.sql
\ir ../migrations/20261220235900_purchase_currency_foundation.sql
\ir ../migrations/20261224120000_purchase_currency_classification_permission.sql
\ir ../migrations/20261224130000_controlled_legacy_purchase_currency_classification.sql
REVOKE ALL ON FUNCTION public.rpc_save_purchase_draft_v2(uuid,uuid,jsonb,numeric) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.rpc_save_purchase_draft_v2(uuid,uuid,jsonb,numeric) TO authenticated;
REVOKE ALL ON FUNCTION public.rpc_create_grn_v2(text,uuid,date,text,text,text,jsonb,uuid) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.rpc_create_grn_v2(text,uuid,date,text,text,text,jsonb,uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.rpc_delete_grn_v2(uuid) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.rpc_delete_grn_v2(uuid) TO authenticated;

DO $purchase_write_acl$
BEGIN
  IF has_table_privilege('authenticated','public.purchases','INSERT')
     OR has_table_privilege('authenticated','public.purchases','UPDATE')
     OR has_table_privilege('authenticated','public.purchases','DELETE')
     OR EXISTS (
       SELECT 1 FROM information_schema.column_privileges
       WHERE table_schema='public' AND table_name='purchases'
         AND grantee='authenticated' AND privilege_type IN ('INSERT','UPDATE')
     ) THEN
    RAISE EXCEPTION 'Authenticated role retains direct Purchase table or column write privileges';
  END IF;
  IF NOT has_function_privilege('authenticated','public.rpc_save_purchase_draft_v2(uuid,uuid,jsonb,numeric)','EXECUTE')
     OR NOT has_function_privilege('authenticated','public.rpc_save_purchase_draft_currency_v1(uuid,uuid,jsonb,numeric,text)','EXECUTE') THEN
    RAISE EXCEPTION 'Controlled Purchase save RPCs are not executable by authenticated users';
  END IF;
END
$purchase_write_acl$;

INSERT INTO public.companies(id,name) VALUES
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Synthetic Company A'),
 ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','Synthetic Company B');
INSERT INTO public.profiles(id,auth_user_id,company_id,role,permissions,full_name) VALUES
 ('cccccccc-cccc-4ccc-8ccc-cccccccccccc','dddddddd-dddd-4ddd-8ddd-dddddddddddd',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','owner','{}','Runtime Owner A'),
 ('cccccccc-cccc-4ccc-8ccc-cccccccccccd','dddddddd-dddd-4ddd-8ddd-dddddddddddd',
  'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','owner','{}','Runtime Owner B');
INSERT INTO public.contacts(id,company_id,contact_type,current_balance) VALUES
 ('eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','supplier',0),
 ('eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeef','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','supplier',0);
INSERT INTO public.products(id,company_id,name,base_cost,landing_cost,selling_price,stock_qty) VALUES
 ('11111111-1111-4111-8111-111111111111','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Synthetic Goods',0,0,150,0),
 ('33333333-3333-4333-8333-333333333333','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Free Sample',0,0,0,0),
 ('22222222-2222-4222-8222-222222222222','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','Tenant B Goods',0,0,150,0);

SELECT set_config('test.user_id','dddddddd-dddd-4ddd-8ddd-dddddddddddd',false);

-- Controlled legacy currency classification runtime: permissions, eligibility,
-- audit atomicity, direct-write guard, and payload-bound idempotent replay.
INSERT INTO public.profiles(id,auth_user_id,company_id,role,permissions,full_name) VALUES
 ('cccccccc-cccc-4ccc-8ccc-ccccccccccce','dddddddd-dddd-4ddd-8ddd-ddddddddddde',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','staff',ARRAY['purchases']::text[],'Classification Denied Staff'),
 ('cccccccc-cccc-4ccc-8ccc-cccccccccccf','dddddddd-dddd-4ddd-8ddd-dddddddddddf',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','staff',ARRAY['purchases','purchase_currency_classify']::text[],'Classification Staff');
INSERT INTO public.roles(id,company_id,name,permissions)
VALUES('cccccccc-cccc-4ccc-8ccc-cccccccccd01','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
       'Purchase Currency Classifier','["purchases","purchase_currency_classify"]'::jsonb);
INSERT INTO public.profiles(id,auth_user_id,company_id,role,permissions,full_name,role_id)
VALUES('cccccccc-cccc-4ccc-8ccc-cccccccccd02','dddddddd-dddd-4ddd-8ddd-ddddddddddc0',
       'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','staff',NULL,'Role Template Classifier',
       'cccccccc-cccc-4ccc-8ccc-cccccccccd01');
-- Seed true pre-migration legacy rows: the post-migration INSERT guard must not
-- rewrite historical NULL currency into the new-purchase MMK default.
ALTER TABLE public.purchases DISABLE TRIGGER purchase_currency_insert_guard;
INSERT INTO public.purchases(id,company_id,supplier_id,items_total,amount_paid,prepaid_amount,transport_fee,is_received,purchase_currency_code)
VALUES
 ('70000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',100,0,0,0,false,NULL),
 ('70000000-0000-4000-8000-000000000002','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',100,0,0,10,false,NULL),
 ('70000000-0000-4000-8000-000000000003','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeef',100,0,0,0,false,NULL),
 ('70000000-0000-4000-8000-000000000004','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',100,0,0,0,false,NULL),
 ('70000000-0000-4000-8000-000000000005','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',100,0,0,0,false,NULL),
 ('70000000-0000-4000-8000-000000000006','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',100,0,0,0,false,NULL),
 ('70000000-0000-4000-8000-000000000007','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',100,0,0,0,false,NULL);
ALTER TABLE public.purchases ENABLE TRIGGER purchase_currency_insert_guard;
DO $legacy_currency_fixture$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.purchases
    WHERE id IN (
      '70000000-0000-4000-8000-000000000001','70000000-0000-4000-8000-000000000002',
      '70000000-0000-4000-8000-000000000003','70000000-0000-4000-8000-000000000004',
      '70000000-0000-4000-8000-000000000005','70000000-0000-4000-8000-000000000006',
      '70000000-0000-4000-8000-000000000007'
    ) AND purchase_currency_code IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'Legacy Purchase fixture unexpectedly received a currency default';
  END IF;
END
$legacy_currency_fixture$;
INSERT INTO public.purchase_items(id,purchase_id,product_id,qty,unit_price,received_qty)
VALUES('72000000-0000-4000-8000-000000000005','70000000-0000-4000-8000-000000000005','11111111-1111-4111-8111-111111111111',1,100,1);
INSERT INTO public.company_currency_settings(company_id,functional_currency_code)
VALUES('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','MMK')
ON CONFLICT(company_id) DO UPDATE
SET functional_currency_code=EXCLUDED.functional_currency_code;

DO $classification_runtime$
DECLARE
 v_denied boolean:=false;
 v_result jsonb;
 v_audit_count bigint;
 v_before public.purchases%rowtype;
BEGIN
 SELECT * INTO v_before FROM public.purchases
 WHERE id='70000000-0000-4000-8000-000000000001';
 -- Staff with Purchase access only must not gain classification implicitly.
 PERFORM set_config('test.user_id','dddddddd-dddd-4ddd-8ddd-ddddddddddde',false);
 IF auth.uid() IS DISTINCT FROM 'dddddddd-dddd-4ddd-8ddd-ddddddddddde'::uuid
    OR public.current_company_id() IS DISTINCT FROM 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::uuid
    OR NOT EXISTS(
      SELECT 1 FROM public.profiles p
      WHERE p.id='cccccccc-cccc-4ccc-8ccc-ccccccccccce'
        AND p.auth_user_id=auth.uid()::text
        AND lower(btrim(p.role))='staff'
        AND NOT ('purchase_currency_classify'=ANY(coalesce(p.permissions,'{}'::text[])))
    ) THEN
   RAISE EXCEPTION 'Runtime fixture failed to switch into the unprivileged Staff actor context';
 END IF;
 BEGIN
   PERFORM public.rpc_classify_legacy_purchase_currency_v1(
     '70000000-0000-4000-8000-000000000001','MMK','Invoice verified','INV-LEGACY-001',
     '71000000-0000-4000-8000-000000000001','classify-denied-001');
 EXCEPTION WHEN SQLSTATE '42501' THEN v_denied:=true;
 END;
 IF NOT v_denied OR (SELECT purchase_currency_code FROM public.purchases
   WHERE id='70000000-0000-4000-8000-000000000001') IS NOT NULL THEN
   RAISE EXCEPTION 'Staff without classification permission was allowed to classify Purchase';
 END IF;

 -- The ordinary Purchase save RPC cannot bypass reason/evidence classification.
 PERFORM set_config('test.user_id','dddddddd-dddd-4ddd-8ddd-dddddddddddf',false);
 v_denied:=false;
 BEGIN
   PERFORM public.rpc_save_purchase_draft_currency_v1(
     '70000000-0000-4000-8000-000000000001','eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
     jsonb_build_array(jsonb_build_object('product_id','11111111-1111-4111-8111-111111111111','qty',1,'unit_price',100)),
     0,'MMK');
 EXCEPTION WHEN SQLSTATE '55000' THEN v_denied:=true;
 END;
 IF NOT v_denied OR (SELECT purchase_currency_code FROM public.purchases
   WHERE id='70000000-0000-4000-8000-000000000001') IS NOT NULL THEN
   RAISE EXCEPTION 'Ordinary Purchase save RPC bypassed controlled legacy classification';
 END IF;

 -- Explicitly granted Staff may classify one eligible Purchase.
 PERFORM set_config('test.user_id','dddddddd-dddd-4ddd-8ddd-dddddddddddf',false);
 v_result:=public.rpc_classify_legacy_purchase_currency_v1(
   '70000000-0000-4000-8000-000000000001','MMK','Invoice and supplier confirmation verified',
   'Supplier invoice INV-LEGACY-001','71000000-0000-4000-8000-000000000002','classify-ok-001');
 IF coalesce((v_result->>'success')::boolean,false) IS NOT TRUE
    OR (SELECT purchase_currency_code FROM public.purchases
        WHERE id='70000000-0000-4000-8000-000000000001')<>'MMK' THEN
   RAISE EXCEPTION 'Eligible legacy Purchase currency classification failed';
 END IF;
 SELECT count(*) INTO v_audit_count FROM public.audit_events
 WHERE event_name='purchase_currency_classified'
   AND request_id='71000000-0000-4000-8000-000000000002';
 IF v_audit_count<>1 THEN RAISE EXCEPTION 'Classification audit event missing or duplicated'; END IF;

 -- Inject an audit failure and prove the currency update and idempotency record
 -- roll back together; no successful classification may exist without its audit.
 EXECUTE $ddl$
   CREATE OR REPLACE FUNCTION public.fn_test_reject_currency_classification_audit()
   RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,public,pg_temp AS $test$
   BEGIN
     IF NEW.event_name='purchase_currency_classified' THEN
       RAISE EXCEPTION 'Injected classification audit failure' USING ERRCODE='P0001';
     END IF;
     RETURN NEW;
   END
   $test$
 $ddl$;
 EXECUTE 'CREATE TRIGGER test_reject_currency_classification_audit
          BEFORE INSERT ON public.audit_events
          FOR EACH ROW EXECUTE FUNCTION public.fn_test_reject_currency_classification_audit()';
 v_denied:=false;
 BEGIN
   PERFORM public.rpc_classify_legacy_purchase_currency_v1(
     '70000000-0000-4000-8000-000000000007','MMK','Rollback audit failure test',
     'Supplier invoice INV-ROLLBACK-007','71000000-0000-4000-8000-000000000010','classify-rollback-007');
 EXCEPTION WHEN SQLSTATE 'P0001' THEN v_denied:=true;
 END;
 EXECUTE 'DROP TRIGGER test_reject_currency_classification_audit ON public.audit_events';
 EXECUTE 'DROP FUNCTION public.fn_test_reject_currency_classification_audit()';
 IF NOT v_denied
    OR (SELECT purchase_currency_code FROM public.purchases
        WHERE id='70000000-0000-4000-8000-000000000007') IS NOT NULL
    OR EXISTS(SELECT 1 FROM public.purchase_currency_classification_requests
              WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
                AND idempotency_key='classify-rollback-007')
    OR EXISTS(SELECT 1 FROM public.audit_events
              WHERE request_id='71000000-0000-4000-8000-000000000010'
                AND event_name='purchase_currency_classified') THEN
   RAISE EXCEPTION 'Classification audit failure did not atomically roll back currency and idempotency record';
 END IF;

 -- The sensitive action grant alone is insufficient without Purchase module access.
 UPDATE public.roles SET permissions='["purchase_currency_classify"]'::jsonb
 WHERE id='cccccccc-cccc-4ccc-8ccc-cccccccccd01';
 PERFORM set_config('test.user_id','dddddddd-dddd-4ddd-8ddd-ddddddddddc0',false);
 v_denied:=false;
 BEGIN
   PERFORM public.rpc_classify_legacy_purchase_currency_v1(
     '70000000-0000-4000-8000-000000000006','MMK','Action-only grant must be denied',
     'Role Template RT-CLASSIFIER-001','71000000-0000-4000-8000-000000000009','classify-action-only-001');
 EXCEPTION WHEN SQLSTATE '42501' THEN v_denied:=true;
 END;
 IF NOT v_denied OR (SELECT purchase_currency_code FROM public.purchases
   WHERE id='70000000-0000-4000-8000-000000000006') IS NOT NULL THEN
   RAISE EXCEPTION 'Classification action permission bypassed missing Purchases module permission';
 END IF;
 UPDATE public.roles SET permissions='["purchases","purchase_currency_classify"]'::jsonb
 WHERE id='cccccccc-cccc-4ccc-8ccc-cccccccccd01';

 -- A Staff actor with NULL individual permissions must inherit the action from
 -- the active company Role Template, matching fn_has_manual_permission semantics.
 PERFORM set_config('test.user_id','dddddddd-dddd-4ddd-8ddd-ddddddddddc0',false);
 v_result:=public.rpc_classify_legacy_purchase_currency_v1(
   '70000000-0000-4000-8000-000000000006','MMK','Verified role-template permission',
   'Role Template RT-CLASSIFIER-001','71000000-0000-4000-8000-000000000007','classify-role-template-001');
 IF coalesce((v_result->>'success')::boolean,false) IS NOT TRUE
    OR (SELECT purchase_currency_code FROM public.purchases
        WHERE id='70000000-0000-4000-8000-000000000006')<>'MMK' THEN
   RAISE EXCEPTION 'Role Template classification permission was not honored';
 END IF;
 IF (SELECT count(*) FROM public.audit_events
     WHERE event_name='purchase_currency_classified'
       AND request_id='71000000-0000-4000-8000-000000000007')<>1 THEN
   RAISE EXCEPTION 'Role Template classification audit event missing or duplicated';
 END IF;
 PERFORM set_config('test.user_id','dddddddd-dddd-4ddd-8ddd-dddddddddddf',false);

 -- Exact retry must return stored response and create no duplicate audit.
 v_result:=public.rpc_classify_legacy_purchase_currency_v1(
   '70000000-0000-4000-8000-000000000001','MMK','Invoice and supplier confirmation verified',
   'Supplier invoice INV-LEGACY-001','71000000-0000-4000-8000-000000000002','classify-ok-001');
 IF coalesce((v_result->>'idempotent_replay')::boolean,false) IS NOT TRUE
    OR (SELECT count(*) FROM public.audit_events
        WHERE event_name='purchase_currency_classified'
          AND request_id='71000000-0000-4000-8000-000000000002')<>1 THEN
   RAISE EXCEPTION 'Classification idempotent replay duplicated side effects';
 END IF;

 -- Reusing a key with a changed payload must fail.
 v_denied:=false;
 BEGIN
   PERFORM public.rpc_classify_legacy_purchase_currency_v1(
     '70000000-0000-4000-8000-000000000001','MMK','Changed reason',
     'Supplier invoice INV-LEGACY-001','71000000-0000-4000-8000-000000000002','classify-ok-001');
 EXCEPTION WHEN SQLSTATE '22023' THEN v_denied:=true;
 END;
 IF NOT v_denied THEN RAISE EXCEPTION 'Changed payload reused the same classification idempotency key'; END IF;

 -- Direct column updates are blocked even for otherwise eligible rows.
 v_denied:=false;
 BEGIN
   UPDATE public.purchases SET purchase_currency_code='USD'
   WHERE id='70000000-0000-4000-8000-000000000001';
 EXCEPTION WHEN SQLSTATE '42501' THEN v_denied:=true;
 END;
 IF NOT v_denied THEN RAISE EXCEPTION 'Direct Purchase currency update bypassed classification RPC'; END IF;

 -- Foreign currency is blocked until functional currency exists and scalar freight is zero.
 v_denied:=false;
 BEGIN
   PERFORM public.rpc_classify_legacy_purchase_currency_v1(
     '70000000-0000-4000-8000-000000000002','USD','Verified source','Invoice USD-001',
     '71000000-0000-4000-8000-000000000003','classify-freight-001');
 EXCEPTION WHEN SQLSTATE '55000' THEN v_denied:=true;
 END;
 IF NOT v_denied OR (SELECT purchase_currency_code FROM public.purchases
   WHERE id='70000000-0000-4000-8000-000000000002') IS NOT NULL THEN
   RAISE EXCEPTION 'Foreign classification with scalar transport fee was not blocked';
 END IF;

 -- Foreign classification succeeds only when functional currency is configured and scalar freight is zero.
 v_result:=public.rpc_classify_legacy_purchase_currency_v1(
   '70000000-0000-4000-8000-000000000004','USD','Verified foreign invoice',
   'Supplier invoice USD-004','71000000-0000-4000-8000-000000000005','classify-usd-001');
 IF coalesce((v_result->>'success')::boolean,false) IS NOT TRUE
    OR (SELECT purchase_currency_code FROM public.purchases
        WHERE id='70000000-0000-4000-8000-000000000004')<>'USD' THEN
   RAISE EXCEPTION 'Eligible foreign Purchase classification failed despite configured functional currency';
 END IF;

 -- A legacy row with item-level received quantity is ineligible even if no GRN header exists.
 v_denied:=false;
 BEGIN
   PERFORM public.rpc_classify_legacy_purchase_currency_v1(
     '70000000-0000-4000-8000-000000000005','MMK','Verified receipt history','Legacy received item',
     '71000000-0000-4000-8000-000000000006','classify-received-001');
 EXCEPTION WHEN SQLSTATE '55000' THEN v_denied:=true;
 END;
 IF NOT v_denied OR (SELECT purchase_currency_code FROM public.purchases
   WHERE id='70000000-0000-4000-8000-000000000005') IS NOT NULL THEN
   RAISE EXCEPTION 'Item-level received quantity was not treated as historical receipt activity';
 END IF;

 -- A Purchase in another tenant is invisible to this actor.
 v_denied:=false;
 BEGIN
   PERFORM public.rpc_classify_legacy_purchase_currency_v1(
     '70000000-0000-4000-8000-000000000003','MMK','Verified source','Invoice TENANT-B',
     '71000000-0000-4000-8000-000000000004','classify-tenant-001');
 EXCEPTION WHEN SQLSTATE '42501' THEN v_denied:=true;
 END;
 IF NOT v_denied THEN RAISE EXCEPTION 'Cross-tenant Purchase classification was not blocked'; END IF;

 -- No unrelated Purchase business fields may change during classification.
 IF (SELECT items_total FROM public.purchases WHERE id='70000000-0000-4000-8000-000000000001') IS DISTINCT FROM v_before.items_total
    OR (SELECT amount_paid FROM public.purchases WHERE id='70000000-0000-4000-8000-000000000001') IS DISTINCT FROM v_before.amount_paid
    OR (SELECT prepaid_amount FROM public.purchases WHERE id='70000000-0000-4000-8000-000000000001') IS DISTINCT FROM v_before.prepaid_amount
    OR (SELECT transport_fee FROM public.purchases WHERE id='70000000-0000-4000-8000-000000000001') IS DISTINCT FROM v_before.transport_fee THEN
   RAISE EXCEPTION 'Classification changed unrelated Purchase business fields';
 END IF;
 PERFORM set_config('test.user_id','dddddddd-dddd-4ddd-8ddd-dddddddddddd',false);
END
$classification_runtime$;

-- A caller cannot spoof the transaction-local GUC to bypass the trigger,
-- even when a table-level UPDATE grant exists (which subsumes column revokes).
GRANT UPDATE ON public.purchases TO authenticated;
SET ROLE authenticated;
SELECT set_config('app.purchase_currency_classification_rpc','on',false);
DO $spoofed_guard$
DECLARE
  v_spoof_denied boolean:=false;
  v_capability_insert_denied boolean:=false;
BEGIN
  IF has_table_privilege(current_user,'public.purchase_currency_write_authorizations','INSERT')
     OR has_table_privilege(current_user,'public.purchase_currency_write_authorizations','SELECT') THEN
    RAISE EXCEPTION 'Authenticated role unexpectedly has access to protected currency write capabilities';
  END IF;
  BEGIN
    INSERT INTO public.purchase_currency_write_authorizations(transaction_id,backend_pid,purchase_id)
    VALUES(txid_current(),pg_backend_pid(),'70000000-0000-4000-8000-000000000001');
  EXCEPTION WHEN SQLSTATE '42501' THEN v_capability_insert_denied:=true;
  END;
  IF NOT v_capability_insert_denied THEN
    RAISE EXCEPTION 'Authenticated caller inserted a protected currency write capability';
  END IF;
  BEGIN
    UPDATE public.purchases SET purchase_currency_code='USD'
    WHERE id='70000000-0000-4000-8000-000000000001';
  EXCEPTION WHEN SQLSTATE '42501' THEN v_spoof_denied:=true;
  END;
  IF NOT v_spoof_denied THEN
    RAISE EXCEPTION 'Authenticated caller spoofed the currency classification GUC and bypassed the write guard';
  END IF;
END
$spoofed_guard$;
RESET ROLE;
SELECT set_config('app.purchase_currency_classification_rpc','off',false);

-- Immutable request records reject direct UPDATE/DELETE but must not block the
-- explicit Owner company-deletion cascade.
INSERT INTO public.companies(id,name)
VALUES('cccccccc-cccc-4ccc-8ccc-cccccccccd10','Classification Delete Test');
INSERT INTO public.purchase_currency_classification_requests(
 company_id,idempotency_key,request_hash,request_id,response,created_by
) VALUES(
 'cccccccc-cccc-4ccc-8ccc-cccccccccd10','company-delete-test',repeat('a',64),
 '71000000-0000-4000-8000-000000000008'::uuid,'{}'::jsonb,
 'cccccccc-cccc-4ccc-8ccc-cccccccccd11'::uuid
);
DO $request_immutability$
DECLARE v_update_denied boolean:=false; v_delete_denied boolean:=false;
BEGIN
 BEGIN
   UPDATE public.purchase_currency_classification_requests
   SET response='{"tampered":true}'::jsonb
   WHERE company_id='cccccccc-cccc-4ccc-8ccc-cccccccccd10';
 EXCEPTION WHEN SQLSTATE '55000' THEN v_update_denied:=true;
 END;
 BEGIN
   DELETE FROM public.purchase_currency_classification_requests
   WHERE company_id='cccccccc-cccc-4ccc-8ccc-cccccccccd10';
 EXCEPTION WHEN SQLSTATE '55000' THEN v_delete_denied:=true;
 END;
 IF NOT v_update_denied OR NOT v_delete_denied THEN
   RAISE EXCEPTION 'Classification request immutability guard did not reject direct mutation';
 END IF;
END
$request_immutability$;
DELETE FROM public.companies WHERE id='cccccccc-cccc-4ccc-8ccc-cccccccccd10';
DO $verify_company_cascade$
BEGIN
  IF EXISTS (SELECT 1 FROM public.purchase_currency_classification_requests
             WHERE company_id='cccccccc-cccc-4ccc-8ccc-cccccccccd10') THEN
    RAISE EXCEPTION 'Company deletion cascade left orphaned classification requests';
  END IF;
END
$verify_company_cascade$;

DO $runtime$
DECLARE
 v_po jsonb; v_purchase uuid; v_item uuid; v_free_item uuid; v_result jsonb; v_grn uuid; v_group uuid;
 v_before_stock numeric; v_before_balance numeric; v_before_ledger bigint;
 v_replay jsonb; v_tenant_denied boolean:=false; v_lock_denied boolean:=false;
BEGIN
 v_po:=public.rpc_save_purchase_draft_v2(NULL,'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
   jsonb_build_array(
     jsonb_build_object('product_id','11111111-1111-4111-8111-111111111111','qty',20,'unit_price',100),
     jsonb_build_object('product_id','33333333-3333-4333-8333-333333333333','qty',5,'unit_price',0)
   ),500);
 v_purchase:=(v_po->>'purchase_id')::uuid;
 SELECT id INTO v_item FROM public.purchase_items WHERE purchase_id=v_purchase AND product_id='11111111-1111-4111-8111-111111111111';
 SELECT id INTO v_free_item FROM public.purchase_items WHERE purchase_id=v_purchase AND product_id='33333333-3333-4333-8333-333333333333';
 IF v_purchase IS NULL OR (v_po->>'items_total')::numeric<>2000
    OR (SELECT stock_qty FROM public.products WHERE id='11111111-1111-4111-8111-111111111111')<>0 THEN
   RAISE EXCEPTION 'Purchase draft did not persist commercial lines without moving stock';
 END IF;
 UPDATE public.purchases SET transport_fee=100 WHERE id=v_purchase;
 INSERT INTO public.purchase_shipment_costs(company_id,purchase_id,amount)
 VALUES('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',v_purchase,100);
 v_result:=public.rpc_create_grn_v2('GRN-RUNTIME-001','eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
   DATE '2026-12-19',NULL,'Synthetic Carrier','partial receipt',
   jsonb_build_array(jsonb_build_object('purchase_item_id',v_item,'product_id','11111111-1111-4111-8111-111111111111',
     'qty_received',10,'qty_good',8,'qty_damaged',2,'unit_cost',100),
     jsonb_build_object('purchase_item_id',v_free_item,'product_id','33333333-3333-4333-8333-333333333333',
       'qty_received',5,'qty_good',5,'qty_damaged',0,'unit_cost',0)),v_purchase);
 v_grn:=(v_result->>'grn_id')::uuid;
 IF v_grn IS NULL OR (SELECT received_qty FROM public.purchase_items WHERE id=v_item)<>10
    OR (SELECT stock_qty FROM public.products WHERE id='11111111-1111-4111-8111-111111111111')<>8
    OR (SELECT count(*) FROM public.damaged_stock WHERE source_grn_id=v_grn AND qty=2 AND qty_remaining=2)<>1
    OR (SELECT landing_cost FROM public.products WHERE id='11111111-1111-4111-8111-111111111111')<>110
    OR (SELECT stock_qty FROM public.products WHERE id='33333333-3333-4333-8333-333333333333')<>5 THEN
   RAISE EXCEPTION 'Partial GRN did not correctly split good/damaged quantities or capitalize freight';
 END IF;
 SELECT ledger_entry_group_id INTO v_group FROM public.grn WHERE id=v_grn;
 IF (SELECT sum(debit-credit) FROM public.ledger WHERE entry_group_id=v_group)<>0
    OR (SELECT current_balance FROM public.contacts WHERE id='eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee')<>800 THEN
   RAISE EXCEPTION 'Partial GRN Inventory/AP/prepayment/freight journal is not balanced';
 END IF;

 -- Exact retry is read-only and returns the original receipt identity.
 v_replay:=public.rpc_create_grn_v2('GRN-RUNTIME-001','eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
   DATE '2026-12-19',NULL,'Synthetic Carrier','partial receipt',
   jsonb_build_array(
     jsonb_build_object('purchase_item_id',v_item,'product_id','11111111-1111-4111-8111-111111111111',
       'qty_received',10,'qty_good',8,'qty_damaged',2,'unit_cost',100),
     jsonb_build_object('purchase_item_id',v_free_item,'product_id','33333333-3333-4333-8333-333333333333',
       'qty_received',5,'qty_good',5,'qty_damaged',0,'unit_cost',0)),v_purchase);
 IF coalesce((v_replay->>'idempotent_replay')::boolean,false) IS NOT TRUE
    OR (SELECT count(*) FROM public.grn WHERE purchase_id=v_purchase)<>1
    OR (SELECT stock_qty FROM public.products WHERE id='11111111-1111-4111-8111-111111111111')<>8 THEN
   RAISE EXCEPTION 'GRN idempotent replay duplicated receipt or stock';
 END IF;

 -- Invalid physical split must roll back every affected source and accounting row.
 SELECT stock_qty INTO v_before_stock FROM public.products WHERE id='11111111-1111-4111-8111-111111111111';
 SELECT current_balance INTO v_before_balance FROM public.contacts WHERE id='eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
 SELECT count(*) INTO v_before_ledger FROM public.ledger;
 BEGIN
   PERFORM public.rpc_create_grn_v2('GRN-RUNTIME-BAD','eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
     DATE '2026-12-19',NULL,'Synthetic Carrier','invalid split',
     jsonb_build_array(jsonb_build_object('purchase_item_id',v_item,'product_id','11111111-1111-4111-8111-111111111111',
       'qty_received',2,'qty_good',2,'qty_damaged',1,'unit_cost',100)),v_purchase);
   RAISE EXCEPTION 'Invalid GRN physical split unexpectedly succeeded';
 EXCEPTION WHEN check_violation OR invalid_parameter_value THEN NULL;
 END;
 IF (SELECT stock_qty FROM public.products WHERE id='11111111-1111-4111-8111-111111111111')<>v_before_stock
    OR (SELECT current_balance FROM public.contacts WHERE id='eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee')<>v_before_balance
    OR (SELECT count(*) FROM public.ledger)<>v_before_ledger
    OR EXISTS(SELECT 1 FROM public.grn WHERE grn_no='GRN-RUNTIME-BAD') THEN
   RAISE EXCEPTION 'Failed GRN left partial source, stock, supplier or ledger mutations';
 END IF;

 -- Tenant B cannot receive against Tenant A's Purchase.
 PERFORM set_config('test.user_id','dddddddd-dddd-4ddd-8ddd-dddddddddddd',true);
 UPDATE public.profiles SET company_id='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
 WHERE auth_user_id='dddddddd-dddd-4ddd-8ddd-dddddddddddd';
 BEGIN
   PERFORM public.rpc_create_grn_v2('GRN-CROSS-TENANT','eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeef',
     DATE '2026-12-19',NULL,'Carrier',NULL,
     jsonb_build_array(jsonb_build_object('purchase_item_id',v_item,'qty_received',1,'qty_good',1,'qty_damaged',0,'unit_cost',100)),
     v_purchase);
 EXCEPTION WHEN insufficient_privilege THEN v_tenant_denied:=true;
 END;
 IF NOT v_tenant_denied THEN RAISE EXCEPTION 'Cross-tenant Purchase receipt unexpectedly succeeded'; END IF;
 UPDATE public.profiles SET company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
 WHERE auth_user_id='dddddddd-dddd-4ddd-8ddd-dddddddddddd';

 -- Locked accounting date rejects a new receipt but still permits an exact replay.
 INSERT INTO public.company_accounting_period_locks(company_id,period_start,period_end,is_locked)
 VALUES('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',DATE '2026-12-19',DATE '2026-12-19',true);
 BEGIN
   PERFORM public.rpc_create_grn_v2('GRN-RUNTIME-LOCKED','eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
     DATE '2026-12-19',NULL,'Carrier',NULL,
     jsonb_build_array(jsonb_build_object('purchase_item_id',v_item,'qty_received',1,'qty_good',1,'qty_damaged',0,'unit_cost',100)),
     v_purchase);
 EXCEPTION WHEN object_not_in_prerequisite_state THEN v_lock_denied:=true;
 END;
 IF NOT v_lock_denied THEN RAISE EXCEPTION 'Locked accounting period unexpectedly accepted a new GRN'; END IF;
 v_replay:=public.rpc_create_grn_v2('GRN-RUNTIME-001','eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
   DATE '2026-12-19',NULL,'Synthetic Carrier','partial receipt',
   jsonb_build_array(
     jsonb_build_object('purchase_item_id',v_item,'product_id','11111111-1111-4111-8111-111111111111',
       'qty_received',10,'qty_good',8,'qty_damaged',2,'unit_cost',100),
     jsonb_build_object('purchase_item_id',v_free_item,'product_id','33333333-3333-4333-8333-333333333333',
       'qty_received',5,'qty_good',5,'qty_damaged',0,'unit_cost',0)),v_purchase);
 IF coalesce((v_replay->>'idempotent_replay')::boolean,false) IS NOT TRUE THEN
   RAISE EXCEPTION 'Exact idempotent retry was blocked by the period lock';
 END IF;
 DELETE FROM public.company_accounting_period_locks WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';

 -- Complete the remaining ten units and reconcile cumulative quantities and values.
 v_result:=public.rpc_create_grn_v2('GRN-RUNTIME-002','eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
   DATE '2026-12-19',NULL,'Synthetic Carrier','final receipt',
   jsonb_build_array(jsonb_build_object('purchase_item_id',v_item,'product_id','11111111-1111-4111-8111-111111111111',
     'qty_received',10,'qty_good',10,'qty_damaged',0,'unit_cost',100)),v_purchase);
 IF (SELECT received_qty FROM public.purchase_items WHERE id=v_item)<>20
    OR (SELECT is_received FROM public.purchases WHERE id=v_purchase) IS NOT TRUE
    OR (SELECT stock_qty FROM public.products WHERE id='11111111-1111-4111-8111-111111111111')<>18
    OR (SELECT count(*) FROM public.grn WHERE purchase_id=v_purchase)<>2
    OR (SELECT round(sum(debit-credit),2) FROM public.ledger WHERE entry_group_id=v_group)<>0
    OR (SELECT current_balance FROM public.contacts WHERE id='eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee')<>1600 THEN
   RAISE EXCEPTION 'Final GRN did not reconcile Purchase, stock, AP and aggregate journal';
 END IF;
 IF (SELECT sum(qty_received) FROM public.grn_items gi JOIN public.grn g ON g.id=gi.grn_id WHERE g.purchase_id=v_purchase)<>25
    OR (SELECT sum(accounting_total) FROM public.grn WHERE purchase_id=v_purchase)<>2200
    OR (SELECT sum(accounting_paid) FROM public.grn WHERE purchase_id=v_purchase)<>500
    OR (SELECT sum(accounting_shipment_transport_fee) FROM public.grn WHERE purchase_id=v_purchase)<>100 THEN
   RAISE EXCEPTION 'Cumulative GRN source accounting does not reconcile to the Purchase';
 END IF;
END
$runtime$;

-- Partial GRN deletion must reverse stock, PO receipt quantity, supplier AP,
-- and the exact journal group atomically; the tombstone must block stale retries.
DO $grn_delete_runtime$
DECLARE
 v_po jsonb;
 v_purchase uuid;
 v_item uuid;
 v_result jsonb;
 v_grn uuid;
 v_group uuid;
 v_stock_before numeric;
 v_balance_before numeric;
 v_denied boolean:=false;
BEGIN
 PERFORM set_config('test.user_id','dddddddd-dddd-4ddd-8ddd-dddddddddddd',false);
 v_po:=public.rpc_save_purchase_draft_v2(NULL,'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
   jsonb_build_array(jsonb_build_object(
     'product_id','11111111-1111-4111-8111-111111111111','qty',3,'unit_price',100
   )),0);
 v_purchase:=(v_po->>'purchase_id')::uuid;
 SELECT id INTO v_item FROM public.purchase_items
 WHERE purchase_id=v_purchase
   AND product_id='11111111-1111-4111-8111-111111111111';
 SELECT stock_qty INTO v_stock_before FROM public.products
 WHERE id='11111111-1111-4111-8111-111111111111';
 SELECT current_balance INTO v_balance_before FROM public.contacts
 WHERE id='eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';

 v_result:=public.rpc_create_grn_v2('GRN-DELETE-PARTIAL-001',
   'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',DATE '2026-12-20',NULL,
   'Synthetic Carrier','partial receipt for reversal test',
   jsonb_build_array(jsonb_build_object(
     'purchase_item_id',v_item,
     'product_id','11111111-1111-4111-8111-111111111111',
     'qty_received',1,'qty_good',1,'qty_damaged',0,'unit_cost',100
   )),v_purchase);
 v_grn:=(v_result->>'grn_id')::uuid;
 SELECT ledger_entry_group_id INTO v_group FROM public.grn WHERE id=v_grn;
 IF v_grn IS NULL OR v_group IS NULL
    OR (SELECT received_qty FROM public.purchase_items WHERE id=v_item)<>1
    OR (SELECT stock_qty FROM public.products
        WHERE id='11111111-1111-4111-8111-111111111111')<>v_stock_before+1 THEN
   RAISE EXCEPTION 'Partial GRN fixture did not post expected PO quantity and stock';
 END IF;

 PERFORM public.rpc_delete_grn_v2(v_grn);

 IF EXISTS(SELECT 1 FROM public.grn WHERE id=v_grn)
    OR EXISTS(SELECT 1 FROM public.grn_items WHERE grn_id=v_grn)
    OR (SELECT received_qty FROM public.purchase_items WHERE id=v_item)<>0
    OR (SELECT stock_qty FROM public.products
        WHERE id='11111111-1111-4111-8111-111111111111')<>v_stock_before
    OR (SELECT current_balance FROM public.contacts
        WHERE id='eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee')<>v_balance_before
    OR (SELECT count(*) FROM public.ledger
        WHERE ref_id=v_grn AND entry_group_id=v_group
          AND reversal_of_entry_group_id IS NULL)=0
    OR (SELECT count(*) FROM public.ledger
        WHERE ref_id=v_grn AND reversal_of_entry_group_id=v_group)
       <> (SELECT count(*) FROM public.ledger
           WHERE ref_id=v_grn AND entry_group_id=v_group
             AND reversal_of_entry_group_id IS NULL)
    OR (SELECT round(sum(debit-credit),2) FROM public.ledger
        WHERE ref_id=v_grn)<>0
    OR EXISTS (
      SELECT 1
      FROM (
        SELECT account_code, sum(debit) AS debit, sum(credit) AS credit
        FROM public.ledger
        WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
          AND ref_id=v_grn AND entry_group_id=v_group
          AND reversal_of_entry_group_id IS NULL
        GROUP BY account_code
      ) original
      FULL JOIN (
        SELECT account_code, sum(debit) AS debit, sum(credit) AS credit
        FROM public.ledger
        WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
          AND ref_id=v_grn AND reversal_of_entry_group_id=v_group
        GROUP BY account_code
      ) reversed USING(account_code)
      WHERE coalesce(original.debit,0)<>coalesce(reversed.credit,0)
         OR coalesce(original.credit,0)<>coalesce(reversed.debit,0)
    )
    OR NOT EXISTS(SELECT 1 FROM public.grn_receipt_tombstones
                  WHERE company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
                    AND grn_no='GRN-DELETE-PARTIAL-001') THEN
   RAISE EXCEPTION 'Partial GRN deletion failed to reverse source, stock, AP, ledger, and tombstone state';
 END IF;

 v_denied:=false;
 BEGIN
   PERFORM public.rpc_create_grn_v2('GRN-DELETE-PARTIAL-001',
     'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',DATE '2026-12-20',NULL,
     'Synthetic Carrier','stale retry after deletion',
     jsonb_build_array(jsonb_build_object(
       'purchase_item_id',v_item,
       'product_id','11111111-1111-4111-8111-111111111111',
       'qty_received',1,'qty_good',1,'qty_damaged',0,'unit_cost',100
     )),v_purchase);
 EXCEPTION WHEN invalid_parameter_value THEN v_denied:=true;
 END;
 IF NOT v_denied
    OR (SELECT received_qty FROM public.purchase_items WHERE id=v_item)<>0
    OR (SELECT stock_qty FROM public.products
        WHERE id='11111111-1111-4111-8111-111111111111')<>v_stock_before THEN
   RAISE EXCEPTION 'Deleted GRN number was reusable or stale retry mutated stock/PO state';
 END IF;
END
$grn_delete_runtime$;


-- Negative reversal guards: later GRN, fully received Purchase, AP history,
-- changed stock/cost snapshot, and disposed damaged stock must all fail closed.
DO $grn_delete_guards$
DECLARE
 v_po jsonb;
 v_purchase uuid;
 v_item uuid;
 v_grn1 uuid;
 v_grn2 uuid;
 v_stock numeric;
 v_denied boolean;
 v_result jsonb;
BEGIN
 PERFORM set_config('test.user_id','dddddddd-dddd-4ddd-8ddd-dddddddddddd',false);

 -- A later receipt prevents deleting an earlier partial GRN.
 v_po:=public.rpc_save_purchase_draft_v2(NULL,'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
   jsonb_build_array(jsonb_build_object('product_id','11111111-1111-4111-8111-111111111111','qty',3,'unit_price',100)),0);
 v_purchase:=(v_po->>'purchase_id')::uuid;
 SELECT id INTO v_item FROM public.purchase_items WHERE purchase_id=v_purchase LIMIT 1;
 v_result:=public.rpc_create_grn_v2('GRN-DELETE-GUARD-LATER-1','eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
   DATE '2026-12-20',NULL,'Synthetic Carrier','first partial',
   jsonb_build_array(jsonb_build_object('purchase_item_id',v_item,'product_id','11111111-1111-4111-8111-111111111111',
     'qty_received',1,'qty_good',1,'qty_damaged',0,'unit_cost',100)),v_purchase);
 v_grn1:=(v_result->>'grn_id')::uuid;
 v_result:=public.rpc_create_grn_v2('GRN-DELETE-GUARD-LATER-2','eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
   DATE '2026-12-20',NULL,'Synthetic Carrier','second partial',
   jsonb_build_array(jsonb_build_object('purchase_item_id',v_item,'product_id','11111111-1111-4111-8111-111111111111',
     'qty_received',1,'qty_good',1,'qty_damaged',0,'unit_cost',100)),v_purchase);
 v_grn2:=(v_result->>'grn_id')::uuid;
 v_stock:=(SELECT stock_qty FROM public.products WHERE id='11111111-1111-4111-8111-111111111111');
 v_denied:=false;
 BEGIN
   PERFORM public.rpc_delete_grn_v2(v_grn1);
 EXCEPTION WHEN invalid_parameter_value THEN v_denied:=true;
 END;
 IF NOT v_denied OR NOT EXISTS(SELECT 1 FROM public.grn WHERE id=v_grn1)
    OR (SELECT received_qty FROM public.purchase_items WHERE id=v_item)<>2
    OR (SELECT stock_qty FROM public.products WHERE id='11111111-1111-4111-8111-111111111111')<>v_stock THEN
   RAISE EXCEPTION 'Deleting a non-latest partial GRN was not rejected atomically';
 END IF;

 -- Stock/cost movement after the latest partial receipt invalidates its snapshot.
 v_denied:=false;
 UPDATE public.products SET stock_qty=stock_qty+1
 WHERE id='11111111-1111-4111-8111-111111111111';
 v_stock:=(SELECT stock_qty FROM public.products WHERE id='11111111-1111-4111-8111-111111111111');
 BEGIN
   PERFORM public.rpc_delete_grn_v2(v_grn2);
 EXCEPTION WHEN invalid_parameter_value THEN v_denied:=true;
 END;
 IF NOT v_denied OR NOT EXISTS(SELECT 1 FROM public.grn WHERE id=v_grn2)
    OR (SELECT received_qty FROM public.purchase_items WHERE id=v_item)<>2
    OR (SELECT stock_qty FROM public.products WHERE id='11111111-1111-4111-8111-111111111111')<>v_stock THEN
   RAISE EXCEPTION 'GRN reversal ignored post-receipt stock movement or mutated Purchase state';
 END IF;

 -- A Purchase completed by its final receipt cannot use partial-GRN deletion.
 v_po:=public.rpc_save_purchase_draft_v2(NULL,'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
   jsonb_build_array(jsonb_build_object('product_id','11111111-1111-4111-8111-111111111111','qty',1,'unit_price',100)),0);
 v_purchase:=(v_po->>'purchase_id')::uuid;
 SELECT id INTO v_item FROM public.purchase_items WHERE purchase_id=v_purchase LIMIT 1;
 v_result:=public.rpc_create_grn_v2('GRN-DELETE-GUARD-FINAL','eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
   DATE '2026-12-20',NULL,'Synthetic Carrier','fully received',
   jsonb_build_array(jsonb_build_object('purchase_item_id',v_item,'product_id','11111111-1111-4111-8111-111111111111',
     'qty_received',1,'qty_good',1,'qty_damaged',0,'unit_cost',100)),v_purchase);
 v_grn1:=(v_result->>'grn_id')::uuid;
 v_denied:=false;
 BEGIN
   PERFORM public.rpc_delete_grn_v2(v_grn1);
 EXCEPTION WHEN invalid_parameter_value THEN v_denied:=true;
 END;
 IF NOT v_denied OR (SELECT is_received FROM public.purchases WHERE id=v_purchase) IS NOT TRUE
    OR NOT EXISTS(SELECT 1 FROM public.grn WHERE id=v_grn1) THEN
   RAISE EXCEPTION 'Fully received Purchase GRN reversal was not blocked';
 END IF;

 -- AP payment history independently blocks deletion before any reversal.
 v_po:=public.rpc_save_purchase_draft_v2(NULL,'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
   jsonb_build_array(jsonb_build_object('product_id','11111111-1111-4111-8111-111111111111','qty',3,'unit_price',100)),0);
 v_purchase:=(v_po->>'purchase_id')::uuid;
 SELECT id INTO v_item FROM public.purchase_items WHERE purchase_id=v_purchase LIMIT 1;
 v_result:=public.rpc_create_grn_v2('GRN-DELETE-GUARD-AP','eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
   DATE '2026-12-20',NULL,'Synthetic Carrier','AP payment exists',
   jsonb_build_array(jsonb_build_object('purchase_item_id',v_item,'product_id','11111111-1111-4111-8111-111111111111',
     'qty_received',1,'qty_good',1,'qty_damaged',0,'unit_cost',100)),v_purchase);
 v_grn1:=(v_result->>'grn_id')::uuid;
 INSERT INTO public.ap_payments(company_id,purchase_id,contact_id,amount,created_at)
 VALUES('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',v_purchase,
   'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',1,clock_timestamp());
 v_denied:=false;
 BEGIN
   PERFORM public.rpc_delete_grn_v2(v_grn1);
 EXCEPTION WHEN invalid_parameter_value THEN v_denied:=true;
 END;
 IF NOT v_denied OR NOT EXISTS(SELECT 1 FROM public.grn WHERE id=v_grn1)
    OR (SELECT received_qty FROM public.purchase_items WHERE id=v_item)<>1 THEN
   RAISE EXCEPTION 'GRN with AP payment history was not protected from deletion';
 END IF;

 -- Disposed damaged stock cannot be silently removed with its source GRN.
 v_po:=public.rpc_save_purchase_draft_v2(NULL,'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
   jsonb_build_array(jsonb_build_object('product_id','11111111-1111-4111-8111-111111111111','qty',2,'unit_price',100)),0);
 v_purchase:=(v_po->>'purchase_id')::uuid;
 SELECT id INTO v_item FROM public.purchase_items WHERE purchase_id=v_purchase LIMIT 1;
 v_result:=public.rpc_create_grn_v2('GRN-DELETE-GUARD-DAMAGED','eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
   DATE '2026-12-20',NULL,'Synthetic Carrier','damaged disposition exists',
   jsonb_build_array(jsonb_build_object('purchase_item_id',v_item,'product_id','11111111-1111-4111-8111-111111111111',
     'qty_received',1,'qty_good',0,'qty_damaged',1,'unit_cost',100)),v_purchase);
 v_grn1:=(v_result->>'grn_id')::uuid;
 UPDATE public.damaged_stock SET disposition='returned',status='returned'
 WHERE source_grn_id=v_grn1;
 v_denied:=false;
 BEGIN
   PERFORM public.rpc_delete_grn_v2(v_grn1);
 EXCEPTION WHEN invalid_parameter_value THEN v_denied:=true;
 END;
 IF NOT v_denied OR NOT EXISTS(SELECT 1 FROM public.grn WHERE id=v_grn1)
    OR NOT EXISTS(SELECT 1 FROM public.damaged_stock WHERE source_grn_id=v_grn1) THEN
   RAISE EXCEPTION 'Disposed damaged-stock evidence was not preserved by GRN reversal guard';
 END IF;
END
$grn_delete_guards$;

-- Purchase currency foundation: legacy currency stays unknown; new MMK remains
-- backward compatible; foreign GRN and AP settlement fail closed.
INSERT INTO public.company_currency_settings(company_id,functional_currency_code)
VALUES('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','MMK')
ON CONFLICT(company_id) DO UPDATE
SET functional_currency_code=EXCLUDED.functional_currency_code;

DO $purchase_currency$
DECLARE
 v_result jsonb;
 v_purchase uuid;
 v_item uuid;
 v_denied boolean:=false;
 v_product_count integer;
BEGIN
 PERFORM set_config('test.user_id','dddddddd-dddd-4ddd-8ddd-dddddddddddd',false);

 -- A legacy Purchase with any linked journal must not be reclassified,
 -- even when it has no GRN/AP/Shipment row and the ledger group is attached.
 -- Attach a journal to a row that was created before the currency migration.
 UPDATE public.purchases
 SET ledger_entry_group_id='aaaaaaaa-9999-4999-8999-999999999999'
 WHERE id='88888888-8888-4888-8888-888888888888';
 INSERT INTO public.ledger(company_id,account_code,debit,credit,ref_id,entry_group_id,description)
 VALUES
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','1300',100,0,
  '88888888-8888-4888-8888-888888888888','aaaaaaaa-9999-4999-8999-999999999999','legacy purchase journal'),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2100',0,100,
  '88888888-8888-4888-8888-888888888888','aaaaaaaa-9999-4999-8999-999999999999','legacy purchase journal');
 v_denied:=false;
 BEGIN
   PERFORM public.rpc_save_purchase_draft_currency_v1(
     '88888888-8888-4888-8888-888888888888',
     'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
     jsonb_build_array(jsonb_build_object(
       'product_id','11111111-1111-4111-8111-111111111111','qty',1,'unit_price',100
     )),0,'MMK'
   );
 EXCEPTION WHEN SQLSTATE '55000' THEN v_denied:=true;
 END;
 IF NOT v_denied OR (SELECT purchase_currency_code FROM public.purchases
   WHERE id='88888888-8888-4888-8888-888888888888') IS NOT NULL THEN
   RAISE EXCEPTION 'Currency RPC allowed reclassification after linked ledger activity';
 END IF;
 INSERT INTO public.purchase_currency_write_authorizations(transaction_id,backend_pid,purchase_id)
 VALUES(txid_current(),pg_backend_pid(),'88888888-8888-4888-8888-888888888888');
 v_denied:=false;
 BEGIN
   UPDATE public.purchases SET purchase_currency_code='MMK'
   WHERE id='88888888-8888-4888-8888-888888888888';
 EXCEPTION WHEN SQLSTATE '55000' THEN v_denied:=true;
 END;
 DELETE FROM public.purchase_currency_write_authorizations
 WHERE transaction_id=txid_current() AND backend_pid=pg_backend_pid()
   AND purchase_id='88888888-8888-4888-8888-888888888888';
 IF NOT v_denied OR (SELECT purchase_currency_code FROM public.purchases
   WHERE id='88888888-8888-4888-8888-888888888888') IS NOT NULL THEN
   RAISE EXCEPTION 'Direct table update bypassed linked-ledger currency immutability';
 END IF;

 -- A simultaneous currency + NEW ledger-group assignment must not bypass the trigger.
 -- These journal rows deliberately have no ref_id; only the NEW group can identify them.
 INSERT INTO public.ledger(company_id,account_code,debit,credit,ref_id,entry_group_id,description)
 VALUES
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','1300',200,0,NULL,
  'aaaaaaaa-9998-4998-8998-999999999998','group-only legacy journal'),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2100',0,200,NULL,
  'aaaaaaaa-9998-4998-8998-999999999998','group-only legacy journal');
 INSERT INTO public.purchase_currency_write_authorizations(transaction_id,backend_pid,purchase_id)
 VALUES(txid_current(),pg_backend_pid(),'99999999-9999-4999-8999-999999999999');
 v_denied:=false;
 BEGIN
   UPDATE public.purchases
   SET purchase_currency_code='MMK',
       ledger_entry_group_id='aaaaaaaa-9998-4998-8998-999999999998'
   WHERE id='99999999-9999-4999-8999-999999999999';
 EXCEPTION WHEN SQLSTATE '55000' THEN v_denied:=true;
 END;
 DELETE FROM public.purchase_currency_write_authorizations
 WHERE transaction_id=txid_current() AND backend_pid=pg_backend_pid()
   AND purchase_id='99999999-9999-4999-8999-999999999999';
 IF NOT v_denied
    OR (SELECT purchase_currency_code FROM public.purchases
        WHERE id='99999999-9999-4999-8999-999999999999') IS NOT NULL
    OR (SELECT ledger_entry_group_id FROM public.purchases
        WHERE id='99999999-9999-4999-8999-999999999999') IS NOT NULL THEN
   RAISE EXCEPTION 'Combined currency and NEW ledger-group update bypassed immutability guard';
 END IF;

 -- A historical row created before migration remains unclassified.
 IF (SELECT purchase_currency_code FROM public.purchases
     WHERE id='77777777-7777-4777-8777-777777777777') IS NOT NULL THEN
   RAISE EXCEPTION 'Unknown legacy Purchase currency was silently classified';
 END IF;

 INSERT INTO public.purchase_items(id,purchase_id,product_id,qty,unit_price,received_qty)
 VALUES('88888888-8888-4888-8888-888888888888',
        '77777777-7777-4777-8777-777777777777',
        '11111111-1111-4111-8111-111111111111',1,10,0);
 v_denied:=false;
 BEGIN
   PERFORM public.rpc_create_grn_v2(
     'GRN-LEGACY-UNKNOWN','eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',DATE '2026-12-19',
     NULL,'Synthetic Carrier','legacy currency must be classified',
     jsonb_build_array(jsonb_build_object('purchase_item_id','88888888-8888-4888-8888-888888888888',
       'product_id','11111111-1111-4111-8111-111111111111',
       'qty_received',1,'qty_good',1,'qty_damaged',0,'unit_cost',10)),
     '77777777-7777-4777-8777-777777777777'
   );
 EXCEPTION WHEN SQLSTATE '55000' THEN v_denied:=true;
 END;
 IF NOT v_denied OR EXISTS(SELECT 1 FROM public.grn WHERE grn_no='GRN-LEGACY-UNKNOWN') THEN
   RAISE EXCEPTION 'Unclassified legacy Purchase was allowed to enter GRN';
 END IF;

 v_denied:=false;
 BEGIN
   INSERT INTO public.ap_payments(company_id,purchase_id,amount)
   VALUES('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','77777777-7777-4777-8777-777777777777',1);
 EXCEPTION WHEN SQLSTATE '55000' THEN v_denied:=true;
 END;
 IF NOT v_denied THEN RAISE EXCEPTION 'Unclassified legacy Purchase accepted AP payment'; END IF;

 v_denied:=false;
 BEGIN
   INSERT INTO public.purchase_shipment_costs(company_id,purchase_id,amount)
   VALUES('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','77777777-7777-4777-8777-777777777777',1);
 EXCEPTION WHEN SQLSTATE '55000' THEN v_denied:=true;
 END;
 IF NOT v_denied THEN RAISE EXCEPTION 'Unclassified legacy Purchase accepted shipment cost'; END IF;

 -- Explicit user-selected MMK classification must use the dedicated,
 -- evidence-backed RPC; the ordinary draft-save wrapper must never classify legacy rows.
 v_result:=public.rpc_classify_legacy_purchase_currency_v1(
   '77777777-7777-4777-8777-777777777777','MMK',
   'Verified historical supplier invoice currency',
   'Original supplier invoice reviewed: INV-LEGACY-7777',
   '71000000-0000-4000-8000-000000000008',
   'classify-legacy-mmk-7777'
 );
 IF coalesce((v_result->>'success')::boolean,false) IS NOT TRUE
    OR v_result->>'purchase_currency_code'<>'MMK'
    OR (SELECT purchase_currency_code FROM public.purchases
        WHERE id='77777777-7777-4777-8777-777777777777')<>'MMK' THEN
   RAISE EXCEPTION 'Evidence-backed legacy Purchase currency classification failed';
 END IF;

 -- Foreign Purchase is recorded in its source currency, but scalar prepayment
 -- remains disabled until currency-aware Supplier and Cash/Bank ledgers exist.
 v_result:=public.rpc_save_purchase_draft_currency_v1(
   NULL,'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
   jsonb_build_array(jsonb_build_object(
     'product_id','11111111-1111-4111-8111-111111111111','qty',1,'unit_price',25
   )),0,'USD'
 );
 v_purchase:=(v_result->>'purchase_id')::uuid;
 IF v_purchase IS NULL OR v_result->>'purchase_currency_code'<>'USD'
    OR (SELECT purchase_currency_code FROM public.purchases WHERE id=v_purchase)<>'USD' THEN
   RAISE EXCEPTION 'Foreign Purchase currency was not persisted';
 END IF;

 -- Foreign unit prices must not initialize functional-currency Product costs.
 SELECT count(*) INTO v_product_count FROM public.products WHERE name='Foreign Cost Trap';
 v_denied:=false;
 BEGIN
   PERFORM public.rpc_save_purchase_draft_currency_v1(
     NULL,'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
     jsonb_build_array(jsonb_build_object(
       'new_name','Foreign Cost Trap','qty',1,'unit_price',250,'unit','ခု'
     )),0,'USD'
   );
 EXCEPTION WHEN SQLSTATE '55000' THEN v_denied:=true;
 END;
 IF NOT v_denied
    OR (SELECT count(*) FROM public.products WHERE name='Foreign Cost Trap')<>v_product_count THEN
   RAISE EXCEPTION 'Foreign-currency inline Product creation contaminated functional-currency cost fields';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM public.audit_events WHERE event_name='purchase_currency_saved'
   AND payload_json->>'purchase_id'=v_purchase::text AND payload_json->>'purchase_currency_code'='USD') THEN
   RAISE EXCEPTION 'Purchase currency assignment audit event is missing';
 END IF;

 SELECT id INTO v_item FROM public.purchase_items WHERE purchase_id=v_purchase LIMIT 1;
 v_denied:=false;
 BEGIN
   PERFORM public.rpc_create_grn_v2(
     'GRN-FOREIGN-BLOCK','eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',DATE '2026-12-19',
     NULL,'Synthetic Carrier','foreign currency must fail closed',
     jsonb_build_array(jsonb_build_object('purchase_item_id',v_item,
       'product_id','11111111-1111-4111-8111-111111111111',
       'qty_received',1,'qty_good',1,'qty_damaged',0,'unit_cost',25)),v_purchase
   );
 EXCEPTION WHEN SQLSTATE '55000' THEN v_denied:=true;
 END;
 IF NOT v_denied OR EXISTS(SELECT 1 FROM public.grn WHERE grn_no='GRN-FOREIGN-BLOCK') THEN
   RAISE EXCEPTION 'Foreign-currency GRN was not blocked atomically';
 END IF;

 v_denied:=false;
 BEGIN
   INSERT INTO public.ap_payments(company_id,purchase_id,amount)
   VALUES('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',v_purchase,1);
 EXCEPTION WHEN SQLSTATE '55000' THEN v_denied:=true;
 END;
 IF NOT v_denied OR EXISTS(SELECT 1 FROM public.ap_payments WHERE purchase_id=v_purchase) THEN
   RAISE EXCEPTION 'Foreign-currency AP settlement was not blocked';
 END IF;

 v_denied:=false;
 BEGIN
   INSERT INTO public.purchase_shipment_costs(company_id,purchase_id,amount)
   VALUES('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',v_purchase,1);
 EXCEPTION WHEN SQLSTATE '55000' THEN v_denied:=true;
 END;
 IF NOT v_denied OR EXISTS(SELECT 1 FROM public.purchase_shipment_costs WHERE purchase_id=v_purchase) THEN
   RAISE EXCEPTION 'Foreign-currency Purchase shipment cost was not blocked';
 END IF;

 v_denied:=false;
 BEGIN
   UPDATE public.purchases SET transport_fee=1 WHERE id=v_purchase;
 EXCEPTION WHEN SQLSTATE '55000' THEN v_denied:=true;
 END;
 IF NOT v_denied OR (SELECT transport_fee FROM public.purchases WHERE id=v_purchase)<>0 THEN
   RAISE EXCEPTION 'Foreign-currency Purchase transport fee was not blocked';
 END IF;

 v_denied:=false;
 BEGIN
   PERFORM public.rpc_save_purchase_draft_currency_v1(
     NULL,'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
     jsonb_build_array(jsonb_build_object(
       'product_id','11111111-1111-4111-8111-111111111111','qty',1,'unit_price',25
     )),5,'USD'
   );
 EXCEPTION WHEN SQLSTATE '55000' THEN v_denied:=true;
 END;
 IF NOT v_denied THEN RAISE EXCEPTION 'Foreign-currency prepayment unexpectedly succeeded'; END IF;

 -- A pre-existing MMK prepayment cannot be silently reclassified as foreign.
 v_result:=public.rpc_save_purchase_draft_currency_v1(
   NULL,'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
   jsonb_build_array(jsonb_build_object(
     'product_id','11111111-1111-4111-8111-111111111111','qty',1,'unit_price',25
   )),5,'MMK'
 );
 v_purchase:=(v_result->>'purchase_id')::uuid;
 IF (SELECT purchase_currency_code FROM public.purchases WHERE id=v_purchase) IS DISTINCT FROM 'MMK' THEN
   RAISE EXCEPTION 'New MMK Purchase wrapper did not persist its currency';
 END IF;
 v_denied:=false;
 BEGIN
   PERFORM public.rpc_save_purchase_draft_currency_v1(
     v_purchase,'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
     jsonb_build_array(jsonb_build_object(
       'product_id','11111111-1111-4111-8111-111111111111','qty',1,'unit_price',25
     )),0,'USD'
   );
 EXCEPTION WHEN SQLSTATE '55000' THEN v_denied:=true;
 END;
 IF NOT v_denied
    OR (SELECT amount_paid FROM public.purchases WHERE id=v_purchase)<>5
    OR (SELECT purchase_currency_code FROM public.purchases WHERE id=v_purchase)<>'MMK' THEN
   RAISE EXCEPTION 'Existing MMK prepayment was lost during currency reclassification';
 END IF;

 -- Exercise Foundation eligibility guards with an explicit test-only capability;
 -- authenticated callers cannot create these protected capability rows.
 INSERT INTO public.purchase_currency_write_authorizations(transaction_id,backend_pid,purchase_id)
 VALUES(txid_current(),pg_backend_pid(),v_purchase);
 v_denied:=false;
 BEGIN
   UPDATE public.purchases SET purchase_currency_code='USD' WHERE id=v_purchase;
 EXCEPTION WHEN SQLSTATE '55000' THEN v_denied:=true;
 END;
 DELETE FROM public.purchase_currency_write_authorizations
 WHERE transaction_id=txid_current() AND backend_pid=pg_backend_pid()
   AND purchase_id=v_purchase;
 IF NOT v_denied THEN RAISE EXCEPTION 'Purchase prepayment currency guard was not enforced'; END IF;

 INSERT INTO public.purchase_currency_write_authorizations(transaction_id,backend_pid,purchase_id)
 SELECT txid_current(),pg_backend_pid(),id FROM public.purchases
 WHERE is_received=true AND company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
 v_denied:=false;
 BEGIN
   UPDATE public.purchases SET purchase_currency_code='USD'
   WHERE is_received=true AND company_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
 EXCEPTION WHEN SQLSTATE '55000' THEN v_denied:=true;
 END;
 DELETE FROM public.purchase_currency_write_authorizations
 WHERE transaction_id=txid_current() AND backend_pid=pg_backend_pid();
 IF NOT v_denied THEN RAISE EXCEPTION 'Purchase currency update after GRN was not blocked'; END IF;

 -- A new MMK draft still uses the established Purchase workflow.
 v_result:=public.rpc_save_purchase_draft_currency_v1(
   NULL,'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
   jsonb_build_array(jsonb_build_object(
     'product_id','11111111-1111-4111-8111-111111111111','qty',1,'unit_price',25
   )),0,'MMK'
 );
 IF v_result->>'purchase_currency_code'<>'MMK' THEN
   RAISE EXCEPTION 'MMK Purchase compatibility regression';
 END IF;
END
$purchase_currency$;


-- Pause the first concurrent receipt inside its journal transaction so the
-- second identical request must wait on the same Purchase/GRN serialization.
CREATE OR REPLACE FUNCTION public.test_pause_grn_ledger_insert()
RETURNS trigger LANGUAGE plpgsql AS $pause$
BEGIN
 IF current_setting('test.pause_grn',true)='yes' THEN
   PERFORM set_config('test.pause_grn','no',true);
   PERFORM pg_sleep(4);
 END IF;
 RETURN NEW;
END
$pause$;
CREATE TRIGGER test_pause_grn_ledger_insert
BEFORE INSERT ON public.ledger
FOR EACH ROW EXECUTE FUNCTION public.test_pause_grn_ledger_insert();

INSERT INTO public.products(id,company_id,name,base_cost,landing_cost,stock_qty)
VALUES('44444444-4444-4444-8444-444444444444',
       'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Concurrent GRN Product',0,0,0);
INSERT INTO public.purchases(
 id,company_id,supplier_id,items_total,amount_paid,prepaid_amount,transport_fee,is_received
) VALUES(
 '55555555-5555-4555-8555-555555555555',
 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',100,0,0,0,false
);
INSERT INTO public.purchase_items(id,purchase_id,product_id,qty,unit_price,received_qty)
VALUES('66666666-6666-4666-8666-666666666666',
       '55555555-5555-4555-8555-555555555555',
       '44444444-4444-4444-8444-444444444444',1,100,0);
