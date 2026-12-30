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
SET search_path = pg_catalog, public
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

NOTIFY pgrst,'reload schema';
COMMIT;
