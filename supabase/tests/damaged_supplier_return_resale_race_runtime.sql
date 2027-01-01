\set ON_ERROR_STOP on
-- Integration fixture: real Supplier Return physical-receipt RPC versus real
-- discounted-resale RPC and canonical POS v2 posting. Disposable PostgreSQL only.
-- POS baseline includes the real replay/credit-control migrations and its
-- production-reference legacy posting dependency.
\ir pos_posting_production_reference_runtime.sql

DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
END
$roles$;
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;

ALTER TABLE public.companies ADD COLUMN allow_price_edit boolean NOT NULL DEFAULT false;
ALTER TABLE public.profiles ADD COLUMN permissions text[] NOT NULL DEFAULT '{}';
ALTER TABLE public.profiles ADD COLUMN full_name text;
ALTER TABLE public.contacts ADD COLUMN contact_type text NOT NULL DEFAULT 'customer';
ALTER TABLE public.contacts ADD COLUMN is_deleted boolean NOT NULL DEFAULT false;
ALTER TABLE public.bank_accounts ADD COLUMN is_active boolean NOT NULL DEFAULT true;
ALTER TABLE public.bank_accounts ADD COLUMN is_deleted boolean NOT NULL DEFAULT false;
ALTER TABLE public.products ADD COLUMN selling_price numeric(18,2);
UPDATE public.companies SET allow_price_edit=true WHERE id='10000000-0000-4000-8000-000000000001';
UPDATE public.products SET selling_price=100 WHERE id='30000000-0000-4000-8000-000000000001';

CREATE OR REPLACE FUNCTION public.fn_has_manual_permission(p_required_permissions text[])
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp AS $fn$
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
    SELECT 1 FROM unnest(coalesce(v_permissions,array[]::text[])) g(permission)
    JOIN unnest(p_required_permissions) r(permission)
      ON lower(g.permission)=lower(r.permission) OR lower(g.permission)='all'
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

CREATE TABLE public.damaged_stock(
 id uuid PRIMARY KEY, company_id uuid NOT NULL, product_id uuid NOT NULL, supplier_id uuid NOT NULL,
 source_grn_id uuid NOT NULL, source_grn_item_id uuid NOT NULL,
 qty numeric(18,2) NOT NULL, qty_remaining numeric(18,2) NOT NULL,
 unit_cost numeric(18,4) NOT NULL, total_cost numeric(18,2) GENERATED ALWAYS AS (qty*unit_cost) STORED,
 landed_unit_cost numeric(18,4) NOT NULL, status text NOT NULL, disposition text NOT NULL
);
CREATE TABLE public.damaged_stock_dispositions(
 id uuid PRIMARY KEY, company_id uuid NOT NULL, damaged_stock_id uuid NOT NULL,
 action text NOT NULL, quantity numeric(18,2) NOT NULL,
 supplier_amount numeric(18,2) NOT NULL, freight_loss_amount numeric(18,2) NOT NULL,
 resale_unit_price numeric(18,2), transaction_id uuid, ledger_entry_group_id uuid,
 idempotency_key text NOT NULL, request_hash text NOT NULL, note text, created_by uuid NOT NULL
);
-- Discounted resale intentionally leaves supplier-return settlement amounts NULL;
-- those fields are only populated for supplier-return dispositions.
ALTER TABLE public.damaged_stock_dispositions ALTER COLUMN supplier_amount DROP NOT NULL;
ALTER TABLE public.damaged_stock_dispositions ALTER COLUMN freight_loss_amount DROP NOT NULL;


\ir ../migrations/20261216162849_damaged_supplier_return_lifecycle.sql
\ir ../migrations/20261216162910_damaged_supplier_return_accounting_policy_v2.sql
\ir ../migrations/20270101180000_supplier_return_damage_lock_order.sql

-- Exact resale RPC copied from the production migration; POS posting is NOT mocked.
CREATE OR REPLACE FUNCTION public.rpc_resell_damaged_stock_v2(
  p_idempotency_key text,p_damaged_stock_id uuid,p_quantity numeric,p_unit_price numeric,
  p_customer_id uuid DEFAULT NULL,p_note text DEFAULT NULL
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,extensions,public,pg_temp AS $function$
DECLARE
  v_company_id uuid:=public.current_company_id(); v_profile_id uuid;
  v_damage public.damaged_stock%rowtype; v_product_stock numeric(18,2);
  v_stock_after numeric(18,2); v_old_landing_cost numeric(18,4);
  v_product_price numeric(18,2); v_allow_price_edit boolean:=false;
  v_quantity numeric(18,2); v_unit_price numeric(18,2); v_total numeric(18,2);
  v_remaining numeric(18,2); v_request_hash text; v_existing_id uuid;
  v_existing_hash text; v_existing_tx uuid; v_existing_group uuid;
  v_request_id uuid:=uuid_generate_v4(); v_disposition_id uuid:=uuid_generate_v4();
  v_result jsonb; v_transaction_id uuid; v_group_id uuid; v_draft jsonb;
BEGIN
  PERFORM public.fn_assert_manual_permission(array['damaged_stock']);
  PERFORM public.fn_assert_manual_permission(array['pos']);
  IF v_company_id IS NULL THEN RAISE EXCEPTION 'Active company context required' USING errcode='42501'; END IF;
  IF p_idempotency_key IS NULL OR length(trim(p_idempotency_key))<8 OR length(p_idempotency_key)>128
    THEN RAISE EXCEPTION 'A valid idempotency key is required' USING errcode='22023'; END IF;
  IF p_damaged_stock_id IS NULL OR p_quantity IS NULL OR p_quantity<=0
    OR p_quantity::text IN ('NaN','Infinity','-Infinity') OR round(p_quantity,2)<>p_quantity
    THEN RAISE EXCEPTION 'Resale quantity must be positive with at most 2 decimals' USING errcode='22023'; END IF;
  IF p_unit_price IS NULL OR p_unit_price<=0
    OR p_unit_price::text IN ('NaN','Infinity','-Infinity') OR round(p_unit_price,2)<>p_unit_price
    THEN RAISE EXCEPTION 'Resale unit price must be positive with at most 2 decimals' USING errcode='22023'; END IF;

  v_request_hash:=encode(extensions.digest(jsonb_build_object(
    'action','discounted_resale','damaged_stock_id',p_damaged_stock_id,'quantity',p_quantity,
    'unit_price',p_unit_price,'customer_id',p_customer_id,'note',nullif(trim(p_note),'')
  )::text,'sha256'),'hex');
  PERFORM pg_advisory_xact_lock(hashtextextended(v_company_id::text||':damaged_stock_disposition:'||trim(p_idempotency_key),0));
  SELECT d.id,d.request_hash,d.transaction_id,d.ledger_entry_group_id
    INTO v_existing_id,v_existing_hash,v_existing_tx,v_existing_group
  FROM public.damaged_stock_dispositions d
  WHERE d.company_id=v_company_id AND d.idempotency_key=trim(p_idempotency_key);
  IF FOUND THEN
    IF v_existing_hash IS DISTINCT FROM v_request_hash THEN
      RAISE EXCEPTION 'Idempotency key was reused with a different discounted-resale payload' USING errcode='22023';
    END IF;
    RETURN jsonb_build_object('success',true,'disposition_id',v_existing_id,'transaction_id',v_existing_tx,
      'ledger_entry_group_id',v_existing_group,'idempotent_replay',true);
  END IF;

  SELECT * INTO v_damage FROM public.damaged_stock
  WHERE id=p_damaged_stock_id AND company_id=v_company_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Damaged-stock record not found in active company' USING errcode='42501'; END IF;
  IF v_damage.status IS DISTINCT FROM 'pending'
    OR v_damage.disposition NOT IN ('quarantine','partially_disposed') OR coalesce(v_damage.qty_remaining,0)<=0
    THEN RAISE EXCEPTION 'Damaged stock has no remaining quarantined quantity' USING errcode='22023'; END IF;
  IF p_quantity>v_damage.qty_remaining THEN RAISE EXCEPTION 'Resale quantity exceeds remaining quarantined quantity' USING errcode='22023'; END IF;
  IF coalesce(v_damage.landed_unit_cost,0)<=0 THEN
    RAISE EXCEPTION 'Damaged stock landed cost must be positive for resale COGS' USING errcode='22023'; END IF;

  SELECT coalesce(c.allow_price_edit,false) INTO v_allow_price_edit FROM public.companies c WHERE c.id=v_company_id;
  IF NOT v_allow_price_edit THEN RAISE EXCEPTION 'Discounted resale requires company price override to be enabled' USING errcode='42501'; END IF;
  IF p_customer_id IS NOT NULL THEN
    PERFORM 1 FROM public.contacts c WHERE c.id=p_customer_id AND c.company_id=v_company_id
      AND lower(coalesce(c.contact_type,'')) IN ('customer','both') AND NOT coalesce(c.is_deleted,false) FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Customer not found in active company' USING errcode='42501'; END IF;
  END IF;

  SELECT p.id INTO v_profile_id FROM public.profiles p
  WHERE p.auth_user_id=auth.uid()::text AND p.company_id=v_company_id
    AND coalesce(p.is_active,true) AND NOT coalesce(p.is_deleted,false)
  ORDER BY p.created_at NULLS LAST,p.id LIMIT 1;
  IF v_profile_id IS NULL THEN RAISE EXCEPTION 'Active staff profile not found' USING errcode='42501'; END IF;

  SELECT coalesce(p.stock_qty,0),p.landing_cost,p.selling_price
    INTO v_product_stock,v_old_landing_cost,v_product_price
  FROM public.products p WHERE p.id=v_damage.product_id AND p.company_id=v_company_id
    AND NOT coalesce(p.is_deleted,false) FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Damaged-stock product not found in active company' USING errcode='42501'; END IF;
  IF v_product_price IS NULL OR p_unit_price>=v_product_price THEN
    RAISE EXCEPTION 'Discounted resale price must be below the current standard selling price' USING errcode='22023'; END IF;

  v_quantity:=p_quantity::numeric(18,2); v_unit_price:=p_unit_price::numeric(18,2);
  v_total:=round(v_quantity*v_unit_price,2);
  IF v_total<=0 THEN RAISE EXCEPTION 'Discounted resale total must be positive' USING errcode='22023'; END IF;
  v_remaining:=v_damage.qty_remaining-v_quantity;

  UPDATE public.products SET stock_qty=coalesce(stock_qty,0)+v_quantity,landing_cost=v_damage.landed_unit_cost
  WHERE id=v_damage.product_id AND company_id=v_company_id;
  v_draft:=jsonb_build_object(
    'occurred_at',now(),
    'parties',jsonb_build_object('customer_id',coalesce(p_customer_id::text,''),'staff_profile_id',v_profile_id::text),
    'references',jsonb_build_object('external_ref','DAMAGED_STOCK_RESALE:'||v_damage.id::text),
    'totals',jsonb_build_object('grand_total',v_total,'amount_paid',v_total),
    'payment',jsonb_build_object('payment_type','cash','bank_account_id',''),
    'lines',jsonb_build_array(jsonb_build_object('product_id',v_damage.product_id,'qty',v_quantity,'unit_price',v_unit_price))
  );
  v_result:=public.rpc_post_pos_sale_from_draft_v2(v_request_id,'damaged-resale:'||trim(p_idempotency_key),v_draft);
  IF coalesce(v_result->>'status','')<>'POSTED' THEN
    RAISE EXCEPTION 'Canonical POS posting did not create a new sale: %',coalesce(v_result->>'status','unknown'); END IF;
  v_transaction_id:=(v_result->>'transaction_id')::uuid; v_group_id:=(v_result->>'entry_group_id')::uuid;

  SELECT coalesce(p.stock_qty,0) INTO v_stock_after FROM public.products p
  WHERE p.id=v_damage.product_id AND p.company_id=v_company_id FOR UPDATE;
  IF v_stock_after IS DISTINCT FROM v_product_stock THEN
    RAISE EXCEPTION 'Temporary quarantine stock was not fully restored after POS posting' USING errcode='40001'; END IF;
  UPDATE public.products SET landing_cost=v_old_landing_cost WHERE id=v_damage.product_id AND company_id=v_company_id;
  UPDATE public.transactions SET payment_type='cash',bank_account_id=NULL WHERE id=v_transaction_id AND company_id=v_company_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Posted damaged-stock resale transaction is missing'; END IF;

  INSERT INTO public.damaged_stock_dispositions(
    id,company_id,damaged_stock_id,action,quantity,resale_unit_price,transaction_id,
    ledger_entry_group_id,idempotency_key,request_hash,note,created_by
  ) VALUES(v_disposition_id,v_company_id,v_damage.id,'discounted_resale',v_quantity,v_unit_price,
    v_transaction_id,v_group_id,trim(p_idempotency_key),v_request_hash,nullif(trim(p_note),''),v_profile_id);
  UPDATE public.damaged_stock SET qty_remaining=v_remaining,
    disposition=CASE WHEN v_remaining>0 THEN 'partially_disposed'
      WHEN EXISTS(SELECT 1 FROM public.damaged_stock_dispositions d
        WHERE d.company_id=v_company_id AND d.damaged_stock_id=v_damage.id AND d.action<>'discounted_resale')
      THEN 'disposed' ELSE 'resold' END
  WHERE id=v_damage.id AND company_id=v_company_id;
  INSERT INTO public.audit_events(company_id,user_id,event_name,payload_json)
  VALUES(v_company_id,v_profile_id,'damaged_stock_discounted_resale',jsonb_build_object(
    'damaged_stock_id',v_damage.id,'disposition_id',v_disposition_id,'source_grn_id',v_damage.source_grn_id,
    'quantity',v_quantity,'qty_remaining',v_remaining,'unit_price',v_unit_price,'total_amount',v_total,
    'transaction_id',v_transaction_id,'ledger_entry_group_id',v_group_id,'landed_unit_cost',v_damage.landed_unit_cost));
  RETURN jsonb_build_object('success',true,'disposition_id',v_disposition_id,'damaged_stock_id',v_damage.id,
    'quantity_resold',v_quantity,'qty_remaining',v_remaining,'unit_price',v_unit_price,'total_amount',v_total,
    'transaction_id',v_transaction_id,'ledger_entry_group_id',v_group_id);
END
$function$;
REVOKE ALL ON FUNCTION public.rpc_resell_damaged_stock_v2(text,uuid,numeric,numeric,uuid,text) FROM public,anon;
GRANT EXECUTE ON FUNCTION public.rpc_resell_damaged_stock_v2(text,uuid,numeric,numeric,uuid,text) TO authenticated;

-- Separate authenticated actor for the integrated RPC calls.
INSERT INTO public.profiles(id,auth_user_id,company_id,role,permissions,full_name)
VALUES('20000000-0000-4000-8000-000000000010','20000000-0000-4000-8000-000000000010',
 '10000000-0000-4000-8000-000000000001','staff',ARRAY['damaged_stock','purchases','pos'],'Race Runtime Staff');
INSERT INTO public.contacts(id,company_id,contact_type,current_balance)
VALUES('50000000-0000-4000-8000-000000000010','10000000-0000-4000-8000-000000000001','supplier',0);
INSERT INTO public.damaged_stock(id,company_id,product_id,supplier_id,source_grn_id,source_grn_item_id,
 qty,qty_remaining,unit_cost,landed_unit_cost,status,disposition)
VALUES('60000000-0000-4000-8000-000000000010','10000000-0000-4000-8000-000000000001',
 '30000000-0000-4000-8000-000000000001','50000000-0000-4000-8000-000000000010',
 '61000000-0000-4000-8000-000000000010','62000000-0000-4000-8000-000000000010',
 5,4,15,20,'pending','partially_disposed');
SELECT set_config('test.jwt_role','authenticated',false);
SELECT set_config('test.user_id','20000000-0000-4000-8000-000000000010',false);
SELECT set_config('app.current_company_id','',false);

-- Dispatch one unit to create a real Supplier Return case, then reject it so
-- the physical receipt is authorized. Remaining quarantine quantity is 3.
SELECT public.rpc_return_damaged_stock_to_supplier(
 'integrated-dispatch-0001','60000000-0000-4000-8000-000000000010',1,'integration race dispatch');
SELECT public.rpc_update_damaged_supplier_return_v2(
 'integrated-reject-0001',
 (SELECT r.id FROM public.damaged_stock_supplier_returns r
  JOIN public.damaged_stock_dispositions d ON d.id=r.disposition_id
  WHERE d.idempotency_key='integrated-dispatch-0001'),
 'rejected',1,NULL,NULL,NULL,'integration race rejection');

DO $baseline$
BEGIN
  DROP TABLE IF EXISTS public.supplier_return_resale_race_baseline;
  CREATE TABLE public.supplier_return_resale_race_baseline AS
  SELECT (SELECT count(*) FROM public.transactions) tx_count,
         (SELECT count(*) FROM public.transaction_items) item_count,
         (SELECT count(*) FROM public.ledger) ledger_count,
         (SELECT stock_qty FROM public.products WHERE id='30000000-0000-4000-8000-000000000001') product_stock;
END
$baseline$;

SELECT 'Prepared real Supplier Return vs Discounted Resale race fixture' AS status;


-- The workflow runs the two RPCs in independent psql sessions after this
-- fixture has committed. Final assertions are in the workflow's final psql step.
