-- New company creation establishes the business Owner, not a delegated Admin.
-- Existing profiles are deliberately untouched; current Admin accounts remain Admin.

CREATE OR REPLACE FUNCTION public.fn_signup_create_company(
  p_auth_user_id text,
  p_company_name text,
  p_full_name text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid;
BEGIN
  INSERT INTO public.companies(name)
  VALUES (p_company_name)
  RETURNING id INTO v_company_id;

  INSERT INTO public.profiles(
    auth_user_id, company_id, full_name, role, login_pin, is_active
  )
  VALUES (
    p_auth_user_id,
    v_company_id,
    p_full_name,
    'Owner',
    extensions.crypt('0000', extensions.gen_salt('bf')),
    true
  );

  RETURN v_company_id;
END;
$function$;

-- Keep the legacy Auth trigger safe if it is attached by a future deployment.
-- The current production signup API provisions profiles explicitly.
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid;
  v_company_name text;
BEGIN
  v_company_name := split_part(NEW.email, '@', 1) || '''s Company';

  INSERT INTO public.companies(name, created_at)
  VALUES (v_company_name, now())
  RETURNING id INTO v_company_id;

  INSERT INTO public.profiles(
    auth_user_id, company_id, full_name,
    role, login_pin, is_active, is_deleted, created_at
  )
  VALUES (
    NEW.id::text,
    v_company_id,
    coalesce(NEW.raw_user_meta_data->>'full_name', split_part(NEW.email, '@', 1)),
    'Owner',
    extensions.crypt('0000', extensions.gen_salt('bf')),
    true,
    false,
    now()
  );

  RETURN NEW;
END;
$function$;
