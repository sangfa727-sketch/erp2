-- Contacts direct finance access must be denied; permission-gated RPC remains available.
DO $contract$
DECLARE
  v_source text;
  v_is_definer boolean;
  v_oid regprocedure := 'public.rpc_contacts_page_v1(uuid,text,text,boolean,integer,integer)'::regprocedure;
BEGIN
  SELECT p.prosrc,p.prosecdef INTO v_source,v_is_definer FROM pg_proc p WHERE p.oid=v_oid;
  IF v_is_definer IS NOT TRUE
     OR position('fn_has_manual_permission' in v_source)=0
     OR position('fn_assert_manual_permission' in v_source)=0
     OR position('WHEN ''Supplier'' THEN public.fn_has_manual_permission(ARRAY[''ap'']::text[])' in v_source)=0 THEN
    RAISE EXCEPTION 'Contacts finance read RPC must be SECURITY DEFINER and enforce Customer AR / Supplier AP';
  END IF;
  IF has_table_privilege('authenticated','public.contacts','SELECT') THEN
    RAISE EXCEPTION 'Authenticated must not retain table-level SELECT on contacts';
  END IF;
  IF has_column_privilege('authenticated','public.contacts','current_balance','SELECT')
     OR has_column_privilege('authenticated','public.contacts','credit_limit','SELECT')
     OR has_column_privilege('authenticated','public.contacts','credit_days','SELECT')
     OR has_column_privilege('authenticated','public.contacts','is_blacklisted','SELECT')
     OR has_column_privilege('authenticated','public.contacts','blacklist_reason','SELECT')
     OR has_column_privilege('authenticated','public.contacts','telegram_chat_id','SELECT') THEN
    RAISE EXCEPTION 'Authenticated retains direct SELECT on protected contacts attributes';
  END IF;
  IF NOT has_column_privilege('authenticated','public.contacts','id','SELECT')
     OR NOT has_column_privilege('authenticated','public.contacts','company_id','SELECT')
     OR NOT has_column_privilege('authenticated','public.contacts','contact_name','SELECT')
     OR NOT has_column_privilege('authenticated','public.contacts','phone','SELECT')
     OR NOT has_column_privilege('authenticated','public.contacts','is_deleted','SELECT') THEN
    RAISE EXCEPTION 'Required basic contacts profile SELECT grants are missing';
  END IF;
  IF has_column_privilege('authenticated','public.contacts','credit_limit','UPDATE')
     OR has_column_privilege('authenticated','public.contacts','credit_days','UPDATE')
     OR has_column_privilege('authenticated','public.contacts','is_blacklisted','UPDATE')
     OR has_column_privilege('authenticated','public.contacts','blacklist_reason','UPDATE') THEN
    RAISE EXCEPTION 'Authenticated retains direct UPDATE on protected contacts finance attributes';
  END IF;
  IF has_table_privilege('authenticated','public.contacts','DELETE')
     OR has_column_privilege('authenticated','public.contacts','is_deleted','UPDATE') THEN
    RAISE EXCEPTION 'Authenticated retains direct Contacts deletion privileges';
  END IF;
  IF NOT has_function_privilege('authenticated','public.rpc_delete_customer_v1(uuid)','EXECUTE')
     OR NOT has_function_privilege('authenticated','public.rpc_delete_supplier_v1(uuid)','EXECUTE')
     OR has_function_privilege('anon','public.rpc_delete_customer_v1(uuid)','EXECUTE')
     OR has_function_privilege('anon','public.rpc_delete_supplier_v1(uuid)','EXECUTE') THEN
    RAISE EXCEPTION 'Contacts deletion RPC grant boundary is incorrect';
  END IF;
  IF has_function_privilege('anon',v_oid,'EXECUTE') THEN
    RAISE EXCEPTION 'Anonymous contacts RPC execution must remain denied';
  END IF;
END;
$contract$;

INSERT INTO public.profiles(id,auth_user_id,company_id,role,permissions)
VALUES
 ('aaaaaaaa-7777-4777-8777-777777777777','77777777-7777-4777-8777-777777777777',
  'aaaaaaaa-0000-4000-8000-000000000001','staff',ARRAY['customers','ar']),
 ('aaaaaaaa-8888-4888-8888-888888888888','88888888-8888-4888-8888-888888888888',
  'aaaaaaaa-0000-4000-8000-000000000001','staff',ARRAY['suppliers','ap']);

-- Customer-only (Cashier-style) users can read profile fields and the redacted RPC,
-- but direct PostgREST access to finance columns is denied at the SQL privilege layer.
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','55555555-5555-4555-8555-555555555555',false);
DO $customer_only$
DECLARE v_result jsonb; v_row jsonb; v_direct numeric; v_profile_id uuid; v_denied boolean:=false;
BEGIN
  SELECT id INTO v_profile_id FROM public.contacts
  WHERE id='aaaaaaaa-0000-4000-8000-000000000088';
  IF v_profile_id IS NULL THEN RAISE EXCEPTION 'Basic profile SELECT was unexpectedly denied'; END IF;
  BEGIN
    SELECT current_balance INTO v_direct FROM public.contacts
    WHERE id='aaaaaaaa-0000-4000-8000-000000000088';
  EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
  END;
  IF NOT v_denied THEN RAISE EXCEPTION 'Customer-only user read contacts.current_balance directly'; END IF;
  v_result:=public.rpc_contacts_page_v1(
    'aaaaaaaa-0000-4000-8000-000000000001','Customer','Directory redaction fixture',false,1,50);
  v_row:=v_result->'contacts'->0;
  IF v_row IS NULL OR v_row->>'current_balance' IS NOT NULL
     OR v_row->>'credit_limit' IS NOT NULL OR v_row->>'credit_days' IS NOT NULL
     OR v_row->>'is_blacklisted' IS NOT NULL THEN
    RAISE EXCEPTION 'Customer-only directory RPC leaked protected finance fields: %',v_result;
  END IF;
END;
$customer_only$;

-- AR + Customers retains its authorized finance read model.
SELECT set_config('request.jwt.claim.sub','77777777-7777-4777-8777-777777777777',false);
DO $customer_ar$
DECLARE v_result jsonb; v_row jsonb;
BEGIN
  v_result:=public.rpc_contacts_page_v1(
    'aaaaaaaa-0000-4000-8000-000000000001','Customer','Directory redaction fixture',false,1,50);
  v_row:=v_result->'contacts'->0;
  IF (v_row->>'current_balance')::numeric<>123456
     OR (v_row->>'credit_limit')::numeric<>500000
     OR (v_row->>'credit_days')::integer<>30
     OR (v_row->>'is_blacklisted')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 'AR-authorized Customer read model lost finance fields: %',v_result;
  END IF;
END;
$customer_ar$;

-- Supplier module alone is not AP permission. AP + Suppliers may read payables.
SELECT set_config('request.jwt.claim.sub','44444444-4444-4444-8444-444444444444',false);
DO $supplier_only$
DECLARE v_result jsonb; v_row jsonb; v_denied boolean:=false; v_direct numeric;
BEGIN
  BEGIN
    SELECT current_balance INTO v_direct FROM public.contacts
    WHERE id='aaaaaaaa-0000-4000-8000-000000000066';
  EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
  END;
  IF NOT v_denied THEN RAISE EXCEPTION 'Supplier-only user read contacts.current_balance directly'; END IF;
  v_result:=public.rpc_contacts_page_v1(
    'aaaaaaaa-0000-4000-8000-000000000001','Supplier','Supplier payable redaction fixture',false,1,50);
  v_row:=v_result->'contacts'->0;
  IF v_row IS NULL OR v_row->>'current_balance' IS NOT NULL
     OR v_row->>'credit_limit' IS NOT NULL THEN
    RAISE EXCEPTION 'Supplier-only directory RPC leaked AP attributes: %',v_result;
  END IF;
END;
$supplier_only$;

SELECT set_config('request.jwt.claim.sub','88888888-8888-4888-8888-888888888888',false);
DO $supplier_ap$
DECLARE v_result jsonb; v_row jsonb;
BEGIN
  v_result:=public.rpc_contacts_page_v1(
    'aaaaaaaa-0000-4000-8000-000000000001','Supplier','Supplier payable redaction fixture',false,1,50);
  v_row:=v_result->'contacts'->0;
  IF (v_row->>'current_balance')::numeric<>654321
     OR (v_row->>'credit_limit')::numeric<>700000 THEN
    RAISE EXCEPTION 'AP-authorized Supplier read model lost payable fields: %',v_result;
  END IF;
END;
$supplier_ap$;

-- Direct finance mutation is denied; scoped mutation RPCs require AR/AP.
SELECT set_config('request.jwt.claim.sub','55555555-5555-4555-8555-555555555555',false);
DO $customer_write_denied$
DECLARE v_denied boolean:=false;
BEGIN
  BEGIN
    UPDATE public.contacts SET credit_limit=900000
    WHERE id='aaaaaaaa-0000-4000-8000-000000000088';
  EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
  END;
  IF NOT v_denied THEN RAISE EXCEPTION 'Customer-only user directly changed credit_limit'; END IF;
  v_denied:=false;
  BEGIN
    PERFORM public.rpc_update_customer_v1(
      'aaaaaaaa-0000-4000-8000-000000000088','Directory redaction fixture','09-888',
      'Tenant A','Private finance note',900000,30,true
    );
  EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
  END;
  IF NOT v_denied THEN RAISE EXCEPTION 'Customer-only user invoked AR finance mutation RPC'; END IF;
END;
$customer_write_denied$;

SELECT set_config('request.jwt.claim.sub','77777777-7777-4777-8777-777777777777',false);
DO $customer_ar_write$
DECLARE v_result jsonb;
BEGIN
  v_result:=public.rpc_update_customer_v1(
    'aaaaaaaa-0000-4000-8000-000000000088','Directory redaction fixture updated','09-888',
    'Tenant A','Private finance note',600000,45,false
  );
  IF coalesce(v_result->>'success','false')<>'true' THEN
    RAISE EXCEPTION 'AR-authorized Customer finance update failed: %',v_result;
  END IF;
END;
$customer_ar_write$;

SELECT set_config('request.jwt.claim.sub','44444444-4444-4444-8444-444444444444',false);
DO $supplier_write_denied$
DECLARE v_denied boolean:=false;
BEGIN
  BEGIN
    PERFORM public.rpc_update_supplier_v1(
      'aaaaaaaa-0000-4000-8000-000000000066','Supplier payable redaction fixture','09-066',
      'Tenant A','Supplier finance note',900000
    );
  EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
  END;
  IF NOT v_denied THEN RAISE EXCEPTION 'Supplier-only user changed AP credit limit'; END IF;
END;
$supplier_write_denied$;

SELECT set_config('request.jwt.claim.sub','88888888-8888-4888-8888-888888888888',false);
DO $supplier_ap_write$
DECLARE v_result jsonb;
BEGIN
  v_result:=public.rpc_update_supplier_v1(
    'aaaaaaaa-0000-4000-8000-000000000066','Supplier payable redaction fixture updated','09-066',
    'Tenant A','Supplier finance note',800000
  );
  IF coalesce(v_result->>'success','false')<>'true' THEN
    RAISE EXCEPTION 'AP-authorized Supplier finance update failed: %',v_result;
  END IF;
END;
$supplier_ap_write$;

-- Contact creation cannot smuggle finance fields through the legacy create RPC.
SELECT set_config('request.jwt.claim.sub','55555555-5555-4555-8555-555555555555',false);
DO $customer_create_denied$
DECLARE v_denied boolean:=false;
BEGIN
  BEGIN
    PERFORM public.rpc_create_contact_v1(
      'finance-customer-only-'||gen_random_uuid()::text,'Denied Customer','Customer',
      NULL,NULL,100,10,NULL
    );
  EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
  END;
  IF NOT v_denied THEN RAISE EXCEPTION 'Customer-only user created a Customer with AR finance fields'; END IF;
END;
$customer_create_denied$;

DO $customer_create_profile_only$
DECLARE v_result jsonb; v_contact jsonb;
BEGIN
  v_result:=public.rpc_create_contact_v1(
    'profile-customer-only-'||gen_random_uuid()::text,'Profile Only Customer','Customer',
    NULL,NULL,0,0,NULL
  );
  v_contact:=v_result->'contact';
  IF coalesce(v_result->>'success','false')<>'true'
     OR v_contact->>'id' IS NULL
     OR v_contact->>'current_balance' IS NOT NULL
     OR v_contact->>'credit_limit' IS NOT NULL
     OR v_contact->>'is_blacklisted' IS NOT NULL THEN
    RAISE EXCEPTION 'Customer-only contact creation leaked finance attributes: %',v_result;
  END IF;
END;
$customer_create_profile_only$;

SELECT set_config('request.jwt.claim.sub','77777777-7777-4777-8777-777777777777',false);
DO $customer_create_ar$
DECLARE v_result jsonb; v_contact jsonb;
BEGIN
  v_result:=public.rpc_create_contact_v1(
    'finance-customer-ar-'||gen_random_uuid()::text,'AR Customer','Customer',
    NULL,NULL,100,10,NULL
  );
  v_contact:=v_result->'contact';
  IF (v_contact->>'credit_limit')::numeric<>100
     OR (v_contact->>'credit_days')::integer<>10 THEN
    RAISE EXCEPTION 'AR Customer contact creation failed or redacted authorized fields: %',v_result;
  END IF;
END;
$customer_create_ar$;

SELECT set_config('request.jwt.claim.sub','44444444-4444-4444-8444-444444444444',false);
DO $supplier_create_denied$
DECLARE v_denied boolean:=false;
BEGIN
  BEGIN
    PERFORM public.rpc_create_contact_v1(
      'finance-supplier-only-'||gen_random_uuid()::text,'Denied Supplier','Supplier',
      NULL,NULL,100,0,NULL
    );
  EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
  END;
  IF NOT v_denied THEN RAISE EXCEPTION 'Supplier-only user created a Supplier with AP finance fields'; END IF;
END;
$supplier_create_denied$;

DO $supplier_create_profile_only$
DECLARE v_result jsonb; v_contact jsonb;
BEGIN
  v_result:=public.rpc_create_contact_v1(
    'profile-supplier-only-'||gen_random_uuid()::text,'Profile Only Supplier','Supplier',
    NULL,NULL,0,0,NULL
  );
  v_contact:=v_result->'contact';
  IF coalesce(v_result->>'success','false')<>'true'
     OR v_contact->>'id' IS NULL
     OR v_contact->>'current_balance' IS NOT NULL
     OR v_contact->>'credit_limit' IS NOT NULL THEN
    RAISE EXCEPTION 'Supplier-only contact creation leaked AP attributes: %',v_result;
  END IF;
END;
$supplier_create_profile_only$;

SELECT set_config('request.jwt.claim.sub','88888888-8888-4888-8888-888888888888',false);
DO $supplier_create_ap$
DECLARE v_result jsonb; v_contact jsonb;
BEGIN
  v_result:=public.rpc_create_contact_v1(
    'finance-supplier-ap-'||gen_random_uuid()::text,'AP Supplier','Supplier',
    NULL,NULL,200,0,NULL
  );
  v_contact:=v_result->'contact';
  IF (v_contact->>'credit_limit')::numeric<>200 THEN
    RAISE EXCEPTION 'AP Supplier contact creation failed or redacted authorized fields: %',v_result;
  END IF;
END;
$supplier_create_ap$;

-- Customer/Supplier deletion requires finance authorization at the database boundary.
SELECT set_config('request.jwt.claim.sub','55555555-5555-4555-8555-555555555555',false);
DO $customer_delete_denied$
DECLARE v_denied boolean:=false;
BEGIN
  BEGIN
    DELETE FROM public.contacts WHERE id='aaaaaaaa-0000-4000-8000-000000000088';
  EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
  END;
  IF NOT v_denied THEN RAISE EXCEPTION 'Customer-only user directly deleted a Customer'; END IF;
  v_denied:=false;
  BEGIN
    UPDATE public.contacts SET is_deleted=true WHERE id='aaaaaaaa-0000-4000-8000-000000000088';
  EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
  END;
  IF NOT v_denied THEN RAISE EXCEPTION 'Customer-only user directly soft-deleted a Customer'; END IF;
  v_denied:=false;
  BEGIN
    PERFORM public.rpc_delete_customer_v1('aaaaaaaa-0000-4000-8000-000000000088');
  EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
  END;
  IF NOT v_denied THEN RAISE EXCEPTION 'Customer-only user invoked AR-gated Customer deletion'; END IF;
END;
$customer_delete_denied$;

SELECT set_config('request.jwt.claim.sub','77777777-7777-4777-8777-777777777777',false);
DO $customer_ar_delete$
DECLARE v_result jsonb;
BEGIN
  v_result:=public.rpc_delete_customer_v1('aaaaaaaa-0000-4000-8000-000000000088');
  IF coalesce(v_result->>'success','false')<>'true' THEN
    RAISE EXCEPTION 'AR-authorized Customer deletion RPC failed: %',v_result;
  END IF;
END;
$customer_ar_delete$;

-- RLS hides soft-deleted rows from authenticated users; verify persistence as fixture owner.
RESET ROLE;
DO $customer_delete_persisted$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.contacts
    WHERE id='aaaaaaaa-0000-4000-8000-000000000088' AND is_deleted=true) THEN
    RAISE EXCEPTION 'AR-authorized Customer soft-delete did not persist';
  END IF;
END;
$customer_delete_persisted$;
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','44444444-4444-4444-8444-444444444444',false);
DO $supplier_delete_denied$
DECLARE v_denied boolean:=false;
BEGIN
  BEGIN
    DELETE FROM public.contacts WHERE id='aaaaaaaa-0000-4000-8000-000000000066';
  EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
  END;
  IF NOT v_denied THEN RAISE EXCEPTION 'Supplier-only user directly deleted a Supplier'; END IF;
  v_denied:=false;
  BEGIN
    UPDATE public.contacts SET is_deleted=true WHERE id='aaaaaaaa-0000-4000-8000-000000000066';
  EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
  END;
  IF NOT v_denied THEN RAISE EXCEPTION 'Supplier-only user directly soft-deleted a Supplier'; END IF;
  v_denied:=false;
  BEGIN
    PERFORM public.rpc_delete_supplier_v1('aaaaaaaa-0000-4000-8000-000000000066');
  EXCEPTION WHEN insufficient_privilege THEN v_denied:=true;
  END;
  IF NOT v_denied THEN RAISE EXCEPTION 'Supplier-only user invoked AP-gated Supplier deletion'; END IF;
END;
$supplier_delete_denied$;

SELECT set_config('request.jwt.claim.sub','88888888-8888-4888-8888-888888888888',false);
DO $supplier_ap_delete$
DECLARE v_result jsonb;
BEGIN
  v_result:=public.rpc_delete_supplier_v1('aaaaaaaa-0000-4000-8000-000000000066');
  IF coalesce(v_result->>'success','false')<>'true' THEN
    RAISE EXCEPTION 'AP-authorized Supplier deletion RPC failed: %',v_result;
  END IF;
END;
$supplier_ap_delete$;
RESET ROLE;
DO $supplier_delete_persisted$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.contacts
    WHERE id='aaaaaaaa-0000-4000-8000-000000000066' AND is_deleted=true) THEN
    RAISE EXCEPTION 'AP-authorized Supplier soft-delete did not persist';
  END IF;
END;
$supplier_delete_persisted$;
