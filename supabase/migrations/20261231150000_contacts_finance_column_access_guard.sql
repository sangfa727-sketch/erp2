-- Enforce server-only access to contact finance attributes.
-- The directory RPC is SECURITY DEFINER with explicit tenant/module/finance checks;
-- direct PostgREST SELECT is limited to non-financial profile columns.
BEGIN;

CREATE OR REPLACE FUNCTION public.rpc_contacts_page_v1(
  p_company_id uuid,
  p_contact_type text,
  p_search text DEFAULT '',
  p_blacklist_only boolean DEFAULT false,
  p_page integer DEFAULT 1,
  p_page_size integer DEFAULT 50
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_search text := lower(btrim(coalesce(p_search, '')));
  v_offset bigint;
  v_can_read_finance boolean := false;
  v_result jsonb;
BEGIN
  IF p_company_id IS NULL OR p_company_id IS DISTINCT FROM public.get_my_company_id() THEN
    RAISE EXCEPTION 'Contacts company scope mismatch' USING ERRCODE='42501';
  END IF;
  IF p_contact_type IS NULL OR p_contact_type NOT IN ('Supplier', 'Customer') THEN
    RAISE EXCEPTION 'Unsupported contact type' USING ERRCODE='22023';
  END IF;
  IF p_contact_type = 'Customer' THEN
    PERFORM public.fn_assert_manual_permission(ARRAY['customers']::text[]);
  ELSE
    PERFORM public.fn_assert_manual_permission(ARRAY['suppliers']::text[]);
  END IF;
  v_can_read_finance := CASE p_contact_type
    WHEN 'Customer' THEN public.fn_has_manual_permission(ARRAY['ar']::text[])
    WHEN 'Supplier' THEN public.fn_has_manual_permission(ARRAY['ap']::text[])
    ELSE false
  END;
  IF p_page IS NULL OR p_page < 1 OR p_page > 10000 THEN
    RAISE EXCEPTION 'Contacts page is outside the supported range' USING ERRCODE='22023';
  END IF;
  IF p_page_size IS NULL OR p_page_size < 1 OR p_page_size > 100 THEN
    RAISE EXCEPTION 'Contacts page size must be between 1 and 100' USING ERRCODE='22023';
  END IF;
  IF length(v_search) > 100 THEN
    RAISE EXCEPTION 'Contacts search must not exceed 100 characters' USING ERRCODE='22023';
  END IF;
  IF coalesce(p_blacklist_only,false) AND (p_contact_type <> 'Customer' OR NOT v_can_read_finance) THEN
    RAISE EXCEPTION 'AR permission is required to filter blacklist records' USING ERRCODE='42501';
  END IF;

  v_offset := (p_page::bigint - 1) * p_page_size::bigint;

  SELECT jsonb_build_object(
    'contacts',
    coalesce((
      SELECT jsonb_agg(to_jsonb(page_rows) ORDER BY page_rows.contact_name,page_rows.id)
      FROM (
        SELECT c.id,c.contact_name,c.contact_type,c.phone,c.address,
          CASE WHEN v_can_read_finance THEN c.current_balance ELSE NULL END AS current_balance,
          CASE WHEN v_can_read_finance THEN c.credit_limit ELSE NULL END AS credit_limit,
          CASE WHEN v_can_read_finance THEN c.credit_days ELSE NULL END AS credit_days,
          c.internal_remarks,
          CASE WHEN v_can_read_finance THEN c.is_blacklisted ELSE NULL END AS is_blacklisted
        FROM public.contacts c
        WHERE c.company_id=p_company_id AND c.contact_type=p_contact_type
          AND NOT coalesce(c.is_deleted,false)
          AND (NOT coalesce(p_blacklist_only,false) OR coalesce(c.is_blacklisted,false))
          AND (v_search='' OR position(v_search in lower(c.contact_name))>0
            OR position(v_search in lower(coalesce(c.phone,'')))>0)
        ORDER BY c.contact_name,c.id OFFSET v_offset LIMIT p_page_size
      ) page_rows
    ),'[]'::jsonb),
    'total_count',(
      SELECT count(*) FROM public.contacts c
      WHERE c.company_id=p_company_id AND c.contact_type=p_contact_type
        AND NOT coalesce(c.is_deleted,false)
        AND (NOT coalesce(p_blacklist_only,false) OR coalesce(c.is_blacklisted,false))
        AND (v_search='' OR position(v_search in lower(c.contact_name))>0
          OR position(v_search in lower(coalesce(c.phone,'')))>0)
    ),
    'total_balance',CASE WHEN v_can_read_finance THEN coalesce((
      SELECT sum(coalesce(c.current_balance,0)) FROM public.contacts c
      WHERE c.company_id=p_company_id AND c.contact_type=p_contact_type
        AND NOT coalesce(c.is_deleted,false)
        AND (NOT coalesce(p_blacklist_only,false) OR coalesce(c.is_blacklisted,false))
        AND (v_search='' OR position(v_search in lower(c.contact_name))>0
          OR position(v_search in lower(coalesce(c.phone,'')))>0)
    ),0) ELSE NULL END,
    'total_with_debt',CASE WHEN v_can_read_finance THEN (
      SELECT count(*) FROM public.contacts c
      WHERE c.company_id=p_company_id AND c.contact_type=p_contact_type
        AND NOT coalesce(c.is_deleted,false)
        AND (NOT coalesce(p_blacklist_only,false) OR coalesce(c.is_blacklisted,false))
        AND coalesce(c.current_balance,0)>0
        AND (v_search='' OR position(v_search in lower(c.contact_name))>0
          OR position(v_search in lower(coalesce(c.phone,'')))>0)
    ) ELSE NULL END
  ) INTO v_result;
  RETURN v_result;
END;
$function$;

-- Contact creation cannot set/read finance values without AR/AP permission.
CREATE OR REPLACE FUNCTION public.rpc_create_contact_v1(
  p_idempotency_key text,
  p_contact_name text,
  p_contact_type text,
  p_phone text DEFAULT NULL,
  p_address text DEFAULT NULL,
  p_credit_limit numeric DEFAULT 0,
  p_credit_days integer DEFAULT 0,
  p_internal_remarks text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid;
  v_contact_id uuid;
  v_existing_contact_id uuid;
  v_existing_hash text;
  v_request_hash text;
  v_contact_name text;
  v_contact_type text;
  v_phone text;
  v_address text;
  v_internal_remarks text;
  v_credit_limit numeric;
  v_credit_days integer;
  v_contact public.contacts%ROWTYPE;
  v_can_read_finance boolean := false;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  v_company_id := public.current_company_id();
  IF v_company_id IS NULL THEN
    RAISE EXCEPTION 'Active company context required' USING ERRCODE = '42501';
  END IF;

  IF p_contact_type IS NULL OR lower(btrim(p_contact_type)) NOT IN ('customer','supplier') THEN
    RAISE EXCEPTION 'Only Customer or Supplier contacts can be created here' USING ERRCODE = '22023';
  END IF;

  v_contact_type := CASE lower(btrim(p_contact_type))
    WHEN 'customer' THEN 'Customer'
    WHEN 'supplier' THEN 'Supplier'
  END;

  IF v_contact_type = 'Customer' THEN
    PERFORM public.fn_assert_manual_permission(ARRAY['customers']::text[]);
    IF coalesce(p_credit_limit,0) <> 0 OR coalesce(p_credit_days,0) <> 0 THEN
      PERFORM public.fn_assert_manual_permission(ARRAY['ar']::text[]);
    END IF;
    v_can_read_finance := public.fn_has_manual_permission(ARRAY['ar']::text[]);
  ELSE
    PERFORM public.fn_assert_manual_permission(ARRAY['suppliers']::text[]);
    IF coalesce(p_credit_limit,0) <> 0 OR coalesce(p_credit_days,0) <> 0 THEN
      PERFORM public.fn_assert_manual_permission(ARRAY['ap']::text[]);
    END IF;
    v_can_read_finance := public.fn_has_manual_permission(ARRAY['ap']::text[]);
  END IF;

  IF p_idempotency_key IS NULL
     OR p_idempotency_key <> btrim(p_idempotency_key)
     OR length(p_idempotency_key) < 8
     OR length(p_idempotency_key) > 128 THEN
    RAISE EXCEPTION 'A valid idempotency key is required' USING ERRCODE = '22023';
  END IF;

  v_contact_name := nullif(btrim(p_contact_name), '');
  IF v_contact_name IS NULL THEN
    RAISE EXCEPTION 'Contact name is required' USING ERRCODE = '22023';
  END IF;

  v_phone := nullif(btrim(p_phone), '');
  v_address := nullif(btrim(p_address), '');
  v_internal_remarks := nullif(btrim(p_internal_remarks), '');
  v_credit_limit := coalesce(p_credit_limit, 0);
  v_credit_days := coalesce(p_credit_days, 0);

  IF v_credit_limit < 0 OR v_credit_limit::text IN ('NaN','Infinity','-Infinity') THEN
    RAISE EXCEPTION 'Credit limit must be a finite non-negative amount' USING ERRCODE = '22023';
  END IF;
  IF v_credit_days < 0 THEN
    RAISE EXCEPTION 'Credit days must be zero or greater' USING ERRCODE = '22023';
  END IF;

  v_request_hash := encode(extensions.digest(convert_to(jsonb_build_object(
    'contact_name', v_contact_name,
    'contact_type', v_contact_type,
    'phone', v_phone,
    'address', v_address,
    'credit_limit', v_credit_limit,
    'credit_days', v_credit_days,
    'internal_remarks', v_internal_remarks
  )::text, 'UTF8'), 'sha256'), 'hex');

  PERFORM pg_advisory_xact_lock(
    hashtextextended(v_company_id::text || ':contact-create:' || p_idempotency_key, 0)
  );

  SELECT r.request_hash, r.contact_id
    INTO v_existing_hash, v_existing_contact_id
  FROM public.contact_creation_requests r
  WHERE r.company_id = v_company_id
    AND r.idempotency_key = p_idempotency_key
  FOR UPDATE;

  IF FOUND THEN
    IF v_existing_hash IS DISTINCT FROM v_request_hash THEN
      RAISE EXCEPTION 'Idempotency key was already used with a different contact payload'
        USING ERRCODE = '22023';
    END IF;

    SELECT c.* INTO v_contact
    FROM public.contacts c
    WHERE c.id = v_existing_contact_id
      AND c.company_id = v_company_id
      AND NOT coalesce(c.is_deleted, false);

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Idempotent contact record is missing or deleted; manual review required'
        USING ERRCODE = '55000';
    END IF;

    RETURN jsonb_build_object(
      'success', true,
      'contact', jsonb_build_object(
        'id',v_contact.id,'contact_name',v_contact.contact_name,
        'contact_type',v_contact.contact_type,'phone',v_contact.phone,
        'address',v_contact.address,'internal_remarks',v_contact.internal_remarks,
        'credit_limit',CASE WHEN v_can_read_finance THEN v_contact.credit_limit ELSE NULL END,
        'credit_days',CASE WHEN v_can_read_finance THEN v_contact.credit_days ELSE NULL END,
        'current_balance',CASE WHEN v_can_read_finance THEN v_contact.current_balance ELSE NULL END,
        'is_blacklisted',CASE WHEN v_can_read_finance THEN v_contact.is_blacklisted ELSE NULL END
      ),
      'idempotent_replay', true
    );
  END IF;

  INSERT INTO public.contacts (
    company_id, contact_name, contact_type, phone, address,
    credit_limit, credit_days, internal_remarks,
    current_balance, is_blacklisted, is_deleted
  ) VALUES (
    v_company_id, v_contact_name, v_contact_type, v_phone, v_address,
    v_credit_limit, v_credit_days, v_internal_remarks,
    0, false, false
  )
  RETURNING * INTO v_contact;

  v_contact_id := v_contact.id;

  INSERT INTO public.contact_creation_requests (
    company_id, idempotency_key, request_hash, contact_id
  ) VALUES (
    v_company_id, p_idempotency_key, v_request_hash, v_contact_id
  );

  RETURN jsonb_build_object(
    'success', true,
    'contact', jsonb_build_object(
        'id',v_contact.id,'contact_name',v_contact.contact_name,
        'contact_type',v_contact.contact_type,'phone',v_contact.phone,
        'address',v_contact.address,'internal_remarks',v_contact.internal_remarks,
        'credit_limit',CASE WHEN v_can_read_finance THEN v_contact.credit_limit ELSE NULL END,
        'credit_days',CASE WHEN v_can_read_finance THEN v_contact.credit_days ELSE NULL END,
        'current_balance',CASE WHEN v_can_read_finance THEN v_contact.current_balance ELSE NULL END,
        'is_blacklisted',CASE WHEN v_can_read_finance THEN v_contact.is_blacklisted ELSE NULL END
      ),
    'idempotent_replay', false
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.rpc_create_contact_v1(text,text,text,text,text,numeric,integer,text) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.rpc_create_contact_v1(text,text,text,text,text,numeric,integer,text) TO authenticated;

-- Finance mutations must also cross a permission-checked server boundary.
CREATE OR REPLACE FUNCTION public.rpc_update_customer_v1(
  p_contact_id uuid,p_contact_name text,p_phone text,p_address text,
  p_internal_remarks text,p_credit_limit numeric,p_credit_days integer,p_is_blacklisted boolean
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,extensions,public,pg_temp
AS $function$
DECLARE v_company uuid:=public.current_company_id(); v_id uuid;
BEGIN
  PERFORM public.fn_assert_manual_permission(ARRAY['customers']::text[]);
  PERFORM public.fn_assert_manual_permission(ARRAY['ar']::text[]);
  IF auth.uid() IS NULL OR v_company IS NULL OR p_contact_id IS NULL
     OR p_contact_name IS NULL OR length(btrim(p_contact_name))=0
     OR p_credit_limit IS NULL OR p_credit_limit<0
     OR p_credit_limit::text IN ('NaN','Infinity','-Infinity')
     OR p_credit_days IS NULL OR p_credit_days<0
     OR p_is_blacklisted IS NULL THEN
    RAISE EXCEPTION 'Invalid Customer profile or finance update' USING ERRCODE='22023';
  END IF;
  UPDATE public.contacts SET
    contact_name=btrim(p_contact_name),phone=nullif(btrim(coalesce(p_phone,'')),''),
    address=nullif(btrim(coalesce(p_address,'')),''),
    internal_remarks=nullif(btrim(coalesce(p_internal_remarks,'')),''),
    credit_limit=p_credit_limit,credit_days=p_credit_days,is_blacklisted=p_is_blacklisted
  WHERE id=p_contact_id AND company_id=v_company
    AND lower(btrim(coalesce(contact_type,'')))='customer'
    AND NOT coalesce(is_deleted,false)
  RETURNING id INTO v_id;
  IF v_id IS NULL THEN RAISE EXCEPTION 'Customer not found in active company' USING ERRCODE='42501'; END IF;
  RETURN jsonb_build_object('success',true,'contact_id',v_id);
END;
$function$;

CREATE OR REPLACE FUNCTION public.rpc_update_supplier_v1(
  p_contact_id uuid,p_contact_name text,p_phone text,p_address text,
  p_internal_remarks text,p_credit_limit numeric DEFAULT NULL
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,extensions,public,pg_temp
AS $function$
DECLARE v_company uuid:=public.current_company_id(); v_id uuid;
BEGIN
  PERFORM public.fn_assert_manual_permission(ARRAY['suppliers']::text[]);
  IF p_credit_limit IS NOT NULL THEN
    PERFORM public.fn_assert_manual_permission(ARRAY['ap']::text[]);
    IF p_credit_limit<0 OR p_credit_limit::text IN ('NaN','Infinity','-Infinity') THEN
      RAISE EXCEPTION 'Invalid Supplier credit limit' USING ERRCODE='22023';
    END IF;
  END IF;
  IF auth.uid() IS NULL OR v_company IS NULL OR p_contact_id IS NULL
     OR p_contact_name IS NULL OR length(btrim(p_contact_name))=0 THEN
    RAISE EXCEPTION 'Invalid Supplier profile update' USING ERRCODE='22023';
  END IF;
  UPDATE public.contacts SET
    contact_name=btrim(p_contact_name),phone=nullif(btrim(coalesce(p_phone,'')),''),
    address=nullif(btrim(coalesce(p_address,'')),''),
    internal_remarks=nullif(btrim(coalesce(p_internal_remarks,'')),''),
    credit_limit=coalesce(p_credit_limit,credit_limit)
  WHERE id=p_contact_id AND company_id=v_company
    AND lower(btrim(coalesce(contact_type,'')))='supplier'
    AND NOT coalesce(is_deleted,false)
  RETURNING id INTO v_id;
  IF v_id IS NULL THEN RAISE EXCEPTION 'Supplier not found in active company' USING ERRCODE='42501'; END IF;
  RETURN jsonb_build_object('success',true,'contact_id',v_id);
END;
$function$;

CREATE OR REPLACE FUNCTION public.rpc_delete_customer_v1(p_contact_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,extensions,public,pg_temp
AS $function$
DECLARE v_company uuid:=public.current_company_id(); v_id uuid;
BEGIN
  PERFORM public.fn_assert_manual_permission(ARRAY['customers']::text[]);
  PERFORM public.fn_assert_manual_permission(ARRAY['ar']::text[]);
  IF auth.uid() IS NULL OR v_company IS NULL OR p_contact_id IS NULL THEN
    RAISE EXCEPTION 'Active Customer and company are required' USING ERRCODE='42501';
  END IF;
  UPDATE public.contacts SET is_deleted=true
  WHERE id=p_contact_id AND company_id=v_company
    AND lower(btrim(coalesce(contact_type,'')))='customer'
    AND NOT coalesce(is_deleted,false)
  RETURNING id INTO v_id;
  IF v_id IS NULL THEN RAISE EXCEPTION 'Customer not found or already deleted' USING ERRCODE='P0002'; END IF;
  RETURN jsonb_build_object('success',true,'contact_id',v_id);
END;
$function$;

CREATE OR REPLACE FUNCTION public.rpc_delete_supplier_v1(p_contact_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,extensions,public,pg_temp
AS $function$
DECLARE v_company uuid:=public.current_company_id(); v_id uuid;
BEGIN
  PERFORM public.fn_assert_manual_permission(ARRAY['suppliers']::text[]);
  PERFORM public.fn_assert_manual_permission(ARRAY['ap']::text[]);
  IF auth.uid() IS NULL OR v_company IS NULL OR p_contact_id IS NULL THEN
    RAISE EXCEPTION 'Active Supplier and company are required' USING ERRCODE='42501';
  END IF;
  UPDATE public.contacts SET is_deleted=true
  WHERE id=p_contact_id AND company_id=v_company
    AND lower(btrim(coalesce(contact_type,'')))='supplier'
    AND NOT coalesce(is_deleted,false)
  RETURNING id INTO v_id;
  IF v_id IS NULL THEN RAISE EXCEPTION 'Supplier not found or already deleted' USING ERRCODE='P0002'; END IF;
  RETURN jsonb_build_object('success',true,'contact_id',v_id);
END;
$function$;

REVOKE ALL ON FUNCTION public.rpc_delete_customer_v1(uuid) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.rpc_delete_customer_v1(uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.rpc_delete_supplier_v1(uuid) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.rpc_delete_supplier_v1(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.rpc_update_customer_v1(uuid,text,text,text,text,numeric,integer,boolean) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.rpc_update_customer_v1(uuid,text,text,text,text,numeric,integer,boolean) TO authenticated;
REVOKE ALL ON FUNCTION public.rpc_update_supplier_v1(uuid,text,text,text,text,numeric) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.rpc_update_supplier_v1(uuid,text,text,text,text,numeric) TO authenticated;

REVOKE ALL ON FUNCTION public.rpc_contacts_page_v1(uuid,text,text,boolean,integer,integer)
  FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.rpc_contacts_page_v1(uuid,text,text,boolean,integer,integer)
  TO authenticated;

-- Remove broad table SELECT and any inherited column SELECT grants. Keep only the
-- profile columns required by Customer/Supplier/POS selectors and scoped updates.
REVOKE SELECT ON TABLE public.contacts FROM authenticated;
REVOKE SELECT (id,company_id,contact_name,contact_type,phone,address,is_blacklisted,
  blacklist_reason,credit_limit,credit_days,current_balance,internal_remarks,
  created_at,is_deleted,telegram_chat_id) ON TABLE public.contacts FROM authenticated;
GRANT SELECT (id,company_id,contact_name,contact_type,phone,address,internal_remarks,
  created_at,is_deleted) ON TABLE public.contacts TO authenticated;
REVOKE UPDATE (is_blacklisted,blacklist_reason,credit_limit,credit_days)
  ON TABLE public.contacts FROM authenticated;
REVOKE UPDATE (is_deleted) ON TABLE public.contacts FROM authenticated;
REVOKE DELETE ON TABLE public.contacts FROM authenticated;

NOTIFY pgrst,'reload schema';
COMMIT;
