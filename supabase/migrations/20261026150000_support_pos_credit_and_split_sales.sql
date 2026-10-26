-- Support credit and split POS sales without replacing the canonical sale-posting RPC.
-- The underlying RPC continues to own idempotency, stock, customer AR and double-entry ledger posting.
create or replace function public.rpc_post_pos_sale_from_draft_v2(
  p_request_id uuid,
  p_idempotency_key text,
  p_draft jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_company uuid := public.current_company_id();
  v_result jsonb;
  v_tx uuid;
  v_bank uuid;
  v_type text := lower(coalesce(p_draft #>> '{payment,payment_type}', 'cash'));
  v_paid numeric := coalesce(nullif(p_draft #>> '{totals,amount_paid}', '')::numeric, 0);
  v_total numeric := coalesce(nullif(p_draft #>> '{totals,grand_total}', '')::numeric, 0);
  v_customer uuid := nullif(p_draft #>> '{parties,customer_id}', '')::uuid;
  v_existing_type text;
  v_existing_bank uuid;
begin
  if v_company is null then raise exception 'No company context'; end if;
  if v_type not in ('cash', 'bank', 'credit', 'split') then
    raise exception 'payment_type must be cash, bank, credit or split';
  end if;
  if v_total < 0 or v_paid < 0 or v_paid > v_total then
    raise exception 'Invalid payment amount';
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

  -- A bank account is required for full bank sales. For split sales it is optional:
  -- when supplied, the paid portion is posted to that bank account; otherwise it is cash.
  if v_type = 'bank' or (v_type = 'split' and nullif(p_draft #>> '{payment,bank_account_id}', '') is not null) then
    v_bank := nullif(p_draft #>> '{payment,bank_account_id}', '')::uuid;
    if v_bank is null then raise exception 'Bank account is required'; end if;
    perform 1 from public.bank_accounts
      where id = v_bank and company_id = v_company and is_active = true and is_deleted = false
      for update;
    if not found then raise exception 'Bank account not found or inactive'; end if;
  end if;

  v_result := public.rpc_post_pos_sale_from_draft(p_request_id, p_idempotency_key, p_draft);
  if coalesce(v_result->>'status', '') <> 'POSTED' then return v_result; end if;
  v_tx := (v_result->>'transaction_id')::uuid;

  -- Lock the posted transaction and only adjust bank balance on the first transition.
  -- The canonical RPC may return the same POSTED transaction for an idempotent retry.
  select payment_type, bank_account_id into v_existing_type, v_existing_bank
    from public.transactions where id = v_tx and company_id = v_company for update;
  if not found then raise exception 'Posted transaction not found in current company'; end if;

  if v_type = 'bank' then
    update public.transactions set bank_account_id = v_bank, payment_type = 'bank'
      where id = v_tx and company_id = v_company;
    if v_existing_type is distinct from 'bank' or v_existing_bank is distinct from v_bank then
    update public.ledger set bank_account_id = v_bank
      where company_id = v_company and ref_id = v_tx and account_code = '1001' and debit > 0;
    update public.bank_accounts set current_balance = coalesce(current_balance, 0) + v_paid
      where id = v_bank and company_id = v_company;
    end if;
  elsif v_type = 'split' then
    update public.transactions set bank_account_id = v_bank, payment_type = 'split'
      where id = v_tx and company_id = v_company;
    if v_bank is not null and (v_existing_type is distinct from 'split' or v_existing_bank is distinct from v_bank) then
      update public.ledger set bank_account_id = v_bank
        where company_id = v_company and ref_id = v_tx and account_code = '1001' and debit > 0;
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

revoke execute on function public.rpc_post_pos_sale_from_draft_v2(uuid, text, jsonb) from public;
grant execute on function public.rpc_post_pos_sale_from_draft_v2(uuid, text, jsonb) to authenticated;
