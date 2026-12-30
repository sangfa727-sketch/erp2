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
RESET ROLE;
