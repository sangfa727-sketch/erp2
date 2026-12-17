-- Company deletion must be authorized by an Owner in the active tenant,
-- not by an Owner profile belonging to another company that shares the Auth identity.
CREATE OR REPLACE FUNCTION public.fn_delete_own_account()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  v_company_id := public.current_company_id();
  IF v_company_id IS NULL THEN
    RAISE EXCEPTION 'Active company profile not found' USING ERRCODE = '42501';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.auth_user_id = auth.uid()::text
      AND p.company_id = v_company_id
      AND lower(btrim(coalesce(p.role, ''))) = 'owner'
      AND coalesce(p.is_active, true) = true
      AND coalesce(p.is_deleted, false) = false
  ) THEN
    RAISE EXCEPTION 'Only the active Owner of this company can delete the company account'
      USING ERRCODE = '42501';
  END IF;

  -- Preserve the existing audited deletion implementation and transactional order.
  PERFORM public.fn_delete_own_account_legacy();
END;
$function$;

REVOKE ALL ON FUNCTION public.fn_delete_own_account() FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.fn_delete_own_account() TO authenticated;
