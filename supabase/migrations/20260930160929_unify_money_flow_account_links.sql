
alter table public.transactions
  add column if not exists bank_account_id uuid,
  add column if not exists payment_type text;

alter table public.expenses
  add column if not exists bank_account_id uuid;

alter table public.ledger
  add column if not exists bank_account_id uuid;

do $$
begin
  if not exists (select 1 from pg_constraint where conname='transactions_bank_account_id_fkey') then
    alter table public.transactions
      add constraint transactions_bank_account_id_fkey
      foreign key (bank_account_id) references public.bank_accounts(id);
  end if;
  if not exists (select 1 from pg_constraint where conname='expenses_bank_account_id_fkey') then
    alter table public.expenses
      add constraint expenses_bank_account_id_fkey
      foreign key (bank_account_id) references public.bank_accounts(id);
  end if;
  if not exists (select 1 from pg_constraint where conname='ledger_bank_account_id_fkey') then
    alter table public.ledger
      add constraint ledger_bank_account_id_fkey
      foreign key (bank_account_id) references public.bank_accounts(id);
  end if;
end $$;

create index if not exists idx_transactions_bank_account_id on public.transactions(bank_account_id);
create index if not exists idx_expenses_bank_account_id on public.expenses(bank_account_id);
create index if not exists idx_ledger_bank_account_id on public.ledger(bank_account_id);
create index if not exists idx_ledger_entry_group_id on public.ledger(entry_group_id);
