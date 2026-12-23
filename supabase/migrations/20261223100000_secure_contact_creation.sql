-- Secure authenticated Customer/Supplier creation without granting direct contacts INSERT.
-- Company identity and module permission are resolved exclusively from the Auth session.
BEGIN;

DO $preflight$
DECLARE
  v_columns integer;
BEGIN
  IF to_regclass('public.companies') IS NULL
     OR to_regclass('public.contacts') IS NULL
     OR to_regclass('public.profiles') IS NULL
     OR to_regprocedure('public.current_company_id()') IS NULL
     OR to_regprocedure('public.fn_assert_manual_permission(text[])') IS NULL THEN
    RAISE EXCEPTION 'Secure contact creation prerequisites are missing';
  END IF;

  SELECT count(*) INTO v_columns
  FROM information_schema.columns
  WHERE table_schema='public' AND table_name='contacts'
    AND column_name IN (
      'id','company_id','contact_name','contact_type','phone','address',
      'credit_limit','credit_days','current_balance','internal_remarks',
      'is_blacklisted','is_deleted','blacklist_reason','created_at','telegram_chat_id'
    );
  IF v_columns <> 15 THEN
    RAISE EXCEPTION 'Contacts schema does not match the secure creation contract';
  END IF;
END;
$preflight$;

CREATE TABLE IF NOT EXISTS public.contact_creation_requests (
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  idempotency_key text NOT NULL CHECK (length(idempotency_key) BETWEEN 8 AND 128),
  request_hash text NOT NULL CHECK (request_hash ~ '^[0-9a-f]{64}$'),
  contact_id uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (company_id, idempotency_key)
);

ALTER TABLE public.contact_creation_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.contact_creation_requests
  FROM PUBLIC, anon, authenticated, service_role;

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
    PERFORM public.fn_assert_manual_permission(ARRAY['customers','ar']::text[]);
  ELSE
    PERFORM public.fn_assert_manual_permission(ARRAY['suppliers','ap','damaged_stock']::text[]);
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
      'contact', to_jsonb(v_contact),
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
    'contact', to_jsonb(v_contact),
    'idempotent_replay', false
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.rpc_create_contact_v1(text,text,text,text,text,numeric,integer,text)
  FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.rpc_create_contact_v1(text,text,text,text,text,numeric,integer,text)
  TO authenticated;

-- Keep direct INSERT closed, including any legacy column-level grants.
REVOKE INSERT ON TABLE public.contacts FROM PUBLIC, anon, authenticated;
REVOKE INSERT (
  id, company_id, contact_name, contact_type, phone, address,
  is_blacklisted, blacklist_reason, credit_limit, credit_days,
  current_balance, internal_remarks, created_at, is_deleted, telegram_chat_id
) ON TABLE public.contacts FROM PUBLIC, anon, authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
