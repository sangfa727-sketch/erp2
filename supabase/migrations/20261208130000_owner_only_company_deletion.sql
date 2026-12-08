-- Company-wide deletion is an irreversible owner-level operation.
-- Preserve the existing audited deletion implementation, but make it callable
-- only through an Owner-checked public entrypoint.

DO $migration$
BEGIN
  IF to_regprocedure('public.fn_delete_own_account_legacy()') IS NULL THEN
    IF to_regprocedure('public.fn_delete_own_account()') IS NULL THEN
      RAISE EXCEPTION 'Expected existing fn_delete_own_account() implementation was not found';
    END IF;
    ALTER FUNCTION public.fn_delete_own_account() RENAME TO fn_delete_own_account_legacy;
  END IF;
END;
$migration$;

-- The legacy destructive implementation must never be callable directly by API roles.
REVOKE ALL ON FUNCTION public.fn_delete_own_account_legacy() FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.fn_delete_own_account()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
DECLARE
  v_role text;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  SELECT lower(btrim(coalesce(p.role, '')))
    INTO v_role
  FROM public.profiles p
  WHERE p.auth_user_id = auth.uid()::text
    AND coalesce(p.is_active, true) = true
    AND coalesce(p.is_deleted, false) = false
  ORDER BY p.created_at NULLS LAST, p.id
  LIMIT 1;

  IF coalesce(v_role, '') <> 'owner' THEN
    RAISE EXCEPTION 'Only the company Owner can delete the company account'
      USING ERRCODE = '42501';
  END IF;

  -- Keep the existing deletion transaction and its audited data-cleanup order.
  PERFORM public.fn_delete_own_account_legacy();
END;
$function$;

REVOKE ALL ON FUNCTION public.fn_delete_own_account() FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.fn_delete_own_account() TO authenticated;
