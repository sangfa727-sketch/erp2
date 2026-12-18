-- Disposable PostgreSQL 17 fixture for ledger guard regression tests.
create table public.companies (id uuid primary key);
insert into public.companies(id) values ('10000000-0000-4000-8000-000000000001');
create table public.chart_of_accounts (
  code text primary key,
  name text not null,
  account_type text
);
create table public.company_chart_of_accounts (
  company_id uuid not null,
  code text not null,
  name text not null,
  account_type text not null,
  is_active boolean not null default true,
  primary key(company_id, code)
);
create table public.ledger (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null,
  account_code text,
  debit numeric default 0,
  credit numeric default 0,
  entry_group_id uuid default gen_random_uuid(),
  ref_id uuid,
  description text,
  created_at timestamptz default now(),
  reversal_of_entry_group_id uuid,
  reversal_reason text,
  bank_account_id uuid,
  foreign key(company_id, account_code)
    references public.company_chart_of_accounts(company_id, code)
);
create table public.grn (
  id uuid primary key,
  company_id uuid not null,
  ledger_entry_group_id uuid,
  grn_no text
);
insert into public.chart_of_accounts(code,name,account_type) values
 ('1001','Cash/Bank','Asset'),
 ('1200','Inventory','Asset'),
 ('2100','Accounts Payable','Liability'),
 ('4000','Revenue','Revenue'),
 ('X003','Global Expense','Liability');
insert into public.company_chart_of_accounts(company_id,code,name,account_type,is_active) values
 ('10000000-0000-4000-8000-000000000001','1001','Cash/Bank','Asset',true),
 ('10000000-0000-4000-8000-000000000001','1200','Inventory','Asset',true),
 ('10000000-0000-4000-8000-000000000001','2100','Accounts Payable','Liability',true),
 ('10000000-0000-4000-8000-000000000001','4000','Revenue','Revenue',true),
 ('10000000-0000-4000-8000-000000000001','X001','Custom Expense','Expense',true),
 ('10000000-0000-4000-8000-000000000001','X002','Inactive Expense','Expense',false),
 ('10000000-0000-4000-8000-000000000001','X003','Mismatched Asset','Asset',true);
insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description)
values
 ('10000000-0000-4000-8000-000000000001','1001',10,0,'e0000000-0000-4000-8000-000000000001','f0000000-0000-4000-8000-000000000001','historic original A'),
 ('10000000-0000-4000-8000-000000000001','1001',10,0,'e0000000-0000-4000-8000-000000000001','f0000000-0000-4000-8000-000000000001','historic original B'),
 ('10000000-0000-4000-8000-000000000001','4000',0,20,'e0000000-0000-4000-8000-000000000001','f0000000-0000-4000-8000-000000000001','historic original revenue');
insert into public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,reversal_of_entry_group_id,reversal_reason)
values
 ('10000000-0000-4000-8000-000000000001','1001',0,10,'f0000000-0000-4000-8000-000000000002','f0000000-0000-4000-8000-000000000001','historic reverse A','e0000000-0000-4000-8000-000000000001','historic fixture reversal'),
 ('10000000-0000-4000-8000-000000000001','1001',0,10,'f0000000-0000-4000-8000-000000000002','f0000000-0000-4000-8000-000000000001','historic reverse B','e0000000-0000-4000-8000-000000000001','historic fixture reversal'),
 ('10000000-0000-4000-8000-000000000001','4000',20,0,'f0000000-0000-4000-8000-000000000002','f0000000-0000-4000-8000-000000000001','historic reverse revenue','e0000000-0000-4000-8000-000000000001','historic fixture reversal');
