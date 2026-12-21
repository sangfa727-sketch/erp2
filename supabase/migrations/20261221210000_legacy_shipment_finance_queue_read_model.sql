-- Tenant-scoped read model for Finance to classify captured Legacy Shipment costs.
-- This endpoint is read-only: it never recognizes AP, posts GL, settles cash/bank, or allocates GRN.
BEGIN;

DO $preflight$
BEGIN
  IF to_regclass('public.shipment_cost_lines') IS NULL
     OR to_regclass('public.shipment_cost_events') IS NULL
     OR to_regclass('public.shipments') IS NULL
     OR to_regclass('public.contacts') IS NULL
     OR to_regclass('public.fx_rates') IS NULL
     OR to_regclass('public.fx_conversion_snapshots') IS NULL
     OR to_regclass('public.company_currency_settings') IS NULL
     OR to_regprocedure('public.fn_shipment_cost_assert_finance_access()') IS NULL
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns
       WHERE table_schema='public' AND table_name='companies' AND column_name='accounting_timezone') THEN
    RAISE EXCEPTION 'Legacy Shipment Finance Queue prerequisites are missing';
  END IF;
END;
$preflight$;

DROP FUNCTION IF EXISTS public.rpc_legacy_shipment_finance_queue_v1(integer,integer);
DROP FUNCTION IF EXISTS public.rpc_legacy_shipment_finance_queue_v1(integer,timestamptz,uuid,boolean);

CREATE OR REPLACE FUNCTION public.rpc_legacy_shipment_finance_queue_v1(
  p_limit integer DEFAULT 100,
  p_after_incurred_at timestamptz DEFAULT NULL,
  p_after_cost_line_id uuid DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
DECLARE
  v_company uuid;
  v_result jsonb;
BEGIN
  SELECT a.company_id INTO v_company
  FROM public.fn_shipment_cost_assert_finance_access() a;

  IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 250
     OR ((p_after_incurred_at IS NULL) <> (p_after_cost_line_id IS NULL)) THEN
    RAISE EXCEPTION 'Invalid Legacy Shipment Finance Queue cursor' USING ERRCODE='22023';
  END IF;

  WITH page_candidates AS MATERIALIZED (
    SELECT
      l.id AS cost_line_id,
      l.legacy_shipment_id,
      l.cost_code,
      l.description,
      l.amount,
      l.currency_code,
      l.incurred_at,
      (l.incurred_at AT TIME ZONE co.accounting_timezone)::date AS transaction_date,
      l.capitalization_class,
      l.approval_status,
      l.posting_status,
      l.payee_contact_id,
      l.functional_amount,
      l.functional_currency_code,
      l.fx_rate,
      l.fx_rate_id,
      l.fx_rate_date,
      l.fx_source,
      l.fx_conversion_snapshot_id,
      l.submitted_at,
      l.reviewed_at,
      l.rejection_reason,
      sh.ref_type,
      sh.ref_id,
      sh.status AS shipment_status,
      sh.total_charge,
      sh.currency_code AS shipment_currency_code,
      payee.contact_name AS payee_name,
      payee.contact_type AS payee_contact_type,
      payee.is_deleted AS payee_is_deleted
    FROM public.shipment_cost_lines l
    JOIN public.shipments sh
      ON sh.company_id=l.company_id AND sh.id=l.legacy_shipment_id
    LEFT JOIN public.contacts payee
      ON payee.company_id=l.company_id AND payee.id=l.payee_contact_id
    JOIN public.companies co ON co.id=l.company_id
    WHERE l.company_id=v_company
      AND l.source_kind='legacy_shipment'
      AND l.trip_id IS NULL AND l.stage_id IS NULL
      AND (l.incurred_at,l.id) < (
        coalesce(p_after_incurred_at,'infinity'::timestamptz),
        coalesce(p_after_cost_line_id,'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid)
      )
    ORDER BY l.incurred_at DESC,l.id DESC
    LIMIT p_limit + 1
  ),
  page_source_rows AS (
    SELECT page_candidates.*,
      row_number() OVER (ORDER BY incurred_at DESC,cost_line_id DESC) AS page_row_number
    FROM page_candidates
  ),
  page_rows_with_events AS (
    SELECT p.*,
      coalesce(ev.event_count,0)::integer AS event_count,
      ev.last_event_at,
      ev.last_event_type,
      coalesce(ev.has_configuration_event,false) AS has_configuration_event
    FROM page_source_rows p
    LEFT JOIN LATERAL (
      SELECT
        count(*)::integer AS event_count,
        max(e.created_at) AS last_event_at,
        (array_agg(e.event_type ORDER BY e.created_at DESC,e.id DESC))[1] AS last_event_type,
        bool_or(e.event_type='legacy_shipment_finance_configured') AS has_configuration_event
      FROM public.shipment_cost_events e
      WHERE e.company_id=v_company AND e.cost_line_id=p.cost_line_id
    ) ev ON true
  ),
  rows_json AS (
    SELECT
      jsonb_build_object(
        'cost_line_id',cost_line_id,
        'legacy_shipment_id',legacy_shipment_id,
        'cost_code',cost_code,
        'description',description,
        'amount',amount,
        'currency_code',currency_code,
        'incurred_at',incurred_at,
        'transaction_date',transaction_date,
        'capitalization_class',capitalization_class,
        'approval_status',approval_status,
        'posting_status',posting_status,
        'payee_contact_id',payee_contact_id,
        'payee_name',payee_name,
        'functional_amount',functional_amount,
        'functional_currency_code',functional_currency_code,
        'fx_rate',fx_rate,
        'fx_rate_id',fx_rate_id,
        'fx_conversion_snapshot_id',fx_conversion_snapshot_id,
        'submitted_at',submitted_at,
        'reviewed_at',reviewed_at,
        'rejection_reason',rejection_reason,
        'shipment_ref_type',ref_type,
        'purchase_id',CASE WHEN ref_type='purchase' THEN ref_id ELSE NULL END,
        'shipment_status',shipment_status,
        'shipment_total_charge',total_charge,
        'shipment_currency_code',shipment_currency_code,
        'last_event_type',last_event_type,
        'last_event_at',last_event_at,
        'integrity_status',CASE
          WHEN shipment_status IS DISTINCT FROM 'delivered'
            OR total_charge IS DISTINCT FROM amount
            OR shipment_currency_code IS DISTINCT FROM currency_code
            OR event_count=0 THEN 'source_integrity_review'
          WHEN capitalization_class='pending_policy' AND approval_status='draft'
            AND posting_status='unposted' AND payee_contact_id IS NULL
            AND fx_conversion_snapshot_id IS NULL AND event_count=1
            AND last_event_type='legacy_shipment_cost_captured' THEN 'pending_configuration'
          WHEN payee_contact_id IS NULL OR payee_contact_type IS DISTINCT FROM 'supplier'
            OR coalesce(payee_is_deleted,true)
            OR (capitalization_class='capitalizable' AND (ref_type IS DISTINCT FROM 'purchase' OR ref_id IS NULL))
            OR NOT has_configuration_event THEN 'configuration_integrity_review'
          WHEN fx_conversion_snapshot_id IS NULL OR functional_amount IS NULL
            OR functional_currency_code IS NULL
            OR NOT EXISTS (
              SELECT 1 FROM public.fx_conversion_snapshots fx
              WHERE fx.company_id=v_company AND fx.id=fx_conversion_snapshot_id
                AND fx.source_type='shipment_cost_line' AND fx.source_id=cost_line_id::text
                AND fx.source_amount=amount AND fx.source_currency_code=currency_code
                AND fx.functional_amount=page_rows_with_events.functional_amount
                AND fx.functional_currency_code=page_rows_with_events.functional_currency_code
                AND fx.fx_rate=page_rows_with_events.fx_rate
                AND fx.fx_rate_id IS NOT DISTINCT FROM page_rows_with_events.fx_rate_id
                AND fx.fx_rate_date IS NOT DISTINCT FROM page_rows_with_events.fx_rate_date
                AND fx.fx_rate_source IS NOT DISTINCT FROM page_rows_with_events.fx_source
                AND fx.transaction_date=page_rows_with_events.transaction_date
            ) THEN 'fx_integrity_review'
          ELSE 'configured'
        END
      ) AS item
    FROM page_rows_with_events
    WHERE page_row_number <= p_limit
    ORDER BY incurred_at DESC,cost_line_id DESC
  ),
  functional AS (
    SELECT s.functional_currency_code
    FROM public.company_currency_settings s
    WHERE s.company_id=v_company
  )
  SELECT jsonb_build_object(
    'items',coalesce((
      SELECT jsonb_agg(r.item ORDER BY r.item->>'incurred_at' DESC,r.item->>'cost_line_id' DESC)
      FROM rows_json r
    ),'[]'::jsonb),
    'has_more',(SELECT count(*) > p_limit FROM page_source_rows),
    'next_cursor',(
      SELECT jsonb_build_object('incurred_at',p.incurred_at,'cost_line_id',p.cost_line_id)
      FROM page_source_rows p
      WHERE p.page_row_number <= p_limit
      ORDER BY p.page_row_number DESC LIMIT 1
    ),
    'suppliers','[]'::jsonb,
    'functional_currency_code',(SELECT f.functional_currency_code FROM functional f LIMIT 1),
    'fx_rates','[]'::jsonb
  ) INTO v_result;

  RETURN coalesce(v_result,jsonb_build_object(
    'items','[]'::jsonb,'has_more',false,'suppliers','[]'::jsonb,'fx_rates','[]'::jsonb
  ));
END;
$fn$;



-- Bounded supplier lookup. Company context is derived from the Finance access guard.
CREATE OR REPLACE FUNCTION public.rpc_legacy_shipment_finance_suppliers_v1(
  p_search text DEFAULT NULL,
  p_limit integer DEFAULT 50,
  p_after_name text DEFAULT NULL,
  p_after_id uuid DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
DECLARE
  v_company uuid;
  v_search text:=nullif(btrim(coalesce(p_search,'')),'');
  v_result jsonb;
BEGIN
  SELECT a.company_id INTO v_company FROM public.fn_shipment_cost_assert_finance_access() a;
  IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100
     OR ((p_after_name IS NULL) <> (p_after_id IS NULL))
     OR length(coalesce(v_search,''))>100 THEN
    RAISE EXCEPTION 'Invalid Legacy Shipment supplier lookup parameters' USING ERRCODE='22023';
  END IF;
  WITH candidates AS MATERIALIZED (
    SELECT c.id,c.contact_name,
      row_number() OVER (ORDER BY lower(c.contact_name),c.id) AS row_no
    FROM public.contacts c
    WHERE c.company_id=v_company AND lower(c.contact_type)='supplier'
      AND NOT coalesce(c.is_deleted,false)
      AND (v_search IS NULL OR lower(c.contact_name) LIKE lower(v_search)||'%')
      AND (lower(c.contact_name),c.id)>(coalesce(lower(p_after_name),''),coalesce(p_after_id,'00000000-0000-0000-0000-000000000000'::uuid))
    ORDER BY lower(c.contact_name),c.id
    LIMIT p_limit+1
  ), visible AS (
    SELECT * FROM candidates WHERE row_no<=p_limit
  )
  SELECT jsonb_build_object(
    'items',coalesce((SELECT jsonb_agg(jsonb_build_object('id',id,'name',contact_name) ORDER BY lower(contact_name),id) FROM visible),'[]'::jsonb),
    'has_more',(SELECT count(*)>p_limit FROM candidates),
    'next_cursor',(SELECT jsonb_build_object('name',contact_name,'id',id) FROM visible ORDER BY row_no DESC LIMIT 1)
  ) INTO v_result;
  RETURN v_result;
END;
$fn$;

-- Approved FX evidence lookup is bound to the selected source currency and
-- company-local transaction date; keyset pagination avoids large rate payloads.
CREATE OR REPLACE FUNCTION public.rpc_legacy_shipment_finance_fx_rates_v1(
  p_source_currency_code text,
  p_transaction_date date,
  p_limit integer DEFAULT 50,
  p_after_effective_date date DEFAULT NULL,
  p_after_id uuid DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
DECLARE
  v_company uuid;
  v_functional text;
  v_source text:=upper(btrim(coalesce(p_source_currency_code,'')));
  v_result jsonb;
BEGIN
  SELECT a.company_id INTO v_company FROM public.fn_shipment_cost_assert_finance_access() a;
  SELECT s.functional_currency_code INTO v_functional
  FROM public.company_currency_settings s WHERE s.company_id=v_company;
  IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100
     OR p_transaction_date IS NULL OR v_source='' OR v_functional IS NULL
     OR v_source=v_functional
     OR ((p_after_effective_date IS NULL) <> (p_after_id IS NULL)) THEN
    RAISE EXCEPTION 'Invalid Legacy Shipment FX lookup parameters' USING ERRCODE='22023';
  END IF;
  WITH candidates AS MATERIALIZED (
    SELECT r.id,r.source_currency_code,r.functional_currency_code,r.effective_date,r.rate,r.rate_source,
      row_number() OVER (ORDER BY r.effective_date DESC,r.id DESC) AS row_no
    FROM public.fx_rates r
    WHERE r.company_id=v_company AND r.status='approved'
      AND r.source_currency_code=v_source
      AND r.functional_currency_code=v_functional
      AND r.effective_date<=p_transaction_date
      AND (r.effective_date,r.id)<(
        coalesce(p_after_effective_date,'infinity'::date),
        coalesce(p_after_id,'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid)
      )
    ORDER BY r.effective_date DESC,r.id DESC
    LIMIT p_limit+1
  ), visible AS (
    SELECT * FROM candidates WHERE row_no<=p_limit
  )
  SELECT jsonb_build_object(
    'items',coalesce((SELECT jsonb_agg(jsonb_build_object(
      'id',id,'source_currency_code',source_currency_code,
      'functional_currency_code',functional_currency_code,
      'effective_date',effective_date,'rate',rate,'rate_source',rate_source
    ) ORDER BY effective_date DESC,id DESC) FROM visible),'[]'::jsonb),
    'has_more',(SELECT count(*)>p_limit FROM candidates),
    'next_cursor',(SELECT jsonb_build_object('effective_date',effective_date,'id',id) FROM visible ORDER BY row_no DESC LIMIT 1)
  ) INTO v_result;
  RETURN v_result;
END;
$fn$;

REVOKE ALL ON FUNCTION public.rpc_legacy_shipment_finance_suppliers_v1(text,integer,text,uuid)
  FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.rpc_legacy_shipment_finance_suppliers_v1(text,integer,text,uuid)
  TO authenticated;
REVOKE ALL ON FUNCTION public.rpc_legacy_shipment_finance_fx_rates_v1(text,date,integer,date,uuid)
  FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.rpc_legacy_shipment_finance_fx_rates_v1(text,date,integer,date,uuid)
  TO authenticated;

CREATE INDEX IF NOT EXISTS contacts_active_supplier_name_lookup_idx
  ON public.contacts(company_id,lower(contact_name),id) INCLUDE(contact_name)
  WHERE lower(contact_type)='supplier' AND NOT coalesce(is_deleted,false);

REVOKE ALL ON FUNCTION public.rpc_legacy_shipment_finance_queue_v1(integer,timestamptz,uuid)
  FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.rpc_legacy_shipment_finance_queue_v1(integer,timestamptz,uuid)
  TO authenticated;

CREATE INDEX IF NOT EXISTS shipment_cost_lines_legacy_finance_queue_idx
  ON public.shipment_cost_lines(company_id,incurred_at DESC,id DESC)
  WHERE source_kind='legacy_shipment';

CREATE INDEX IF NOT EXISTS shipment_cost_events_queue_lookup_idx
  ON public.shipment_cost_events(company_id,cost_line_id,created_at DESC,id DESC);

NOTIFY pgrst,'reload schema';
COMMIT;
