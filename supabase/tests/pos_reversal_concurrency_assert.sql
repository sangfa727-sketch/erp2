-- Assertions after the CI two-session POS reversal race test.
do $concurrency_assert$
declare
  v_company uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  v_transaction uuid := '10000000-0000-4000-8000-000000000006';
  v_group uuid := '40000000-0000-4000-8000-000000000006';
  v_bank uuid := 'dddddddd-dddd-4ddd-8ddd-ddddddddddde';
begin
  if not (select is_reversed from public.transactions where id=v_transaction and company_id=v_company) then
    raise exception 'CONCURRENCY: original sale was not marked reversed';
  end if;
  if (select current_balance from public.bank_accounts where id=v_bank and company_id=v_company) <> 400 then
    raise exception 'CONCURRENCY: bank balance changed more than once';
  end if;
  if (select stock_qty from public.products where id='20000000-0000-4000-8000-000000000006') <> 6 then
    raise exception 'CONCURRENCY: stock was restored more than once';
  end if;
  if (select count(*) from public.ledger where company_id=v_company and reversal_of_entry_group_id=v_group) <> 2 then
    raise exception 'CONCURRENCY: duplicate reversal journal was written';
  end if;
  if (select coalesce(sum(debit-credit),0) from public.ledger
      where company_id=v_company and reversal_of_entry_group_id=v_group and bank_account_id=v_bank) <> -100 then
    raise exception 'CONCURRENCY: reversal bank journal amount is incorrect';
  end if;
end;
$concurrency_assert$;
