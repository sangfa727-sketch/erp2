-- Response-minimization assertions for the Customer directory read model.
DO $contract$
DECLARE
  v_source text;
  v_is_definer boolean;
  v_oid regprocedure := 'public.rpc_contacts_page_v1(uuid,text,text,boolean,integer,integer)'::regprocedure;
BEGIN
  SELECT p.prosrc,p.prosecdef INTO v_source,v_is_definer
  FROM pg_proc p WHERE p.oid=v_oid;
  IF v_is_definer IS TRUE
     OR position('fn_has_manual_permission' in v_source)=0
     OR position('fn_assert_manual_permission' in v_source)=0
     OR position('CASE WHEN v_can_read_finance THEN c.current_balance ELSE NULL END' in v_source)=0
     OR position('CASE WHEN v_can_read_finance THEN c.credit_limit ELSE NULL END' in v_source)=0
     OR position('CASE WHEN v_can_read_finance THEN c.credit_days ELSE NULL END' in v_source)=0
     OR position('CASE WHEN v_can_read_finance THEN c.is_blacklisted ELSE NULL END' in v_source)=0
     OR position('ELSE NULL END' in v_source)=0 THEN
    RAISE EXCEPTION 'Customer directory must remain SECURITY INVOKER and redact finance fields without AR';
  END IF;
  IF has_function_privilege('anon',
      'public.rpc_contacts_page_v1(uuid,text,text,boolean,integer,integer)','EXECUTE') THEN
    RAISE EXCEPTION 'Anonymous execution must remain denied';
  END IF;
END;
$contract$;

-- Seed sensitive values before switching to the authenticated Staff role.
INSERT INTO public.contacts(
  id,company_id,contact_name,contact_type,phone,address,
  current_balance,credit_limit,credit_days,internal_remarks,is_blacklisted,is_deleted
) VALUES (
  'aaaaaaaa-0000-4000-8000-000000000088',
  'aaaaaaaa-0000-4000-8000-000000000001',
  'Directory redaction fixture','Customer','09-888','Tenant A',
  123456,500000,30,'Private finance note',true,false
);

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','55555555-5555-4555-8555-555555555555',false);
DO $redact$
DECLARE v_result jsonb; v_contact jsonb;
BEGIN
  v_result := public.rpc_contacts_page_v1(
    'aaaaaaaa-0000-4000-8000-000000000001','Customer','Directory redaction fixture',false,1,50
  );
  v_contact := v_result->'contacts'->0;
  IF v_contact IS NULL OR v_contact->>'current_balance' IS NOT NULL
     OR v_contact->>'credit_limit' IS NOT NULL
     OR v_contact->>'credit_days' IS NOT NULL
     OR v_contact->>'is_blacklisted' IS NOT NULL
     OR v_result->'total_balance' IS DISTINCT FROM 'null'::jsonb
     OR v_result->'total_with_debt' IS DISTINCT FROM 'null'::jsonb THEN
    RAISE EXCEPTION 'Customers-only directory response leaked AR or blacklist attributes: %',v_result;
  END IF;
  BEGIN
    PERFORM public.rpc_contacts_page_v1(
      'aaaaaaaa-0000-4000-8000-000000000001','Customer','',true,1,50
    );
    RAISE EXCEPTION 'Customers-only Staff unexpectedly filtered blacklist records';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END;
$redact$;

SELECT set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false);
DO $ar_visible$
DECLARE v_result jsonb; v_contact jsonb;
BEGIN
  v_result := public.rpc_contacts_page_v1(
    'aaaaaaaa-0000-4000-8000-000000000001','Customer','Directory redaction fixture',false,1,50
  );
  v_contact := v_result->'contacts'->0;
  IF (v_contact->>'current_balance')::numeric <> 123456
     OR (v_contact->>'credit_limit')::numeric <> 500000
     OR (v_contact->>'credit_days')::integer <> 30
     OR (v_contact->>'is_blacklisted')::boolean IS NOT TRUE
     OR (v_result->>'total_balance')::numeric <> 123456
     OR (v_result->>'total_with_debt')::integer <> 1 THEN
    RAISE EXCEPTION 'AR-authorized directory response lost required finance fields: %',v_result;
  END IF;
END;
$ar_visible$;
RESET ROLE;

-- Preserve existing Supplier directory finance response behavior for Supplier-authorized Staff.
INSERT INTO public.contacts(
  id,company_id,contact_name,contact_type,phone,address,
  current_balance,credit_limit,credit_days,internal_remarks,is_blacklisted,is_deleted
) VALUES (
  'aaaaaaaa-0000-4000-8000-000000000066',
  'aaaaaaaa-0000-4000-8000-000000000001',
  'Supplier payable redaction fixture','Supplier','09-066','Tenant A',
  654321,700000,45,'Supplier finance note',false,false
);
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','44444444-4444-4444-8444-444444444444',false);
DO $supplier_visible$
DECLARE v_result jsonb; v_contact jsonb;
BEGIN
  v_result := public.rpc_contacts_page_v1(
    'aaaaaaaa-0000-4000-8000-000000000001','Supplier','Supplier payable redaction fixture',false,1,50
  );
  v_contact := v_result->'contacts'->0;
  IF (v_contact->>'current_balance')::numeric <> 654321
     OR (v_contact->>'credit_limit')::numeric <> 700000
     OR (v_contact->>'credit_days')::integer <> 45
     OR (v_result->>'total_balance')::numeric <> 654321 THEN
    RAISE EXCEPTION 'Supplier directory finance response changed unexpectedly: %',v_result;
  END IF;
END;
$supplier_visible$;
RESET ROLE;

-- POS-only Staff must not call the Customer directory RPC directly.
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','22222222-2222-4222-8222-222222222222',false);
DO $no_customer_directory$
DECLARE v_failed boolean := false;
BEGIN
  BEGIN
    PERFORM public.rpc_contacts_page_v1(
      'aaaaaaaa-0000-4000-8000-000000000001','Customer','',false,1,50
    );
  EXCEPTION WHEN insufficient_privilege THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'POS-only Staff unexpectedly read Customer directory'; END IF;
END;
$no_customer_directory$;
RESET ROLE;
