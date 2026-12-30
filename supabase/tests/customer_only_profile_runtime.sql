-- Runtime coverage for Customer-only profile CRUD. Runs after contact_creation_runtime.sql.
DO $privileges$
BEGIN
  IF NOT has_function_privilege('authenticated',
    'public.rpc_create_customer_profile_v1(text,text,text,text,text)','EXECUTE')
     OR NOT has_function_privilege('authenticated',
    'public.rpc_update_customer_profile_v1(uuid,text,text,text,text)','EXECUTE') THEN
    RAISE EXCEPTION 'Customer profile RPCs are not executable by authenticated';
  END IF;
  IF has_function_privilege('anon',
    'public.rpc_create_customer_profile_v1(text,text,text,text,text)','EXECUTE')
     OR has_function_privilege('service_role',
    'public.rpc_update_customer_profile_v1(uuid,text,text,text,text)','EXECUTE') THEN
    RAISE EXCEPTION 'Customer profile RPC grant boundary is incorrect';
  END IF;
END;
$privileges$;

INSERT INTO public.contacts(id,company_id,contact_name,contact_type,phone,address)
VALUES
 ('aaaaaaaa-0000-4000-8000-000000000099','aaaaaaaa-0000-4000-8000-000000000001','Supplier fixture','Supplier','09-099','Tenant A'),
 ('aaaaaaaa-0000-4000-8000-000000000077','aaaaaaaa-0000-4000-8000-000000000001','Both fixture','Both','09-077','Tenant A'),
 ('bbbbbbbb-0000-4000-8000-000000000099','bbbbbbbb-0000-4000-8000-000000000002','Cross tenant customer','Customer','09-099','Tenant B');

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','55555555-5555-4555-8555-555555555555',false);
DO $customers_only$
DECLARE
  v_created jsonb;
  v_replay jsonb;
  v_id uuid;
  v_failed boolean := false;
  v_row public.contacts%ROWTYPE;
BEGIN
  v_created := public.rpc_create_customer_profile_v1(
    'customer-profile-create-0001','Customer-only Profile','09-555','Pyin Oo Lwin','Profile notes'
  );
  v_id := (v_created->'contact'->>'id')::uuid;
  IF coalesce((v_created->>'success')::boolean,false) IS NOT TRUE OR v_id IS NULL
     OR (v_created->'contact') ?| ARRAY['current_balance','credit_limit','credit_days','is_blacklisted','company_id','is_deleted'] THEN
    RAISE EXCEPTION 'Customers-only staff could not create a basic customer profile';
  END IF;
  SELECT * INTO v_row FROM public.contacts WHERE id=v_id;
  IF v_row.company_id <> 'aaaaaaaa-0000-4000-8000-000000000001'
     OR v_row.contact_type <> 'Customer' OR v_row.credit_limit <> 0
     OR v_row.credit_days <> 0 OR v_row.current_balance <> 0
     OR v_row.is_blacklisted OR v_row.is_deleted THEN
    RAISE EXCEPTION 'Customer profile creation changed protected financial or status fields';
  END IF;

  v_replay := public.rpc_create_customer_profile_v1(
    'customer-profile-create-0001','Customer-only Profile','09-555','Pyin Oo Lwin','Profile notes'
  );
  IF (v_replay->'contact'->>'id')::uuid IS DISTINCT FROM v_id
     OR coalesce((v_replay->>'idempotent_replay')::boolean,false) IS NOT TRUE THEN
    RAISE EXCEPTION 'Customer profile create retry was not idempotent';
  END IF;

  v_failed := false;
  BEGIN
    PERFORM public.rpc_create_customer_profile_v1(
      'customer-profile-create-0001','Changed payload','09-555','Pyin Oo Lwin','Profile notes'
    );
  EXCEPTION WHEN invalid_parameter_value THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'Customer profile idempotency accepted a changed payload'; END IF;

  PERFORM public.rpc_update_customer_profile_v1(v_id,'Updated Profile','09-556','Mandalay','Updated notes');
  SELECT * INTO v_row FROM public.contacts WHERE id=v_id;
  IF (public.rpc_update_customer_profile_v1(v_id,'Updated Profile','09-556','Mandalay','Updated notes')->'contact') ?| ARRAY['current_balance','credit_limit','credit_days','is_blacklisted','company_id','is_deleted'] THEN
    RAISE EXCEPTION 'Customer-only update response leaked protected contact attributes';
  END IF;
  IF v_row.contact_name <> 'Updated Profile' OR v_row.phone <> '09-556'
     OR v_row.address <> 'Mandalay' OR v_row.internal_remarks <> 'Updated notes'
     OR v_row.credit_limit <> 0 OR v_row.credit_days <> 0
     OR v_row.current_balance <> 0 OR v_row.is_blacklisted THEN
    RAISE EXCEPTION 'Customer profile update changed protected columns or missed allowed fields';
  END IF;

  v_failed := false;
  BEGIN
    PERFORM public.rpc_update_customer_profile_v1(
      'bbbbbbbb-0000-4000-8000-000000000099','Cross tenant','09',NULL,NULL
    );
  EXCEPTION WHEN insufficient_privilege THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'Cross-company customer profile update was not denied'; END IF;

  v_failed := false;
  BEGIN
    PERFORM public.rpc_update_customer_profile_v1(
      'aaaaaaaa-0000-4000-8000-000000000099','Supplier target','09',NULL,NULL
    );
  EXCEPTION WHEN insufficient_privilege THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'Non-customer profile update was not denied'; END IF;
  v_failed := false;
  BEGIN
    PERFORM public.rpc_update_customer_profile_v1(
      'aaaaaaaa-0000-4000-8000-000000000077','Both target','09',NULL,NULL
    );
  EXCEPTION WHEN insufficient_privilege THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'Both-contact profile update was not denied'; END IF;
END;
$customers_only$;

-- A Staff user without the customers grant cannot use either RPC.
SELECT set_config('request.jwt.claim.sub','22222222-2222-4222-8222-222222222222',false);
DO $denied$
DECLARE v_failed boolean := false;
BEGIN
  BEGIN
    PERFORM public.rpc_create_customer_profile_v1(
      'customer-profile-denied-0001','Denied','09',NULL,NULL
    );
  EXCEPTION WHEN insufficient_privilege THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'Staff without customers permission created a profile'; END IF;
END;
$denied$;

-- AR-only Staff cannot create or update Customer profiles without customers.
SELECT set_config('request.jwt.claim.sub','66666666-6666-4666-8666-666666666666',false);
DO $ar_only$
DECLARE v_failed boolean := false;
BEGIN
  BEGIN
    PERFORM public.rpc_create_customer_profile_v1(
      'customer-profile-ar-only-0001','AR only denied','09',NULL,NULL
    );
  EXCEPTION WHEN insufficient_privilege THEN v_failed := true;
  END;
  IF NOT v_failed THEN RAISE EXCEPTION 'AR-only Staff unexpectedly created a Customer profile'; END IF;
END;
$ar_only$;
RESET ROLE;
