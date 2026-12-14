-- Restore the canonical GRN-gated purchase finalization RPC after the
-- initial Owner PIN gate migration. The PIN gate must not weaken procurement
-- permissions or allow the legacy RPC to bypass partial/full GRN receipt.
begin;

create or replace function public.rpc_receive_purchase(
  p_company_id uuid,
  p_purchase_id uuid,
  p_received_by text default null
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_purchase public.purchases%rowtype;
  v_my_company_id uuid;
  v_received_by text;
  v_now timestamptz := now();
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;

  perform public.fn_assert_manual_permission(array['grn']);
  perform public.fn_assert_manual_permission(array['purchases']);

  v_my_company_id := public.current_company_id();
  if v_my_company_id is null or p_company_id is null or v_my_company_id <> p_company_id then
    raise exception 'Forbidden: company context does not match authenticated user' using errcode = '42501';
  end if;
  if p_purchase_id is null then
    raise exception 'purchase_id is required';
  end if;

  select * into v_purchase
  from public.purchases
  where id = p_purchase_id and company_id = p_company_id
  for update;
  if not found then
    raise exception 'Purchase not found in active company' using errcode = '42501';
  end if;
  if v_purchase.is_received then
    raise exception 'Purchase is already fully received';
  end if;

  if exists (
    select 1 from public.purchase_items pi
    where pi.purchase_id = p_purchase_id and pi.received_qty < pi.qty
  ) or not exists (
    select 1 from public.purchase_items pi where pi.purchase_id = p_purchase_id
  ) then
    raise exception 'Receive all ordered quantities through GRN before finalizing this Purchase';
  end if;

  select coalesce(nullif(trim(p.full_name), ''), 'Staff') into v_received_by
  from public.profiles p
  where p.auth_user_id = auth.uid()::text
    and p.company_id = v_my_company_id
    and not coalesce(p.is_deleted, false)
    and coalesce(p.is_active, true)
  order by p.created_at nulls last, p.id
  limit 1;

  update public.purchases
  set is_received = true, received_at = v_now, received_by = v_received_by
  where id = p_purchase_id and company_id = p_company_id;

  return jsonb_build_object(
    'success', true,
    'purchase_id', p_purchase_id,
    'po_no', v_purchase.po_no,
    'received_at', v_now,
    'received_by', v_received_by,
    'items_total', v_purchase.items_total,
    'transport_fee', coalesce(v_purchase.transport_fee, 0),
    'grand_total', v_purchase.grand_total,
    'amount_paid', v_purchase.amount_paid,
    'ledger_entry_group_id', (
      select ledger_entry_group_id
      from public.purchases
      where id = p_purchase_id and company_id = p_company_id
    ),
    'note', 'GRN posts stock; Purchase finalization posts the financial batch once'
  );
end;
$function$;

revoke all on function public.rpc_receive_purchase(uuid, uuid, text)
  from public, anon, service_role;
grant execute on function public.rpc_receive_purchase(uuid, uuid, text)
  to authenticated;

commit;
