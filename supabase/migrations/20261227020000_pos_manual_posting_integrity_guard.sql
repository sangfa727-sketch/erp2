-- Source-scoped, commit-time financial integrity for new POS and Manual AR postings.
-- Existing transactions remain NULL-scoped and are not backfilled or revalidated.
ALTER TABLE public.transactions
  ADD COLUMN IF NOT EXISTS posting_source text,
  ADD COLUMN IF NOT EXISTS posting_integrity_finalized boolean NOT NULL DEFAULT false;

DO $constraint$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid='public.transactions'::regclass
      AND conname='transactions_posting_source_check'
  ) THEN
    ALTER TABLE public.transactions
      ADD CONSTRAINT transactions_posting_source_check
      CHECK (posting_source IS NULL OR posting_source IN ('pos_sale','manual_ar'));
  END IF;
END
$constraint$;

CREATE OR REPLACE FUNCTION public.fn_assert_posted_transaction_integrity(p_transaction_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_tx public.transactions%ROWTYPE;
  v_item_count bigint;
  v_item_total numeric(18,2);
  v_item_cogs numeric(18,2);
  v_ledger_count bigint;
  v_debit numeric(18,2);
  v_credit numeric(18,2);
  v_revenue numeric(18,2);
  v_ar_debit numeric(18,2);
  v_cash_net numeric(18,2);
  v_cogs_debit numeric(18,2);
  v_inventory_credit numeric(18,2);
BEGIN
  IF p_transaction_id IS NULL THEN RETURN; END IF;

  SELECT * INTO v_tx
  FROM public.transactions
  WHERE id = p_transaction_id
  FOR UPDATE;

  IF NOT FOUND OR NOT coalesce(v_tx.is_posted, false) OR v_tx.posting_source IS NULL THEN
    RETURN; -- Preserve legacy rows and unposted drafts.
  END IF;

  IF v_tx.posting_source NOT IN ('pos_sale','manual_ar')
     OR v_tx.ledger_entry_group_id IS NULL
     OR v_tx.total_amount IS NULL
     OR v_tx.total_amount::text IN ('NaN','Infinity','-Infinity') THEN
    RAISE EXCEPTION 'Posted transaction % has invalid source or header evidence', p_transaction_id
      USING ERRCODE='23514';
  END IF;

  IF v_tx.customer_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.contacts c
    WHERE c.id=v_tx.customer_id AND c.company_id=v_tx.company_id
  ) THEN
    RAISE EXCEPTION 'Posted transaction % references a missing or cross-company customer', p_transaction_id
      USING ERRCODE='23514';
  END IF;
  IF v_tx.posting_source='manual_ar' AND v_tx.customer_id IS NULL THEN
    RAISE EXCEPTION 'Manual AR transaction % requires a customer', p_transaction_id
      USING ERRCODE='23514';
  END IF;

  IF v_tx.bank_account_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.bank_accounts b
    WHERE b.id=v_tx.bank_account_id AND b.company_id=v_tx.company_id
  ) THEN
    RAISE EXCEPTION 'Posted transaction % references a missing or cross-company bank account', p_transaction_id
      USING ERRCODE='23514';
  END IF;

  SELECT count(*),
         round(coalesce(sum(quantity * unit_price),0),2),
         round(coalesce(sum(quantity * coalesce(cost_at_sale,0)),0),2)
  INTO v_item_count, v_item_total, v_item_cogs
  FROM public.transaction_items
  WHERE transaction_id = p_transaction_id;

  SELECT count(*),
         round(coalesce(sum(debit),0),2),
         round(coalesce(sum(credit),0),2),
         round(coalesce(sum(credit) FILTER (WHERE account_code='4000'),0),2),
         round(coalesce(sum(debit) FILTER (WHERE account_code='1100'),0),2),
         round(coalesce(sum(debit-credit) FILTER (WHERE account_code='1001'),0),2),
         round(coalesce(sum(debit) FILTER (WHERE account_code='5000'),0),2),
         round(coalesce(sum(credit) FILTER (WHERE account_code='1200'),0),2)
  INTO v_ledger_count, v_debit, v_credit, v_revenue, v_ar_debit,
       v_cash_net, v_cogs_debit, v_inventory_credit
  FROM public.ledger
  WHERE entry_group_id = v_tx.ledger_entry_group_id
    AND reversal_of_entry_group_id IS NULL;

  IF EXISTS (
    SELECT 1 FROM public.ledger l
    WHERE l.entry_group_id = v_tx.ledger_entry_group_id
      AND (l.company_id IS DISTINCT FROM v_tx.company_id
        OR l.ref_id IS DISTINCT FROM p_transaction_id
        OR l.reversal_of_entry_group_id IS NOT NULL)
  ) THEN
    RAISE EXCEPTION 'Posted transaction % has cross-tenant or unlinked original ledger rows', p_transaction_id
      USING ERRCODE='23514';
  END IF;

  IF v_tx.posting_source = 'pos_sale' AND EXISTS (
    SELECT 1
    FROM public.transaction_items ti
    LEFT JOIN public.products p
      ON p.id = ti.product_id
     AND p.company_id = v_tx.company_id
    WHERE ti.transaction_id = p_transaction_id
      AND (p.id IS NULL
        OR ti.quantity IS NULL
        OR ti.unit_price IS NULL
        OR ti.cost_at_sale IS NULL
        OR ti.quantity <= 0
        OR ti.quantity::text IN ('NaN','Infinity','-Infinity')
        OR ti.unit_price < 0
        OR ti.unit_price::text IN ('NaN','Infinity','-Infinity')
        OR coalesce(ti.cost_at_sale,0) < 0
        OR coalesce(ti.cost_at_sale,0)::text IN ('NaN','Infinity','-Infinity'))
  ) THEN
    RAISE EXCEPTION 'POS transaction % contains invalid or cross-company item evidence', p_transaction_id
      USING ERRCODE='23514';
  END IF;

  IF v_tx.posting_source = 'pos_sale' THEN
    IF v_item_count = 0 OR abs(v_item_total - v_tx.total_amount) > 0.05 THEN
      RAISE EXCEPTION 'POS transaction % item lines do not reconcile to total', p_transaction_id
        USING ERRCODE='23514';
    END IF;
    IF v_ledger_count = 0 AND (v_tx.total_amount <> 0 OR v_item_cogs <> 0) THEN
      RAISE EXCEPTION 'POS transaction % is missing original ledger evidence', p_transaction_id
        USING ERRCODE='23514';
    END IF;
    IF v_revenue <> round(v_tx.total_amount,2)
       OR v_ar_debit < 0 OR v_ar_debit > round(v_tx.total_amount,2)
       OR v_cash_net + v_ar_debit <> round(v_tx.total_amount,2)
       OR v_cogs_debit <> v_item_cogs
       OR v_inventory_credit <> v_item_cogs
       OR abs(v_debit - v_credit) > 0.01 THEN
      RAISE EXCEPTION 'POS transaction % ledger totals do not reconcile', p_transaction_id
        USING ERRCODE='23514';
    END IF;
    IF EXISTS (
      SELECT 1 FROM public.ledger l
      WHERE l.entry_group_id=v_tx.ledger_entry_group_id
        AND l.reversal_of_entry_group_id IS NULL
        AND l.account_code NOT IN ('1001','1100','1200','4000','5000')
    ) THEN
      RAISE EXCEPTION 'POS transaction % contains an unexpected original ledger account', p_transaction_id
        USING ERRCODE='23514';
    END IF;
  ELSIF v_tx.posting_source = 'manual_ar' THEN
    IF v_item_count <> 0 OR v_ledger_count <> 2
       OR v_ar_debit <> round(v_tx.total_amount,2)
       OR v_revenue <> round(v_tx.total_amount,2)
       OR abs(v_debit - v_credit) > 0.01
       OR EXISTS (
         SELECT 1 FROM public.ledger l
         WHERE l.entry_group_id=v_tx.ledger_entry_group_id
           AND l.reversal_of_entry_group_id IS NULL
           AND l.account_code NOT IN ('1100','4000')
       ) THEN
      RAISE EXCEPTION 'Manual AR transaction % does not reconcile to its AR/revenue journal', p_transaction_id
        USING ERRCODE='23514';
    END IF;
  END IF;

  -- Finalize the immutable source evidence only after every deferred check passes.
  -- This prevents later item/ledger inserts from rewriting an already-committed sale.
  IF NOT v_tx.posting_integrity_finalized THEN
    UPDATE public.transactions
    SET posting_integrity_finalized=true
    WHERE id=p_transaction_id AND posting_integrity_finalized=false;
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION public.fn_guard_posting_source()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
BEGIN
  IF TG_OP='DELETE' THEN
    IF OLD.is_posted IS TRUE AND OLD.posting_source IS NOT NULL
       AND current_setting('app.audit_archive_reason', true) IS DISTINCT FROM 'company_deletion' THEN
      RAISE EXCEPTION 'Source-scoped posted transactions cannot be deleted; use reversal or void workflow'
        USING ERRCODE='23514';
    END IF;
    RETURN OLD;
  END IF;

  IF NEW.posting_integrity_finalized IS TRUE
     AND (NEW.posting_source IS NULL OR NEW.is_posted IS DISTINCT FROM true) THEN
    RAISE EXCEPTION 'Only a validated posted transaction can be finalized'
      USING ERRCODE='23514';
  END IF;
  IF TG_OP='INSERT' AND NEW.posting_integrity_finalized IS TRUE THEN
    RAISE EXCEPTION 'Posting integrity finalization is internal-only'
      USING ERRCODE='23514';
  END IF;
  IF TG_OP='UPDATE' AND NEW.posting_integrity_finalized IS DISTINCT FROM OLD.posting_integrity_finalized
     AND (NEW.posting_integrity_finalized IS NOT TRUE OR pg_trigger_depth() <= 1) THEN
    RAISE EXCEPTION 'Posting integrity finalization is internal-only'
      USING ERRCODE='23514';
  END IF;

  IF NEW.is_posted IS TRUE AND NEW.posting_source IS NULL
     AND (TG_OP='INSERT' OR OLD.is_posted IS DISTINCT FROM true) THEN
    RAISE EXCEPTION 'New posted transactions require posting_source'
      USING ERRCODE='23514';
  END IF;
  IF NEW.posting_source IS NOT NULL AND NEW.posting_source NOT IN ('pos_sale','manual_ar') THEN
    RAISE EXCEPTION 'Invalid posting_source'
      USING ERRCODE='23514';
  END IF;
  IF NEW.posting_source IS NOT NULL AND NEW.payment_type IS NOT NULL
     AND NEW.payment_type NOT IN ('cash','bank','credit','split') THEN
    RAISE EXCEPTION 'Invalid posted transaction payment type'
      USING ERRCODE='23514';
  END IF;
  IF NEW.posting_source IS NOT NULL AND (
       NEW.amount_received IS NULL
       OR NEW.amount_received < 0
       OR NEW.amount_received > NEW.total_amount
       OR NEW.amount_received::text IN ('NaN','Infinity','-Infinity')
  ) THEN
    RAISE EXCEPTION 'Source-scoped posted received amount must be finite and within the transaction total'
      USING ERRCODE='23514';
  END IF;

  IF TG_OP='UPDATE' AND OLD.posting_source IS NOT NULL AND OLD.is_posted IS TRUE THEN
    IF NEW.posting_source IS DISTINCT FROM OLD.posting_source
       OR NEW.is_posted IS DISTINCT FROM true
       OR NEW.id IS DISTINCT FROM OLD.id
       OR NEW.company_id IS DISTINCT FROM OLD.company_id
       OR NEW.customer_id IS DISTINCT FROM OLD.customer_id
       OR NEW.staff_id IS DISTINCT FROM OLD.staff_id
       OR NEW.created_at IS DISTINCT FROM OLD.created_at
       OR NEW.total_amount IS DISTINCT FROM OLD.total_amount
       OR NEW.ledger_entry_group_id IS DISTINCT FROM OLD.ledger_entry_group_id THEN
      RAISE EXCEPTION 'Posted transaction source and financial header fields are immutable'
        USING ERRCODE='23514';
    END IF;
    IF OLD.payment_type IS NOT NULL AND (
         NEW.payment_type IS DISTINCT FROM OLD.payment_type
         OR NEW.bank_account_id IS DISTINCT FROM OLD.bank_account_id
       ) THEN
      RAISE EXCEPTION 'Posted transaction payment source metadata is immutable after assignment'
        USING ERRCODE='23514';
    END IF;
    IF OLD.bank_account_id IS NOT NULL AND NEW.bank_account_id IS DISTINCT FROM OLD.bank_account_id THEN
      RAISE EXCEPTION 'Posted transaction bank account is immutable after assignment'
        USING ERRCODE='23514';
    END IF;
    IF OLD.is_reversed IS TRUE AND NEW.is_reversed IS DISTINCT FROM true THEN
      RAISE EXCEPTION 'A reversed posted transaction cannot be un-reversed'
        USING ERRCODE='23514';
    END IF;
    IF NEW.amount_received < OLD.amount_received THEN
      RAISE EXCEPTION 'Posted transaction received amount cannot decrease'
        USING ERRCODE='23514';
    END IF;
  ELSIF TG_OP='UPDATE' AND OLD.posting_source IS NOT NULL
     AND NEW.posting_source IS DISTINCT FROM OLD.posting_source THEN
    RAISE EXCEPTION 'posting_source is immutable after assignment'
      USING ERRCODE='23514';
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.fn_lock_posted_transaction_child()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_source text;
  v_finalized boolean;
  v_group uuid;
BEGIN
  IF TG_TABLE_NAME='transaction_items' THEN
    IF TG_OP='UPDATE' AND OLD.transaction_id IS DISTINCT FROM NEW.transaction_id THEN
      SELECT posting_source, posting_integrity_finalized
        INTO v_source, v_finalized
      FROM public.transactions WHERE id=OLD.transaction_id FOR UPDATE;
      IF v_source IS NOT NULL THEN
        RAISE EXCEPTION 'A source-scoped transaction item cannot be reassigned'
          USING ERRCODE='23514';
      END IF;
      SELECT posting_source, posting_integrity_finalized
        INTO v_source, v_finalized
      FROM public.transactions WHERE id=NEW.transaction_id FOR UPDATE;
      IF v_source IS NOT NULL THEN
        RAISE EXCEPTION 'A source-scoped transaction item cannot be reassigned'
          USING ERRCODE='23514';
      END IF;
    END IF;

    IF TG_OP <> 'INSERT' THEN
      SELECT posting_source, posting_integrity_finalized
        INTO v_source, v_finalized
      FROM public.transactions WHERE id=OLD.transaction_id FOR UPDATE;
      IF v_source IS NOT NULL AND v_finalized IS TRUE
         AND current_setting('app.audit_archive_reason', true) IS DISTINCT FROM 'company_deletion' THEN
        RAISE EXCEPTION 'Finalized POS item evidence is immutable'
          USING ERRCODE='23514';
      END IF;
    END IF;
    IF TG_OP <> 'DELETE' THEN
      SELECT posting_source, posting_integrity_finalized
        INTO v_source, v_finalized
      FROM public.transactions WHERE id=NEW.transaction_id FOR UPDATE;
      IF v_source IS NOT NULL AND v_finalized IS TRUE
         AND current_setting('app.audit_archive_reason', true) IS DISTINCT FROM 'company_deletion' THEN
        RAISE EXCEPTION 'Finalized POS item evidence is immutable'
          USING ERRCODE='23514';
      END IF;
    END IF;
  ELSIF TG_TABLE_NAME='ledger' AND TG_OP='INSERT' THEN
    SELECT posting_source, posting_integrity_finalized, ledger_entry_group_id
      INTO v_source, v_finalized, v_group
    FROM public.transactions
    WHERE id=NEW.ref_id AND posting_source IS NOT NULL
    FOR UPDATE;
    IF v_source IS NOT NULL AND v_finalized IS TRUE
       AND NEW.reversal_of_entry_group_id IS DISTINCT FROM v_group THEN
      RAISE EXCEPTION 'Finalized posting ledger group is immutable; only its linked reversal group may reference the transaction'
        USING ERRCODE='23514';
    END IF;
    IF v_source IS NOT NULL AND v_finalized IS TRUE
       AND NEW.entry_group_id=v_group THEN
      RAISE EXCEPTION 'Finalized original posting ledger group is immutable'
        USING ERRCODE='23514';
    END IF;
  END IF;
  IF TG_OP='DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.fn_validate_posted_transaction_integrity_trigger()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
BEGIN
  IF TG_TABLE_NAME='transactions' THEN
    IF TG_OP <> 'INSERT' THEN
      PERFORM public.fn_assert_posted_transaction_integrity(OLD.id);
    END IF;
    IF TG_OP <> 'DELETE' THEN
      PERFORM public.fn_assert_posted_transaction_integrity(NEW.id);
    END IF;
  ELSIF TG_TABLE_NAME='transaction_items' THEN
    IF TG_OP <> 'INSERT' THEN
      PERFORM public.fn_assert_posted_transaction_integrity(OLD.transaction_id);
    END IF;
    IF TG_OP <> 'DELETE' THEN
      PERFORM public.fn_assert_posted_transaction_integrity(NEW.transaction_id);
    END IF;
  ELSIF TG_TABLE_NAME='ledger' THEN
    PERFORM public.fn_assert_posted_transaction_integrity(NEW.ref_id);
  END IF;
  IF TG_OP='DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trg_guard_posting_source ON public.transactions;
CREATE TRIGGER trg_guard_posting_source
BEFORE INSERT OR UPDATE OR DELETE ON public.transactions
FOR EACH ROW EXECUTE FUNCTION public.fn_guard_posting_source();

DROP TRIGGER IF EXISTS trg_lock_posted_transaction_item ON public.transaction_items;
CREATE TRIGGER trg_lock_posted_transaction_item
BEFORE INSERT OR UPDATE OR DELETE ON public.transaction_items
FOR EACH ROW EXECUTE FUNCTION public.fn_lock_posted_transaction_child();

DROP TRIGGER IF EXISTS trg_lock_posted_transaction_ledger ON public.ledger;
CREATE TRIGGER trg_lock_posted_transaction_ledger
BEFORE INSERT ON public.ledger
FOR EACH ROW EXECUTE FUNCTION public.fn_lock_posted_transaction_child();

DROP TRIGGER IF EXISTS trg_validate_posted_transaction ON public.transactions;
CREATE CONSTRAINT TRIGGER trg_validate_posted_transaction
AFTER INSERT OR UPDATE OR DELETE ON public.transactions
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_posted_transaction_integrity_trigger();

DROP TRIGGER IF EXISTS trg_validate_posted_transaction_items ON public.transaction_items;
CREATE CONSTRAINT TRIGGER trg_validate_posted_transaction_items
AFTER INSERT OR UPDATE OR DELETE ON public.transaction_items
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_posted_transaction_integrity_trigger();

DROP TRIGGER IF EXISTS trg_validate_posted_transaction_ledger ON public.ledger;
CREATE CONSTRAINT TRIGGER trg_validate_posted_transaction_ledger
AFTER INSERT ON public.ledger
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION public.fn_validate_posted_transaction_integrity_trigger();

REVOKE ALL ON FUNCTION public.fn_assert_posted_transaction_integrity(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_guard_posting_source() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_lock_posted_transaction_child() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_validate_posted_transaction_integrity_trigger() FROM PUBLIC, anon, authenticated, service_role;

-- Patch each supported posted-transaction writer exactly once. Fail closed if its
-- body differs from the audited definition; this also makes re-application safe.
DO $patch$
DECLARE
  v_signature text;
  v_definition text;
  v_old text;
  v_new text;
  v_old_count integer;
  v_new_count integer;
BEGIN
  FOREACH v_signature IN ARRAY ARRAY[
    'public.rpc_post_pos_sale_from_draft(uuid,text,jsonb)',
    'public.rpc_record_sale(uuid,uuid,uuid,jsonb,text,numeric)',
    'public.rpc_create_manual_ar(text,uuid,numeric,date,text)'
  ]
  LOOP
    IF to_regprocedure(v_signature) IS NULL THEN
      RAISE EXCEPTION 'Posting integrity prerequisite missing: %', v_signature;
    END IF;

    IF v_signature='public.rpc_post_pos_sale_from_draft(uuid,text,jsonb)' THEN
      v_old := $old$INSERT INTO public.transactions(id, company_id, customer_id, staff_id, total_amount, amount_received, is_posted, created_at, ledger_entry_group_id)
  VALUES (v_trans_id, v_company_id, v_customer_id, v_staff_id, v_grand_total, v_amount_paid, true, v_occurred_at, v_entry_group_id);$old$;
      v_new := $new$INSERT INTO public.transactions(id, company_id, customer_id, staff_id, total_amount, amount_received, is_posted, created_at, ledger_entry_group_id, posting_source)
  VALUES (v_trans_id, v_company_id, v_customer_id, v_staff_id, v_grand_total, v_amount_paid, true, v_occurred_at, v_entry_group_id, 'pos_sale');$new$;
    ELSIF v_signature='public.rpc_record_sale(uuid,uuid,uuid,jsonb,text,numeric)' THEN
      v_old := $old$INSERT INTO transactions (
    id, company_id, customer_id, staff_id, trans_no,
    total_amount, amount_received, is_posted, ledger_entry_group_id, created_at
  ) VALUES (
    v_trans_id, p_company_id, p_customer_id, p_staff_id, v_trans_no,
    v_total_amount,
    CASE WHEN p_payment_type = 'cash' THEN v_total_amount ELSE COALESCE(p_amount_received, 0) END,
    true, v_entry_group, now()
  );$old$;
      v_new := $new$INSERT INTO transactions (
    id, company_id, customer_id, staff_id, trans_no,
    total_amount, amount_received, is_posted, ledger_entry_group_id, created_at, posting_source
  ) VALUES (
    v_trans_id, p_company_id, p_customer_id, p_staff_id, v_trans_no,
    v_total_amount,
    CASE WHEN p_payment_type = 'cash' THEN v_total_amount ELSE COALESCE(p_amount_received, 0) END,
    true, v_entry_group, now(), 'pos_sale'
  );$new$;
    ELSE
      v_old := $old$INSERT INTO public.transactions(
    id, company_id, customer_id, staff_id, total_amount, amount_received,
    is_posted, created_at, ledger_entry_group_id, payment_type, idempotency_key, request_hash
  ) VALUES (
    v_transaction_id, v_company_id, p_customer_id, v_profile_id, p_amount, 0,
    true, v_created_at, v_entry_group_id, 'credit', p_idempotency_key, v_request_hash
  );$old$;
      v_new := $new$INSERT INTO public.transactions(
    id, company_id, customer_id, staff_id, total_amount, amount_received,
    is_posted, created_at, ledger_entry_group_id, payment_type, idempotency_key, request_hash, posting_source
  ) VALUES (
    v_transaction_id, v_company_id, p_customer_id, v_profile_id, p_amount, 0,
    true, v_created_at, v_entry_group_id, 'credit', p_idempotency_key, v_request_hash, 'manual_ar'
  );$new$;
    END IF;

    v_definition := replace(pg_get_functiondef(to_regprocedure(v_signature)), E'\r\n', E'\n');
    v_old_count := (length(v_definition)-length(replace(v_definition,v_old,''))) / length(v_old);
    v_new_count := (length(v_definition)-length(replace(v_definition,v_new,''))) / length(v_new);

    IF v_old_count=1 AND v_new_count=0 THEN
      EXECUTE replace(v_definition,v_old,v_new);
    ELSIF v_old_count=0 AND v_new_count=1 THEN
      NULL; -- Already patched.
    ELSE
      RAISE EXCEPTION 'Posting writer patch is ambiguous or already drifted: %, old %, new %',
        v_signature, v_old_count, v_new_count;
    END IF;
  END LOOP;
END;
$patch$;
