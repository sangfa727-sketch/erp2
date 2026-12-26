-- End-to-end POS posting -> reversal runtime test.
-- Runs only after pos_posting_production_reference_runtime.sql in a disposable database.
-- The reversal function is copied from the checked-in migration for isolated runtime coverage.

ALTER TABLE public.transactions
  ADD COLUMN IF NOT EXISTS is_reversed boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS payment_type text,
  ADD COLUMN IF NOT EXISTS bank_account_id uuid;
ALTER TABLE public.ledger
  ADD COLUMN IF NOT EXISTS reversal_of_entry_group_id uuid,
  ADD COLUMN IF NOT EXISTS reversal_reason text,
  ADD COLUMN IF NOT EXISTS bank_account_id uuid;

CREATE TABLE public.sales_returns (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL,
  original_transaction_id uuid NOT NULL,
  is_voided boolean NOT NULL DEFAULT false
);
CREATE TABLE public.damaged_stock (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL,
  product_id uuid NOT NULL,
  qty numeric(18,2) NOT NULL,
  qty_remaining numeric(18,2) NOT NULL,
  disposition text
);
CREATE TABLE public.damaged_stock_dispositions (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL,
  damaged_stock_id uuid NOT NULL,
  transaction_id uuid NOT NULL,
  action text NOT NULL
);
CREATE TABLE IF NOT EXISTS public.bank_accounts (
  id uuid PRIMARY KEY,
  company_id uuid NOT NULL,
  current_balance numeric(18,2) NOT NULL DEFAULT 0
);

INSERT INTO public.profiles(id, auth_user_id, company_id, role, is_active, is_deleted, pin_change_required)
VALUES (
  '20000000-0000-4000-8000-000000000099',
  '20000000-0000-4000-8000-000000000099',
  '10000000-0000-4000-8000-000000000001',
  'Admin', true, false, false
);

CREATE OR REPLACE FUNCTION public.is_admin()
RETURNS boolean LANGUAGE sql STABLE
SET search_path = pg_catalog, public, pg_temp
AS $function$ SELECT lower(coalesce(public.current_user_role(),'')) IN ('admin','owner') $function$;

CREATE OR REPLACE FUNCTION public.rpc_reverse_pos_sale(
  p_request_id uuid,
  p_transaction_id uuid,
  p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_company_id uuid := public.current_company_id();
  v_is_admin boolean := public.is_admin();
  v_entry_group_id uuid;
  v_rev_group_id uuid := uuid_generate_v4();
  v_total numeric(18,2);
  v_received numeric(18,2);
  v_ar numeric(18,2);
  v_customer_id uuid;
  v_is_posted boolean;
  v_is_reversed boolean;
  v_payment_type text;
  v_transaction_bank_id uuid;
  v_item record;
  v_bank_flow record;
  v_damaged_stock_id uuid;
  v_damaged_qty numeric(18,2);
  v_damaged_remaining numeric(18,2);
  v_damaged_new_remaining numeric(18,2);
  v_original_ledger_rows bigint;
  v_original_debit numeric(18,2);
  v_original_credit numeric(18,2);
  v_transaction_item_rows bigint;
  v_invalid_item_rows bigint;
  v_reversal_rows bigint;
BEGIN
  IF v_company_id IS NULL THEN RAISE EXCEPTION 'No company context'; END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'request_id is required'; END IF;
  IF p_transaction_id IS NULL THEN RAISE EXCEPTION 'transaction_id is required'; END IF;
  IF NOT v_is_admin THEN RAISE EXCEPTION 'Admin only reversal' USING ERRCODE='42501'; END IF;

  SELECT ledger_entry_group_id,total_amount,amount_received,customer_id,
         is_posted,coalesce(is_reversed,false),payment_type,bank_account_id
  INTO v_entry_group_id,v_total,v_received,v_customer_id,
       v_is_posted,v_is_reversed,v_payment_type,v_transaction_bank_id
  FROM public.transactions
  WHERE id=p_transaction_id AND company_id=v_company_id
  FOR UPDATE;
  IF NOT FOUND OR v_entry_group_id IS NULL THEN RAISE EXCEPTION 'Transaction not found or missing ledger group'; END IF;
  IF NOT coalesce(v_is_posted,false) THEN RAISE EXCEPTION 'Only posted POS sales can be reversed'; END IF;
  IF v_is_reversed THEN RAISE EXCEPTION 'POS sale has already been reversed'; END IF;
  IF EXISTS (SELECT 1 FROM public.sales_returns sr
    WHERE sr.company_id=v_company_id AND sr.original_transaction_id=p_transaction_id AND NOT sr.is_voided) THEN
    RAISE EXCEPTION 'POS sale with an active sales return cannot be reversed; reverse the return first';
  END IF;
  IF lower(coalesce(v_payment_type,''))='bank' AND coalesce(v_received,0)>0 AND v_transaction_bank_id IS NULL THEN
    RAISE EXCEPTION 'Bank-paid POS sale has no linked bank account; reconcile the original posting before reversal';
  END IF;

  SELECT count(*),coalesce(sum(coalesce(debit,0)),0),coalesce(sum(coalesce(credit,0)),0)
  INTO v_original_ledger_rows,v_original_debit,v_original_credit
  FROM public.ledger WHERE company_id=v_company_id AND entry_group_id=v_entry_group_id;
  IF v_original_ledger_rows=0 THEN RAISE EXCEPTION 'Original POS ledger group is missing; reconcile before reversal'; END IF;
  IF abs(v_original_debit-v_original_credit)>0.01 THEN RAISE EXCEPTION 'Original POS ledger group is unbalanced; reconcile before reversal'; END IF;

  SELECT count(*),count(*) FILTER (WHERE product_id IS NULL OR quantity IS NULL OR quantity<=0)
  INTO v_transaction_item_rows,v_invalid_item_rows
  FROM public.transaction_items WHERE transaction_id=p_transaction_id;
  IF v_transaction_item_rows=0 THEN RAISE EXCEPTION 'POS sale has no transaction items; stock cannot be restored safely'; END IF;
  IF v_invalid_item_rows>0 THEN RAISE EXCEPTION 'POS sale contains invalid stock item rows; reconcile before reversal'; END IF;

  v_ar:=coalesce(v_total,0)-coalesce(v_received,0);
  FOR v_item IN
    SELECT product_id,quantity FROM public.transaction_items
    WHERE transaction_id=p_transaction_id ORDER BY product_id
  LOOP
    v_damaged_stock_id:=NULL;
    SELECT ds.id,ds.qty,ds.qty_remaining
    INTO v_damaged_stock_id,v_damaged_qty,v_damaged_remaining
    FROM public.damaged_stock_dispositions d
    JOIN public.damaged_stock ds ON ds.id=d.damaged_stock_id AND ds.company_id=d.company_id
    WHERE d.company_id=v_company_id AND d.transaction_id=p_transaction_id
      AND d.action='discounted_resale' AND ds.product_id=v_item.product_id
    FOR UPDATE OF ds;
    IF v_damaged_stock_id IS NOT NULL THEN
      v_damaged_new_remaining:=coalesce(v_damaged_remaining,0)+v_item.quantity;
      IF v_damaged_new_remaining>v_damaged_qty THEN RAISE EXCEPTION 'Damaged-stock reversal exceeds original quarantine quantity'; END IF;
      UPDATE public.damaged_stock
      SET qty_remaining=v_damaged_new_remaining,
          disposition=CASE WHEN v_damaged_new_remaining>=v_damaged_qty THEN 'quarantine' ELSE 'partially_disposed' END
      WHERE id=v_damaged_stock_id AND company_id=v_company_id;
    ELSE
      UPDATE public.products SET stock_qty=coalesce(stock_qty,0)+v_item.quantity
      WHERE id=v_item.product_id AND company_id=v_company_id;
      IF NOT FOUND THEN RAISE EXCEPTION 'POS reversal product not found in active company'; END IF;
    END IF;
  END LOOP;

  IF v_customer_id IS NOT NULL AND v_ar>0 THEN
    UPDATE public.contacts SET current_balance=coalesce(current_balance,0)-v_ar
    WHERE id=v_customer_id AND company_id=v_company_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'POS reversal customer not found in active company'; END IF;
  END IF;

  INSERT INTO public.ledger(company_id,account_code,debit,credit,entry_group_id,ref_id,description,
    reversal_of_entry_group_id,reversal_reason,bank_account_id)
  SELECT l.company_id,l.account_code,l.credit,l.debit,v_rev_group_id,p_transaction_id,
    'REVERSAL: '||coalesce(p_reason,'(no reason)'),v_entry_group_id,p_reason,
    coalesce(l.bank_account_id,CASE WHEN l.account_code='1001' AND l.debit>0
      AND lower(coalesce(v_payment_type,'')) IN ('bank','split') THEN v_transaction_bank_id END)
  FROM public.ledger l WHERE l.company_id=v_company_id AND l.entry_group_id=v_entry_group_id;
  GET DIAGNOSTICS v_reversal_rows=ROW_COUNT;
  IF v_reversal_rows<>v_original_ledger_rows THEN RAISE EXCEPTION 'POS reversal journal row count does not match the original ledger group'; END IF;

  FOR v_bank_flow IN
    SELECT coalesce(l.bank_account_id,CASE WHEN l.account_code='1001' AND l.debit>0
      AND lower(coalesce(v_payment_type,'')) IN ('bank','split') THEN v_transaction_bank_id END) AS bank_id,
      sum(coalesce(l.debit,0)-coalesce(l.credit,0)) AS net_amount
    FROM public.ledger l WHERE l.company_id=v_company_id AND l.entry_group_id=v_entry_group_id
      AND coalesce(l.bank_account_id,CASE WHEN l.account_code='1001' AND l.debit>0
        AND lower(coalesce(v_payment_type,'')) IN ('bank','split') THEN v_transaction_bank_id END) IS NOT NULL
    GROUP BY 1 ORDER BY 1
  LOOP
    UPDATE public.bank_accounts SET current_balance=coalesce(current_balance,0)-v_bank_flow.net_amount
    WHERE id=v_bank_flow.bank_id AND company_id=v_company_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'POS reversal bank account % is missing from active company',v_bank_flow.bank_id; END IF;
  END LOOP;

  UPDATE public.transactions SET is_reversed=true
  WHERE id=p_transaction_id AND company_id=v_company_id AND NOT is_reversed;
  IF NOT FOUND THEN RAISE EXCEPTION 'POS transaction reversal state changed concurrently'; END IF;

  INSERT INTO public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  VALUES(v_company_id,(
    SELECT id FROM public.profiles WHERE auth_user_id=auth.uid()::text AND company_id=v_company_id
      AND coalesce(is_active,true) AND NOT coalesce(is_deleted,false)
    ORDER BY created_at NULLS LAST,id LIMIT 1
  ),p_request_id,'POS_SALE_REVERSED',jsonb_build_object(
    'transaction_id',p_transaction_id,'original_entry_group_id',v_entry_group_id,
    'reversal_entry_group_id',v_rev_group_id,'reason',p_reason,
    'payment_type',v_payment_type,'bank_account_id',v_transaction_bank_id));
  RETURN jsonb_build_object('status','REVERSED','transaction_id',p_transaction_id,
    'original_entry_group_id',v_entry_group_id,'reversal_entry_group_id',v_rev_group_id);
END;
$function$;

-- Switch from the privileged posting fixture context to a profile-backed Admin identity.
SELECT set_config('test.jwt_role','authenticated',false);
SELECT set_config('test.user_id','20000000-0000-4000-8000-000000000099',false);

DO $reversal_assert$
DECLARE
  v_tx uuid;
  v_group uuid;
  v_result jsonb;
  v_reversal_group uuid;
  v_stock numeric(18,2);
  v_debit numeric(18,2);
  v_credit numeric(18,2);
BEGIN
  SELECT (payload_json->>'transaction_id')::uuid INTO v_tx
  FROM public.audit_events
  WHERE request_id='40000000-0000-4000-8000-000000000001'
    AND event_name='POS_SALE_POSTED';
  IF v_tx IS NULL THEN RAISE EXCEPTION 'Could not locate newly posted sale for reversal test'; END IF;

  SELECT ledger_entry_group_id INTO v_group FROM public.transactions WHERE id=v_tx;
  SELECT stock_qty INTO v_stock FROM public.products
  WHERE id='30000000-0000-4000-8000-000000000001';
  IF v_stock<>8 THEN RAISE EXCEPTION 'Unexpected stock before reversal: %',v_stock; END IF;

  v_result:=public.rpc_reverse_pos_sale(
    '50000000-0000-4000-8000-000000000001',v_tx,'CI end-to-end POS reversal'
  );
  IF v_result->>'status'<>'REVERSED' THEN RAISE EXCEPTION 'POS reversal failed: %',v_result; END IF;
  v_reversal_group:=(v_result->>'reversal_entry_group_id')::uuid;

  SELECT stock_qty INTO v_stock FROM public.products
  WHERE id='30000000-0000-4000-8000-000000000001';
  IF v_stock<>10 THEN RAISE EXCEPTION 'Reversal did not restore sold stock: %',v_stock; END IF;
  IF NOT (SELECT is_reversed FROM public.transactions WHERE id=v_tx) THEN
    RAISE EXCEPTION 'Newly posted sale was not marked reversed';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.ledger WHERE entry_group_id=v_reversal_group
    AND reversal_of_entry_group_id=v_group) THEN
    RAISE EXCEPTION 'Reversal journal does not reference the original posting group';
  END IF;
  SELECT sum(debit),sum(credit) INTO v_debit,v_credit
  FROM public.ledger WHERE entry_group_id=v_reversal_group;
  IF v_debit<>v_credit OR v_debit<>130 THEN
    RAISE EXCEPTION 'Reversal journal is not balanced: debit %, credit %',v_debit,v_credit;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.audit_events
    WHERE request_id='50000000-0000-4000-8000-000000000001'
      AND event_name='POS_SALE_REVERSED') THEN
    RAISE EXCEPTION 'POS_SALE_REVERSED audit event missing';
  END IF;
  RAISE NOTICE 'End-to-end POS posting and reversal assertions passed.';
END;
$reversal_assert$;
