-- Bank/Cash Integrity PR #2: controlled zero-balance bank-account creation.
-- This migration is additive and must be deployed only through the separately approved
-- Production migration process. It deliberately does not post opening balances.

BEGIN;

DO $preflight$
DECLARE
  v_account_columns integer;
  v_type_columns integer;
BEGIN
  IF to_regclass('public.companies') IS NULL
     OR to_regclass('public.bank_accounts') IS NULL
     OR to_regclass('public.bank_account_types') IS NULL
     OR to_regprocedure('public.current_company_id()') IS NULL
     OR to_regprocedure('public.fn_assert_manual_permission(text[])') IS NULL THEN
    RAISE EXCEPTION 'Controlled bank-account creation prerequisites are missing';
  END IF;

  SELECT count(*) INTO v_account_columns
  FROM information_schema.columns
  WHERE table_schema='public' AND table_name='bank_accounts'
    AND column_name IN ('id','company_id','account_type_id','account_name','account_number',
                        'opening_balance','current_balance','is_active','is_deleted');
  IF v_account_columns <> 10 THEN
    RAISE EXCEPTION 'Bank-account table does not match the controlled creation contract';
  END IF;

  SELECT count(*) INTO v_type_columns
  FROM information_schema.columns
  WHERE table_schema='public' AND table_name='bank_account_types'
    AND column_name IN ('id','company_id','is_active');
  IF v_type_columns <> 3 THEN
    RAISE EXCEPTION 'Bank-account type table does not match the controlled creation contract';
  END IF;
END;
$preflight$;

CREATE TABLE IF NOT EXISTS public.bank_account_creation_requests (
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  idempotency_key text NOT NULL,
  request_hash text NOT NULL CHECK (request_hash ~ '^[0-9a-f]{64}$'),
  bank_account_id uuid NOT NULL REFERENCES public.bank_accounts(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (company_id, idempotency_key),
  CHECK (length(idempotency_key) BETWEEN 8 AND 128)
);

ALTER TABLE public.bank_account_creation_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.bank_account_creation_requests
  FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.rpc_create_bank_account_v1(
  p_idempotency_key text,
  p_account_name text,
  p_account_type_id uuid,
  p_account_number text DEFAULT NULL,
  p_is_active boolean DEFAULT true
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid;
  v_account_id uuid;
  v_existing_account_id uuid;
  v_existing_hash text;
  v_request_hash text;
  v_account_name text;
  v_account_number text;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  v_company_id := public.current_company_id();
  IF v_company_id IS NULL THEN
    RAISE EXCEPTION 'Active company context required' USING ERRCODE = '42501';
  END IF;
  PERFORM public.fn_assert_manual_permission(ARRAY['bank_accounts']::text[]);

  IF p_idempotency_key IS NULL
     OR p_idempotency_key <> btrim(p_idempotency_key)
     OR length(p_idempotency_key) < 8
     OR length(p_idempotency_key) > 128 THEN
    RAISE EXCEPTION 'A valid idempotency key is required' USING ERRCODE = '22023';
  END IF;

  v_account_name := nullif(btrim(p_account_name), '');
  v_account_number := nullif(btrim(p_account_number), '');
  IF v_account_name IS NULL OR length(v_account_name) > 120 THEN
    RAISE EXCEPTION 'Account name must contain 1 to 120 characters' USING ERRCODE = '22023';
  END IF;
  IF v_account_number IS NOT NULL AND length(v_account_number) > 100 THEN
    RAISE EXCEPTION 'Account number must not exceed 100 characters' USING ERRCODE = '22023';
  END IF;
  IF p_account_type_id IS NULL OR p_is_active IS NULL THEN
    RAISE EXCEPTION 'Account type and active status are required' USING ERRCODE = '22023';
  END IF;

  v_request_hash := encode(digest(convert_to(jsonb_build_object(
    'account_name', v_account_name,
    'account_number', v_account_number,
    'account_type_id', p_account_type_id,
    'is_active', p_is_active,
    'opening_balance', 0,
    'current_balance', 0
  )::text, 'UTF8'), 'sha256'), 'hex');

  PERFORM pg_advisory_xact_lock(
    hashtextextended(v_company_id::text || ':bank-account-create:' || p_idempotency_key, 0)
  );

  SELECT r.request_hash, r.bank_account_id
    INTO v_existing_hash, v_existing_account_id
  FROM public.bank_account_creation_requests r
  WHERE r.company_id = v_company_id
    AND r.idempotency_key = p_idempotency_key
  FOR UPDATE;

  IF FOUND THEN
    IF v_existing_hash IS DISTINCT FROM v_request_hash THEN
      RAISE EXCEPTION 'Idempotency key was already used with a different bank-account payload'
        USING ERRCODE = '22023';
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM public.bank_accounts a
      WHERE a.id = v_existing_account_id
        AND a.company_id = v_company_id
    ) THEN
      RAISE EXCEPTION 'Idempotent bank-account record is inconsistent; manual review required'
        USING ERRCODE = '55000';
    END IF;
    RETURN jsonb_build_object(
      'success', true,
      'bank_account_id', v_existing_account_id,
      'idempotent_replay', true
    );
  END IF;

  -- Serialize against concurrent account-type deactivation or tenant reassignment.
  PERFORM 1
  FROM public.bank_account_types t
  WHERE t.id = p_account_type_id
    AND coalesce(t.is_active, true) = true
    AND (t.company_id IS NULL OR t.company_id = v_company_id)
  FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Account type is inactive or does not belong to the active company'
      USING ERRCODE = '42501';
  END IF;

  -- Creation is metadata-only. No opening journal, GL contra account, or balance
  -- initialization beyond zero is permitted until the company-wide policy is approved.
  INSERT INTO public.bank_accounts (
    company_id, account_type_id, account_name, account_number,
    opening_balance, current_balance, is_active, is_deleted
  ) VALUES (
    v_company_id, p_account_type_id, v_account_name, v_account_number,
    0, 0, p_is_active, false
  )
  RETURNING id INTO v_account_id;

  INSERT INTO public.bank_account_creation_requests (
    company_id, idempotency_key, request_hash, bank_account_id
  ) VALUES (
    v_company_id, p_idempotency_key, v_request_hash, v_account_id
  );

  RETURN jsonb_build_object(
    'success', true,
    'bank_account_id', v_account_id,
    'idempotent_replay', false
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.rpc_create_bank_account_v1(text, text, uuid, text, boolean)
  FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.rpc_create_bank_account_v1(text, text, uuid, text, boolean)
  TO authenticated;

-- The metadata update allowlist includes account_type_id. Guard that reference at
-- the database boundary so a direct UPDATE cannot attach another tenant's type.
CREATE OR REPLACE FUNCTION public.fn_guard_bank_account_type_tenant()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
BEGIN
  IF TG_OP = 'INSERT'
     OR NEW.account_type_id IS DISTINCT FROM OLD.account_type_id
     OR NEW.company_id IS DISTINCT FROM OLD.company_id THEN
    PERFORM 1
    FROM public.bank_account_types t
    WHERE t.id = NEW.account_type_id
      AND coalesce(t.is_active, true) = true
      AND (t.company_id IS NULL OR t.company_id = NEW.company_id)
    FOR SHARE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Account type must be active and global or owned by the bank account company'
        USING ERRCODE = '42501';
    END IF;
  END IF;
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.fn_guard_bank_account_type_tenant()
  FROM PUBLIC, anon, authenticated, service_role;
DROP TRIGGER IF EXISTS trg_guard_bank_account_type_tenant ON public.bank_accounts;
CREATE TRIGGER trg_guard_bank_account_type_tenant
BEFORE INSERT OR UPDATE OF account_type_id, company_id ON public.bank_accounts
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_bank_account_type_tenant();

-- Remove direct client writes, including any column-level INSERT grants.
REVOKE INSERT, DELETE, UPDATE ON TABLE public.bank_accounts
  FROM PUBLIC, anon, authenticated;
REVOKE INSERT (id, company_id, account_type_id, account_name, account_number,
  opening_balance, current_balance, is_active, is_deleted, created_at)
  ON TABLE public.bank_accounts FROM PUBLIC, anon, authenticated;
REVOKE UPDATE (id, company_id, account_type_id, account_name, account_number,
  opening_balance, current_balance, is_active, is_deleted, created_at)
  ON TABLE public.bank_accounts FROM PUBLIC, anon, authenticated;

-- Preserve read access for existing finance workflows and the exact metadata/status
-- update allowlist already documented by PR #1.
GRANT SELECT ON TABLE public.bank_accounts TO authenticated;
GRANT UPDATE (account_name, account_number, account_type_id, is_active, is_deleted)
  ON TABLE public.bank_accounts TO authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
