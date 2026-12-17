-- Isolated fixture for manual bank/expense audit trigger tests.
DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN BYPASSRLS; END IF;
END;
$roles$;

-- Match Supabase's trusted service role semantics even when the role pre-exists.
ALTER ROLE service_role BYPASSRLS;

CREATE SCHEMA IF NOT EXISTS auth;
CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE
AS $fn$
  SELECT nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
$fn$;

CREATE TABLE public.profiles (
  id uuid PRIMARY KEY,
  auth_user_id text NOT NULL,
  company_id uuid NOT NULL,
  is_active boolean NOT NULL DEFAULT true,
  is_deleted boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE OR REPLACE FUNCTION public.current_company_id()
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $fn$
  SELECT p.company_id FROM public.profiles p
  WHERE p.auth_user_id = auth.uid()::text
    AND p.is_active AND NOT p.is_deleted
  ORDER BY p.created_at, p.id LIMIT 1
$fn$;

CREATE TABLE public.audit_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL,
  user_id uuid,
  request_id uuid,
  event_name text NOT NULL,
  payload_json jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.audit_events ENABLE ROW LEVEL SECURITY;
CREATE POLICY audit_events_company_read ON public.audit_events
  FOR SELECT TO authenticated USING (company_id = public.current_company_id());
GRANT SELECT ON public.audit_events TO authenticated, service_role;

CREATE TABLE public.bank_accounts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid,
  account_name text NOT NULL,
  account_number text,
  opening_balance numeric(18,2) NOT NULL DEFAULT 0,
  current_balance numeric(18,2) NOT NULL DEFAULT 0,
  account_type_id uuid,
  is_active boolean NOT NULL DEFAULT true,
  is_deleted boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.bank_accounts ENABLE ROW LEVEL SECURITY;
CREATE POLICY bank_accounts_company_all ON public.bank_accounts
  FOR ALL TO authenticated
  USING (company_id = public.current_company_id())
  WITH CHECK (company_id = public.current_company_id());
GRANT SELECT ON public.bank_accounts TO authenticated;
GRANT INSERT (id,company_id,account_name,account_number,opening_balance,current_balance,account_type_id,is_active,is_deleted)
  ON public.bank_accounts TO authenticated;
GRANT UPDATE (account_name,account_number,account_type_id,is_active,is_deleted)
  ON public.bank_accounts TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.bank_accounts TO service_role;

CREATE TABLE public.expenses (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL,
  expense_date date NOT NULL DEFAULT current_date,
  category text NOT NULL,
  description text,
  amount numeric(18,2) NOT NULL,
  paid_by text NOT NULL DEFAULT 'cash',
  bank_account_id uuid,
  ref_type text NOT NULL DEFAULT 'general',
  ref_id uuid,
  ledger_entry_group_id uuid,
  is_voided boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now(),
  idempotency_key text,
  request_hash text
);
ALTER TABLE public.expenses ENABLE ROW LEVEL SECURITY;
CREATE POLICY expenses_company_read ON public.expenses
  FOR SELECT TO authenticated USING (company_id = public.current_company_id());
CREATE POLICY expenses_unposted_update ON public.expenses
  FOR UPDATE TO authenticated
  USING (company_id = public.current_company_id() AND ledger_entry_group_id IS NULL)
  WITH CHECK (company_id = public.current_company_id() AND ledger_entry_group_id IS NULL);
CREATE POLICY expenses_unposted_delete ON public.expenses
  FOR DELETE TO authenticated
  USING (company_id = public.current_company_id() AND ledger_entry_group_id IS NULL);
GRANT SELECT, UPDATE, DELETE ON public.expenses TO authenticated;

INSERT INTO public.profiles(id, auth_user_id, company_id) VALUES
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','11111111-1111-4111-8111-111111111111','aaaaaaaa-0000-4000-8000-000000000001'),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','22222222-2222-4222-8222-222222222222','bbbbbbbb-0000-4000-8000-000000000002');

-- Seed a pre-existing legacy row before installing the audit trigger.
INSERT INTO public.bank_accounts(id,company_id,account_name)
VALUES ('22222222-2222-4222-8222-222222222223',NULL,'Legacy Unscoped');
