-- Secure AR reconciliation and verified receivable payment enforcement.
-- This migration changes application behavior only when deployed; it is not run on Production here.

create or replace function public.rpc_ar_reconciliation_v1(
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
  v_limit integer := least(greatest(coalesce(p_limit,1000),1),1000);
  v_offset integer := greatest(coalesce(p_offset,0),0);
begin
  perform public.fn_assert_manual_permission(array['ar']);
  if v_company_id is null then
    raise exception 'No company context' using errcode='42501';
  end if;

  return (
    with base as (
      select
        t.id,
        t.trans_no,
        t.created_at,
        t.customer_id,
        t.total_amount,
        t.amount_received,
        t.ledger_entry_group_id,
        c.contact_name,
        c.contact_type,
        c.current_balance,
        c.is_deleted as customer_deleted,
        coalesce(src.source_rows,0)::integer as source_rows,
        coalesce(src.source_ar,0)::numeric as source_ar,
        coalesce(pay.payment_rows,0)::integer as payment_rows,
        coalesce(pay.payment_total,0)::numeric as payment_total,
        coalesce(pay.payment_ledger,0)::numeric as payment_ledger,
        coalesce(ret.return_rows,0)::integer as return_rows,
        coalesce(ret.return_total,0)::numeric as return_total,
        coalesce(ret.return_ledger,0)::numeric as return_ledger,
        coalesce(unalloc.unallocated_payment_total,0)::numeric as unallocated_payment_total
      from public.transactions t
      left join public.contacts c
        on c.id=t.customer_id and c.company_id=t.company_id
      left join lateral (
        select count(*) as source_rows, coalesce(sum(l.debit-l.credit),0) as source_ar
        from public.ledger l
        where l.company_id=t.company_id
          and l.account_code='1100'
          and (
            l.ref_id=t.id
            or (t.ledger_entry_group_id is not null and (
              l.entry_group_id=t.ledger_entry_group_id
              or l.reversal_of_entry_group_id=t.ledger_entry_group_id
            ))
          )
      ) src on true
      left join lateral (
        select
          count(*) as payment_rows,
          coalesce(sum(ap.amount),0) as payment_total,
          coalesce(sum(coalesce(pl.payment_ledger,0)),0) as payment_ledger
        from public.ar_payments ap
        left join lateral (
          select sum(l.credit-l.debit) as payment_ledger
          from public.ledger l
          where l.company_id=ap.company_id
            and l.ref_id=ap.id
            and l.account_code='1100'
        ) pl on true
        where ap.company_id=t.company_id
          and ap.transaction_id=t.id
      ) pay on true
      left join lateral (
        select
          count(*) as return_rows,
          coalesce(sum(case when not coalesce(sr.is_voided,false) then sr.total_amount else 0 end),0) as return_total,
          coalesce(sum(coalesce(rl.return_ledger,0)),0) as return_ledger
        from public.sales_returns sr
        left join lateral (
          select sum(l.credit-l.debit) as return_ledger
          from public.ledger l
          where l.company_id=sr.company_id
            and l.ref_id=sr.id
            and l.account_code='1100'
        ) rl on true
        where sr.company_id=t.company_id
          and sr.original_transaction_id=t.id
          and lower(coalesce(sr.refund_method,''))='credit'
      ) ret on true
      left join lateral (
        select coalesce(sum(ap.amount),0) as unallocated_payment_total
        from public.ar_payments ap
        where ap.company_id=t.company_id
          and ap.contact_id=t.customer_id
          and ap.transaction_id is null
      ) unalloc on true
      where t.company_id=v_company_id
        and coalesce(t.is_posted,false)=true
        and not coalesce(t.is_reversed,false)
    ),
    calculated as (
      select
        b.*,
        greatest(0,coalesce(b.total_amount,0) - greatest(0,coalesce(b.amount_received,0)-b.payment_total)) as expected_source_ar,
        b.source_ar-b.payment_ledger-b.return_ledger as verified_outstanding
      from base b
    ),
    classified as (
      select
        x.*,
        case
          when x.customer_id is null then 'unassigned_customer'
          when x.contact_name is null then 'missing_customer'
          when coalesce(x.customer_deleted,false) then 'deleted_customer'
          when lower(coalesce(x.contact_type,'')) not in ('customer','both') then 'invalid_customer_type'
          when x.source_rows=0 and x.expected_source_ar>0.01 then 'missing_source_ledger'
          when abs(x.source_ar-x.expected_source_ar)>0.01 then 'source_ledger_mismatch'
          when x.payment_rows>0 and (
            abs(x.payment_total-x.payment_ledger)>0.01
            or x.payment_total>coalesce(x.amount_received,0)+0.01
          ) then 'payment_ledger_mismatch'
          when x.return_rows>0 and abs(x.return_total-x.return_ledger)>0.01 then 'return_ledger_mismatch'
          when x.verified_outstanding < -0.01 then 'negative_receivable_review'
          when x.unallocated_payment_total>0.01 then 'unallocated_customer_payment'
          else 'verified'
        end as status
      from calculated x
    ),
    visible as (
      select *
      from classified
      where
        (status='verified' and verified_outstanding>0.01)
        or (status<>'verified' and greatest(expected_source_ar,verified_outstanding,0)>0.01)
      order by created_at desc,id
    ),
    page_rows as (
      select *
      from visible
      order by created_at desc,id
      limit v_limit offset v_offset
    ),
    customer_totals as (
      select
        coalesce(sum(coalesce(current_balance,0)),0) as customer_balance_total
      from public.contacts
      where company_id=v_company_id
        and lower(coalesce(contact_type,'')) in ('customer','both')
        and not coalesce(is_deleted,false)
    ),
    customer_unallocated as (
      select ap.contact_id,coalesce(sum(ap.amount),0) as unallocated_payment_total
      from public.ar_payments ap
      where ap.company_id=v_company_id and ap.transaction_id is null
      group by ap.contact_id
    ),
    customer_reconciliation as (
      select
        c.id,
        c.contact_name,
        coalesce(c.current_balance,0) as current_balance,
        coalesce(sum(case when x.status='verified' then greatest(x.verified_outstanding,0) else 0 end),0) as verified_invoice_balance,
        coalesce(sum(case when x.status<>'verified' then greatest(x.expected_source_ar,x.verified_outstanding,0) else 0 end),0) as review_invoice_balance,
        coalesce(cu.unallocated_payment_total,0) as unallocated_payment_total,
        coalesce(c.current_balance,0) - (
          coalesce(sum(case when x.status='verified' then greatest(x.verified_outstanding,0) else 0 end),0)
          + coalesce(sum(case when x.status<>'verified' then greatest(x.expected_source_ar,x.verified_outstanding,0) else 0 end),0)
          - coalesce(cu.unallocated_payment_total,0)
        ) as balance_variance
      from public.contacts c
      left join classified x on x.customer_id=c.id
      left join customer_unallocated cu on cu.contact_id=c.id
      where c.company_id=v_company_id
        and lower(coalesce(c.contact_type,'')) in ('customer','both')
        and not coalesce(c.is_deleted,false)
      group by c.id,c.contact_name,c.current_balance,cu.unallocated_payment_total
    ),
    unallocated_totals as (
      select coalesce(sum(ap.amount),0) as unallocated_payment_total
      from public.ar_payments ap
      join public.contacts c
        on c.id=ap.contact_id and c.company_id=ap.company_id
      where ap.company_id=v_company_id
        and ap.transaction_id is null
        and not coalesce(c.is_deleted,false)
    )
    select jsonb_build_object(
      'rows',coalesce((
        select jsonb_agg(jsonb_build_object(
          'transaction_id',p.id,
          'trans_no',p.trans_no,
          'created_at',p.created_at,
          'customer_id',p.customer_id,
          'customer_name',p.contact_name,
          'customer_balance',coalesce(p.current_balance,0),
          'total_amount',p.total_amount,
          'amount_received',p.amount_received,
          'linked_payment_total',p.payment_total,
          'credit_return_total',p.return_total,
          'source_ledger_balance',p.source_ar,
          'expected_source_balance',p.expected_source_ar,
          'outstanding_balance',greatest(0,p.verified_outstanding),
          'review_balance',greatest(0,p.expected_source_ar,p.verified_outstanding),
          'unallocated_payment_total',p.unallocated_payment_total,
          'status',p.status,
          'payment_enabled',(
            p.status='verified'
            and p.verified_outstanding>0.01
            and coalesce(p.current_balance,0)>0.01
          ),
          'payment_max',case
            when p.status='verified' then least(greatest(0,p.verified_outstanding),greatest(0,coalesce(p.current_balance,0)))
            else 0
          end
        ) order by p.created_at desc,p.id)
        from page_rows p
      ),'[]'::jsonb),
      'has_more',(select count(*) from visible)>v_offset::bigint+v_limit::bigint,
      'total_rows',(select count(*) from visible),
      'summary',jsonb_build_object(
        'verified_receivable',coalesce((select sum(verified_outstanding) from classified where status='verified' and verified_outstanding>0.01),0),
        'review_receivable',coalesce((select sum(greatest(expected_source_ar,verified_outstanding,0)) from classified where status<>'verified'),0),
        'customer_balance_total',(select customer_balance_total from customer_totals),
        'customer_balance_variance_total',coalesce((select sum(abs(balance_variance)) from customer_reconciliation),0),
        'unallocated_customer_payments',(select unallocated_payment_total from unallocated_totals)
      ),
      'customer_reconciliation',coalesce((
        select jsonb_agg(jsonb_build_object(
          'customer_id',r.id,
          'customer_name',r.contact_name,
          'current_balance',r.current_balance,
          'verified_invoice_balance',r.verified_invoice_balance,
          'review_invoice_balance',r.review_invoice_balance,
          'unallocated_payment_total',r.unallocated_payment_total,
          'balance_variance',r.balance_variance
        ) order by abs(r.balance_variance) desc,r.contact_name)
        from customer_reconciliation r
        where abs(r.balance_variance)>0.01
      ),'[]'::jsonb)
    )
  );
end;
$function$;

-- Replace the payment path so an invoice can only be settled against a verified,
-- source-ledger-backed balance after linked payments and credit returns are netted.
create or replace function public.rpc_record_ar_payment_v2(
  p_idempotency_key text,
  p_contact_id uuid,
  p_amount numeric,
  p_payment_method text default 'cash',
  p_transaction_id uuid default null,
  p_bank_account_id uuid default null,
  p_payment_date date default null,
  p_notes text default null
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_payment_id uuid := uuid_generate_v4();
  v_entry_group uuid := uuid_generate_v4();
  v_date date := coalesce(p_payment_date,current_date);
  v_balance numeric;
  v_name text;
  v_tx_total numeric := 0;
  v_tx_received numeric := 0;
  v_tx_group uuid;
  v_source_rows integer := 0;
  v_source_ar numeric := 0;
  v_payment_total numeric := 0;
  v_payment_ledger numeric := 0;
  v_return_total numeric := 0;
  v_return_ledger numeric := 0;
  v_unallocated_payment_total numeric := 0;
  v_initial_received numeric := 0;
  v_expected_source_ar numeric := 0;
  v_verified_outstanding numeric := 0;
  v_request_hash text;
  v_existing_id uuid;
  v_existing_hash text;
  v_existing_group uuid;
begin
  perform public.fn_assert_manual_permission(array['ar']);
  if v_company_id is null then raise exception 'No company context'; end if;
  if p_idempotency_key is null or length(trim(p_idempotency_key)) < 8 or length(p_idempotency_key)>128 then
    raise exception 'A valid idempotency key is required' using errcode='22023';
  end if;

  v_request_hash := encode(digest(jsonb_build_object(
    'contact_id',p_contact_id,
    'amount',p_amount,
    'payment_method',lower(coalesce(p_payment_method,'cash')),
    'transaction_id',p_transaction_id,
    'bank_account_id',p_bank_account_id,
    'payment_date',coalesce(p_payment_date,current_date),
    'notes',p_notes
  )::text,'sha256'),'hex');

  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':ar:'||p_idempotency_key,0));
  select p.id,p.request_hash,
    (select l.entry_group_id from public.ledger l where l.company_id=v_company_id and l.ref_id=p.id order by l.created_at desc limit 1)
  into v_existing_id,v_existing_hash,v_existing_group
  from public.ar_payments p
  where p.company_id=v_company_id and p.idempotency_key=p_idempotency_key;
  if found then
    if v_existing_hash is distinct from v_request_hash then
      raise exception 'Idempotency key was already used for a different AR payment' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'payment_id',v_existing_id,'ledger_entry_group_id',v_existing_group,'idempotent_replay',true);
  end if;

  if p_amount is null or p_amount<=0 or p_amount::text in ('NaN','Infinity','-Infinity') then
    raise exception 'amount must be positive and finite';
  end if;
  if lower(coalesce(p_payment_method,'cash')) not in ('cash','bank') then
    raise exception 'payment_method must be cash or bank';
  end if;

  if p_transaction_id is not null then
    select total_amount,amount_received,ledger_entry_group_id
      into v_tx_total,v_tx_received,v_tx_group
    from public.transactions
    where id=p_transaction_id
      and company_id=v_company_id
      and customer_id=p_contact_id
      and is_posted=true
      and not coalesce(is_reversed,false)
    for update;
    if not found then raise exception 'Posted transaction not found for customer'; end if;

    -- Keep the same transaction -> customer lock order as sales returns.
    -- This serializes invoice settlement against customer-level payments.
    select current_balance,contact_name into v_balance,v_name
    from public.contacts
    where id=p_contact_id
      and company_id=v_company_id
      and lower(contact_type) in ('customer','both')
      and is_deleted=false
    for update;
    if not found then raise exception 'Customer not found'; end if;

    select count(*),coalesce(sum(l.debit-l.credit),0)
      into v_source_rows,v_source_ar
    from public.ledger l
    where l.company_id=v_company_id
      and l.account_code='1100'
      and (
        l.ref_id=p_transaction_id
        or (v_tx_group is not null and (
          l.entry_group_id=v_tx_group
          or l.reversal_of_entry_group_id=v_tx_group
        ))
      );
    if v_source_rows=0 then
      raise exception 'Transaction has no verified AR ledger source; payment is blocked' using errcode='22023';
    end if;

    select coalesce(sum(ap.amount),0),coalesce(sum(coalesce(pl.payment_ledger,0)),0)
      into v_payment_total,v_payment_ledger
    from public.ar_payments ap
    left join lateral (
      select sum(l.credit-l.debit) as payment_ledger
      from public.ledger l
      where l.company_id=ap.company_id and l.ref_id=ap.id and l.account_code='1100'
    ) pl on true
    where ap.company_id=v_company_id and ap.transaction_id=p_transaction_id;

    if abs(v_payment_total-v_payment_ledger)>0.01
       or v_payment_total>coalesce(v_tx_received,0)+0.01 then
      raise exception 'Linked AR payment ledger does not reconcile; payment is blocked' using errcode='22023';
    end if;

    v_initial_received:=coalesce(v_tx_received,0)-v_payment_total;
    if v_initial_received < -0.01 then
      raise exception 'Transaction received amount is inconsistent with linked payments' using errcode='22023';
    end if;
    v_expected_source_ar:=greatest(0,coalesce(v_tx_total,0)-greatest(0,v_initial_received));
    if abs(v_source_ar-v_expected_source_ar)>0.01 then
      raise exception 'Transaction AR source ledger does not match its original receivable; payment is blocked' using errcode='22023';
    end if;

    select coalesce(sum(case when not coalesce(sr.is_voided,false) then sr.total_amount else 0 end),0),coalesce(sum(coalesce(rl.return_ledger,0)),0)
      into v_return_total,v_return_ledger
    from public.sales_returns sr
    left join lateral (
      select sum(l.credit-l.debit) as return_ledger
      from public.ledger l
      where l.company_id=sr.company_id and l.ref_id=sr.id and l.account_code='1100'
    ) rl on true
    where sr.company_id=v_company_id
      and sr.original_transaction_id=p_transaction_id
      and lower(coalesce(sr.refund_method,''))='credit';

    if abs(v_return_total-v_return_ledger)>0.01 then
      raise exception 'Credit sales return ledger does not reconcile; payment is blocked' using errcode='22023';
    end if;

    v_verified_outstanding:=v_source_ar-v_payment_ledger-v_return_ledger;
    if v_verified_outstanding<=0.01 then
      raise exception 'Transaction has no verified outstanding receivable' using errcode='22023';
    end if;
    if p_amount>v_verified_outstanding+0.01 then
      raise exception 'Payment exceeds verified transaction receivable' using errcode='22023';
    end if;

    select coalesce(sum(ap.amount),0) into v_unallocated_payment_total
    from public.ar_payments ap
    where ap.company_id=v_company_id
      and ap.contact_id=p_contact_id
      and ap.transaction_id is null;
    if v_unallocated_payment_total>0.01 then
      raise exception 'Unallocated customer-level AR payments must be reconciled before invoice-level payment' using errcode='22023';
    end if;
  end if;

  if p_transaction_id is null then
    select current_balance,contact_name into v_balance,v_name
    from public.contacts
    where id=p_contact_id
      and company_id=v_company_id
      and lower(contact_type) in ('customer','both')
      and is_deleted=false
    for update;
    if not found then raise exception 'Customer not found'; end if;
  end if;
  if coalesce(v_balance,0)<=0 then raise exception 'Customer has no outstanding balance'; end if;
  if p_amount>v_balance then raise exception 'Payment exceeds customer balance'; end if;

  if lower(coalesce(p_payment_method,'cash'))='bank' then
    if p_bank_account_id is null then raise exception 'Bank account is required'; end if;
    perform 1 from public.bank_accounts
    where id=p_bank_account_id and company_id=v_company_id and is_active=true and is_deleted=false
    for update;
    if not found then raise exception 'Bank account not found or inactive'; end if;
  elsif p_bank_account_id is not null then
    raise exception 'Cash payment cannot include bank account';
  end if;

  insert into public.ar_payments(
    id,company_id,contact_id,transaction_id,payment_date,amount,bank_account_id,
    payment_method,notes,created_at,idempotency_key,request_hash
  ) values (
    v_payment_id,v_company_id,p_contact_id,p_transaction_id,v_date,p_amount,
    p_bank_account_id,lower(coalesce(p_payment_method,'cash')),p_notes,now(),
    p_idempotency_key,v_request_hash
  );

  if p_transaction_id is not null then
    update public.transactions
    set amount_received=coalesce(amount_received,0)+p_amount
    where id=p_transaction_id and company_id=v_company_id;
  end if;

  update public.contacts
  set current_balance=coalesce(current_balance,0)-p_amount
  where id=p_contact_id and company_id=v_company_id;

  if p_bank_account_id is not null then
    update public.bank_accounts
    set current_balance=coalesce(current_balance,0)+p_amount
    where id=p_bank_account_id and company_id=v_company_id;
  end if;

  insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,created_at,bank_account_id)
  values
    (v_company_id,'1001',p_amount,0,v_entry_group,v_payment_id,'AR Payment - '||v_name,now(),p_bank_account_id),
    (v_company_id,'1100',0,p_amount,v_entry_group,v_payment_id,'AR Payment - '||v_name,now(),null);

  return jsonb_build_object(
    'success',true,
    'payment_id',v_payment_id,
    'ledger_entry_group_id',v_entry_group,
    'verified_outstanding_before_payment',case when p_transaction_id is null then null else v_verified_outstanding end,
    'idempotent_replay',false
  );
end;
$function$;

create index if not exists idx_ar_payments_company_transaction
  on public.ar_payments(company_id,transaction_id)
  where transaction_id is not null;
create index if not exists idx_ar_payments_company_unlinked_contact
  on public.ar_payments(company_id,contact_id)
  where transaction_id is null;
create index if not exists idx_sales_returns_company_original_credit
  on public.sales_returns(company_id,original_transaction_id,refund_method,is_voided);

revoke all on function public.rpc_ar_reconciliation_v1(integer,integer) from public,anon;
grant execute on function public.rpc_ar_reconciliation_v1(integer,integer) to authenticated;
revoke all on function public.rpc_record_ar_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text) from public,anon;
grant execute on function public.rpc_record_ar_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text) to authenticated;

-- Refresh PostgREST's schema cache so the newly defined RPC is discoverable immediately.
NOTIFY pgrst, 'reload schema';
