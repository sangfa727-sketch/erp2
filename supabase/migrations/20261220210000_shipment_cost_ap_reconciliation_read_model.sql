-- PR #139: tenant-scoped Shipment Cost payable read model for AP.
-- Keep the existing purchase-only rpc_ap_reconciliation_v1 contract unchanged.
BEGIN;

CREATE OR REPLACE FUNCTION public.rpc_ap_shipment_cost_payables_v1(
  p_limit integer DEFAULT 1000,
  p_offset integer DEFAULT 0
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $fn$
DECLARE
  v_company uuid := public.current_company_id();
  v_result jsonb;
BEGIN
  PERFORM public.fn_assert_manual_permission(ARRAY['ap']);
  IF auth.uid() IS NULL OR v_company IS NULL THEN
    RAISE EXCEPTION 'Authenticated company context is required' USING ERRCODE='42501';
  END IF;
  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 1000
     OR p_offset IS NULL OR p_offset < 0 THEN
    RAISE EXCEPTION 'Invalid Shipment Cost AP pagination' USING ERRCODE='22023';
  END IF;

  WITH source_rows AS (
    SELECT
      p.id AS payable_id,
      p.company_id,
      p.cost_line_id,
      p.payee_contact_id,
      p.currency_code,
      p.recognized_amount,
      p.functional_amount,
      p.functional_currency_code,
      p.fx_rate,
      p.fx_rate_id,
      p.fx_conversion_snapshot_id,
      p.ledger_entry_group_id AS recognition_ledger_group_id,
      p.recognized_at,
      p.recognition_date,
      p.status AS payable_status,
      l.payee_contact_id AS source_payee_contact_id,
      c.id AS matched_payee_id,
      c.contact_type AS payee_contact_type,
      c.is_deleted AS payee_is_deleted,
      c.contact_name AS payee_name,
      c.current_balance AS supplier_current_balance,
      l.cost_code,
      l.description AS cost_description,
      l.amount AS source_amount,
      l.currency_code AS source_currency_code,
      l.approval_status,
      l.posting_status,
      l.recognition_method,
      l.trip_id,
      l.stage_id,
      t.trip_reference,
      s.id AS matched_stage_id,
      s.stage_no,
      s.origin,
      s.destination,
      s.carrier_name_snapshot,
      (
        SELECT count(*)::integer
        FROM public.ledger j
        WHERE j.company_id=p.company_id
          AND j.entry_group_id=p.ledger_entry_group_id
      ) AS recognition_line_count,
      (
        SELECT count(*)::integer
        FROM public.ledger j
        WHERE j.company_id=p.company_id
          AND j.entry_group_id=p.ledger_entry_group_id
          AND j.ref_id=p.cost_line_id
          AND j.account_code='5200' AND j.debit=p.functional_amount AND j.credit=0
      ) AS recognition_expense_lines,
      (
        SELECT count(*)::integer
        FROM public.ledger j
        WHERE j.company_id=p.company_id
          AND j.entry_group_id=p.ledger_entry_group_id
          AND j.ref_id=p.cost_line_id
          AND j.account_code='2100' AND j.debit=0 AND j.credit=p.functional_amount
      ) AS recognition_ap_lines,
      coalesce(st.paid_total,0) AS paid_total,
      coalesce(st.settlement_count,0) AS settlement_count,
      coalesce(st.invalid_settlement_count,0) AS invalid_settlement_count,
      coalesce(st.settlement_rows,'[]'::jsonb) AS settlement_rows
    FROM public.shipment_cost_payables p
    JOIN public.shipment_cost_lines l
      ON l.company_id=p.company_id AND l.id=p.cost_line_id
    JOIN public.transport_trips t
      ON t.company_id=l.company_id AND t.id=l.trip_id
    LEFT JOIN public.transport_stages s
      ON s.company_id=l.company_id AND s.id=l.stage_id AND s.trip_id=l.trip_id
    LEFT JOIN public.contacts c
      ON c.company_id=p.company_id AND c.id=p.payee_contact_id
    LEFT JOIN LATERAL (
      SELECT
        sum(x.amount) FILTER (WHERE x.journal_valid) AS paid_total,
        count(*)::integer AS settlement_count,
        count(*) FILTER (WHERE NOT x.journal_valid)::integer AS invalid_settlement_count,
        jsonb_agg(jsonb_build_object(
          'settlement_id',x.id,
          'settlement_date',x.settlement_date,
          'amount',x.amount,
          'payment_method',x.payment_method,
          'bank_account_id',x.bank_account_id,
          'ledger_entry_group_id',x.ledger_entry_group_id,
          'journal_valid',x.journal_valid
        ) ORDER BY x.settlement_date,x.created_at,x.id) AS settlement_rows
      FROM (
        SELECT
          scs.id,scs.settlement_date,scs.amount,scs.payment_method,
          scs.bank_account_id,scs.ledger_entry_group_id,scs.created_at,
          (
            SELECT count(*)::integer
            FROM public.ledger j
            WHERE j.company_id=scs.company_id
              AND j.entry_group_id=scs.ledger_entry_group_id
          )=2
          AND (
            SELECT count(*)::integer
            FROM public.ledger j
            WHERE j.company_id=scs.company_id
              AND j.entry_group_id=scs.ledger_entry_group_id
              AND j.ref_id=scs.id
              AND j.account_code='2100' AND j.debit=scs.amount AND j.credit=0
              AND j.bank_account_id IS NULL
          )=1
          AND (
            SELECT count(*)::integer
            FROM public.ledger j
            WHERE j.company_id=scs.company_id
              AND j.entry_group_id=scs.ledger_entry_group_id
              AND j.ref_id=scs.id
              AND j.account_code='1001' AND j.debit=0 AND j.credit=scs.amount
              AND j.bank_account_id IS NOT DISTINCT FROM scs.bank_account_id
          )=1
          AND (
            (scs.payment_method='cash' AND scs.bank_account_id IS NULL)
            OR (scs.payment_method='bank' AND scs.bank_account_id IS NOT NULL)
          ) AS journal_valid
        FROM public.shipment_cost_settlements scs
        WHERE scs.company_id=p.company_id AND scs.payable_id=p.id
      ) x
    ) st ON true
    WHERE p.company_id=v_company
  ),
  classified AS (
    SELECT
      sr.*,
      CASE
        WHEN sr.approval_status<>'approved' OR sr.posting_status<>'posted'
          OR sr.recognition_method<>'credit'
          OR sr.payable_status IS DISTINCT FROM 'open'
          OR sr.payee_contact_id IS NULL
          OR sr.source_payee_contact_id IS DISTINCT FROM sr.payee_contact_id
          OR sr.matched_payee_id IS NULL
          OR sr.payee_contact_type IS DISTINCT FROM 'supplier'
          OR coalesce(sr.payee_is_deleted,true)
          OR (sr.stage_id IS NOT NULL AND sr.matched_stage_id IS NULL)
          OR sr.source_amount IS DISTINCT FROM sr.recognized_amount
          OR sr.functional_amount IS NULL OR sr.functional_amount<=0
          OR sr.functional_currency_code IS NULL OR sr.fx_conversion_snapshot_id IS NULL
          OR NOT EXISTS (
            SELECT 1 FROM public.fx_conversion_snapshots fx
            WHERE fx.company_id=sr.company_id AND fx.id=sr.fx_conversion_snapshot_id
              AND fx.source_type='shipment_cost_line' AND fx.source_id=sr.cost_line_id::text
              AND fx.source_amount=sr.recognized_amount AND fx.source_currency_code=sr.currency_code
              AND fx.functional_amount=sr.functional_amount
              AND fx.functional_currency_code=sr.functional_currency_code
              AND fx.fx_rate=sr.fx_rate AND fx.fx_rate_id IS NOT DISTINCT FROM sr.fx_rate_id
          )
          OR sr.source_currency_code IS DISTINCT FROM sr.currency_code
          OR sr.recognition_line_count<>2
          OR sr.recognition_expense_lines<>1
          OR sr.recognition_ap_lines<>1
          THEN 'recognition_integrity_review'
        WHEN sr.invalid_settlement_count>0
          OR sr.paid_total>sr.recognized_amount
          THEN 'payment_integrity_review'
        ELSE 'verified'
      END AS source_status
    FROM source_rows sr
  ),
  eligible AS (
    SELECT
      row_number() OVER (ORDER BY recognized_at DESC,payable_id DESC) AS row_number,
      recognized_at,
      payable_id,
      jsonb_build_object(
        'payable_id',payable_id,
        'cost_line_id',cost_line_id,
        'trip_id',trip_id,
        'trip_reference',trip_reference,
        'stage_id',stage_id,
        'stage_no',stage_no,
        'origin',origin,
        'destination',destination,
        'carrier_name',carrier_name_snapshot,
        'cost_code',cost_code,
        'description',cost_description,
        'payee_contact_id',payee_contact_id,
        'payee_name',payee_name,
        'currency_code',currency_code,
        'recognized_amount',recognized_amount,
        'functional_amount',functional_amount::text,
        'functional_currency_code',functional_currency_code,
        'fx_rate',fx_rate,
        'fx_rate_id',fx_rate_id,
        'fx_conversion_snapshot_id',fx_conversion_snapshot_id,
        'paid_to_date',round(paid_total,6),
        'outstanding_amount',round(greatest(0,recognized_amount-paid_total),6),
        'recognition_date',recognition_date,
        'recognition_ledger_group_id',recognition_ledger_group_id,
        'settlement_count',settlement_count,
        'settlements',settlement_rows,
        'supplier_current_balance',supplier_current_balance,
        'source_status',source_status,
        'payment_enabled',source_status='verified'
          AND currency_code='MMK' AND functional_currency_code='MMK'
          AND greatest(0,recognized_amount-paid_total)>0.000001
          AND coalesce(supplier_current_balance,0)>0
      ) AS payable_row
    FROM classified
  )
  SELECT jsonb_build_object(
    'payables',coalesce((
      SELECT jsonb_agg(e.payable_row ORDER BY e.recognized_at DESC,e.payable_id DESC)
      FROM eligible e
      WHERE e.row_number>p_offset
        AND e.row_number<=p_offset::bigint+p_limit::bigint
    ),'[]'::jsonb),
    'has_more',(SELECT count(*)>p_offset::bigint+p_limit::bigint FROM eligible)
  ) INTO v_result;

  RETURN coalesce(v_result,jsonb_build_object('payables','[]'::jsonb,'has_more',false));
END;
$fn$;

REVOKE ALL ON FUNCTION public.rpc_ap_shipment_cost_payables_v1(integer,integer) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.rpc_ap_shipment_cost_payables_v1(integer,integer) TO authenticated;

CREATE INDEX IF NOT EXISTS idx_shipment_cost_payables_company_recognized
  ON public.shipment_cost_payables(company_id,recognized_at DESC,id DESC);
CREATE INDEX IF NOT EXISTS idx_shipment_cost_settlements_company_payable
  ON public.shipment_cost_settlements(company_id,payable_id,settlement_date,id);

NOTIFY pgrst,'reload schema';
COMMIT;
