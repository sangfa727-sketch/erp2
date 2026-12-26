-- Recover a committed POS sale after a lost response without re-running mutable
-- product/stock validation or any financial side effects.
-- Forward-only: preserve the historical manual-auth migration.

create or replace function public.fn_replay_pos_sale_from_idempotency(
  p_company_id uuid,
  p_request_id uuid,
  p_idempotency_key text,
  p_draft jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_first_request_id uuid;
  v_tx uuid;
  v_group uuid;
  v_customer uuid := nullif(p_draft #>> '{parties,customer_id}', '')::uuid;
  v_type text := lower(coalesce(p_draft #>> '{payment,payment_type}', 'cash'));
  v_bank uuid := nullif(p_draft #>> '{payment,bank_account_id}', '')::uuid;
  v_total numeric(18,2) := nullif(p_draft #>> '{totals,grand_total}', '')::numeric(18,2);
  v_paid numeric(18,2) := nullif(p_draft #>> '{totals,amount_paid}', '')::numeric(18,2);
  v_audit_count integer;
  v_audit jsonb;
  v_transaction public.transactions%rowtype;
  v_item_count integer;
  v_ledger_count integer;
  v_debits numeric(18,2);
  v_credits numeric(18,2);
  v_cash_debit numeric(18,2);
  v_ar_debit numeric(18,2);
  v_revenue_credit numeric(18,2);
  v_cogs_debit numeric(18,2);
  v_inventory_credit numeric(18,2);
  v_cogs numeric(18,2);
  v_items_cogs numeric(18,2);
begin
  select ik.first_request_id
    into v_first_request_id
  from public.idempotency_keys ik
  where ik.company_id = p_company_id
    and ik.scope = 'POS_SALE_POST'
    and ik.key = p_idempotency_key
  for update;

  if not found then
    return null;
  end if;

  if v_first_request_id is distinct from p_request_id then
    raise exception 'POS idempotency key is already bound to another request'
      using errcode = '22023';
  end if;

  if jsonb_typeof(p_draft->'lines') is distinct from 'array' then
    raise exception 'POS idempotency replay payload lines must be an array'
      using errcode = '22023';
  end if;
  if jsonb_array_length(p_draft->'lines') = 0
     or v_total is null or v_paid is null
     or v_total <= 0 or v_paid < 0 or v_paid > v_total then
    raise exception 'POS idempotency replay payload is invalid'
      using errcode = '22023';
  end if;

  select count(*) into v_audit_count
  from public.audit_events a
  where a.company_id = p_company_id
    and a.request_id = p_request_id
    and a.event_name = 'POS_SALE_POSTED';

  if v_audit_count <> 1 then
    raise exception 'POS idempotency replay has no unique committed posting evidence'
      using errcode = '40001';
  end if;

  select a.payload_json into v_audit
  from public.audit_events a
  where a.company_id = p_company_id
    and a.request_id = p_request_id
    and a.event_name = 'POS_SALE_POSTED'
  order by a.created_at, a.id
  limit 1;

  v_tx := nullif(v_audit->>'transaction_id', '')::uuid;
  v_group := nullif(v_audit->>'entry_group_id', '')::uuid;

  if v_tx is null or v_group is null then
    raise exception 'POS idempotency replay has no unique committed posting evidence'
      using errcode = '40001';
  end if;

  select t.* into v_transaction
  from public.transactions t
  where t.id = v_tx and t.company_id = p_company_id
  for key share;

  if not found
     or v_transaction.is_posted is distinct from true
     or v_transaction.is_reversed is distinct from false
     or v_transaction.customer_id is distinct from v_customer
     or v_transaction.total_amount is distinct from v_total
     or v_transaction.amount_received is distinct from v_paid
     or lower(coalesce(v_transaction.payment_type, '')) is distinct from v_type
     or v_transaction.bank_account_id is distinct from v_bank
     or v_transaction.ledger_entry_group_id is distinct from v_group then
    raise exception 'POS idempotency replay transaction evidence does not match the request'
      using errcode = '40001';
  end if;

  if v_customer is not null and not exists (
    select 1 from public.contacts c
    where c.id = v_customer and c.company_id = p_company_id
  ) then
    raise exception 'POS replay customer ownership does not match'
      using errcode = '42501';
  end if;

  -- Product ownership is checked, but current active/deleted state and current
  -- selling price are deliberately irrelevant to replaying an already-posted sale.
  if exists (
    select 1
    from jsonb_array_elements(p_draft->'lines') x
    left join public.products p
      on p.id = nullif(x->>'product_id', '')::uuid
     and p.company_id = p_company_id
    where p.id is null
  ) then
    raise exception 'POS replay references a missing or cross-company product'
      using errcode = '42501';
  end if;

  if exists (
    with requested as (
      select (x->>'product_id')::uuid as product_id,
             (x->>'qty')::numeric(18,2) as quantity,
             (x->>'unit_price')::numeric(18,2) as unit_price
      from jsonb_array_elements(p_draft->'lines') x
    ),
    actual as (
      select ti.product_id, ti.quantity, ti.unit_price
      from public.transaction_items ti
      where ti.transaction_id = v_tx
    ),
    difference as (
      (select * from requested except all select * from actual)
      union all
      (select * from actual except all select * from requested)
    )
    select 1 from difference
  ) then
    raise exception 'POS idempotency replay sale lines do not match the original transaction'
      using errcode = '22023';
  end if;

  select count(*) into v_item_count
  from public.transaction_items ti where ti.transaction_id = v_tx;
  if v_item_count <> jsonb_array_length(p_draft->'lines') then
    raise exception 'POS idempotency replay sale line count does not match'
      using errcode = '22023';
  end if;

  if v_bank is not null and not exists (
    select 1 from public.bank_accounts b
    where b.id = v_bank and b.company_id = p_company_id
  ) then
    raise exception 'POS replay bank account ownership does not match'
      using errcode = '42501';
  end if;

  v_cogs := nullif(v_audit->>'cogs', '')::numeric(18,2);
  select coalesce(sum(ti.quantity * coalesce(ti.cost_at_sale, 0)), 0)::numeric(18,2)
    into v_items_cogs
  from public.transaction_items ti
  where ti.transaction_id = v_tx;

  if v_items_cogs is distinct from v_cogs then
    raise exception 'POS idempotency replay COGS snapshot does not match ledger evidence'
      using errcode = '40001';
  end if;

  if v_cogs is null
     or nullif(v_audit->>'grand_total', '')::numeric(18,2) is distinct from v_total
     or nullif(v_audit->>'amount_paid', '')::numeric(18,2) is distinct from v_paid
     or nullif(v_audit->>'ar', '')::numeric(18,2) is distinct from (v_total - v_paid) then
    raise exception 'POS idempotency replay audit totals do not match'
      using errcode = '40001';
  end if;

  select count(*),
         coalesce(sum(l.debit), 0),
         coalesce(sum(l.credit), 0),
         coalesce(sum(l.debit - l.credit) filter (where l.account_code = '1001'), 0),
         coalesce(sum(l.debit) filter (where l.account_code = '1100'), 0),
         coalesce(sum(l.credit) filter (where l.account_code = '4000'), 0),
         coalesce(sum(l.debit) filter (where l.account_code = '5000'), 0),
         coalesce(sum(l.credit) filter (where l.account_code = '1200'), 0)
    into v_ledger_count, v_debits, v_credits, v_cash_debit, v_ar_debit,
         v_revenue_credit, v_cogs_debit, v_inventory_credit
  from public.ledger l
  where l.company_id = p_company_id
    and l.entry_group_id = v_group
    and l.ref_id = v_tx;

  if v_bank is not null and v_paid > 0 and not exists (
    select 1 from public.ledger l
    where l.company_id = p_company_id
      and l.entry_group_id = v_group
      and l.ref_id = v_tx
      and l.account_code = '1001'
      and l.bank_account_id = v_bank
      and l.debit = v_paid
      and l.credit = 0
      and l.description in (
        'POS Bank Reclassification - bank receipt',
        'POS Split Reclassification - bank receipt'
      )
  ) then
    raise exception 'POS idempotency replay bank reclassification evidence is missing'
      using errcode = '40001';
  end if;

  if v_ledger_count < 5
     or v_debits is distinct from v_credits
     or v_cash_debit is distinct from v_paid
     or v_ar_debit is distinct from (v_total - v_paid)
     or v_revenue_credit is distinct from v_total
     or v_cogs_debit is distinct from v_cogs
     or v_inventory_credit is distinct from v_cogs then
    raise exception 'POS idempotency replay ledger evidence is incomplete or unbalanced'
      using errcode = '40001';
  end if;

  return jsonb_build_object(
    'status', 'POSTED',
    'request_id', p_request_id,
    'transaction_id', v_tx,
    'entry_group_id', v_group,
    'grand_total', v_total,
    'amount_paid', v_paid,
    'ar', v_total - v_paid,
    'cogs', v_cogs,
    'replayed', true
  );
end
$function$;

revoke all on function public.fn_replay_pos_sale_from_idempotency(uuid, uuid, text, jsonb)
  from public, anon, authenticated, service_role;

create or replace function public.rpc_post_pos_sale_from_draft_v2(
  p_request_id uuid,
  p_idempotency_key text,
  p_draft jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_company uuid := public.current_company_id();
  v_profile_id uuid;
  v_draft jsonb := p_draft;
  v_allow_price_edit boolean := false;
  v_line jsonb;
  v_line_product uuid;
  v_line_qty numeric(18,2);
  v_line_price numeric(18,2);
  v_product_price numeric(18,2);
  v_line_total numeric(18,2) := 0;
  v_result jsonb;
  v_replay jsonb;
  v_tx uuid;
  v_bank uuid;
  v_type text := lower(coalesce(p_draft #>> '{payment,payment_type}', 'cash'));
  v_paid numeric := coalesce(nullif(p_draft #>> '{totals,amount_paid}', '')::numeric, 0);
  v_total numeric := coalesce(nullif(p_draft #>> '{totals,grand_total}', '')::numeric, 0);
  v_customer uuid := nullif(p_draft #>> '{parties,customer_id}', '')::uuid;
  v_existing_type text;
  v_existing_bank uuid;
begin
  perform public.fn_assert_manual_permission(array['pos']);
  if v_company is null then raise exception 'No company context'; end if;

  select p.id into v_profile_id
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and p.company_id = v_company
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
  order by p.created_at nulls last, p.id
  limit 1;
  if v_profile_id is null then
    raise exception 'Active staff profile not found' using errcode = '42501';
  end if;

  if p_request_id is null or p_idempotency_key is null or length(p_idempotency_key) < 8 then
    raise exception 'Missing/invalid POS request identity';
  end if;
  if jsonb_typeof(p_draft) is distinct from 'object' then
    raise exception 'POS draft must be an object';
  end if;
  if jsonb_typeof(p_draft->'lines') is distinct from 'array' then
    raise exception 'Draft.lines must be an array';
  end if;
  if jsonb_array_length(p_draft->'lines') = 0 then
    raise exception 'Draft must contain at least one sale line';
  end if;

  -- Serialize requests for the same company/key before looking for a committed
  -- idempotency claim. This closes the race where a retry validates a changed
  -- current product price while the first request is still committing.
  perform pg_advisory_xact_lock(hashtextextended(v_company::text || ':POS_SALE_POST:' || p_idempotency_key, 0));

  v_replay := public.fn_replay_pos_sale_from_idempotency(
    v_company, p_request_id, p_idempotency_key, p_draft
  );
  if v_replay is not null then
    return v_replay;
  end if;

  v_draft := jsonb_set(
    jsonb_set(coalesce(v_draft, '{}'::jsonb), '{parties}', coalesce(v_draft->'parties', '{}'::jsonb), true),
    '{parties,staff_profile_id}',
    to_jsonb(v_profile_id::text),
    true
  );

  select coalesce(c.allow_price_edit, false) into v_allow_price_edit
  from public.companies c where c.id = v_company;

  for v_line in select * from jsonb_array_elements(v_draft->'lines')
  loop
    v_line_product := nullif(v_line->>'product_id', '')::uuid;
    v_line_qty := coalesce(nullif(v_line->>'qty', '')::numeric(18,2), 0);
    v_line_price := coalesce(nullif(v_line->>'unit_price', '')::numeric(18,2), 0);
    if v_line_product is null or v_line_qty <= 0 or v_line_price < 0 then
      raise exception 'Invalid sale line';
    end if;

    select p.selling_price into v_product_price
    from public.products p
    where p.id = v_line_product
      and p.company_id = v_company
      and coalesce(p.is_deleted, false) = false;
    if not found then
      raise exception 'Product not found in current company';
    end if;
    if not v_allow_price_edit and abs(v_line_price - v_product_price) > 0.01 then
      raise exception 'Price override is not allowed for this company';
    end if;

    v_line_total := v_line_total + (v_line_qty * v_line_price);
  end loop;

  if abs(v_line_total - v_total) > 0.05 then
    raise exception 'Draft line total does not match grand_total';
  end if;

  if v_customer is not null then
    perform 1
    from public.contacts c
    where c.id = v_customer
      and c.company_id = v_company
      and lower(coalesce(c.contact_type, '')) in ('customer', 'both')
      and coalesce(c.is_deleted, false) = false
    for update;
    if not found then
      raise exception 'Customer not found in current company';
    end if;
  end if;
  if v_type not in ('cash', 'bank', 'credit', 'split') then
    raise exception 'payment_type must be cash, bank, credit or split';
  end if;
  if v_total <= 0 or v_paid < 0 or v_paid > v_total then
    raise exception 'Invalid payment amount';
  end if;
  if v_type in ('cash', 'bank') and v_paid <> v_total then
    raise exception 'Cash and bank sales must be paid in full; use split or credit for outstanding balances';
  end if;
  if v_type in ('credit', 'split') and v_customer is null then
    raise exception 'Customer is required for credit or split sale';
  end if;
  if v_type = 'credit' and v_paid <> 0 then
    raise exception 'Credit sale must have amount_paid = 0';
  end if;
  if v_type = 'split' and (v_paid <= 0 or v_paid >= v_total) then
    raise exception 'Split sale requires partial payment between zero and grand_total';
  end if;

  if v_type = 'bank' or (v_type = 'split' and nullif(p_draft #>> '{payment,bank_account_id}', '') is not null) then
    v_bank := nullif(p_draft #>> '{payment,bank_account_id}', '')::uuid;
    if v_bank is null then raise exception 'Bank account is required'; end if;
    perform 1 from public.bank_accounts
      where id = v_bank and company_id = v_company and is_active = true and is_deleted = false
      for update;
    if not found then raise exception 'Bank account not found or inactive'; end if;
  end if;

  v_result := public.rpc_post_pos_sale_from_draft(p_request_id, p_idempotency_key, v_draft);
  if coalesce(v_result->>'status', '') = 'DUPLICATE' then
    v_replay := public.fn_replay_pos_sale_from_idempotency(
      v_company, p_request_id, p_idempotency_key, p_draft
    );
    if v_replay is null then
      raise exception 'POS duplicate could not be reconciled to a committed sale'
        using errcode = '40001';
    end if;
    return v_replay;
  end if;
  if coalesce(v_result->>'status', '') <> 'POSTED' then return v_result; end if;
  v_tx := (v_result->>'transaction_id')::uuid;

  select payment_type, bank_account_id into v_existing_type, v_existing_bank
  from public.transactions where id = v_tx and company_id = v_company for update;
  if not found then raise exception 'Posted transaction not found in current company'; end if;

  if v_type = 'bank' then
    update public.transactions set bank_account_id = v_bank, payment_type = 'bank'
    where id = v_tx and company_id = v_company;
    if v_existing_type is distinct from 'bank' or v_existing_bank is distinct from v_bank then
      insert into public.ledger(
        company_id, account_code, debit, credit, entry_group_id, ref_id, bank_account_id, description
      ) values
        (v_company, '1001', 0, v_paid, (v_result->>'entry_group_id')::uuid, v_tx, null,
          'POS Bank Reclassification - reverse cash'),
        (v_company, '1001', v_paid, 0, (v_result->>'entry_group_id')::uuid, v_tx, v_bank,
          'POS Bank Reclassification - bank receipt');
      update public.bank_accounts set current_balance = coalesce(current_balance, 0) + v_paid
      where id = v_bank and company_id = v_company;
    end if;
  elsif v_type = 'split' then
    update public.transactions set bank_account_id = v_bank, payment_type = 'split'
    where id = v_tx and company_id = v_company;
    if v_bank is not null and (v_existing_type is distinct from 'split' or v_existing_bank is distinct from v_bank) then
      insert into public.ledger(
        company_id, account_code, debit, credit, entry_group_id, ref_id, bank_account_id, description
      ) values
        (v_company, '1001', 0, v_paid, (v_result->>'entry_group_id')::uuid, v_tx, null,
          'POS Split Reclassification - reverse cash'),
        (v_company, '1001', v_paid, 0, (v_result->>'entry_group_id')::uuid, v_tx, v_bank,
          'POS Split Reclassification - bank receipt');
      update public.bank_accounts set current_balance = coalesce(current_balance, 0) + v_paid
      where id = v_bank and company_id = v_company;
    end if;
  elsif v_type = 'credit' then
    update public.transactions set payment_type = 'credit', bank_account_id = null
    where id = v_tx and company_id = v_company;
  else
    update public.transactions set payment_type = 'cash', bank_account_id = null
    where id = v_tx and company_id = v_company;
  end if;

  return v_result;
end
$function$;

revoke all on function public.rpc_post_pos_sale_from_draft_v2(uuid, text, jsonb)
  from public, anon, service_role;
grant execute on function public.rpc_post_pos_sale_from_draft_v2(uuid, text, jsonb)
  to authenticated;
