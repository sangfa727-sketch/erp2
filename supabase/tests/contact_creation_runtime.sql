-- Runtime/security tests for rpc_create_contact_v1.
DO $privileges$
BEGIN
  IF has_table_privilege('authenticated','public.contacts','INSERT')
     OR has_column_privilege('authenticated','public.contacts','contact_name','INSERT')
     OR has_column_privilege('authenticated','public.contacts','company_id','INSERT') THEN
    RAISE EXCEPTION 'SECURITY: authenticated retains direct contacts INSERT privilege';
  END IF;
  IF NOT has_function_privilege('authenticated',
    'public.rpc_create_contact_v1(text,text,text,text,text,numeric,integer,text)','EXECUTE') THEN
    RAISE EXCEPTION 'SECURITY: authenticated cannot execute contact creation RPC';
  END IF;
  IF has_function_privilege('anon',
    'public.rpc_create_contact_v1(text,text,text,text,text,numeric,integer,text)','EXECUTE')
     OR has_function_privilege('service_role',
    'public.rpc_create_contact_v1(text,text,text,text,text,numeric,integer,text)','EXECUTE') THEN
    RAISE EXCEPTION 'SECURITY: contact creation RPC grant boundary is incorrect';
  END IF;
  IF has_table_privilege('authenticated','public.contact_creation_requests','SELECT')
     OR has_table_privilege('authenticated','public.contact_creation_requests','INSERT') THEN
    RAISE EXCEPTION 'SECURITY: idempotency records are directly accessible';
  END IF;
END;
$privileges$;

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false);

DO $owner_create$
DECLARE
  v_first jsonb;
  v_replay jsonb;
  v_id uuid;
  v_failed boolean;
BEGIN
  v_first := public.rpc_create_contact_v1(
    'contact-create-key-0001','Alice Customer','Customer','09-123',NULL,250000,30,'first test'
  );
  v_id := (v_first->'contact'->>'id')::uuid;
  IF coalesce((v_first->>'success')::boolean,false) IS NOT TRUE
     OR coalesce((v_first->>'idempotent_replay')::boolean,true) IS NOT FALSE
     OR v_id IS NULL THEN
    RAISE EXCEPTION 'FUNCTIONAL: first customer create response is invalid';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.contacts c
    WHERE c.id=v_id AND c.company_id='aaaaaaaa-0000-4000-8000-000000000001'
      AND c.contact_type='Customer' AND c.current_balance=0
      AND c.credit_limit=250000 AND c.credit_days=30
      AND c.is_blacklisted=false AND c.is_deleted=false
  ) THEN
    RAISE EXCEPTION 'INTEGRITY: created customer fields or zero-balance invariant are incorrect';
  END IF;

  v_replay := public.rpc_create_contact_v1(
    'contact-create-key-0001','Alice Customer','Customer','09-123',NULL,250000,30,'first test'
  );
  IF (v_replay->'contact'->>'id')::uuid IS DISTINCT FROM v_id
     OR coalesce((v_replay->>'idempotent_replay')::boolean,false) IS NOT TRUE THEN
    RAISE EXCEPTION 'IDEMPOTENCY: identical retry did not return original contact';
  END IF;

  v_failed := false;
  BEGIN
    PERFORM public.rpc_create_contact_v1(
      'contact-create-key-0001','Different Customer','Customer','09-123',NULL,250000,30,'first test'
    );
  EXCEPTION WHEN invalid_parameter_value THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'IDEMPOTENCY: changed payload reused an existing key'; END IF;

  v_failed := false;
  BEGIN
    PERFORM public.rpc_create_contact_v1(
      'contact-create-invalid-type','Both Contact','Both',NULL,NULL,0,0,NULL
    );
  EXCEPTION WHEN invalid_parameter_value THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'VALIDATION: unsupported Both contact type was accepted'; END IF;

  v_failed := false;
  BEGIN
    PERFORM public.rpc_create_contact_v1(
      'contact-create-negative','Negative Credit','Customer',NULL,NULL,-1,0,NULL
    );
  EXCEPTION WHEN invalid_parameter_value THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'VALIDATION: negative credit limit was accepted'; END IF;

  v_failed := false;
  BEGIN
    PERFORM public.rpc_create_contact_v1(
      'contact-create-days','Negative Days','Customer',NULL,NULL,0,-1,NULL
    );
  EXCEPTION WHEN invalid_parameter_value THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'VALIDATION: negative credit days were accepted'; END IF;
END;
$owner_create$;

-- Staff without Customer permission must not create contacts; direct INSERT remains blocked.
SELECT set_config('request.jwt.claim.sub','22222222-2222-4222-8222-222222222222',false);
DO $denied$
DECLARE v_failed boolean := false;
BEGIN
  BEGIN
    PERFORM public.rpc_create_contact_v1(
      'contact-create-denied','Denied Customer','Customer',NULL,NULL,0,0,NULL
    );
  EXCEPTION WHEN insufficient_privilege THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'PERMISSION: staff without Customer/AR permission created a contact'; END IF;

  v_failed := false;
  BEGIN
    INSERT INTO public.contacts(company_id,contact_name,contact_type)
    VALUES ('aaaaaaaa-0000-4000-8000-000000000001','Direct Insert','Customer');
  EXCEPTION WHEN insufficient_privilege THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'SECURITY: direct contacts INSERT unexpectedly succeeded'; END IF;
END;
$denied$;

-- Supplier module permission independently authorizes Supplier creation.
SELECT set_config('request.jwt.claim.sub','44444444-4444-4444-8444-444444444444',false);
DO $supplier_permission$
DECLARE v_result jsonb;
BEGIN
  v_result := public.rpc_create_contact_v1(
    'contact-supplier-key-0001','Tenant A Supplier','Supplier',NULL,NULL,0,0,NULL
  );
  IF coalesce((v_result->>'success')::boolean,false) IS NOT TRUE
     OR v_result->'contact'->>'contact_type' <> 'Supplier' THEN
    RAISE EXCEPTION 'PERMISSION: Supplier permission did not create a Supplier contact';
  END IF;
END;
$supplier_permission$;

-- Tenant B is isolated and may reuse Tenant A's idempotency key independently.
SELECT set_config('request.jwt.claim.sub','33333333-3333-4333-8333-333333333333',false);
DO $tenant_b$
DECLARE v_result jsonb; v_visible integer;
BEGIN
  SELECT count(*) INTO v_visible FROM public.contacts;
  IF v_visible <> 0 THEN RAISE EXCEPTION 'TENANT: Tenant B read Tenant A contacts'; END IF;

  v_result := public.rpc_create_contact_v1(
    'contact-create-key-0001','Tenant B Supplier','Supplier',NULL,NULL,0,0,NULL
  );
  IF coalesce((v_result->>'success')::boolean,false) IS NOT TRUE
     OR v_result->'contact'->>'company_id' <> 'bbbbbbbb-0000-4000-8000-000000000002' THEN
    RAISE EXCEPTION 'TENANT: Tenant B contact was not created in its own company';
  END IF;
END;
$tenant_b$;
RESET ROLE;

DO $final$
BEGIN
  IF (SELECT count(*) FROM public.contacts) <> 3 THEN
    RAISE EXCEPTION 'DATA INTEGRITY: expected exactly three isolated contacts';
  END IF;
  IF (SELECT count(*) FROM public.contact_creation_requests) <> 3 THEN
    RAISE EXCEPTION 'IDEMPOTENCY: expected exactly three company-scoped request records';
  END IF;
  IF EXISTS (SELECT 1 FROM public.contacts WHERE current_balance<>0 OR is_blacklisted OR is_deleted) THEN
    RAISE EXCEPTION 'INTEGRITY: contact creation changed financial/status fields';
  END IF;
END;
$final$;
