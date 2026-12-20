-- PR #142: read-only source lineage for Trip / Cargo / Stage / Shipment Cost / AP.
-- No operational writes, ledger writes, or legacy shipment changes.
BEGIN;

CREATE OR REPLACE FUNCTION public.rpc_transport_trip_source_detail_v1(p_trip_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $fn$
DECLARE
  v_company uuid := public.current_company_id();
  v_user uuid := auth.uid();
  v_trip public.transport_trips%ROWTYPE;
  v_result jsonb;
BEGIN
  IF v_company IS NULL OR v_user IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM public.profiles p
       WHERE p.auth_user_id=v_user::text AND p.company_id=v_company
         AND coalesce(p.is_active,true) AND NOT coalesce(p.is_deleted,false)
     )
     OR NOT public.fn_has_manual_permission(ARRAY['shipments'])
     OR NOT public.fn_has_manual_permission(ARRAY['ap']) THEN
    RAISE EXCEPTION 'Shipment source detail permission denied' USING ERRCODE='42501';
  END IF;

  SELECT t.* INTO v_trip
  FROM public.transport_trips t
  WHERE t.id=p_trip_id AND t.company_id=v_company;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Trip not found in active company' USING ERRCODE='42501';
  END IF;

  SELECT jsonb_build_object(
    'trip',to_jsonb(t),
    'cargo',coalesce((
      SELECT jsonb_agg(to_jsonb(c) || jsonb_build_object(
        'purchase_reference',p.po_no,
        'product_name',pr.name,
        'stages',coalesce((
          SELECT jsonb_agg(to_jsonb(sc) || jsonb_build_object(
            'stage_no',s.stage_no,'origin',s.origin,'destination',s.destination,
            'stage_status',s.status
          ) ORDER BY s.stage_no)
          FROM public.stage_cargo sc
          JOIN public.transport_stages s ON s.id=sc.stage_id AND s.company_id=sc.company_id
          WHERE sc.company_id=c.company_id AND sc.trip_cargo_id=c.id
        ),'[]'::jsonb)
      ) ORDER BY c.created_at,c.id)
      FROM public.trip_cargo c
      JOIN public.purchases p ON p.id=c.purchase_id AND p.company_id=c.company_id
      JOIN public.products pr ON pr.id=c.product_id AND pr.company_id=c.company_id
      WHERE c.company_id=v_company AND c.trip_id=t.id
    ),'[]'::jsonb),
    'stages',coalesce((
      SELECT jsonb_agg(to_jsonb(s) || jsonb_build_object(
        'cargo',coalesce((
          SELECT jsonb_agg(to_jsonb(sc) || jsonb_build_object(
            'product_name',pr.name,'purchase_reference',p.po_no
          ) ORDER BY sc.created_at)
          FROM public.stage_cargo sc
          JOIN public.trip_cargo c ON c.id=sc.trip_cargo_id AND c.company_id=sc.company_id
          JOIN public.products pr ON pr.id=c.product_id AND pr.company_id=c.company_id
          JOIN public.purchases p ON p.id=c.purchase_id AND p.company_id=c.company_id
          WHERE sc.company_id=s.company_id AND sc.stage_id=s.id
        ),'[]'::jsonb)
      ) ORDER BY s.stage_no)
      FROM public.transport_stages s
      WHERE s.company_id=v_company AND s.trip_id=t.id
    ),'[]'::jsonb),
    'trip_events',coalesce((
      SELECT jsonb_agg(to_jsonb(e) ORDER BY e.created_at,e.id)
      FROM public.transport_trip_events e
      WHERE e.company_id=v_company AND e.trip_id=t.id
    ),'[]'::jsonb),
    'cost_lines',coalesce((
      SELECT jsonb_agg((to_jsonb(l) - 'evidence_uri') || jsonb_build_object(
        'stage_no',s.stage_no,
        'payee_name',coalesce(payee.contact_name,''),
        'allocations',coalesce((
          SELECT jsonb_agg(to_jsonb(a) || jsonb_build_object(
            'purchase_reference',p.po_no,
            'product_name',pr.name
          ) ORDER BY a.created_at)
          FROM public.shipment_cost_allocations a
          JOIN public.purchases p ON p.id=a.purchase_id AND p.company_id=a.company_id
          JOIN public.trip_cargo c ON c.id=a.trip_cargo_id AND c.company_id=a.company_id
          JOIN public.products pr ON pr.id=c.product_id AND pr.company_id=c.company_id
          WHERE a.company_id=l.company_id AND a.cost_line_id=l.id
        ),'[]'::jsonb),
        'payable',(
          SELECT to_jsonb(ap) || jsonb_build_object(
            'recognition_ledger_valid',(
              SELECT count(*)=2
                AND count(*) FILTER (WHERE j.ref_id=ap.cost_line_id AND j.account_code='5200' AND j.debit=ap.recognized_amount AND j.credit=0)=1
                AND count(*) FILTER (WHERE j.ref_id=ap.cost_line_id AND j.account_code='2100' AND j.debit=0 AND j.credit=ap.recognized_amount)=1
              FROM public.ledger j
              WHERE j.company_id=ap.company_id AND j.entry_group_id=ap.ledger_entry_group_id
            ),
            'settlements',coalesce((
              SELECT jsonb_agg(to_jsonb(st) || jsonb_build_object('journal_valid',(
                SELECT count(*)=2
                  AND count(*) FILTER (WHERE j.ref_id=st.id AND j.account_code='2100' AND j.debit=st.amount AND j.credit=0 AND j.bank_account_id IS NULL)=1
                  AND count(*) FILTER (WHERE j.ref_id=st.id AND j.account_code='1001' AND j.debit=0 AND j.credit=st.amount AND j.bank_account_id IS NOT DISTINCT FROM st.bank_account_id)=1
                FROM public.ledger j
                WHERE j.company_id=st.company_id AND j.entry_group_id=st.ledger_entry_group_id
              )) ORDER BY st.settlement_date,st.created_at)
              FROM public.shipment_cost_settlements st
              WHERE st.company_id=ap.company_id AND st.payable_id=ap.id
            ),'[]'::jsonb)
          )
          FROM public.shipment_cost_payables ap
          WHERE ap.company_id=l.company_id AND ap.cost_line_id=l.id
        ),
        'cost_events',coalesce((
          SELECT jsonb_agg(to_jsonb(ce) ORDER BY ce.created_at,ce.id)
          FROM public.shipment_cost_events ce
          WHERE ce.company_id=l.company_id AND ce.cost_line_id=l.id
        ),'[]'::jsonb)
      ) ORDER BY l.created_at,l.id)
      FROM public.shipment_cost_lines l
      LEFT JOIN public.transport_stages s ON s.id=l.stage_id AND s.company_id=l.company_id
      LEFT JOIN public.contacts payee ON payee.id=l.payee_contact_id AND payee.company_id=l.company_id
      WHERE l.company_id=v_company AND l.trip_id=t.id
    ),'[]'::jsonb)
  ) INTO v_result
  FROM public.transport_trips t
  WHERE t.id=p_trip_id AND t.company_id=v_company;

  RETURN v_result;
END;
$fn$;

REVOKE ALL ON FUNCTION public.rpc_transport_trip_source_detail_v1(uuid)
  FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.rpc_transport_trip_source_detail_v1(uuid) TO authenticated;

NOTIFY pgrst,'reload schema';
COMMIT;
