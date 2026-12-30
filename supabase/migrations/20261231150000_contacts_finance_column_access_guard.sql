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

NOTIFY pgrst,'reload schema';
COMMIT;
