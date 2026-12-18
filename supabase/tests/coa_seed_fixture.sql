\set ON_ERROR_STOP on
CREATE SCHEMA IF NOT EXISTS public;
CREATE TABLE public.companies (id uuid PRIMARY KEY, name text NOT NULL);
CREATE TABLE public.chart_of_accounts (
  code text PRIMARY KEY, name text NOT NULL, account_type text,
  CONSTRAINT chart_of_accounts_account_type_check
    CHECK (account_type = ANY (ARRAY['Asset','Liability','Equity','Revenue','Expense']))
);
CREATE TABLE public.company_chart_of_accounts (
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  code text NOT NULL, name text NOT NULL, account_type text NOT NULL,
  is_active boolean NOT NULL DEFAULT true, created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY(company_id,code),
  CONSTRAINT company_chart_of_accounts_account_type_check
    CHECK (account_type = ANY (ARRAY['Asset','Liability','Equity','Revenue','Expense']))
);

INSERT INTO public.chart_of_accounts(code,name,account_type) VALUES
 ('1001','Cash/Bank','Asset'),
 ('1100','Accounts Receivable','Asset'),
 ('1200','Inventory','Asset'),
 ('2100','Accounts Payable','Liability'),
 ('4000','Revenue','Revenue'),
 ('5000','COGS','Expense'),
 ('5100','Damage Loss','Expense');

INSERT INTO public.companies(id,name) VALUES
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Existing synthetic company');

INSERT INTO public.company_chart_of_accounts(company_id,code,name,account_type) VALUES
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','1001','Cash/Bank','Asset'),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','1100','Accounts Receivable','Asset'),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','1200','Inventory','Asset'),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2100','Accounts Payable','Liability'),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','4000','Revenue','Revenue'),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','5000','COGS','Expense'),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','5100','Damage Loss','Expense'),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','5200','Operating Expenses','Expense'),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','6000','Operating Expenses','Expense'),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','7000','Synthetic Custom Account','Expense');

CREATE OR REPLACE FUNCTION public.fn_seed_company_chart_accounts()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
BEGIN
  INSERT INTO public.company_chart_of_accounts(company_id,code,name,account_type)
  SELECT NEW.id, defaults.code, defaults.name, defaults.account_type
  FROM (
    SELECT code,name,account_type FROM public.chart_of_accounts
    UNION ALL VALUES
      ('5200'::text,'Operating Expenses'::text,'Expense'::text),
      ('6000'::text,'Operating Expenses'::text,'Expense'::text)
  ) defaults(code,name,account_type)
  ON CONFLICT(company_id,code) DO NOTHING;
  RETURN NEW;
END
$fn$;

CREATE TRIGGER trg_seed_company_chart_accounts
AFTER INSERT ON public.companies
FOR EACH ROW EXECUTE FUNCTION public.fn_seed_company_chart_accounts();
