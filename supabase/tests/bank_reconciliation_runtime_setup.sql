-- Additional isolated fixture setup for bank reconciliation snapshot tests.
ALTER TABLE public.profiles ADD COLUMN role text NOT NULL DEFAULT 'admin';
UPDATE public.profiles SET role='staff' WHERE auth_user_id='33333333-3333-4333-8333-333333333333';
INSERT INTO public.profiles(auth_user_id,company_id,can_manage_bank_accounts)
VALUES ('44444444-4444-4444-8444-444444444444','aaaaaaaa-0000-4000-8000-000000000001',true);
UPDATE public.profiles SET role='staff' WHERE auth_user_id='44444444-4444-4444-8444-444444444444';
CREATE OR REPLACE FUNCTION public.current_user_role()
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $fn$
  SELECT p.role FROM public.profiles p WHERE p.auth_user_id = auth.uid()
$fn$;
CREATE TABLE public.ledger (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  company_id uuid NOT NULL REFERENCES public.companies(id),
  bank_account_id uuid,
  debit numeric(18,2) NOT NULL DEFAULT 0,
  credit numeric(18,2) NOT NULL DEFAULT 0
);
GRANT SELECT ON public.ledger TO authenticated;
INSERT INTO public.bank_accounts(
  id,company_id,account_type_id,account_name,opening_balance,current_balance,is_active,is_deleted
) VALUES
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaa101','aaaaaaaa-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1','Tenant A Bank',100,1105,true,false),
 ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbb101','bbbbbbbb-0000-4000-8000-000000000002','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1','Tenant B Bank',50,50,true,false),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaa102','aaaaaaaa-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1','Deleted Bank',10,10,true,true);
INSERT INTO public.ledger(company_id,bank_account_id,debit,credit)
SELECT 'aaaaaaaa-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaa101',1,0
FROM generate_series(1,1005);
INSERT INTO public.ledger(company_id,bank_account_id,debit,credit)
VALUES ('bbbbbbbb-0000-4000-8000-000000000002','bbbbbbbb-aaaa-4bbb-8bbb-bbbbbbbbb101',500,0);
