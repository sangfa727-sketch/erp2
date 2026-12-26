-- POS ledger guard compatibility: omit zero-value journal rows and validate replay semantically.
-- Existing committed transactions are not modified.
DO $migration$
DECLARE
  v_definition text;
  v_old text := $old$
  INSERT INTO public.ledger(company_id, account_code, debit, credit, entry_group_id, ref_id, description)
  VALUES
    (v_company_id, '1001', v_amount_paid, 0, v_entry_group_id, v_trans_id, 'POS Sale - Cash received'),
    (v_company_id, '1100', v_ar, 0, v_entry_group_id, v_trans_id, 'POS Sale - Accounts receivable'),
    (v_company_id, '4000', 0, v_grand_total, v_entry_group_id, v_trans_id, 'POS Sale - Revenue'),
    (v_company_id, '5000', v_cogs, 0, v_entry_group_id, v_trans_id, 'POS Sale - COGS'),
    (v_company_id, '1200', 0, v_cogs, v_entry_group_id, v_trans_id, 'POS Sale - Inventory reduction');
$old$;
  v_new text := $new$
  -- The central ledger guard rejects zero-value rows. Omit absent legs;
  -- preserve exact account totals and the balanced journal.
  INSERT INTO public.ledger(company_id, account_code, debit, credit, entry_group_id, ref_id, description)
  SELECT v_company_id, '1001', v_amount_paid, 0, v_entry_group_id, v_trans_id, 'POS Sale - Cash received'
  WHERE v_amount_paid > 0;
  INSERT INTO public.ledger(company_id, account_code, debit, credit, entry_group_id, ref_id, description)
  SELECT v_company_id, '1100', v_ar, 0, v_entry_group_id, v_trans_id, 'POS Sale - Accounts receivable'
  WHERE v_ar > 0;
  INSERT INTO public.ledger(company_id, account_code, debit, credit, entry_group_id, ref_id, description)
  SELECT v_company_id, '4000', 0, v_grand_total, v_entry_group_id, v_trans_id, 'POS Sale - Revenue'
  WHERE v_grand_total > 0;
  INSERT INTO public.ledger(company_id, account_code, debit, credit, entry_group_id, ref_id, description)
  SELECT v_company_id, '5000', v_cogs, 0, v_entry_group_id, v_trans_id, 'POS Sale - COGS'
  WHERE v_cogs > 0;
  INSERT INTO public.ledger(company_id, account_code, debit, credit, entry_group_id, ref_id, description)
  SELECT v_company_id, '1200', 0, v_cogs, v_entry_group_id, v_trans_id, 'POS Sale - Inventory reduction'
  WHERE v_cogs > 0;
$new$;
BEGIN
  v_definition := replace(pg_get_functiondef('public.rpc_post_pos_sale_from_draft(uuid,text,jsonb)'::regprocedure), E'\r\n', E'\n');
  DECLARE
    v_old_count integer;
    v_new_count integer;
  BEGIN
    v_old_count := (length(v_definition) - length(replace(v_definition, v_old, ''))) / length(v_old);
    v_new_count := (length(v_definition) - length(replace(v_definition, v_new, ''))) / length(v_new);

    IF v_old_count = 1 AND v_new_count = 0 THEN
      v_definition := replace(v_definition, v_old, v_new);
    ELSIF v_old_count = 0 AND v_new_count = 1 THEN
      NULL; -- Already patched by an earlier isolated runtime entry point.
    ELSE
      RAISE EXCEPTION 'Canonical POS ledger body is unknown or ambiguous; refusing unsafe migration';
    END IF;
  END;
  EXECUTE v_definition;
END;
$migration$;

DO $replay$
DECLARE
  v_definition text;
  v_old text := $old$
  if v_ledger_count < 5
     or v_debits is distinct from v_credits
     or v_cash_debit is distinct from v_paid
     or v_ar_debit is distinct from (v_total - v_paid)
     or v_revenue_credit is distinct from v_total
     or v_cogs_debit is distinct from v_cogs
     or v_inventory_credit is distinct from v_cogs then
    raise exception 'POS idempotency replay ledger evidence is incomplete or unbalanced'
      using errcode = '40001';
  end if;
$old$;
  v_new text := $new$
  -- Row count is intentionally not fixed: zero-value account legs are absent.
  -- Reject unknown accounts, malformed/zero rows and any unbalanced journal.
  if exists (
    select 1 from public.ledger l
    where l.company_id = p_company_id
      and l.entry_group_id = v_group
      and l.ref_id is distinct from v_tx
  )
     or (v_bank is not null and v_paid > 0 and (
       (select count(*) from public.ledger l
        where l.company_id=p_company_id and l.entry_group_id=v_group and l.ref_id=v_tx
          and l.description in ('POS Bank Reclassification - reverse cash',
            'POS Split Reclassification - reverse cash',
            'POS Bank Reclassification - bank receipt',
            'POS Split Reclassification - bank receipt')) <> 2
       or not exists (select 1 from public.ledger l
         where l.company_id=p_company_id and l.entry_group_id=v_group and l.ref_id=v_tx
           and l.account_code='1001' and l.bank_account_id is null
           and l.debit=0 and l.credit=v_paid
           and l.description in ('POS Bank Reclassification - reverse cash',
                                 'POS Split Reclassification - reverse cash'))
     ))
     or ((v_bank is null or v_paid = 0) and exists (
       select 1 from public.ledger l
       where l.company_id=p_company_id and l.entry_group_id=v_group and l.ref_id=v_tx
         and l.description in ('POS Bank Reclassification - reverse cash',
           'POS Split Reclassification - reverse cash',
           'POS Bank Reclassification - bank receipt',
           'POS Split Reclassification - bank receipt')
     ))
     or exists (
    select 1 from public.ledger l
    where l.company_id = p_company_id
      and l.entry_group_id = v_group
      and l.ref_id = v_tx
      and (l.account_code not in ('1001','1100','4000','5000','1200')
        or l.debit < 0 or l.credit < 0
        or (l.debit = 0 and l.credit = 0)
        or (l.debit > 0 and l.credit > 0))
  )
     or v_debits is distinct from v_credits
     or v_cash_debit is distinct from v_paid
     or v_ar_debit is distinct from (v_total - v_paid)
     or v_revenue_credit is distinct from v_total
     or v_cogs_debit is distinct from v_cogs
     or v_inventory_credit is distinct from v_cogs then
    raise exception 'POS idempotency replay ledger evidence is incomplete, unexpected or unbalanced'
      using errcode = '40001';
  end if;
$new$;
BEGIN
  v_definition := replace(pg_get_functiondef('public.fn_replay_pos_sale_from_idempotency(uuid,uuid,text,jsonb)'::regprocedure), E'\r\n', E'\n');
  DECLARE
    v_old_count integer;
    v_new_count integer;
  BEGIN
    v_old_count := (length(v_definition) - length(replace(v_definition, v_old, ''))) / length(v_old);
    v_new_count := (length(v_definition) - length(replace(v_definition, v_new, ''))) / length(v_new);

    IF v_old_count = 1 AND v_new_count = 0 THEN
      v_definition := replace(v_definition, v_old, v_new);
    ELSIF v_old_count = 0 AND v_new_count = 1 THEN
      NULL; -- Already patched by an earlier isolated runtime entry point.
    ELSE
      RAISE EXCEPTION 'POS replay validation body is unknown or ambiguous; refusing unsafe migration';
    END IF;
  END;
  EXECUTE v_definition;
END;
$replay$;
