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
 is_active boolean DEFAULT true, is_deleted boolean DEFAULT false, created_at timestamptz DEFAULT now(), full_name text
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
 id uuid PRIMARY KEY, company_id uuid NOT NULL, product_id uuid, supplier_id uuid,
 source_grn_id uuid, source_grn_item_id uuid, qty numeric(18,2) NOT NULL,
 qty_remaining numeric(18,2) NOT NULL, unit_cost numeric(18,4) NOT NULL DEFAULT 0,
 total_cost numeric(18,2) GENERATED ALWAYS AS (qty * unit_cost) STORED,
 landed_unit_cost numeric(18,4) NOT NULL DEFAULT 0,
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

-- Canonical dispatch RPC copied verbatim from the production migration so the
-- isolated runtime test exercises the real function body and dependency contract.
create or replace function public.rpc_return_damaged_stock_to_supplier(
  p_idempotency_key text,
  p_damaged_stock_id uuid,
  p_quantity numeric,
  p_note text default null
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_profile_id uuid;
  v_damage public.damaged_stock%rowtype;
  v_supplier public.contacts%rowtype;
  v_quantity numeric(18,2);
  v_supplier_amount numeric(18,2);
  v_freight_loss numeric(18,2);
  v_inventory_value numeric(18,2);
  v_remaining numeric(18,2);
  v_group_id uuid := uuid_generate_v4();
  v_disposition_id uuid := uuid_generate_v4();
  v_request_hash text;
  v_existing_id uuid;
  v_existing_hash text;
  v_existing_group uuid;
begin
  perform public.fn_assert_manual_permission(array['damaged_stock']);
  perform public.fn_assert_manual_permission(array['purchases']);
  if v_company_id is null then
    raise exception 'Active company context required' using errcode = '42501';
  end if;
  if p_idempotency_key is null or length(trim(p_idempotency_key)) < 8
     or length(p_idempotency_key) > 128 then
    raise exception 'A valid idempotency key is required' using errcode = '22023';
  end if;
  if p_damaged_stock_id is null or p_quantity is null or p_quantity <= 0
     or p_quantity::text in ('NaN','Infinity','-Infinity')
     or round(p_quantity,2) <> p_quantity then
    raise exception 'Return quantity must be a positive value with at most 2 decimals' using errcode = '22023';
  end if;

  v_request_hash := encode(digest(jsonb_build_object(
    'action','supplier_return',
    'damaged_stock_id',p_damaged_stock_id,
    'quantity',p_quantity,
    'note',nullif(trim(p_note),'')
  )::text,'sha256'),'hex');
  perform pg_advisory_xact_lock(hashtextextended(
    v_company_id::text || ':damaged_stock_disposition:' || trim(p_idempotency_key),0
  ));
  select d.id,d.request_hash,d.ledger_entry_group_id
    into v_existing_id,v_existing_hash,v_existing_group
  from public.damaged_stock_dispositions d
  where d.company_id=v_company_id and d.idempotency_key=trim(p_idempotency_key);
  if found then
    if v_existing_hash is distinct from v_request_hash then
      raise exception 'Idempotency key was reused with a different supplier-return payload' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'disposition_id',v_existing_id,
      'ledger_entry_group_id',v_existing_group,'idempotent_replay',true);
  end if;

  select * into v_damage
  from public.damaged_stock
  where id=p_damaged_stock_id and company_id=v_company_id
  for update;
  if not found then raise exception 'Damaged-stock record not found in active company' using errcode='42501'; end if;
  if v_damage.status is distinct from 'pending'
     or v_damage.disposition not in ('quarantine','partially_disposed')
     or coalesce(v_damage.qty_remaining,0) <= 0 then
    raise exception 'Damaged stock has no remaining quarantined quantity' using errcode='22023';
  end if;
  if v_damage.supplier_id is null or v_damage.source_grn_id is null
     or v_damage.source_grn_item_id is null then
    raise exception 'Supplier return requires a GRN-linked quarantine record with a supplier' using errcode='22023';
  end if;
  if p_quantity > v_damage.qty_remaining then
    raise exception 'Return quantity exceeds remaining quarantined quantity' using errcode='22023';
  end if;
  if coalesce(v_damage.unit_cost,0) < 0 or coalesce(v_damage.landed_unit_cost,0) < 0 then
    raise exception 'Supplier and landed unit costs cannot be negative' using errcode='22023';
  end if;
  if coalesce(v_damage.landed_unit_cost,0) < coalesce(v_damage.unit_cost,0) then
    raise exception 'Landed unit cost cannot be below supplier unit cost' using errcode='22023';
  end if;

  select * into v_supplier
  from public.contacts
  where id=v_damage.supplier_id and company_id=v_company_id
    and lower(coalesce(contact_type,'')) in ('supplier','both')
    and not coalesce(is_deleted,false)
  for update;
  if not found then raise exception 'Supplier not found in active company' using errcode='42501'; end if;

  select p.id into v_profile_id
  from public.profiles p
  where p.auth_user_id=auth.uid()::text and p.company_id=v_company_id
    and coalesce(p.is_active,true) and not coalesce(p.is_deleted,false)
  order by p.created_at nulls last,p.id limit 1;
  if v_profile_id is null then raise exception 'Active staff profile not found' using errcode='42501'; end if;

  v_quantity := p_quantity::numeric(18,2);
  v_inventory_value := round(v_quantity * v_damage.landed_unit_cost,2);
  v_supplier_amount := round(v_quantity * v_damage.unit_cost,2);
  v_freight_loss := v_inventory_value - v_supplier_amount;
  if v_freight_loss < 0 then
    raise exception 'Supplier return freight allocation is negative; review the GRN cost basis' using errcode='22023';
  end if;
  v_remaining := v_damage.qty_remaining - v_quantity;

  insert into public.damaged_stock_dispositions(
    id,company_id,damaged_stock_id,action,quantity,supplier_amount,
    freight_loss_amount,ledger_entry_group_id,idempotency_key,request_hash,note,created_by
  ) values (
    v_disposition_id,v_company_id,v_damage.id,'supplier_return',v_quantity,
    v_supplier_amount,v_freight_loss,v_group_id,trim(p_idempotency_key),
    v_request_hash,nullif(trim(p_note),''),v_profile_id
  );

  insert into public.ledger(
    company_id,account_code,debit,credit,ref_id,entry_group_id,description
  ) values
    (v_company_id,'2100',v_supplier_amount,0,v_disposition_id,v_group_id,
      'Supplier Return — AP reduction'),
    (v_company_id,'5200',v_freight_loss,0,v_disposition_id,v_group_id,
      'Supplier Return — non-recoverable freight loss'),
    (v_company_id,'1200',0,v_inventory_value,v_disposition_id,v_group_id,
      'Supplier Return — quarantined inventory reduction');

  update public.contacts
  set current_balance=coalesce(current_balance,0)-v_supplier_amount
  where id=v_supplier.id and company_id=v_company_id;
  if not found then raise exception 'Supplier balance update failed'; end if;

  update public.damaged_stock
  set qty_remaining=v_remaining,
      disposition=case
        when v_remaining > 0 then 'partially_disposed'
        when exists (
          select 1 from public.damaged_stock_dispositions d
          where d.company_id=v_company_id and d.damaged_stock_id=v_damage.id
            and d.action <> 'supplier_return'
        ) then 'disposed'
        else 'returned'
      end
  where id=v_damage.id and company_id=v_company_id;

  insert into public.audit_events(company_id,user_id,event_name,payload_json)
  values(v_company_id,v_profile_id,'damaged_stock_supplier_returned',jsonb_build_object(
    'damaged_stock_id',v_damage.id,'disposition_id',v_disposition_id,
    'source_grn_id',v_damage.source_grn_id,'quantity',v_quantity,
    'qty_remaining',v_remaining,'supplier_amount',v_supplier_amount,
    'freight_loss_amount',v_freight_loss,'inventory_value',v_inventory_value,
    'ledger_entry_group_id',v_group_id
  ));

  return jsonb_build_object('success',true,'disposition_id',v_disposition_id,
    'damaged_stock_id',v_damage.id,'quantity_returned',v_quantity,
    'qty_remaining',v_remaining,'supplier_amount',v_supplier_amount,
    'freight_loss_amount',v_freight_loss,'inventory_value',v_inventory_value,
    'ledger_entry_group_id',v_group_id);
end;
$function$;
revoke all on function public.rpc_return_damaged_stock_to_supplier(text,uuid,numeric,text) from public,anon;

-- Seed a pre-existing Supplier Return before the lifecycle migration. The migration
-- must backfill it as legacy_review, never assume that its supplier credit is unsettled.
INSERT INTO public.profiles(id,auth_user_id,company_id,role,permissions,is_active,is_deleted,full_name)
VALUES ('cccccccc-cccc-4ccc-8ccc-cccccccccccc',
        'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','owner',NULL,true,false,'Runtime Owner'),
       ('cccccccc-cccc-4ccc-8ccc-ccccccccccce',
        'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbc',
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','staff',ARRAY['dashboard'],true,false,'Runtime Staff');
INSERT INTO public.contacts(id,company_id,contact_type,current_balance)
VALUES ('dddddddd-dddd-4ddd-8ddd-dddddddddddd',
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','supplier',0);
INSERT INTO public.damaged_stock(
 id,company_id,supplier_id,source_grn_id,source_grn_item_id,qty,qty_remaining,unit_cost,landed_unit_cost,status,disposition
) VALUES (
 '99999999-9999-4999-8999-999999999999',
 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
 'dddddddd-dddd-4ddd-8ddd-dddddddddddd',
 'aaaaaaaa-9999-4999-8999-999999999999',
 'bbbbbbbb-9999-4999-8999-999999999999',5,3,10,12,'pending','partially_disposed'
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
 'legacy-return-0001',
 encode(extensions.digest(jsonb_build_object(
   'action','supplier_return',
   'damaged_stock_id','99999999-9999-4999-8999-999999999999'::uuid,
   'quantity',2,
   'note','historical return'
 )::text,'sha256'),'hex'),
 'historical return',
 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'
);
