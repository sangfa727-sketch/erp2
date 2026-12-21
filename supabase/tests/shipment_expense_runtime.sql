\set ON_ERROR_STOP on

-- Isolated PostgreSQL 17 fixture. Uses the deployed Shipment and Expense RPC
-- bodies; only identity/permission helpers are minimal test doubles.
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

CREATE TABLE public.companies(id uuid PRIMARY KEY,accounting_timezone text NOT NULL DEFAULT 'UTC');
CREATE TABLE public.profiles(
 id uuid PRIMARY KEY, auth_user_id text NOT NULL, company_id uuid NOT NULL,
 role text NOT NULL DEFAULT 'staff', permissions text[] DEFAULT '{}',
 is_active boolean DEFAULT true, is_deleted boolean DEFAULT false,
 created_at timestamptz DEFAULT now()
);
CREATE OR REPLACE FUNCTION public.current_company_id()
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp AS $fn$
 SELECT p.company_id FROM public.profiles p
 WHERE p.auth_user_id=auth.uid()::text AND coalesce(p.is_active,true)
   AND NOT coalesce(p.is_deleted,false)
 ORDER BY p.created_at,p.id LIMIT 1
$fn$;
CREATE OR REPLACE FUNCTION public.fn_has_manual_permission(p_required_permissions text[])
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp AS $fn$
 SELECT EXISTS(
   SELECT 1 FROM public.profiles p
   CROSS JOIN LATERAL unnest(coalesce(p.permissions,'{}'::text[])) granted(permission)
   WHERE p.auth_user_id=auth.uid()::text
     AND p.company_id=public.current_company_id()
     AND coalesce(p.is_active,true) AND NOT coalesce(p.is_deleted,false)
     AND (lower(granted.permission)='all'
       OR lower(granted.permission)=ANY(SELECT lower(x) FROM unnest(p_required_permissions) x))
 )
$fn$;
CREATE OR REPLACE FUNCTION public.fn_assert_manual_permission(p_required_permissions text[])
RETURNS void LANGUAGE plpgsql STABLE AS $fn$
BEGIN
 IF auth.uid() IS NULL OR public.current_company_id() IS NULL
    OR NOT public.fn_has_manual_permission(p_required_permissions) THEN
   RAISE EXCEPTION 'Permission denied' USING ERRCODE='42501';
 END IF;
END
$fn$;

-- Minimal accounting-date helper required by the canonical Shipment RPC.
CREATE OR REPLACE FUNCTION public.fn_company_accounting_date(p_company_id uuid, p_requested_date date)
RETURNS date LANGUAGE sql STABLE AS $fn$
 SELECT coalesce(p_requested_date,current_date)
$fn$;

CREATE TABLE public.currency_master(
 currency_code text PRIMARY KEY,currency_name text NOT NULL,minor_unit smallint NOT NULL,is_active boolean NOT NULL DEFAULT true
);
INSERT INTO public.currency_master(currency_code,currency_name,minor_unit) VALUES
 ('MMK','Myanmar Kyat',2),('USD','US Dollar',2),('JPY','Japanese Yen',0),('TND','Test Three Decimal',3);
CREATE TABLE public.company_currency_settings(
 company_id uuid PRIMARY KEY,functional_currency_code text NOT NULL REFERENCES public.currency_master(currency_code)
);

CREATE TABLE public.purchases(
 id uuid PRIMARY KEY, company_id uuid NOT NULL, is_received boolean NOT NULL DEFAULT false
);
CREATE TABLE public.transactions(
 id uuid PRIMARY KEY, company_id uuid NOT NULL, is_posted boolean NOT NULL DEFAULT false
);
CREATE TABLE public.grn(purchase_id uuid, company_id uuid);
CREATE TABLE public.shipments(
 id uuid PRIMARY KEY, company_id uuid NOT NULL, ref_type text, ref_id uuid,
 shipment_date date NOT NULL, carrier_type text NOT NULL, carrier_name text,
 vehicle_number text, tracking_number text, origin text, destination text NOT NULL,
 charge_type text NOT NULL, charge_rate numeric NOT NULL,
 quantity numeric, weight_kg numeric,
 total_charge numeric GENERATED ALWAYS AS (
   CASE charge_type WHEN 'fixed' THEN charge_rate
     WHEN 'per_unit' THEN charge_rate*quantity
     WHEN 'per_weight' THEN charge_rate*weight_kg END
 ) STORED,
 notes text, status text DEFAULT 'pending', currency_code text REFERENCES public.currency_master(currency_code), created_at timestamptz DEFAULT now(),
 CHECK (ref_type IN ('standalone','purchase','sale')),
 CHECK (charge_type IN ('fixed','per_unit','per_weight')),
 CHECK (status IN ('pending','in_transit','delivered','cancelled'))
);
CREATE TABLE public.shipment_requests(
 id uuid PRIMARY KEY DEFAULT extensions.uuid_generate_v4(), company_id uuid NOT NULL,
 idempotency_key text NOT NULL, request_hash text NOT NULL, shipment_id uuid NOT NULL,
 created_at timestamptz NOT NULL DEFAULT now(),
 UNIQUE(company_id,idempotency_key),
 FOREIGN KEY(shipment_id) REFERENCES public.shipments(id) ON DELETE RESTRICT
);
CREATE TABLE public.contacts(
 id uuid PRIMARY KEY, company_id uuid NOT NULL, contact_type text,
 is_deleted boolean DEFAULT false, current_balance numeric DEFAULT 0
);
CREATE TABLE public.bank_accounts(
 id uuid PRIMARY KEY, company_id uuid NOT NULL, is_active boolean DEFAULT true,
 is_deleted boolean DEFAULT false, current_balance numeric DEFAULT 0
);
CREATE TABLE public.expenses(
 id uuid PRIMARY KEY, company_id uuid NOT NULL, expense_date date NOT NULL,
 category text NOT NULL, description text, amount numeric NOT NULL,
 paid_by text, bank_account_id uuid, ref_type text, ref_id uuid,
 ledger_entry_group_id uuid, is_voided boolean NOT NULL DEFAULT false,
 created_at timestamptz NOT NULL DEFAULT now(), idempotency_key text,
 request_hash text,
 UNIQUE(company_id,idempotency_key)
);
CREATE TABLE public.ledger(
 id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, company_id uuid NOT NULL,
 account_code text NOT NULL, debit numeric NOT NULL DEFAULT 0,
 credit numeric NOT NULL DEFAULT 0, entry_group_id uuid NOT NULL,
 ref_id uuid, description text, created_at timestamptz DEFAULT now(),
 bank_account_id uuid
);
CREATE TABLE public.purchase_shipment_costs(
 id uuid PRIMARY KEY DEFAULT extensions.uuid_generate_v4(), company_id uuid NOT NULL,
 purchase_id uuid NOT NULL REFERENCES public.purchases(id) ON DELETE RESTRICT,
 shipment_id uuid NOT NULL UNIQUE REFERENCES public.shipments(id) ON DELETE RESTRICT,
 expense_id uuid NOT NULL UNIQUE REFERENCES public.expenses(id) ON DELETE RESTRICT,
 amount numeric NOT NULL CHECK(amount>0), created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE public.shipment_cost_lines(
 id uuid PRIMARY KEY DEFAULT extensions.uuid_generate_v4(),company_id uuid NOT NULL,
 source_kind text NOT NULL,trip_id uuid,stage_id uuid,legacy_shipment_id uuid,
 cost_code text NOT NULL,description text NOT NULL,amount numeric(20,6) NOT NULL,
 currency_code text NOT NULL,payee_contact_id uuid,incurred_at timestamptz NOT NULL,
 capitalization_class text NOT NULL DEFAULT 'pending_policy',
 approval_status text NOT NULL DEFAULT 'draft',posting_status text NOT NULL DEFAULT 'unposted',
 created_by uuid NOT NULL,created_at timestamptz NOT NULL DEFAULT now(),
 UNIQUE(company_id,legacy_shipment_id)
);

CREATE TABLE public.shipment_cost_events(
 id uuid PRIMARY KEY DEFAULT extensions.uuid_generate_v4(),company_id uuid NOT NULL,cost_line_id uuid NOT NULL,
 event_type text NOT NULL,actor_profile_id uuid NOT NULL,reason text,
 before_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,after_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,
 evidence_sha256 text,created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE public.audit_events(
 id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, company_id uuid NOT NULL,
 user_id uuid, event_name text NOT NULL, payload_json jsonb NOT NULL DEFAULT '{}',
 created_at timestamptz NOT NULL DEFAULT now()
);

-- Canonical production Expense RPC body.
CREATE OR REPLACE FUNCTION public.rpc_record_expense_v2(
 p_idempotency_key text, p_expense_date date, p_category text,
 p_description text, p_amount numeric, p_paid_by text DEFAULT 'cash',
 p_bank_account_id uuid DEFAULT NULL, p_ref_type text DEFAULT 'general',
 p_ref_id uuid DEFAULT NULL
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,extensions,public,pg_temp AS $function$
DECLARE
 v_company_id uuid := public.current_company_id();
 v_expense_id uuid := extensions.uuid_generate_v4();
 v_group uuid := extensions.uuid_generate_v4();
 v_request_hash text;
 v_existing_id uuid;
 v_existing_hash text;
 v_existing_group uuid;
BEGIN
 PERFORM public.fn_assert_manual_permission(array['expenses']);
 IF v_company_id IS NULL THEN RAISE EXCEPTION 'No company context' USING errcode='42501'; END IF;
 IF p_amount IS NULL OR p_amount<=0 OR p_amount::text IN ('NaN','Infinity','-Infinity') THEN
   RAISE EXCEPTION 'Amount must be positive and finite' USING errcode='22023';
 END IF;
 IF p_idempotency_key IS NULL OR length(trim(p_idempotency_key))<8 OR length(p_idempotency_key)>128 THEN
   RAISE EXCEPTION 'A valid idempotency key is required' USING errcode='22023';
 END IF;
 v_request_hash:=encode(digest(jsonb_build_object(
   'expense_date',coalesce(p_expense_date,current_date),'category',coalesce(p_category,'Other'),
   'description',p_description,'amount',p_amount,'paid_by',lower(coalesce(p_paid_by,'cash')),
   'bank_account_id',p_bank_account_id,'ref_type',coalesce(p_ref_type,'general'),'ref_id',p_ref_id
 )::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended(v_company_id::text||':expense:'||p_idempotency_key,0));
 SELECT e.id,e.request_hash,e.ledger_entry_group_id
 INTO v_existing_id,v_existing_hash,v_existing_group
 FROM public.expenses e WHERE e.company_id=v_company_id AND e.idempotency_key=p_idempotency_key;
 IF FOUND THEN
   IF v_existing_hash IS DISTINCT FROM v_request_hash THEN
     RAISE EXCEPTION 'Idempotency key was already used for a different expense' USING errcode='22023';
   END IF;
   RETURN jsonb_build_object('success',true,'expense_id',v_existing_id,
     'ledger_entry_group_id',v_existing_group,'idempotent_replay',true);
 END IF;
 IF lower(coalesce(p_paid_by,'cash')) NOT IN ('cash','bank') THEN
   RAISE EXCEPTION 'paid_by must be cash or bank' USING errcode='22023';
 END IF;
 IF lower(coalesce(p_paid_by,'cash'))='bank' THEN
   IF p_bank_account_id IS NULL THEN RAISE EXCEPTION 'Bank account is required' USING errcode='22023'; END IF;
   PERFORM 1 FROM public.bank_accounts
   WHERE id=p_bank_account_id AND company_id=v_company_id AND is_active=true AND is_deleted=false
   FOR UPDATE;
   IF NOT FOUND THEN RAISE EXCEPTION 'Bank account not found or inactive' USING errcode='42501'; END IF;
 ELSIF p_bank_account_id IS NOT NULL THEN
   RAISE EXCEPTION 'Cash expense cannot include bank account' USING errcode='22023';
 END IF;
 INSERT INTO public.expenses(id,company_id,expense_date,category,description,amount,paid_by,
   bank_account_id,ref_type,ref_id,ledger_entry_group_id,is_voided,created_at,idempotency_key,request_hash)
 VALUES(v_expense_id,v_company_id,coalesce(p_expense_date,current_date),coalesce(p_category,'Other'),
   p_description,p_amount,lower(coalesce(p_paid_by,'cash')),p_bank_account_id,p_ref_type,p_ref_id,
   v_group,false,now(),p_idempotency_key,v_request_hash);
 IF p_bank_account_id IS NOT NULL THEN
   UPDATE public.bank_accounts SET current_balance=coalesce(current_balance,0)-p_amount
   WHERE id=p_bank_account_id AND company_id=v_company_id;
 END IF;
 INSERT INTO public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at,bank_account_id)
 VALUES
 (v_company_id,'5200',p_amount,0,v_group,v_expense_id,'Expense - '||coalesce(p_category,'Other'),now(),NULL),
 (v_company_id,'1001',0,p_amount,v_group,v_expense_id,'Expense payment - '||coalesce(p_category,'Other'),now(),p_bank_account_id);
 RETURN jsonb_build_object('success',true,'expense_id',v_expense_id,'ledger_entry_group_id',v_group);
END
$function$;

-- Canonical production Shipment RPC body.
CREATE OR REPLACE FUNCTION public.rpc_save_shipment_v2(
 p_id uuid,p_idempotency_key text,p_ref_type text,p_ref_id uuid,p_shipment_date date,
 p_carrier_type text,p_carrier_name text,p_vehicle_number text,p_tracking_number text,
 p_origin text,p_destination text,p_charge_type text,p_charge_rate numeric,
 p_quantity numeric,p_weight_kg numeric,p_notes text,p_status text
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,extensions,public,pg_temp AS $function$
DECLARE
 v_company_id uuid:=public.current_company_id();
 v_shipment_id uuid:=coalesce(p_id,extensions.uuid_generate_v4());
 v_total numeric(18,2); v_hash text; v_existing_hash text; v_existing_shipment uuid;
 v_old public.shipments%rowtype; v_new public.shipments%rowtype;
 v_expense jsonb; v_expense_id uuid;
BEGIN
 PERFORM public.fn_assert_manual_permission(array['shipments']);
 IF v_company_id IS NULL THEN RAISE EXCEPTION 'No company context' USING errcode='42501'; END IF;
 IF p_idempotency_key IS NULL OR length(trim(p_idempotency_key))<8 OR length(p_idempotency_key)>128 THEN
   RAISE EXCEPTION 'A valid shipment idempotency key is required' USING errcode='22023';
 END IF;
 IF nullif(trim(p_carrier_name),'') IS NULL OR nullif(trim(p_destination),'') IS NULL THEN
   RAISE EXCEPTION 'Carrier and destination are required' USING errcode='22023';
 END IF;
 IF p_carrier_type IS NULL OR p_carrier_type NOT IN ('road','sea','air','express') THEN RAISE EXCEPTION 'Invalid carrier type' USING errcode='22023'; END IF;
 IF p_charge_type IS NULL OR p_charge_type NOT IN ('fixed','per_unit','per_weight') THEN RAISE EXCEPTION 'Invalid charge type' USING errcode='22023'; END IF;
 IF p_status IS NULL OR p_status NOT IN ('pending','in_transit','delivered','cancelled') THEN RAISE EXCEPTION 'Invalid shipment status' USING errcode='22023'; END IF;
 IF p_charge_rate IS NULL OR p_charge_rate<0 OR p_charge_rate::text IN ('NaN','Infinity','-Infinity') THEN
   RAISE EXCEPTION 'Charge rate must be a finite non-negative amount' USING errcode='22023';
 END IF;
 IF p_charge_type='per_unit' AND (p_quantity IS NULL OR p_quantity<=0 OR p_quantity::text IN ('NaN','Infinity','-Infinity')) THEN
   RAISE EXCEPTION 'A positive quantity is required for per-unit charges' USING errcode='22023';
 END IF;
 IF p_charge_type='per_weight' AND (p_weight_kg IS NULL OR p_weight_kg<=0 OR p_weight_kg::text IN ('NaN','Infinity','-Infinity')) THEN
   RAISE EXCEPTION 'A positive weight is required for per-weight charges' USING errcode='22023';
 END IF;
 v_total:=CASE p_charge_type WHEN 'fixed' THEN p_charge_rate WHEN 'per_unit' THEN p_charge_rate*p_quantity WHEN 'per_weight' THEN p_charge_rate*p_weight_kg END;
 IF v_total>9999999999999999.99 THEN RAISE EXCEPTION 'Shipment charge exceeds supported precision' USING errcode='22003'; END IF;
 IF p_ref_type IS NULL OR p_ref_type NOT IN ('standalone','purchase','sale') THEN RAISE EXCEPTION 'Invalid shipment reference type' USING errcode='22023'; END IF;
 IF p_ref_type='standalone' AND p_ref_id IS NOT NULL THEN RAISE EXCEPTION 'Standalone shipment cannot have a reference id' USING errcode='22023'; END IF;
 IF p_ref_type='purchase' THEN
   PERFORM 1 FROM public.purchases WHERE id=p_ref_id AND company_id=v_company_id AND NOT coalesce(is_received,false) FOR KEY SHARE;
   IF NOT FOUND THEN RAISE EXCEPTION 'Purchase reference is not open in the active company' USING errcode='42501'; END IF;
 ELSIF p_ref_type='sale' THEN
   PERFORM 1 FROM public.transactions WHERE id=p_ref_id AND company_id=v_company_id AND is_posted=true FOR KEY SHARE;
   IF NOT FOUND THEN RAISE EXCEPTION 'Posted sale reference is not in the active company' USING errcode='42501'; END IF;
 END IF;
 v_hash:=encode(digest(jsonb_build_object(
   'id',p_id,'ref_type',p_ref_type,'ref_id',p_ref_id,'shipment_date',p_shipment_date,
   'carrier_type',p_carrier_type,'carrier_name',trim(p_carrier_name),'vehicle_number',p_vehicle_number,
   'tracking_number',p_tracking_number,'origin',p_origin,'destination',trim(p_destination),
   'charge_type',p_charge_type,'charge_rate',p_charge_rate,'quantity',p_quantity,
   'weight_kg',p_weight_kg,'notes',p_notes,'status',p_status
 )::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended(v_company_id::text||':shipment:'||p_idempotency_key,0));
 SELECT request_hash,shipment_id INTO v_existing_hash,v_existing_shipment
 FROM public.shipment_requests WHERE company_id=v_company_id AND idempotency_key=p_idempotency_key;
 IF FOUND THEN
   IF v_existing_hash IS DISTINCT FROM v_hash THEN RAISE EXCEPTION 'Shipment idempotency key reused with different data' USING errcode='22023'; END IF;
   RETURN jsonb_build_object('success',true,'shipment_id',v_existing_shipment,'idempotent_replay',true);
 END IF;
 IF p_id IS NULL THEN
   IF p_ref_type='purchase' AND p_status<>'cancelled'
      AND EXISTS(SELECT 1 FROM public.grn WHERE purchase_id=p_ref_id AND company_id=v_company_id) THEN
     RAISE EXCEPTION 'New purchase shipment legs cannot be added after GRN receipt; use a controlled landed-cost adjustment' USING errcode='22023';
   END IF;
   INSERT INTO public.shipments(id,company_id,ref_type,ref_id,shipment_date,carrier_type,carrier_name,
     vehicle_number,tracking_number,origin,destination,charge_type,charge_rate,quantity,weight_kg,notes,status)
   VALUES(v_shipment_id,v_company_id,p_ref_type,p_ref_id,coalesce(p_shipment_date,current_date),
     p_carrier_type,trim(p_carrier_name),nullif(trim(p_vehicle_number),''),nullif(trim(p_tracking_number),''),
     nullif(trim(p_origin),''),trim(p_destination),p_charge_type,p_charge_rate,
     CASE WHEN p_charge_type='per_unit' THEN p_quantity ELSE NULL END,
     CASE WHEN p_charge_type='per_weight' THEN p_weight_kg ELSE NULL END,
     p_notes,p_status) RETURNING * INTO v_new;
 ELSE
   SELECT * INTO v_old FROM public.shipments WHERE id=p_id AND company_id=v_company_id FOR UPDATE;
   IF NOT FOUND THEN RAISE EXCEPTION 'Shipment not found in active company' USING errcode='42501'; END IF;
   IF p_ref_type='purchase' AND p_status<>'cancelled' AND v_old.status IS DISTINCT FROM 'delivered'
      AND EXISTS(SELECT 1 FROM public.grn WHERE purchase_id=p_ref_id AND company_id=v_company_id) THEN
     RAISE EXCEPTION 'Purchase shipment cannot be delivered or reopened after GRN receipt; use a controlled landed-cost adjustment' USING errcode='22023';
   END IF;
   IF v_old.status='delivered' AND (
     v_old.ref_type IS DISTINCT FROM p_ref_type OR v_old.ref_id IS DISTINCT FROM p_ref_id
     OR v_old.shipment_date IS DISTINCT FROM coalesce(p_shipment_date,current_date)
     OR v_old.carrier_name IS DISTINCT FROM trim(p_carrier_name)
     OR v_old.destination IS DISTINCT FROM trim(p_destination)
     OR v_old.charge_type IS DISTINCT FROM p_charge_type OR v_old.charge_rate IS DISTINCT FROM p_charge_rate
     OR v_old.quantity IS DISTINCT FROM CASE WHEN p_charge_type='per_unit' THEN p_quantity ELSE NULL END
     OR v_old.weight_kg IS DISTINCT FROM CASE WHEN p_charge_type='per_weight' THEN p_weight_kg ELSE NULL END
     OR v_old.total_charge IS DISTINCT FROM v_total
   ) THEN RAISE EXCEPTION 'Delivered shipment financial fields are immutable; create a reversal/adjustment instead' USING errcode='22023'; END IF;
   IF v_old.status='delivered' AND p_status<>'delivered' THEN RAISE EXCEPTION 'Delivered shipment cannot be moved back to an unposted status' USING errcode='22023'; END IF;
   IF v_old.status='in_transit' AND p_status='pending' THEN RAISE EXCEPTION 'In-transit shipment cannot return to pending status' USING errcode='22023'; END IF;
   IF v_old.status='cancelled' AND p_status<>'cancelled' THEN RAISE EXCEPTION 'Cancelled shipment cannot be reopened; create a new shipment' USING errcode='22023'; END IF;
   UPDATE public.shipments SET ref_type=p_ref_type,ref_id=p_ref_id,shipment_date=coalesce(p_shipment_date,current_date),
     carrier_type=p_carrier_type,carrier_name=trim(p_carrier_name),vehicle_number=nullif(trim(p_vehicle_number),''),
     tracking_number=nullif(trim(p_tracking_number),''),origin=nullif(trim(p_origin),''),destination=trim(p_destination),
     charge_type=p_charge_type,charge_rate=p_charge_rate,
     quantity=CASE WHEN p_charge_type='per_unit' THEN p_quantity ELSE NULL END,
     weight_kg=CASE WHEN p_charge_type='per_weight' THEN p_weight_kg ELSE NULL END,
     notes=p_notes,status=p_status
   WHERE id=p_id AND company_id=v_company_id RETURNING * INTO v_new;
 END IF;
 INSERT INTO public.shipment_requests(company_id,idempotency_key,request_hash,shipment_id)
 VALUES(v_company_id,p_idempotency_key,v_hash,v_shipment_id);
 IF p_status='delivered' AND v_total>0 AND v_old.status IS DISTINCT FROM 'delivered' THEN
   IF p_ref_type='purchase' THEN
     PERFORM 1 FROM public.purchases WHERE id=p_ref_id AND company_id=v_company_id AND NOT coalesce(is_received,false) FOR UPDATE;
     IF NOT FOUND THEN RAISE EXCEPTION 'Purchase is already received or unavailable for shipment cost capitalization' USING errcode='22023'; END IF;
     IF EXISTS(SELECT 1 FROM public.grn WHERE purchase_id=p_ref_id AND company_id=v_company_id) THEN
       RAISE EXCEPTION 'Purchase shipment cannot be delivered after GRN receipt; use a controlled landed-cost adjustment' USING errcode='22023';
     END IF;
   END IF;
   v_expense:=public.rpc_record_expense_v2(
     'shipment:'||v_shipment_id::text||':delivery',coalesce(p_shipment_date,current_date),
     'သယ်ယူကုန်ကျ','သယ်ယူကုန်ကျ - '||coalesce(trim(p_carrier_name),'')||
       CASE WHEN nullif(trim(p_destination),'') IS NOT NULL THEN ' → '||trim(p_destination) ELSE '' END,
     v_total,'cash',NULL,'shipment',v_shipment_id
   );
   IF p_ref_type='purchase' THEN
     v_expense_id:=nullif(v_expense->>'expense_id','')::uuid;
     IF v_expense_id IS NULL THEN RAISE EXCEPTION 'Shipment expense posting did not return an expense id'; END IF;
     INSERT INTO public.purchase_shipment_costs(company_id,purchase_id,shipment_id,expense_id,amount)
     VALUES(v_company_id,p_ref_id,v_shipment_id,v_expense_id,v_total);
   END IF;
 END IF;
 INSERT INTO public.audit_events(company_id,user_id,event_name,payload_json)
 VALUES(v_company_id,(
   SELECT id FROM public.profiles WHERE auth_user_id=auth.uid()::text AND company_id=v_company_id
     AND coalesce(is_active,true) AND NOT coalesce(is_deleted,false)
   ORDER BY created_at NULLS LAST,id LIMIT 1
 ),CASE WHEN p_id IS NULL THEN 'shipment_created' ELSE 'shipment_updated' END,
 jsonb_build_object('shipment_id',v_shipment_id,'status',p_status,'total_charge',v_total,'expense_posted',v_expense IS NOT NULL));
 RETURN jsonb_build_object('success',true,'shipment_id',v_shipment_id,'total_charge',v_total,'expense',v_expense);
END
$function$;

-- Synthetic tenant fixtures only.
INSERT INTO public.profiles(id,auth_user_id,company_id,role,permissions)
VALUES
 ('cccccccc-cccc-4ccc-8ccc-cccccccccccc','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','staff',ARRAY['shipments']),
 ('cccccccc-cccc-4ccc-8ccc-cccccccccccd','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbc',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaab','staff',ARRAY['shipments','expenses']);
INSERT INTO public.companies(id,accounting_timezone) VALUES
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Asia/Yangon'),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaab','Asia/Yangon');
INSERT INTO public.company_currency_settings(company_id,functional_currency_code) VALUES
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','MMK'),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaab','MMK');
INSERT INTO public.purchases(id,company_id,is_received) VALUES
 ('dddddddd-dddd-4ddd-8ddd-dddddddddddd','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false),
 ('dddddddd-dddd-4ddd-8ddd-ddddddddddde','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaab',false);

SELECT set_config('test.user_id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',false);

-- Missing Expense permission must abort the entire Delivered RPC statement.
DO $assert_permission_rollback$
BEGIN
 BEGIN
   PERFORM public.rpc_save_shipment_v2(
     NULL,'shipment-denied-0001','purchase',
     'dddddddd-dddd-4ddd-8ddd-dddddddddddd','2026-12-17','road','Synthetic Carrier',
     NULL,NULL,'Origin','Destination','fixed',125, NULL,NULL,'permission rollback','delivered');
   RAISE EXCEPTION 'Expected missing Expense permission to reject shipment delivery';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;
 IF EXISTS(SELECT 1 FROM public.shipments) OR EXISTS(SELECT 1 FROM public.expenses)
    OR EXISTS(SELECT 1 FROM public.ledger) OR EXISTS(SELECT 1 FROM public.purchase_shipment_costs)
    OR EXISTS(SELECT 1 FROM public.shipment_requests) OR EXISTS(SELECT 1 FROM public.audit_events) THEN
   RAISE EXCEPTION 'Shipment delivery failure left partial shipment/expense/ledger/cost/request/audit state';
 END IF;
END
$assert_permission_rollback$;

-- Grant the second permission and verify the full real RPC path.
UPDATE public.profiles SET permissions=ARRAY['shipments','expenses']
WHERE auth_user_id=auth.uid()::text;
DO $assert_success$
DECLARE v_result jsonb; v_shipment uuid; v_expense uuid;
BEGIN
 v_result:=public.rpc_save_shipment_v2(
   NULL,'shipment-success-0001','purchase',
   'dddddddd-dddd-4ddd-8ddd-dddddddddddd','2026-12-17','road','Synthetic Carrier',
   NULL,NULL,'Origin','Destination','fixed',125,NULL,NULL,'synthetic shipment','delivered');
 v_shipment:=(v_result->>'shipment_id')::uuid;
 v_expense:=(v_result->'expense'->>'expense_id')::uuid;
 IF coalesce((v_result->>'success')::boolean,false) IS NOT TRUE OR v_shipment IS NULL OR v_expense IS NULL THEN
   RAISE EXCEPTION 'Delivered Shipment did not return its linked Expense';
 END IF;
 IF (SELECT status FROM public.shipments WHERE id=v_shipment) IS DISTINCT FROM 'delivered' THEN
   RAISE EXCEPTION 'Shipment status was not delivered';
 END IF;
 IF (SELECT amount FROM public.expenses WHERE id=v_expense)<>125
    OR (SELECT paid_by FROM public.expenses WHERE id=v_expense)<>'cash'
    OR (SELECT ref_id FROM public.expenses WHERE id=v_expense)<>v_shipment THEN
   RAISE EXCEPTION 'Shipment Expense values/source are incorrect';
 END IF;
 IF (SELECT amount FROM public.purchase_shipment_costs WHERE shipment_id=v_shipment)<>125 THEN
   RAISE EXCEPTION 'Purchase shipment cost link is missing or incorrect';
 END IF;
 IF (SELECT count(*) FROM public.ledger WHERE ref_id=v_expense)<>2
    OR (SELECT sum(debit-credit) FROM public.ledger WHERE ref_id=v_expense)<>0 THEN
   RAISE EXCEPTION 'Shipment Expense journal is missing or unbalanced';
 END IF;
 IF (SELECT count(*) FROM public.audit_events WHERE event_name='shipment_created')<>1 THEN
   RAISE EXCEPTION 'Shipment audit event missing';
 END IF;
END
$assert_success$;

-- Identical retry must replay without duplicating expense, ledger, or cost rows.
DO $assert_idempotency$
DECLARE v_result jsonb;
BEGIN
 v_result:=public.rpc_save_shipment_v2(
   NULL,'shipment-success-0001','purchase',
   'dddddddd-dddd-4ddd-8ddd-dddddddddddd','2026-12-17','road','Synthetic Carrier',
   NULL,NULL,'Origin','Destination','fixed',125,NULL,NULL,'synthetic shipment','delivered');
 IF coalesce((v_result->>'idempotent_replay')::boolean,false) IS NOT TRUE THEN
   RAISE EXCEPTION 'Identical Shipment retry did not return an idempotent replay';
 END IF;
 IF (SELECT count(*) FROM public.shipments)<>1 OR (SELECT count(*) FROM public.expenses)<>1
    OR (SELECT count(*) FROM public.purchase_shipment_costs)<>1
    OR (SELECT count(*) FROM public.ledger)<>2 THEN
   RAISE EXCEPTION 'Idempotent retry duplicated financial or shipment rows';
 END IF;
END
$assert_idempotency$;

-- Reusing a request key with a changed payload must fail closed.
DO $assert_changed_payload$
BEGIN
 BEGIN
   PERFORM public.rpc_save_shipment_v2(
     NULL,'shipment-success-0001','purchase',
     'dddddddd-dddd-4ddd-8ddd-dddddddddddd','2026-12-17','road','Synthetic Carrier',
     NULL,NULL,'Origin','Destination','fixed',126,NULL,NULL,'changed payload','delivered');
   RAISE EXCEPTION 'Changed payload unexpectedly reused Shipment idempotency key';
 EXCEPTION WHEN invalid_parameter_value THEN NULL;
 END;
END
$assert_changed_payload$;

-- Cross-tenant Purchase references must be rejected before any write.
DO $assert_tenant_isolation$
BEGIN
 BEGIN
   PERFORM public.rpc_save_shipment_v2(
     NULL,'shipment-cross-tenant-01','purchase',
     'dddddddd-dddd-4ddd-8ddd-ddddddddddde','2026-12-17','road','Synthetic Carrier',
     NULL,NULL,'Origin','Destination','fixed',50,NULL,NULL,'cross tenant','pending');
   RAISE EXCEPTION 'Cross-tenant Purchase reference unexpectedly accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;
 IF (SELECT count(*) FROM public.shipments)<>1 OR (SELECT count(*) FROM public.shipment_requests)<>1 THEN
   RAISE EXCEPTION 'Cross-tenant rejected request left shipment state';
 END IF;
END
$assert_tenant_isolation$;

SELECT 'SHIPMENT_RUNTIME_TESTS_PASSED' AS result;
