-- Read-only, tenant-scoped AR transaction source lineage.
-- This migration is CI-tested only; it is not applied to Production by this PR.

create or replace function public.rpc_ar_transaction_source_detail_v1(p_transaction_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_tx record;
  v_customer record;
  v_source_rows integer := 0;
  v_source_ar numeric := 0;
  v_expected_source_ar numeric := 0;
  v_payment_rows integer := 0;
  v_payment_total numeric := 0;
  v_payment_ledger numeric := 0;
  v_return_rows integer := 0;
  v_credit_return_total numeric := 0;
  v_return_ledger numeric := 0;
  v_unallocated numeric := 0;
  v_status text := 'verified';
  v_source_ledger jsonb := '[]'::jsonb;
  v_payments jsonb := '[]'::jsonb;
  v_returns jsonb := '[]'::jsonb;
  v_customer_reconciliation jsonb := null;
  v_reconciliation jsonb;
  v_outstanding numeric := 0;
begin
  perform public.fn_assert_manual_permission(array['ar']);
  if v_company_id is null or p_transaction_id is null then
    raise exception 'Transaction and active company are required' using errcode='42501';
  end if;

  select t.id,t.company_id,t.trans_no,t.created_at,t.customer_id,t.total_amount,
         t.amount_received,t.ledger_entry_group_id,t.is_posted,t.is_reversed
    into v_tx
  from public.transactions t
  where t.id=p_transaction_id and t.company_id=v_company_id;

  if not found or not coalesce(v_tx.is_posted,false) or coalesce(v_tx.is_reversed,false) then
    raise exception 'AR transaction source is unavailable' using errcode='P0002';
  end if;

  select c.id,c.contact_name,c.contact_type,c.current_balance,c.is_deleted
    into v_customer
  from public.contacts c
  where c.id=v_tx.customer_id and c.company_id=v_company_id;

  select count(*)::integer,coalesce(sum(l.debit-l.credit),0)
    into v_source_rows,v_source_ar
  from public.ledger l
  where l.company_id=v_company_id and l.account_code='1100'
    and (l.ref_id=v_tx.id or
      (v_tx.ledger_entry_group_id is not null and
       (l.entry_group_id=v_tx.ledger_entry_group_id or l.reversal_of_entry_group_id=v_tx.ledger_entry_group_id)));

  select count(*)::integer,coalesce(sum(ap.amount),0),
         coalesce(sum(coalesce(pl.payment_ledger,0)),0)
    into v_payment_rows,v_payment_total,v_payment_ledger
  from public.ar_payments ap
  left join lateral (
    select sum(l.credit-l.debit) as payment_ledger
    from public.ledger l
    where l.company_id=v_company_id and l.ref_id=ap.id and l.account_code='1100'
  ) pl on true
  where ap.company_id=v_company_id and ap.transaction_id=v_tx.id;

  -- amount_received is cumulative; subtract only the payment rows linked to this sale
  -- to derive the original sale-time receipt before comparing the source AR journal.
  v_expected_source_ar := greatest(0,coalesce(v_tx.total_amount,0)
    - greatest(0,coalesce(v_tx.amount_received,0)-v_payment_total));

  select count(*)::integer,
         coalesce(sum(case when not coalesce(sr.is_voided,false) then sr.total_amount else 0 end),0),
         coalesce(sum(coalesce(rl.return_ledger,0)),0)
    into v_return_rows,v_credit_return_total,v_return_ledger
  from public.sales_returns sr
  left join lateral (
    select sum(l.credit-l.debit) as return_ledger
    from public.ledger l
    where l.company_id=v_company_id and l.ref_id=sr.id and l.account_code='1100'
  ) rl on true
  where sr.company_id=v_company_id and sr.original_transaction_id=v_tx.id
    and lower(coalesce(sr.refund_method,''))='credit';

  select coalesce(sum(ap.amount),0) into v_unallocated
  from public.ar_payments ap
  where ap.company_id=v_company_id and ap.contact_id=v_tx.customer_id and ap.transaction_id is null;

  if v_tx.customer_id is not null then
    v_reconciliation := public.rpc_ar_reconciliation_v1(1,0);
    select item into v_customer_reconciliation
    from jsonb_array_elements(coalesce(v_reconciliation->'customer_reconciliation','[]'::jsonb)) item
    where item->>'customer_id'=v_tx.customer_id::text;
  end if;

  v_outstanding := v_source_ar-v_payment_ledger-v_return_ledger;

  if v_tx.customer_id is null then v_status := 'unassigned_customer';
  elsif v_customer.id is null then v_status := 'missing_customer';
  elsif coalesce(v_customer.is_deleted,false) then v_status := 'deleted_customer';
  elsif lower(coalesce(v_customer.contact_type,'')) not in ('customer','both') then v_status := 'invalid_customer_type';
  elsif v_source_rows=0 and v_expected_source_ar>0.01 then v_status := 'missing_source_ledger';
  elsif abs(v_source_ar-v_expected_source_ar)>0.01 then v_status := 'source_ledger_mismatch';
  elsif v_payment_rows>0 and (abs(v_payment_total-v_payment_ledger)>0.01
      or v_payment_total>coalesce(v_tx.amount_received,0)+0.01) then v_status := 'payment_ledger_mismatch';
  elsif v_return_rows>0 and abs(v_credit_return_total-v_return_ledger)>0.01 then v_status := 'return_ledger_mismatch';
  elsif v_outstanding < -0.01 then v_status := 'negative_receivable_review';
  elsif v_unallocated>0.01 then v_status := 'unallocated_customer_payment';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id',l.id,'account_code',l.account_code,'debit',l.debit,'credit',l.credit,
    'entry_group_id',l.entry_group_id,'reversal_of_entry_group_id',l.reversal_of_entry_group_id,
    'ref_id',l.ref_id,'description',l.description,'created_at',l.created_at
  ) order by l.created_at,l.id),'[]'::jsonb)
  into v_source_ledger
  from public.ledger l
  where l.company_id=v_company_id and (
    l.ref_id=v_tx.id or (v_tx.ledger_entry_group_id is not null and
      (l.entry_group_id=v_tx.ledger_entry_group_id or l.reversal_of_entry_group_id=v_tx.ledger_entry_group_id)));

  select coalesce(jsonb_agg(jsonb_build_object(
    'id',ap.id,'payment_date',ap.payment_date,'amount',ap.amount,'payment_method',ap.payment_method,
    'bank_account_id',ap.bank_account_id,'notes',ap.notes,'created_at',ap.created_at,
    'ledger',coalesce(pl.lines,'[]'::jsonb),
    'ledger_ar_total',coalesce(pl.ar_total,0)
  ) order by ap.created_at,ap.id),'[]'::jsonb)
  into v_payments
  from public.ar_payments ap
  left join lateral (
    select coalesce(jsonb_agg(jsonb_build_object(
      'id',l.id,'account_code',l.account_code,'debit',l.debit,'credit',l.credit,
      'entry_group_id',l.entry_group_id,'description',l.description,'created_at',l.created_at
    ) order by l.created_at,l.id),'[]'::jsonb) as lines,
    coalesce(sum(case when l.account_code='1100' then l.credit-l.debit else 0 end),0) as ar_total
    from public.ledger l where l.company_id=v_company_id and l.ref_id=ap.id
  ) pl on true
  where ap.company_id=v_company_id and ap.transaction_id=v_tx.id;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id',sr.id,'refund_method',sr.refund_method,'total_amount',sr.total_amount,
    'is_voided',sr.is_voided,'created_at',sr.created_at,
    'ledger_entry_group_id',sr.ledger_entry_group_id,
    'ledger',coalesce(rl.lines,'[]'::jsonb),
    'ledger_ar_total',coalesce(rl.ar_total,0)
  ) order by sr.created_at,sr.id),'[]'::jsonb)
  into v_returns
  from public.sales_returns sr
  left join lateral (
    select coalesce(jsonb_agg(jsonb_build_object(
      'id',l.id,'account_code',l.account_code,'debit',l.debit,'credit',l.credit,
      'entry_group_id',l.entry_group_id,'reversal_of_entry_group_id',l.reversal_of_entry_group_id,
      'description',l.description,'created_at',l.created_at
    ) order by l.created_at,l.id),'[]'::jsonb) as lines,
    coalesce(sum(case when l.account_code='1100' then l.credit-l.debit else 0 end),0) as ar_total
    from public.ledger l where l.company_id=v_company_id and
      (l.ref_id=sr.id or (sr.ledger_entry_group_id is not null and
       (l.entry_group_id=sr.ledger_entry_group_id or l.reversal_of_entry_group_id=sr.ledger_entry_group_id)))
  ) rl on true
  where sr.company_id=v_company_id and sr.original_transaction_id=v_tx.id;

  return jsonb_build_object(
    'transaction',jsonb_build_object(
      'id',v_tx.id,'trans_no',v_tx.trans_no,'created_at',v_tx.created_at,
      'customer_id',v_tx.customer_id,'customer_name',v_customer.contact_name,
      'customer_current_balance',v_customer.current_balance,'total_amount',v_tx.total_amount,'amount_received',v_tx.amount_received,
      'ledger_entry_group_id',v_tx.ledger_entry_group_id
    ),
    'integrity',jsonb_build_object(
      'status',v_status,'source_ledger_rows',v_source_rows,'source_ledger_ar',v_source_ar,
      'expected_source_ar',v_expected_source_ar,'payment_total',v_payment_total,
      'payment_ledger_ar',v_payment_ledger,'credit_return_total',v_credit_return_total,
      'credit_return_ledger_ar',v_return_ledger,'unallocated_customer_payment',v_unallocated,
      'verified_outstanding',v_outstanding
    ),
    'source_ledger',v_source_ledger,'payments',v_payments,'returns',v_returns,
    'customer_reconciliation',v_customer_reconciliation
  );
end
$function$;

revoke all on function public.rpc_ar_transaction_source_detail_v1(uuid) from public,anon,service_role;
grant execute on function public.rpc_ar_transaction_source_detail_v1(uuid) to authenticated;
notify pgrst,'reload schema';
