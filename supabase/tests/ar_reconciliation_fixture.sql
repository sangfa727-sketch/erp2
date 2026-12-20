create schema if not exists auth;
create schema if not exists extensions;
create extension if not exists "uuid-ossp" with schema extensions;
create extension if not exists pgcrypto with schema extensions;

do $roles$
begin
  if not exists (select 1 from pg_roles where rolname='anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname='service_role') then create role service_role nologin; end if;
end
$roles$;

create or replace function auth.uid()
returns uuid language sql stable
as $fn$ select nullif(current_setting('test.user_id',true),'')::uuid $fn$;

create or replace function public.current_company_id()
returns uuid language sql stable
as $fn$ select nullif(current_setting('test.company_id',true),'')::uuid $fn$;

create or replace function public.fn_assert_manual_permission(p_required_permissions text[])
returns void language plpgsql stable as $fn$
declare
  v_permissions text[] := string_to_array(coalesce(current_setting('test.permissions',true),''),',');
begin
  if auth.uid() is null or public.current_company_id() is null
     or not (p_required_permissions <@ v_permissions) then
    raise exception 'Manual module permission denied' using errcode='42501';
  end if;
end
$fn$;

create table public.contacts(
  id uuid primary key,
  company_id uuid not null,
  contact_name text not null,
  contact_type text not null,
  current_balance numeric not null default 0,
  is_deleted boolean not null default false
);

create table public.transactions(
  id uuid primary key,
  company_id uuid not null,
  customer_id uuid,
  trans_no text,
  total_amount numeric not null,
  amount_received numeric not null default 0,
  is_posted boolean not null default true,
  is_reversed boolean not null default false,
  ledger_entry_group_id uuid,
  created_at timestamptz not null default now()
);

create table public.ledger(
  id bigserial primary key,
  company_id uuid not null,
  account_code text not null,
  debit numeric not null default 0,
  credit numeric not null default 0,
  entry_group_id uuid,
  reversal_of_entry_group_id uuid,
  ref_id uuid,
  description text,
  created_at timestamptz default now(),
  bank_account_id uuid
);

create table public.ar_payments(
  id uuid primary key,
  company_id uuid not null,
  contact_id uuid not null,
  transaction_id uuid,
  payment_date date,
  amount numeric not null,
  bank_account_id uuid,
  payment_method text,
  notes text,
  created_at timestamptz,
  idempotency_key text,
  request_hash text
);

create table public.sales_returns(
  id uuid primary key,
  company_id uuid not null,
  original_transaction_id uuid not null,
  customer_id uuid,
  refund_method text not null,
  total_amount numeric not null,
  is_voided boolean not null default false,
  ledger_entry_group_id uuid,
  created_at timestamptz not null default now()
);

create table public.bank_accounts(
  id uuid primary key,
  company_id uuid not null,
  is_active boolean not null default true,
  is_deleted boolean not null default false,
  current_balance numeric not null default 0
);

grant usage on schema public to authenticated;
grant select on public.transactions,public.ledger,public.ar_payments,public.sales_returns,public.contacts,public.bank_accounts to authenticated;
