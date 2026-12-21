-- Prospective Legacy Shipment freight capture; logistics delivery is not payment.
-- Historical Expense/Shipment rows remain untouched and are never backfilled.
BEGIN;

DO $preflight$
BEGIN
  IF to_regprocedure('public.rpc_save_shipment_v2(uuid,text,text,uuid,date,text,text,text,text,text,text,text,numeric,numeric,numeric,text,text,text)') IS NULL
     OR to_regclass('public.shipments') IS NULL
     OR to_regclass('public.shipment_requests') IS NULL
     OR to_regclass('public.shipment_cost_lines') IS NULL
     OR to_regclass('public.shipment_cost_events') IS NULL
     OR to_regclass('public.purchase_shipment_costs') IS NULL
     OR to_regclass('public.grn') IS NULL
     OR to_regprocedure('public.current_company_id()') IS NULL
     OR to_regprocedure('public.fn_assert_manual_permission(text[])') IS NULL THEN
    RAISE EXCEPTION 'Legacy Shipment pending-cost capture prerequisites are missing';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='companies' AND column_name='accounting_timezone'
  ) THEN
    RAISE EXCEPTION 'Company accounting timezone is required for Shipment Cost incurred-at snapshots';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='shipment_cost_events'
      AND column_name IN ('company_id','cost_line_id','event_type','actor_profile_id','after_snapshot')
    GROUP BY table_schema,table_name HAVING count(*)=5
  ) THEN
    RAISE EXCEPTION 'Shipment Cost event schema does not match the audited source contract';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='shipment_cost_lines'
      AND column_name IN ('company_id','source_kind','trip_id','stage_id','legacy_shipment_id',
        'cost_code','description','amount','currency_code','payee_contact_id','incurred_at',
        'capitalization_class','approval_status','posting_status','created_by')
    GROUP BY table_schema,table_name HAVING count(*)=15
  ) THEN
    RAISE EXCEPTION 'Legacy Shipment cost-line schema does not match the audited source contract';
  END IF;
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='shipment_cost_lines'
      AND column_name='trip_id' AND is_nullable<>'YES'
  ) THEN
    RAISE EXCEPTION 'Legacy Shipment cost capture requires the nullable Trip source discriminator';
  END IF;
END;
$preflight$;

CREATE OR REPLACE FUNCTION public.rpc_save_shipment_v2(p_id uuid, p_idempotency_key text, p_ref_type text, p_ref_id uuid, p_shipment_date date, p_carrier_type text, p_carrier_name text, p_vehicle_number text, p_tracking_number text, p_origin text, p_destination text, p_charge_type text, p_charge_rate numeric, p_quantity numeric, p_weight_kg numeric, p_notes text, p_status text, p_currency_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'extensions', 'public', 'pg_temp'
AS $function$
declare
  v_company_id uuid := public.current_company_id();
  v_shipment_id uuid := coalesce(p_id, uuid_generate_v4());
  v_total numeric(18,2);
  v_hash text;
  v_legacy_hash text;
  v_existing_hash text;
  v_existing_shipment uuid;
  v_old public.shipments%rowtype;
  v_new public.shipments%rowtype;
  v_cost_line_id uuid;
  v_cost_event_id uuid;
  v_actor_profile_id uuid;
  v_effective_date date;
  v_accounting_timezone text;
  v_currency_code text := nullif(upper(btrim(coalesce(p_currency_code,''))),'');
  v_minor_unit smallint;
begin
  perform public.fn_assert_manual_permission(array['shipments']);
  if v_company_id is null then raise exception 'No company context' using errcode='42501'; end if;
  v_effective_date := coalesce(p_shipment_date, public.fn_company_accounting_date(v_company_id, NULL));
  if p_idempotency_key is null or length(trim(p_idempotency_key)) < 8 or length(p_idempotency_key)>128 then
    raise exception 'A valid shipment idempotency key is required' using errcode='22023';
  end if;
  if nullif(trim(p_carrier_name),'') is null or nullif(trim(p_destination),'') is null then
    raise exception 'Carrier and destination are required' using errcode='22023';
  end if;
  if p_carrier_type is null or p_carrier_type not in ('road','sea','air','express') then raise exception 'Invalid carrier type' using errcode='22023'; end if;
  if p_charge_type is null or p_charge_type not in ('fixed','per_unit','per_weight') then raise exception 'Invalid charge type' using errcode='22023'; end if;
  if p_status is null or p_status not in ('pending','in_transit','delivered','cancelled') then raise exception 'Invalid shipment status' using errcode='22023'; end if;
  if p_charge_rate is null or p_charge_rate < 0 or p_charge_rate::text in ('NaN','Infinity','-Infinity') then
    raise exception 'Charge rate must be a finite non-negative amount' using errcode='22023';
  end if;
  if p_charge_type='per_unit' and (p_quantity is null or p_quantity <= 0 or p_quantity::text in ('NaN','Infinity','-Infinity')) then
    raise exception 'A positive quantity is required for per-unit charges' using errcode='22023';
  end if;
  if p_charge_type='per_weight' and (p_weight_kg is null or p_weight_kg <= 0 or p_weight_kg::text in ('NaN','Infinity','-Infinity')) then
    raise exception 'A positive weight is required for per-weight charges' using errcode='22023';
  end if;
  v_total := case p_charge_type
    when 'fixed' then p_charge_rate
    when 'per_unit' then p_charge_rate * p_quantity
    when 'per_weight' then p_charge_rate * p_weight_kg
  end;
  if v_total > 9999999999999999.99 then raise exception 'Shipment charge exceeds supported precision' using errcode='22003'; end if;

  if p_ref_type is null or p_ref_type not in ('standalone','purchase','sale') then raise exception 'Invalid shipment reference type' using errcode='22023'; end if;
  if p_ref_type='standalone' and p_ref_id is not null then raise exception 'Standalone shipment cannot have a reference id' using errcode='22023'; end if;
  if p_ref_type='purchase' then
    perform 1 from public.purchases
    where id=p_ref_id and company_id=v_company_id and not coalesce(is_received,false)
    for update;
    if not found then raise exception 'Purchase reference is not open in the active company' using errcode='42501'; end if;
  elsif p_ref_type='sale' then
    perform 1 from public.transactions
    where id=p_ref_id and company_id=v_company_id and is_posted=true
    for key share;
    if not found then raise exception 'Posted sale reference is not in the active company' using errcode='42501'; end if;
  end if;

  v_hash := encode(digest(jsonb_build_object(
    'id',p_id,'ref_type',p_ref_type,'ref_id',p_ref_id,'shipment_date',p_shipment_date,
    'carrier_type',p_carrier_type,'carrier_name',trim(p_carrier_name),
    'vehicle_number',p_vehicle_number,'tracking_number',p_tracking_number,
    'origin',p_origin,'destination',trim(p_destination),'charge_type',p_charge_type,
    'charge_rate',p_charge_rate,'quantity',p_quantity,'weight_kg',p_weight_kg,
    'notes',p_notes,'status',p_status,'currency_code',v_currency_code
  )::text,'sha256'),'hex');
  -- Preserve safe retries for requests committed before currency capture existed.
  v_legacy_hash := encode(digest(jsonb_build_object(
    'id',p_id,'ref_type',p_ref_type,'ref_id',p_ref_id,'shipment_date',p_shipment_date,
    'carrier_type',p_carrier_type,'carrier_name',trim(p_carrier_name),
    'vehicle_number',p_vehicle_number,'tracking_number',p_tracking_number,
    'origin',p_origin,'destination',trim(p_destination),'charge_type',p_charge_type,
    'charge_rate',p_charge_rate,'quantity',p_quantity,'weight_kg',p_weight_kg,
    'notes',p_notes,'status',p_status
  )::text,'sha256'),'hex');
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':shipment:'||p_idempotency_key,0));
  select request_hash, shipment_id into v_existing_hash,v_existing_shipment
  from public.shipment_requests where company_id=v_company_id and idempotency_key=p_idempotency_key;
  if found then
    if v_existing_hash is distinct from v_hash
       and not (v_currency_code is null and v_existing_hash=v_legacy_hash) then
      raise exception 'Shipment idempotency key reused with different data' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'shipment_id',v_existing_shipment,'idempotent_replay',true);
  end if;

  if p_id is null then
    if v_currency_code is null then
      raise exception 'Transaction currency is required for new shipments' using errcode='22023';
    end if;
    select minor_unit into v_minor_unit from public.currency_master
    where currency_code=v_currency_code and is_active=true;
    if not found then raise exception 'Shipment currency is unsupported or inactive' using errcode='22023'; end if;
    if v_minor_unit>2 then raise exception 'Shipment amount storage currently supports at most two minor-unit decimals' using errcode='22023'; end if;
    if v_total<>round(v_total,v_minor_unit) then
      raise exception 'Shipment amount exceeds the currency minor-unit precision' using errcode='22023';
    end if;
    if p_ref_type='purchase' and p_status<>'cancelled'
       and exists (select 1 from public.grn where purchase_id=p_ref_id and company_id=v_company_id) then
      raise exception 'New purchase shipment legs cannot be added after GRN receipt; use a controlled landed-cost adjustment' using errcode='22023';
    end if;
    insert into public.shipments(
      id,company_id,ref_type,ref_id,shipment_date,carrier_type,carrier_name,
      vehicle_number,tracking_number,origin,destination,charge_type,charge_rate,
      quantity,weight_kg,notes,status,currency_code
    ) values (
      v_shipment_id,v_company_id,p_ref_type,p_ref_id,v_effective_date,
      p_carrier_type,trim(p_carrier_name),nullif(trim(p_vehicle_number),''),nullif(trim(p_tracking_number),''),
      nullif(trim(p_origin),''),trim(p_destination),p_charge_type,p_charge_rate,
      case when p_charge_type='per_unit' then p_quantity else null end,
      case when p_charge_type='per_weight' then p_weight_kg else null end,
      p_notes,p_status,v_currency_code
    ) returning * into v_new;
  else
    select * into v_old from public.shipments
    where id=p_id and company_id=v_company_id for update;
    if not found then raise exception 'Shipment not found in active company' using errcode='42501'; end if;
    if v_old.currency_code is null then
      if v_currency_code is not null then
        raise exception 'Historical shipment currency is unclassified and cannot be inferred or relabeled here' using errcode='55000';
      end if;
    else
      if v_currency_code is distinct from v_old.currency_code then
        raise exception 'Shipment transaction currency is immutable; create a controlled correction' using errcode='55000';
      end if;
      select minor_unit into v_minor_unit from public.currency_master
      where currency_code=v_old.currency_code;
      if not found then raise exception 'Shipment currency is unsupported or inactive' using errcode='22023'; end if;
      if v_minor_unit>2 then raise exception 'Shipment amount storage currently supports at most two minor-unit decimals' using errcode='22023'; end if;
      if v_total<>round(v_total,v_minor_unit) then
        raise exception 'Shipment amount exceeds the currency minor-unit precision' using errcode='22023';
      end if;
    end if;
    if p_ref_type='purchase' and p_status<>'cancelled'
       and v_old.status is distinct from 'delivered'
       and exists (select 1 from public.grn where purchase_id=p_ref_id and company_id=v_company_id) then
      raise exception 'Purchase shipment cannot be delivered or reopened after GRN receipt; use a controlled landed-cost adjustment' using errcode='22023';
    end if;
    if v_old.status='delivered' and (
      v_old.ref_type is distinct from p_ref_type or v_old.ref_id is distinct from p_ref_id
      or v_old.shipment_date is distinct from v_effective_date
      or v_old.carrier_name is distinct from trim(p_carrier_name)
      or v_old.destination is distinct from trim(p_destination)
      or v_old.charge_type is distinct from p_charge_type
      or v_old.charge_rate is distinct from p_charge_rate
      or v_old.quantity is distinct from case when p_charge_type='per_unit' then p_quantity else null end
      or v_old.weight_kg is distinct from case when p_charge_type='per_weight' then p_weight_kg else null end
      or v_old.total_charge is distinct from v_total
    ) then
      raise exception 'Delivered shipment financial fields are immutable; create a reversal/adjustment instead' using errcode='22023';
    end if;
    if v_old.status='delivered' and p_status<>'delivered' then
      raise exception 'Delivered shipment cannot be moved back to an unposted status' using errcode='22023';
    end if;
    if v_old.status='in_transit' and p_status='pending' then
      raise exception 'In-transit shipment cannot return to pending status' using errcode='22023';
    end if;
    if v_old.status='cancelled' and p_status<>'cancelled' then
      raise exception 'Cancelled shipment cannot be reopened; create a new shipment' using errcode='22023';
    end if;
    update public.shipments set
      ref_type=p_ref_type,ref_id=p_ref_id,shipment_date=v_effective_date,
      carrier_type=p_carrier_type,carrier_name=trim(p_carrier_name),
      vehicle_number=nullif(trim(p_vehicle_number),''),tracking_number=nullif(trim(p_tracking_number),''),
      origin=nullif(trim(p_origin),''),destination=trim(p_destination),
      charge_type=p_charge_type,charge_rate=p_charge_rate,
      quantity=case when p_charge_type='per_unit' then p_quantity else null end,
      weight_kg=case when p_charge_type='per_weight' then p_weight_kg else null end,
      notes=p_notes,status=p_status,currency_code=v_old.currency_code
    where id=p_id and company_id=v_company_id returning * into v_new;
  end if;

  insert into public.shipment_requests(company_id,idempotency_key,request_hash,shipment_id)
  values(v_company_id,p_idempotency_key,v_hash,v_shipment_id);

  if p_status='delivered' and v_total>0 and v_old.status is distinct from 'delivered' then
    if v_new.currency_code is null then
      raise exception 'Historical shipment without proven currency cannot be financially delivered' using errcode='55000';
    end if;
    if p_ref_type='purchase' then
      perform 1 from public.purchases
      where id=p_ref_id and company_id=v_company_id and not coalesce(is_received,false)
      for update;
      if not found then raise exception 'Purchase is already received or unavailable for shipment cost capture' using errcode='22023'; end if;
      if exists (select 1 from public.grn where purchase_id=p_ref_id and company_id=v_company_id) then
        raise exception 'Purchase shipment cannot be delivered after GRN receipt; use a controlled landed-cost adjustment' using errcode='22023';
      end if;
    end if;

    select c.accounting_timezone into v_accounting_timezone
    from public.companies c where c.id=v_company_id;
    if v_accounting_timezone is null then
      raise exception 'Company accounting timezone is required for Shipment Cost capture' using errcode='55000';
    end if;

    select p.id into v_actor_profile_id
    from public.profiles p
    where p.auth_user_id=auth.uid()::text
      and p.company_id=v_company_id
      and coalesce(p.is_active,true)
      and not coalesce(p.is_deleted,false)
    order by p.created_at nulls last,p.id
    limit 1;
    if v_actor_profile_id is null then
      raise exception 'Active company actor profile is required for Shipment Cost capture' using errcode='42501';
    end if;

    insert into public.shipment_cost_lines(
      company_id,source_kind,trip_id,stage_id,legacy_shipment_id,
      cost_code,description,amount,currency_code,payee_contact_id,incurred_at,
      capitalization_class,approval_status,posting_status,created_by
    ) values (
      v_company_id,'legacy_shipment',null,null,v_shipment_id,
      'freight',
      'Shipment freight - '||coalesce(trim(p_carrier_name),'')||
        case when nullif(trim(p_destination),'') is not null then ' → '||trim(p_destination) else '' end,
      v_total,v_new.currency_code,null,(v_effective_date::timestamp AT TIME ZONE v_accounting_timezone),
      'pending_policy','draft','unposted',v_actor_profile_id
    ) returning id into v_cost_line_id;

    insert into public.shipment_cost_events(
      company_id,cost_line_id,event_type,actor_profile_id,after_snapshot
    ) values (
      v_company_id,v_cost_line_id,'legacy_shipment_cost_captured',v_actor_profile_id,
      jsonb_build_object(
        'shipment_id',v_shipment_id,'shipment_date',v_effective_date,
        'amount',v_total,'currency_code',v_new.currency_code,
        'capitalization_class','pending_policy','approval_status','draft','posting_status','unposted'
      )
    ) returning id into v_cost_event_id;
  end if;

  insert into public.audit_events(company_id,user_id,event_name,payload_json)
  values(v_company_id,(
    select id from public.profiles
    where auth_user_id=auth.uid()::text and company_id=v_company_id
      and coalesce(is_active,true) and not coalesce(is_deleted,false)
    order by created_at nulls last,id limit 1
  ),case when p_id is null then 'shipment_created' else 'shipment_updated' end,
  jsonb_build_object('shipment_id',v_shipment_id,'status',p_status,'total_charge',v_total,'currency_code',v_new.currency_code,'cost_line_id',v_cost_line_id,'cost_event_id',v_cost_event_id,'expense_posted',false));

  return jsonb_build_object('success',true,'shipment_id',v_shipment_id,'total_charge',v_total,'currency_code',v_new.currency_code,'cost_line_id',v_cost_line_id,'cost_event_id',v_cost_event_id,'expense',null);
end;
$function$
;

REVOKE ALL ON FUNCTION public.rpc_save_shipment_v2(uuid,text,text,uuid,date,text,text,text,text,text,text,text,numeric,numeric,numeric,text,text,text) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.rpc_save_shipment_v2(uuid,text,text,uuid,date,text,text,text,text,text,text,text,numeric,numeric,numeric,text,text,text) TO authenticated;

-- Fail closed: until the GRN RPC consumes the new source line into inventory value,
-- do not let a Purchase receipt silently omit a captured Legacy Shipment freight cost.
DO $grn_guard_preflight$
BEGIN
  IF to_regclass('public.grn') IS NULL OR to_regclass('public.shipment_cost_lines') IS NULL
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='grn' AND column_name IN ('purchase_id','company_id') GROUP BY table_schema,table_name HAVING count(*)=2)
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='shipment_cost_lines' AND column_name IN ('company_id','source_kind','legacy_shipment_id') GROUP BY table_schema,table_name HAVING count(*)=3) THEN
    RAISE EXCEPTION 'Legacy Shipment GRN fail-closed guard prerequisites are missing';
  END IF;
END;
$grn_guard_preflight$;

CREATE OR REPLACE FUNCTION public.fn_block_grn_with_unintegrated_legacy_shipment_cost()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $guard$
BEGIN
  -- Standalone/freeform GRNs are unchanged; only Purchase-linked receipts need this guard.
  IF NEW.purchase_id IS NULL THEN
    RETURN NEW;
  END IF;

  -- Serialize against concurrent Shipment delivery using the same Purchase-first lock order.
  PERFORM 1 FROM public.purchases
  WHERE id=NEW.purchase_id AND company_id=NEW.company_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'GRN Purchase must belong to the same company' USING ERRCODE='42501';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.shipments s
    LEFT JOIN public.purchase_shipment_costs historical
      ON historical.company_id=s.company_id AND historical.shipment_id=s.id
    LEFT JOIN public.shipment_cost_lines l
      ON l.company_id=s.company_id AND l.legacy_shipment_id=s.id
        AND l.source_kind='legacy_shipment'
    WHERE s.company_id=NEW.company_id
      AND s.ref_type='purchase' AND s.ref_id=NEW.purchase_id
      AND s.status='delivered' AND s.total_charge>0
      AND historical.id IS NULL
      AND (
        l.id IS NULL
        OR (
          l.approval_status<>'rejected'
          AND l.posting_status<>'reversed'
          AND (
            l.capitalization_class IN ('pending_policy','capitalizable')
            OR l.approval_status IN ('draft','submitted')
          )
        )
      )
  ) THEN
    RAISE EXCEPTION 'GRN blocked: Legacy Shipment freight must be classified, recognized and integrated into Inventory landed cost before receipt' USING ERRCODE='55000';
  END IF;
  RETURN NEW;
END
$guard$;
REVOKE ALL ON FUNCTION public.fn_block_grn_with_unintegrated_legacy_shipment_cost() FROM PUBLIC,anon,authenticated,service_role;
DROP TRIGGER IF EXISTS grn_block_unintegrated_legacy_shipment_cost ON public.grn;
CREATE TRIGGER grn_block_unintegrated_legacy_shipment_cost
BEFORE INSERT ON public.grn
FOR EACH ROW EXECUTE FUNCTION public.fn_block_grn_with_unintegrated_legacy_shipment_cost();

NOTIFY pgrst,'reload schema';
COMMIT;
