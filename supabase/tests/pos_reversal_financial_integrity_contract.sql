-- Static database contract for POS reversal financial integrity.
-- Run after the POS reversal migration in a disposable PostgreSQL/Supabase-compatible database.
do $pos_reversal_contract$
declare
  v_definition text;
  v_reconcile_definition text;
begin
  if to_regprocedure('public.rpc_reverse_pos_sale(uuid,uuid,text)') is null then
    raise exception 'POS REVERSAL: RPC is missing';
  end if;
  v_definition := lower(pg_get_functiondef(
    'public.rpc_reverse_pos_sale(uuid,uuid,text)'::regprocedure
  ));

  if position('v_transaction_bank_id' in v_definition) = 0
     or position('v_payment_type' in v_definition) = 0 then
    raise exception 'POS REVERSAL: payment method and transaction bank identity must be loaded';
  end if;
  if position('reversal_reason,bank_account_id' in v_definition) = 0
     or position('coalesce(l.bank_account_id' in v_definition) = 0 then
    raise exception 'POS REVERSAL: bank account dimension is not preserved on reversal rows';
  end if;
  if position('update public.bank_accounts' in v_definition) = 0
     or position('current_balance=coalesce(current_balance,0)-v_bank_flow.net_amount' in v_definition) = 0 then
    raise exception 'POS REVERSAL: bank balance is not atomically reversed';
  end if;
  if position('for update' in v_definition) = 0
     or position('is_reversed=true' in v_definition) = 0
     or position('admin only reversal' in v_definition) = 0
     or position('fn_has_manual_permission' in v_definition) = 0
     or position('array[''pos'']' in v_definition) = 0
     or position('v_actor_role = ''admin''' in v_definition) = 0
     or position('v_actor_role not in (''admin'',''owner'')' in v_definition) = 0 then
    raise exception 'POS REVERSAL: locking, one-time reversal, Admin POS grant, or Owner authorization contract is missing';
  end if;

  if position('v_original_ledger_rows' in v_definition) = 0
     or position('original pos ledger group is missing' in v_definition) = 0
     or position('original pos ledger group is unbalanced' in v_definition) = 0 then
    raise exception 'POS REVERSAL: source ledger existence and balance must be validated';
  end if;
  if position('v_transaction_item_rows' in v_definition) = 0
     or position('pos sale has no transaction items' in v_definition) = 0
     or position('v_invalid_item_rows' in v_definition) = 0 then
    raise exception 'POS REVERSAL: stock restoration requires valid transaction item rows';
  end if;
  if position('get diagnostics v_reversal_rows = row_count' in v_definition) = 0
     or position('v_reversal_rows<>v_original_ledger_rows' in v_definition) = 0 then
    raise exception 'POS REVERSAL: reversal journal must copy every original ledger row';
  end if;
  if position('pos reversal customer not found in active company' in v_definition) = 0 then
    raise exception 'POS REVERSAL: customer balance update must fail closed when customer is missing';
  end if;
  v_reconcile_definition := lower(pg_get_functiondef(
    'public.rpc_reconcile_company_money_flow()'::regprocedure
  ));
  if position('unbalanced_ledger_groups' in v_reconcile_definition) = 0
     or position('not like ''reversal:%''' in v_reconcile_definition) > 0 then
    raise exception 'POS REVERSAL: reconciliation must count unbalanced reversal journals, not exempt them by description';
  end if;

  if not has_function_privilege('authenticated',
       'public.rpc_reverse_pos_sale(uuid,uuid,text)'::regprocedure,'EXECUTE')
     or has_function_privilege('anon',
       'public.rpc_reverse_pos_sale(uuid,uuid,text)'::regprocedure,'EXECUTE') then
    raise exception 'POS REVERSAL: RPC execution grants are incorrect';
  end if;
end;
$pos_reversal_contract$;
