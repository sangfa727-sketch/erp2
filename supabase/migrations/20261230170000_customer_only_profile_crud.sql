-- Narrow Customer-profile CRUD for Staff with the customers grant only.
-- Financial fields, blacklist state, contact classification and tenant ownership
-- remain outside this API and retain their existing AR/RLS controls.
BEGIN;

DO $preflight$
BEGIN
  IF to_regclass('public.contacts') IS NULL
     OR to_regclass('public.contact_creation_requests') IS NULL
     OR to_regprocedure('public.current_company_id()') IS NULL
     OR to_regprocedure('public.fn_assert_manual_permission(text[])') IS NULL THEN
    RAISE EXCEPTION 'Customer profile RPC prerequisites are missing';
  END IF;
END;
$preflight$;

CREATE OR REPLACE FUNCTION public.rpc_create_customer_profile_v1(
  p_idempotency_key text,
  p_contact_name text,
  p_phone text DEFAULT NULL,
  p_address text DEFAULT NULL,
  p_internal_remarks text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid;
  v_contact public.contacts%ROWTYPE;
  v_existing_id uuid;
  v_existing_hash text;
  v_hash text;
  v_key text;
  v_name text;
  v_phone text;
  v_address text;
  v_remarks text;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE='42501';
  END IF;
  v_company_id := public.current_company_id();
  IF v_company_id IS NULL THEN
    RAISE EXCEPTION 'Active company context required' USING ERRCODE='42501';
  END IF;
  PERFORM public.fn_assert_manual_permission(ARRAY['customers']::text[]);

  IF p_idempotency_key IS NULL OR p_idempotency_key <> btrim(p_idempotency_key)
     OR length(p_idempotency_key) < 8 OR length(p_idempotency_key) > 110 THEN
    RAISE EXCEPTION 'A valid idempotency key is required' USING ERRCODE='22023';
  END IF;
  v_name := nullif(btrim(p_contact_name), '');
  IF v_name IS NULL THEN
    RAISE EXCEPTION 'Contact name is required' USING ERRCODE='22023';
  END IF;
  v_phone := nullif(btrim(p_phone), '');
  v_address := nullif(btrim(p_address), '');
  v_remarks := nullif(btrim(p_internal_remarks), '');
  v_key := 'customer-profile:' || p_idempotency_key;
  v_hash := encode(extensions.digest(convert_to(jsonb_build_object(
    'contact_name',v_name,'phone',v_phone,'address',v_address,'internal_remarks',v_remarks
  )::text,'UTF8'),'sha256'),'hex');

  PERFORM pg_advisory_xact_lock(hashtextextended(v_company_id::text || ':contact-create:' || v_key,0));
  SELECT request_hash, contact_id INTO v_existing_hash, v_existing_id
  FROM public.contact_creation_requests
  WHERE company_id=v_company_id AND idempotency_key=v_key
  FOR UPDATE;

  IF FOUND THEN
    IF v_existing_hash IS DISTINCT FROM v_hash THEN
      RAISE EXCEPTION 'Idempotency key was already used with a different customer profile'
        USING ERRCODE='22023';
    END IF;
    SELECT * INTO v_contact FROM public.contacts
    WHERE id=v_existing_id AND company_id=v_company_id
      AND lower(coalesce(contact_type,''))='customer' AND NOT coalesce(is_deleted,false);
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Idempotent customer record is missing or deleted; manual review required'
        USING ERRCODE='55000';
    END IF;
    RETURN jsonb_build_object('success',true,'contact',jsonb_build_object(
      'id',v_contact.id,
      'contact_name',v_contact.contact_name,
      'contact_type',v_contact.contact_type,
      'phone',v_contact.phone,
      'address',v_contact.address,
      'internal_remarks',v_contact.internal_remarks
    ),'idempotent_replay',true);
  END IF;

  INSERT INTO public.contacts(
    company_id,contact_name,contact_type,phone,address,internal_remarks,
    credit_limit,credit_days,current_balance,is_blacklisted,is_deleted
  ) VALUES (
    v_company_id,v_name,'Customer',v_phone,v_address,v_remarks,0,0,0,false,false
  ) RETURNING * INTO v_contact;

  INSERT INTO public.contact_creation_requests(company_id,idempotency_key,request_hash,contact_id)
  VALUES(v_company_id,v_key,v_hash,v_contact.id);

  RETURN jsonb_build_object('success',true,'contact',jsonb_build_object(
      'id',v_contact.id,
      'contact_name',v_contact.contact_name,
      'contact_type',v_contact.contact_type,
      'phone',v_contact.phone,
      'address',v_contact.address,
      'internal_remarks',v_contact.internal_remarks
    ),'idempotent_replay',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.rpc_update_customer_profile_v1(
  p_contact_id uuid,
  p_contact_name text,
  p_phone text DEFAULT NULL,
  p_address text DEFAULT NULL,
  p_internal_remarks text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid;
  v_contact public.contacts%ROWTYPE;
  v_name text;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE='42501';
  END IF;
  v_company_id := public.current_company_id();
  IF v_company_id IS NULL OR p_contact_id IS NULL THEN
    RAISE EXCEPTION 'Active company and customer are required' USING ERRCODE='42501';
  END IF;
  PERFORM public.fn_assert_manual_permission(ARRAY['customers']::text[]);
  v_name := nullif(btrim(p_contact_name), '');
  IF v_name IS NULL THEN
    RAISE EXCEPTION 'Contact name is required' USING ERRCODE='22023';
  END IF;

  SELECT * INTO v_contact
  FROM public.contacts
  WHERE id=p_contact_id AND company_id=v_company_id
    AND lower(coalesce(contact_type,''))='customer'
    AND NOT coalesce(is_deleted,false)
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Customer not found in current company' USING ERRCODE='42501';
  END IF;

  UPDATE public.contacts
  SET contact_name=v_name,
      phone=nullif(btrim(p_phone),''),
      address=nullif(btrim(p_address),''),
      internal_remarks=nullif(btrim(p_internal_remarks),'')
  WHERE id=p_contact_id AND company_id=v_company_id
  RETURNING * INTO v_contact;

  RETURN jsonb_build_object('success',true,'contact',jsonb_build_object(
      'id',v_contact.id,
      'contact_name',v_contact.contact_name,
      'contact_type',v_contact.contact_type,
      'phone',v_contact.phone,
      'address',v_contact.address,
      'internal_remarks',v_contact.internal_remarks
    ));
END;
$function$;

REVOKE ALL ON FUNCTION public.rpc_create_customer_profile_v1(text,text,text,text,text)
  FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.rpc_update_customer_profile_v1(uuid,text,text,text,text)
  FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.rpc_create_customer_profile_v1(text,text,text,text,text)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_update_customer_profile_v1(uuid,text,text,text,text)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
