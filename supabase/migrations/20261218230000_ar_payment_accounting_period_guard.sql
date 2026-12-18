-- Enforce company-local accounting dates and period locks for AR payment posting.
-- Preserve the existing RPC signature, ACL, and legacy idempotency request-hash semantics.
BEGIN;

DO $preflight$
BEGIN
  IF to_regclass('public.ar_payments') IS NULL
     OR to_regclass('public.companies') IS NULL
     OR to_regclass('public.company_accounting_period_locks') IS NULL
     OR to_regprocedure('public.fn_company_accounting_date(uuid,timestamptz)') IS NULL
     OR to_regprocedure('public.fn_assert_accounting_period_open_date(uuid,date)') IS NULL
     OR to_regprocedure('public.rpc_record_ar_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text)') IS NULL THEN
    RAISE EXCEPTION 'AR payment accounting-period migration prerequisites are missing';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='ar_payments'
      AND column_name IN ('company_id','payment_date')
    GROUP BY table_schema,table_name HAVING count(*)=2
  ) THEN RAISE EXCEPTION 'AR payment source columns are missing'; END IF;
END;
$preflight$;

CREATE OR REPLACE FUNCTION public.fn_guard_ar_payment_period()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.company_id IS DISTINCT FROM OLD.company_id THEN
    RAISE EXCEPTION 'AR payment company cannot be changed' USING ERRCODE = '42501';
  END IF;
  -- payment_date is nullable in Production; explicit NULL must not bypass the period lock.
  PERFORM public.fn_assert_accounting_period_open_date(
    NEW.company_id,
    coalesce(NEW.payment_date, public.fn_company_accounting_date(NEW.company_id, NULL))
  );
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION public.fn_guard_ar_payment_period()
  FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS ar_payments_accounting_period_guard ON public.ar_payments;
CREATE TRIGGER ar_payments_accounting_period_guard
BEFORE INSERT OR UPDATE OF company_id, payment_date ON public.ar_payments
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_ar_payment_period();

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
  v_date date := coalesce(p_payment_date, public.fn_company_accounting_date(v_company_id, NULL));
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

  -- Exact idempotent replay above remains read-only even when its period is now locked.
  -- New payment posting must target an open company-local accounting period.
  perform public.fn_assert_accounting_period_open_date(v_company_id, v_date);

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

NOTIFY pgrst, 'reload schema';
COMMIT;
