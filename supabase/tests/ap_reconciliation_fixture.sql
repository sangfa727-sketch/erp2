create schema if not exists auth;
create schema if not exists extensions;
create extension if not exists "uuid-ossp" with schema extensions;
create extension if not exists pgcrypto with schema extensions;
do $roles$
begin
  if not exists (select 1 from pg_roles where rolname='anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
end
$roles$;
create or replace function auth.uid() returns uuid language sql stable
as $fn$ select nullif(current_setting('test.user_id',true),'')::uuid $fn$;
create or replace function public.current_company_id() returns uuid language sql stable
as $fn$ select nullif(current_setting('test.company_id',true),'')::uuid $fn$;
create or replace function public.fn_assert_manual_permission(p_required_permissions text[]) returns void
language plpgsql stable as $fn$
declare v_permissions text[] := string_to_array(coalesce(current_setting('test.permissions',true),''),',');
begin
  if auth.uid() is null or public.current_company_id() is null
     or not (p_required_permissions <@ v_permissions) then
    raise exception 'Manual module permission denied' using errcode='42501';
  end if;
end
$fn$;
create table public.contacts(
 id uuid primary key, company_id uuid not null, contact_name text not null,
 contact_type text not null, current_balance numeric not null default 0,
 is_deleted boolean not null default false
);
create table public.purchases(
 id uuid primary key, company_id uuid not null, supplier_id uuid not null,
 po_no text, items_total numeric, grand_total numeric, amount_paid numeric,
 prepaid_amount numeric, transport_fee numeric, is_received boolean,
 ledger_entry_group_id uuid, created_at timestamptz not null default now()
);
create table public.purchase_items(
 id uuid primary key, purchase_id uuid not null, product_id uuid,
 qty numeric, received_qty numeric not null default 0, unit_price numeric
);
create table public.products(
 id uuid primary key, company_id uuid not null, name text, unit text
);
create table public.grn(
 id uuid primary key, company_id uuid not null, purchase_id uuid,
 ledger_entry_group_id uuid, accounting_paid numeric not null default 0, created_at timestamptz not null default now()
);
create table public.damaged_stock_supplier_returns(
 id uuid primary key,
 company_id uuid not null,
 disposition_id uuid not null,
 source_grn_id uuid not null,
 credit_note_amount numeric not null default 0
);
create table public.ledger(
 id bigserial primary key, company_id uuid not null, account_code text not null,
 debit numeric not null default 0, credit numeric not null default 0,
 entry_group_id uuid, reversal_of_entry_group_id uuid, ref_id uuid, description text, created_at timestamptz default now(),
 bank_account_id uuid
);
create table public.ap_payments(
 id uuid primary key, company_id uuid not null, contact_id uuid not null,
 purchase_id uuid, payment_date date, amount numeric not null,
 bank_account_id uuid, payment_method text, notes text, created_at timestamptz,
 idempotency_key text, request_hash text
);
create table public.bank_accounts(
 id uuid primary key, company_id uuid not null, is_active boolean default true,
 is_deleted boolean default false, current_balance numeric default 0
);
grant usage on schema public to authenticated;
grant select on public.purchases,public.purchase_items,public.products,public.grn,public.ledger,public.ap_payments,public.contacts to authenticated;
