-- Secure AP reconciliation and verified-payable enforcement.
-- This migration changes application behavior only when deployed; it is not run on Production here.
CREATE OR REPLACE FUNCTION public.rpc_record_ap_payment_v2(p_idempotency_key text, p_contact_id uuid, p_amount numeric, p_payment_method text DEFAULT 'cash'::text, p_purchase_id uuid DEFAULT NULL::uuid, p_bank_account_id uuid DEFAULT NULL::uuid, p_payment_date date DEFAULT NULL::date, p_notes text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
declare
  v_company_id uuid := public.current_company_id();
  v_payment_id uuid := uuid_generate_v4();
  v_entry_group uuid := uuid_generate_v4();
  v_date date := coalesce(p_payment_date,current_date);
  v_balance numeric;
  v_name text;
  v_paid numeric;
  v_purchase_total numeric := 0;
  v_purchase_paid numeric := 0;
  v_unlinked_payment_total numeric := 0;
  v_source_ap numeric := 0;
  v_payment_ledger numeric := 0;
  v_has_posting boolean := false;
  v_grn_ids uuid[] := array[]::uuid[];
  v_request_hash text;
  v_existing_id uuid;
  v_existing_hash text;
  v_existing_group uuid;
  v_purchase_group uuid;
  v_purchase_received boolean := false;
begin
 perform public.fn_assert_manual_permission(array['ap']);
  if v_company_id is null then raise exception 'No company context'; end if;
  if p_idempotency_key is null or length(trim(p_idempotency_key)) < 8 or length(p_idempotency_key) > 128 then
    raise exception 'A valid idempotency key is required' using errcode = '22023';
  end if;
  v_request_hash := encode(digest(jsonb_build_object(
    'contact_id', p_contact_id, 'amount', p_amount,
    'payment_method', lower(coalesce(p_payment_method,'cash')),
    'purchase_id', p_purchase_id, 'bank_account_id', p_bank_account_id,
    'payment_date', coalesce(p_payment_date,current_date), 'notes', p_notes
  )::text, 'sha256'), 'hex');
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text || ':ap:' || p_idempotency_key, 0));
  select p.id, p.request_hash,
    (select l.entry_group_id from public.ledger l where l.company_id=v_company_id and l.ref_id=p.id order by l.created_at desc limit 1)
  into v_existing_id, v_existing_hash, v_existing_group
  from public.ap_payments p where p.company_id=v_company_id and p.idempotency_key=p_idempotency_key;
  if found then
    if v_existing_hash is distinct from v_request_hash then
      raise exception 'Idempotency key was already used for a different AP payment' using errcode = '22023';
    end if;
    return jsonb_build_object('success',true,'payment_id',v_existing_id,'ledger_entry_group_id',v_existing_group,'idempotent_replay',true);
  end if;
  if p_amount is null or p_amount <= 0
     or p_amount::text in ('NaN', 'Infinity', '-Infinity') then
    raise exception 'amount must be positive and finite' using errcode = '22023';
  end if;
  if lower(coalesce(p_payment_method,'cash')) not in ('cash','bank') then raise exception 'payment_method must be cash or bank'; end if;

  -- Match GRN receipt lock order: Purchase first, then Supplier, then Bank.
  -- GRN holds the Purchase row before updating the Supplier balance; taking the
  -- Supplier row first here would create a Purchase <-> Supplier deadlock.
  if p_purchase_id is not null then
    select coalesce(grand_total,items_total,0),coalesce(amount_paid,0),
           coalesce(is_received,false),ledger_entry_group_id
      into v_purchase_total,v_purchase_paid,v_purchase_received,v_purchase_group
    from public.purchases
    where id=p_purchase_id and company_id=v_company_id and supplier_id=p_contact_id
    for update;
    if not found then raise exception 'Purchase not found for supplier'; end if;
  end if;

  select current_balance,contact_name into v_balance,v_name
  from public.contacts
  where id=p_contact_id and company_id=v_company_id and lower(contact_type) in ('supplier','both') and is_deleted=false
  for update;
  if not found then raise exception 'Supplier not found'; end if;
  if coalesce(v_balance,0) <= 0 then raise exception 'Supplier has no outstanding balance'; end if;
  if p_amount > v_balance then raise exception 'Payment exceeds supplier balance'; end if;

  if p_purchase_id is not null then
    select coalesce(array_agg(g.id),array[]::uuid[]) into v_grn_ids
    from public.grn g where g.company_id=v_company_id and g.purchase_id=p_purchase_id;

    if not v_purchase_received and cardinality(v_grn_ids)=0 then
      raise exception 'Purchase has no received GRN; AP payment is blocked' using errcode='22023';
    end if;

    select count(*) > 0,
           coalesce(sum(l.credit-l.debit) filter (where l.account_code='2100'),0)
      into v_has_posting,v_source_ap
    from public.ledger l
    where l.company_id=v_company_id
      and (l.ref_id=p_purchase_id
        or l.ref_id=any(v_grn_ids)
        or exists (
          select 1
          from public.damaged_stock_supplier_returns sr
          where sr.company_id=v_company_id
            and sr.source_grn_id=any(v_grn_ids)
            and sr.disposition_id=l.ref_id
            and sr.credit_note_amount>0
        )
        or (v_purchase_group is not null and (
          l.entry_group_id=v_purchase_group
          or l.reversal_of_entry_group_id=v_purchase_group
        )));

    if not v_has_posting then
      raise exception 'Purchase has no verified receipt ledger; AP payment is blocked' using errcode='22023';
    end if;

    select coalesce(sum(ap.amount),0),
           coalesce(sum(l.debit-l.credit),0)
      into v_paid,v_payment_ledger
    from public.ap_payments ap
    left join public.ledger l
      on l.company_id=ap.company_id and l.ref_id=ap.id and l.account_code='2100'
    where ap.company_id=v_company_id and ap.purchase_id=p_purchase_id;

    if abs(v_paid-v_payment_ledger)>0.01 then
      raise exception 'Purchase AP payment ledger does not reconcile; payment is blocked' using errcode='22023';
    end if;
    select coalesce(sum(ap.amount),0) into v_unlinked_payment_total
    from public.ap_payments ap
    where ap.company_id=v_company_id and ap.contact_id=p_contact_id
      and ap.purchase_id is null;
    if v_unlinked_payment_total>0 then
      raise exception 'Unallocated supplier-level AP payments must be reconciled before purchase-level payment' using errcode='22023';
    end if;
    if v_source_ap-v_paid <= 0 then
      raise exception 'Purchase has no verified outstanding AP balance' using errcode='22023';
    end if;
    if p_amount > greatest(0,v_source_ap-v_paid) then
      raise exception 'Payment exceeds verified purchase AP balance' using errcode='22023';
    end if;
    if p_amount > greatest(0,v_purchase_total-v_purchase_paid) then
      raise exception 'Payment exceeds remaining purchase amount after recorded payments' using errcode='22023';
    end if;
  end if;

  if lower(coalesce(p_payment_method,'cash'))='bank' then
    if p_bank_account_id is null then raise exception 'Bank account is required'; end if;
    perform 1 from bank_accounts where id=p_bank_account_id and company_id=v_company_id and is_active=true and is_deleted=false for update;
    if not found then raise exception 'Bank account not found or inactive'; end if;
  elsif p_bank_account_id is not null then
    raise exception 'Cash payment cannot include bank account';
  end if;

  insert into ap_payments(id,company_id,contact_id,purchase_id,payment_date,amount,bank_account_id,payment_method,notes,created_at,idempotency_key,request_hash)
  values(v_payment_id,v_company_id,p_contact_id,p_purchase_id,v_date,p_amount,p_bank_account_id,lower(coalesce(p_payment_method,'cash')),p_notes,now(),p_idempotency_key,v_request_hash);

  if p_purchase_id is not null then
    update purchases set amount_paid=coalesce(amount_paid,0)+p_amount where id=p_purchase_id and company_id=v_company_id;
  end if;

  update contacts set current_balance=coalesce(current_balance,0)-p_amount
  where id=p_contact_id and company_id=v_company_id;

  if p_bank_account_id is not null then
    update bank_accounts set current_balance=coalesce(current_balance,0)-p_amount
    where id=p_bank_account_id and company_id=v_company_id;
  end if;

  insert into ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at,bank_account_id)
  values
    (v_company_id,'2100',p_amount,0,v_entry_group,v_payment_id,'AP Payment - '||v_name,now(),null),
    (v_company_id,'1001',0,p_amount,v_entry_group,v_payment_id,'AP Payment - '||v_name,now(),p_bank_account_id);

  return jsonb_build_object('success',true,'payment_id',v_payment_id,'ledger_entry_group_id',v_entry_group);
end;
$function$;

revoke all on function public.rpc_record_ap_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text) from public,anon;
grant execute on function public.rpc_record_ap_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text) to authenticated;


-- AP read model: expose only tenant-scoped purchase reconciliation to AP users.
-- Ledger remains hidden behind this SECURITY DEFINER boundary.
create or replace function public.rpc_ap_reconciliation_v1(
  p_limit integer default 1000,
  p_offset integer default 0
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_result jsonb;
begin
  perform public.fn_assert_manual_permission(array['ap']);
  if auth.uid() is null or v_company_id is null then
    raise exception 'Authenticated company context is required' using errcode='42501';
  end if;
  if p_limit is null or p_limit < 1 or p_limit > 1000
     or p_offset is null or p_offset < 0 then
    raise exception 'Invalid AP reconciliation pagination' using errcode='22023';
  end if;

  with purchase_rows as (
    select
      p.created_at,
      p.id,
      (
        (not coalesce(p.is_received,false) and (
          remaining.remaining_goods_total > 0.01
          or greatest(0,coalesce(p.prepaid_amount,0)-receipt.allocated_prepaid) > 0.01
          or (grn.grn_count=0 and greatest(0,coalesce(p.grand_total,p.items_total,0)-coalesce(p.amount_paid,0))>0.01)
        ))
        or (src.has_posting and src.source_ap-pay.payment_total>0.01)
        or (coalesce(p.is_received,false) and not src.has_posting
          and greatest(0,coalesce(p.grand_total,p.items_total,0)-coalesce(p.amount_paid,0))>0.01)
        or (grn.grn_count>0 and not src.has_posting)
        or abs(pay.payment_total-pay.payment_ledger_total)>0.01
        or unlinked.unlinked_payment_total>0
      ) as is_relevant,
      jsonb_build_object(
        'id', p.id,
        'po_no', p.po_no,
        'supplier_id', p.supplier_id,
        'supplier', jsonb_build_object('contact_name', c.contact_name),
        'items_total', coalesce(p.items_total,0),
        'grand_total', coalesce(p.grand_total,p.items_total,0),
        'amount_paid', coalesce(p.amount_paid,0),
        'prepaid_amount', coalesce(p.prepaid_amount,0),
        'transport_fee', coalesce(p.transport_fee,0),
        'is_received', coalesce(p.is_received,false),
        'created_at', p.created_at,
        'items', coalesce((
          select jsonb_agg(jsonb_build_object(
            'qty', pi.qty, 'unit_price', pi.unit_price,
            'product', jsonb_build_object('name', pr.name, 'unit', pr.unit)
          ) order by pi.id)
          from public.purchase_items pi
          left join public.products pr on pr.id=pi.product_id and pr.company_id=v_company_id
          where pi.purchase_id=p.id
        ),'[]'::jsonb),
        'review_reason', case
          when grn.grn_count>0 and not src.has_posting then 'grn_without_ledger'
          when abs(pay.payment_total-pay.payment_ledger_total)>0.01 then 'linked_payment_ledger_mismatch'
          when unlinked.unlinked_payment_total>0 then 'unallocated_supplier_payment'
          else null
        end,
        'source_status', case
          when not coalesce(p.is_received,false) and grn.grn_count=0 then 'open_commitment'
          when grn.grn_count>0 and not src.has_posting then 'payment_integrity_review'
          when not src.has_posting then 'unresolved_legacy'
          when abs(pay.payment_total-pay.payment_ledger_total)>0.01
            or unlinked.unlinked_payment_total>0 then 'payment_integrity_review'
          when grn.grn_count>0 then 'verified_grn'
          else 'verified_legacy'
        end,
        'source_ap', round(src.source_ap,2),
        'payment_total', round(pay.payment_total,2),
        'unlinked_supplier_payment_total', round(unlinked.unlinked_payment_total,2),
        'payable_amount', case
          when (coalesce(p.is_received,false) or grn.grn_count>0) and src.has_posting
            and abs(pay.payment_total-pay.payment_ledger_total)<=0.01
            and unlinked.unlinked_payment_total=0
          then round(greatest(0,src.source_ap-pay.payment_total),2)
          else 0
        end,
        'unresolved_candidate_balance', case
          when coalesce(p.is_received,false) and grn.grn_count=0 and not src.has_posting
          then round(greatest(0,coalesce(p.grand_total,p.items_total,0)-coalesce(p.amount_paid,0)),2)
          else 0
        end,
        'remaining_goods_total', round(remaining.remaining_goods_total,2),
        'unallocated_advance', round(greatest(0,coalesce(p.prepaid_amount,0)-receipt.allocated_prepaid),2),
        'open_commitment_balance', case
          when not coalesce(p.is_received,false)
          then round(greatest(0,
            case when remaining.item_count>0 then remaining.remaining_goods_total
              else greatest(0,coalesce(p.grand_total,p.items_total,0))
            end
            - greatest(0,coalesce(p.prepaid_amount,0)-receipt.allocated_prepaid)
          ),2)
          else 0
        end,
        'advance_amount', case
          when not coalesce(p.is_received,false)
          then round(greatest(0,coalesce(p.prepaid_amount,0)-receipt.allocated_prepaid),2)
          else 0
        end,
        'supplier_current_balance', coalesce(c.current_balance,0),
        'grn_count', grn.grn_count,
        'payment_enabled', (coalesce(p.is_received,false) or grn.grn_count>0) and src.has_posting
          and abs(pay.payment_total-pay.payment_ledger_total)<=0.01
          and unlinked.unlinked_payment_total=0
          and coalesce(c.current_balance,0)>0
          and src.source_ap-pay.payment_total>0.01
      ) as purchase_row
    from public.purchases p
    left join public.contacts c
      on c.id=p.supplier_id and c.company_id=v_company_id
    left join lateral (
      select count(*)::integer as grn_count,
             coalesce(array_agg(g.id),array[]::uuid[]) as grn_ids
      from public.grn g
      where g.company_id=v_company_id and g.purchase_id=p.id
    ) grn on true
    left join lateral (
      select coalesce(sum(g.accounting_paid),0) as allocated_prepaid
      from public.grn g
      where g.company_id=v_company_id and g.purchase_id=p.id
    ) receipt on true
    left join lateral (
      select count(*)::integer as item_count,
             coalesce(sum(greatest(pi.qty-coalesce(pi.received_qty,0),0)*pi.unit_price),0) as remaining_goods_total
      from public.purchase_items pi
      where pi.purchase_id=p.id
    ) remaining on true
    left join lateral (
      select count(*)>0 as has_posting,
             coalesce(sum(l.credit-l.debit) filter (where l.account_code='2100'),0) as source_ap
      from public.ledger l
      where l.company_id=v_company_id
        and (l.ref_id=p.id
          or l.ref_id=any(grn.grn_ids)
          or exists (
            select 1
            from public.damaged_stock_supplier_returns sr
            where sr.company_id=v_company_id
              and sr.source_grn_id=any(grn.grn_ids)
              and sr.disposition_id=l.ref_id
              and sr.credit_note_amount>0
          )
          or (p.ledger_entry_group_id is not null and (
            l.entry_group_id=p.ledger_entry_group_id
            or l.reversal_of_entry_group_id=p.ledger_entry_group_id
          )))
    ) src on true
    left join lateral (
      select coalesce(sum(ap.amount),0) as payment_total,
             coalesce(sum(coalesce(pl.paid_ledger,0)),0) as payment_ledger_total
      from public.ap_payments ap
      left join lateral (
        select sum(l.debit-l.credit) as paid_ledger
        from public.ledger l
        where l.company_id=v_company_id and l.ref_id=ap.id and l.account_code='2100'
      ) pl on true
      where ap.company_id=v_company_id and ap.purchase_id=p.id
    ) pay on true
    left join lateral (
      select coalesce(sum(ap.amount),0) as unlinked_payment_total
      from public.ap_payments ap
      where ap.company_id=v_company_id and ap.contact_id=p.supplier_id
        and ap.purchase_id is null
    ) unlinked on true
    where p.company_id=v_company_id
  ),
  eligible as (
    select row_number() over(order by created_at desc,id desc) as row_number,
           created_at,id,purchase_row
    from purchase_rows
    where is_relevant
  )
  select jsonb_build_object(
    'purchases', coalesce((
      select jsonb_agg(e.purchase_row order by e.created_at desc,e.id desc)
      from eligible e
      where e.row_number > p_offset and e.row_number <= p_offset::bigint+p_limit::bigint
    ),'[]'::jsonb),
    'has_more', (select count(*) > p_offset::bigint+p_limit::bigint from eligible)
  ) into v_result;

  return coalesce(v_result,jsonb_build_object('purchases','[]'::jsonb,'has_more',false));
end;
$function$;

-- Index the exact tenant-scoped lookup paths used by AP reconciliation and payment validation.
create index if not exists idx_ledger_company_ref_account
  on public.ledger(company_id,ref_id,account_code);
create index if not exists idx_ledger_company_reversal_group
  on public.ledger(company_id,reversal_of_entry_group_id)
  where reversal_of_entry_group_id is not null;
create index if not exists idx_ap_payments_company_purchase
  on public.ap_payments(company_id,purchase_id)
  where purchase_id is not null;
create index if not exists idx_ap_payments_company_unlinked_supplier
  on public.ap_payments(company_id,contact_id)
  where purchase_id is null;

revoke all on function public.rpc_ap_reconciliation_v1(integer,integer) from public,anon;
grant execute on function public.rpc_ap_reconciliation_v1(integer,integer) to authenticated;

-- Refresh PostgREST's schema cache so the newly defined RPC is discoverable immediately.
NOTIFY pgrst, 'reload schema';
