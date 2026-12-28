-- Bind POS idempotency claims to the authenticated user that created them.
-- Existing rows remain NULL and fail closed for replay; never infer ownership.
ALTER TABLE public.idempotency_keys
  ADD COLUMN IF NOT EXISTS actor_auth_user_id uuid;

CREATE OR REPLACE FUNCTION public.fn_bind_pos_idempotency_actor()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
BEGIN
  IF TG_OP = 'INSERT' AND NEW.scope = 'POS_SALE_POST' THEN
    -- Browser-authenticated POS claims are actor-bound. Trusted service_role
    -- claims keep NULL and are deliberately not eligible for user receipt replay.
    NEW.actor_auth_user_id := auth.uid();
  ELSIF TG_OP = 'UPDATE'
        AND NEW.actor_auth_user_id IS DISTINCT FROM OLD.actor_auth_user_id THEN
    RAISE EXCEPTION 'POS idempotency actor ownership is immutable'
      USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END
$function$;

DROP TRIGGER IF EXISTS idempotency_keys_bind_pos_actor ON public.idempotency_keys;
CREATE TRIGGER idempotency_keys_bind_pos_actor
  BEFORE INSERT OR UPDATE ON public.idempotency_keys
  FOR EACH ROW EXECUTE FUNCTION public.fn_bind_pos_idempotency_actor();

REVOKE ALL ON FUNCTION public.fn_bind_pos_idempotency_actor()
  FROM PUBLIC, anon, authenticated, service_role;

CREATE INDEX IF NOT EXISTS idempotency_keys_pos_request_owner_idx
  ON public.idempotency_keys(company_id, first_request_id)
  WHERE scope = 'POS_SALE_POST';

create or replace function public.fn_replay_pos_sale_from_idempotency(
  p_company_id uuid,
  p_request_id uuid,
  p_idempotency_key text,
  p_draft jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, extensions, public, pg_temp
as $function$
declare
  v_first_request_id uuid;
  v_actor_auth_user_id uuid;
  v_tx uuid;
  v_group uuid;
  v_customer uuid := nullif(p_draft #>> '{parties,customer_id}', '')::uuid;
  v_type text := lower(coalesce(p_draft #>> '{payment,payment_type}', 'cash'));
  v_bank uuid := nullif(p_draft #>> '{payment,bank_account_id}', '')::uuid;
  v_total numeric(18,2) := nullif(p_draft #>> '{totals,grand_total}', '')::numeric(18,2);
  v_paid numeric(18,2) := nullif(p_draft #>> '{totals,amount_paid}', '')::numeric(18,2);
  v_audit_count integer;
  v_audit jsonb;
  v_transaction public.transactions%rowtype;
  v_item_count integer;
  v_ledger_count integer;
  v_debits numeric(18,2);
  v_credits numeric(18,2);
  v_cash_debit numeric(18,2);
  v_ar_debit numeric(18,2);
  v_revenue_credit numeric(18,2);
  v_cogs_debit numeric(18,2);
  v_inventory_credit numeric(18,2);
  v_cogs numeric(18,2);
  v_items_cogs numeric(18,2);
begin
  select ik.first_request_id, ik.actor_auth_user_id
    into v_first_request_id, v_actor_auth_user_id
  from public.idempotency_keys ik
  where ik.company_id = p_company_id
    and ik.scope = 'POS_SALE_POST'
    and ik.key = p_idempotency_key
  for update;

  if not found then
    return null;
  end if;

  if auth.uid() is null or v_actor_auth_user_id is distinct from auth.uid() then
    raise exception 'POS idempotency key belongs to a different or unverified Auth user'
      using errcode = '42501';
  end if;

  if v_first_request_id is distinct from p_request_id then
    raise exception 'POS idempotency key is already bound to another request'
      using errcode = '22023';
  end if;

  if jsonb_typeof(p_draft->'lines') is distinct from 'array' then
    raise exception 'POS idempotency replay payload lines must be an array'
      using errcode = '22023';
  end if;
  if jsonb_array_length(p_draft->'lines') = 0
     or v_total is null or v_paid is null
     or v_total <= 0 or v_paid < 0 or v_paid > v_total then
    raise exception 'POS idempotency replay payload is invalid'
      using errcode = '22023';
  end if;

  select count(*) into v_audit_count
  from public.audit_events a
  where a.company_id = p_company_id
    and a.request_id = p_request_id
    and a.event_name = 'POS_SALE_POSTED';

  if v_audit_count <> 1 then
    raise exception 'POS idempotency replay has no unique committed posting evidence'
      using errcode = '40001';
  end if;

  select a.payload_json into v_audit
  from public.audit_events a
  where a.company_id = p_company_id
    and a.request_id = p_request_id
    and a.event_name = 'POS_SALE_POSTED'
  order by a.created_at, a.id
  limit 1;

  v_tx := nullif(v_audit->>'transaction_id', '')::uuid;
  v_group := nullif(v_audit->>'entry_group_id', '')::uuid;

  if v_tx is null or v_group is null then
    raise exception 'POS idempotency replay has no unique committed posting evidence'
      using errcode = '40001';
  end if;

  select t.* into v_transaction
  from public.transactions t
  where t.id = v_tx and t.company_id = p_company_id
  for key share;

  if not found
     or v_transaction.is_posted is distinct from true
     or v_transaction.is_reversed is distinct from false
     or v_transaction.customer_id is distinct from v_customer
     or v_transaction.total_amount is distinct from v_total
     or v_transaction.amount_received is distinct from v_paid
     or lower(coalesce(v_transaction.payment_type, '')) is distinct from v_type
     or v_transaction.bank_account_id is distinct from v_bank
     or v_transaction.ledger_entry_group_id is distinct from v_group then
    raise exception 'POS idempotency replay transaction evidence does not match the request'
      using errcode = '40001';
  end if;

  if v_customer is not null and not exists (
    select 1 from public.contacts c
    where c.id = v_customer and c.company_id = p_company_id
  ) then
    raise exception 'POS replay customer ownership does not match'
      using errcode = '42501';
  end if;

  -- Product ownership is checked, but current active/deleted state and current
  -- selling price are deliberately irrelevant to replaying an already-posted sale.
  if exists (
    select 1
    from jsonb_array_elements(p_draft->'lines') x
    left join public.products p
      on p.id = nullif(x->>'product_id', '')::uuid
     and p.company_id = p_company_id
    where p.id is null
  ) then
    raise exception 'POS replay references a missing or cross-company product'
      using errcode = '42501';
  end if;

  if exists (
    with requested as (
      select (x->>'product_id')::uuid as product_id,
             (x->>'qty')::numeric(18,2) as quantity,
             (x->>'unit_price')::numeric(18,2) as unit_price
      from jsonb_array_elements(p_draft->'lines') x
    ),
    actual as (
      select ti.product_id, ti.quantity, ti.unit_price
      from public.transaction_items ti
      where ti.transaction_id = v_tx
    ),
    difference as (
      (select * from requested except all select * from actual)
      union all
      (select * from actual except all select * from requested)
    )
    select 1 from difference
  ) then
    raise exception 'POS idempotency replay sale lines do not match the original transaction'
      using errcode = '22023';
  end if;

  select count(*) into v_item_count
  from public.transaction_items ti where ti.transaction_id = v_tx;
  if v_item_count <> jsonb_array_length(p_draft->'lines') then
    raise exception 'POS idempotency replay sale line count does not match'
      using errcode = '22023';
  end if;

  if v_bank is not null and not exists (
    select 1 from public.bank_accounts b
    where b.id = v_bank and b.company_id = p_company_id
  ) then
    raise exception 'POS replay bank account ownership does not match'
      using errcode = '42501';
  end if;

  v_cogs := nullif(v_audit->>'cogs', '')::numeric(18,2);
  select coalesce(sum(ti.quantity * coalesce(ti.cost_at_sale, 0)), 0)::numeric(18,2)
    into v_items_cogs
  from public.transaction_items ti
  where ti.transaction_id = v_tx;

  if v_items_cogs is distinct from v_cogs then
    raise exception 'POS idempotency replay COGS snapshot does not match ledger evidence'
      using errcode = '40001';
  end if;

  if v_cogs is null
     or nullif(v_audit->>'grand_total', '')::numeric(18,2) is distinct from v_total
     or nullif(v_audit->>'amount_paid', '')::numeric(18,2) is distinct from v_paid
     or nullif(v_audit->>'ar', '')::numeric(18,2) is distinct from (v_total - v_paid) then
    raise exception 'POS idempotency replay audit totals do not match'
      using errcode = '40001';
  end if;

  select count(*),
         coalesce(sum(l.debit), 0),
         coalesce(sum(l.credit), 0),
         coalesce(sum(l.debit - l.credit) filter (where l.account_code = '1001'), 0),
         coalesce(sum(l.debit) filter (where l.account_code = '1100'), 0),
         coalesce(sum(l.credit) filter (where l.account_code = '4000'), 0),
         coalesce(sum(l.debit) filter (where l.account_code = '5000'), 0),
         coalesce(sum(l.credit) filter (where l.account_code = '1200'), 0)
    into v_ledger_count, v_debits, v_credits, v_cash_debit, v_ar_debit,
         v_revenue_credit, v_cogs_debit, v_inventory_credit
  from public.ledger l
  where l.company_id = p_company_id
    and l.entry_group_id = v_group
    and l.ref_id = v_tx;

  if v_bank is not null and v_paid > 0 and not exists (
    select 1 from public.ledger l
    where l.company_id = p_company_id
      and l.entry_group_id = v_group
      and l.ref_id = v_tx
      and l.account_code = '1001'
      and l.bank_account_id = v_bank
      and l.debit = v_paid
      and l.credit = 0
      and l.description in (
        'POS Bank Reclassification - bank receipt',
        'POS Split Reclassification - bank receipt'
      )
  ) then
    raise exception 'POS idempotency replay bank reclassification evidence is missing'
      using errcode = '40001';
  end if;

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

  return jsonb_build_object(
    'status', 'POSTED',
    'request_id', p_request_id,
    'transaction_id', v_tx,
    'entry_group_id', v_group,
    'grand_total', v_total,
    'amount_paid', v_paid,
    'ar', v_total - v_paid,
    'cogs', v_cogs,
    'replayed', true
  );
end
$function$;


revoke all on function public.fn_replay_pos_sale_from_idempotency(uuid, uuid, text, jsonb)
  from public, anon, authenticated, service_role;


-- Read-only recovery endpoint for a committed POS receipt after the browser
-- loses the posting response. The idempotency actor is the authorization key.
CREATE OR REPLACE FUNCTION public.rpc_get_pos_receipt_v1(p_request_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, extensions, public, pg_temp
AS $function$
DECLARE
  v_company uuid := public.current_company_id();
  v_profile_id uuid;
  v_actor_auth_user_id uuid;
  v_key_count integer;
  v_audit_count integer;
  v_audit_user_id uuid;
  v_transaction_id uuid;
  v_item_count integer;
  v_result jsonb;
BEGIN
  PERFORM public.fn_assert_manual_permission(ARRAY['pos']);
  IF auth.uid() IS NULL OR v_company IS NULL OR p_request_id IS NULL THEN
    RAISE EXCEPTION 'Authenticated POS company context and request id are required'
      USING ERRCODE = '42501';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.auth_user_id = auth.uid()::text
      AND p.company_id = v_company
      AND COALESCE(p.is_active, true) = true
      AND COALESCE(p.is_deleted, false) = false
  ) THEN
    RAISE EXCEPTION 'Active POS staff profile not found' USING ERRCODE = '42501';
  END IF;

  SELECT count(*) INTO v_key_count
  FROM public.idempotency_keys ik
  WHERE ik.company_id = v_company
    AND ik.scope = 'POS_SALE_POST'
    AND ik.first_request_id = p_request_id;

  IF v_key_count = 0 THEN
    RETURN jsonb_build_object('status', 'NOT_FOUND');
  END IF;
  IF v_key_count <> 1 THEN
    RAISE EXCEPTION 'POS receipt request is bound to multiple idempotency keys'
      USING ERRCODE = '40001';
  END IF;

  SELECT ik.actor_auth_user_id INTO v_actor_auth_user_id
  FROM public.idempotency_keys ik
  WHERE ik.company_id = v_company
    AND ik.scope = 'POS_SALE_POST'
    AND ik.first_request_id = p_request_id
  FOR KEY SHARE;
  IF v_actor_auth_user_id IS DISTINCT FROM auth.uid() THEN
    RAISE EXCEPTION 'POS receipt belongs to a different or unverified Auth user'
      USING ERRCODE = '42501';
  END IF;

  SELECT count(*) INTO v_audit_count
  FROM public.audit_events a
  WHERE a.company_id = v_company
    AND a.request_id = p_request_id
    AND a.event_name = 'POS_SALE_POSTED';

  IF v_audit_count = 1 THEN
    SELECT a.user_id INTO v_audit_user_id
    FROM public.audit_events a
    WHERE a.company_id = v_company
      AND a.request_id = p_request_id
      AND a.event_name = 'POS_SALE_POSTED';
  END IF;

  IF v_audit_count = 0 THEN
    RETURN jsonb_build_object('status', 'NOT_POSTED');
  END IF;
  IF v_audit_count <> 1
     OR v_audit_user_id IS NULL
     OR NOT EXISTS (
       SELECT 1
       FROM public.profiles audit_profile
       WHERE audit_profile.id = v_audit_user_id
         AND audit_profile.auth_user_id = auth.uid()::text
     ) THEN
    RAISE EXCEPTION 'POS receipt posting evidence is ambiguous or actor-mismatched'
      USING ERRCODE = '40001';
  END IF;

  SELECT NULLIF(a.payload_json->>'transaction_id', '')::uuid
    INTO v_transaction_id
  FROM public.audit_events a
  WHERE a.company_id = v_company
    AND a.request_id = p_request_id
    AND a.event_name = 'POS_SALE_POSTED';

  IF v_transaction_id IS NULL THEN
    RAISE EXCEPTION 'POS receipt posting evidence has no transaction'
      USING ERRCODE = '40001';
  END IF;

  SELECT jsonb_build_object(
    'status', 'POSTED',
    'transactionId', t.id::text,
    'companyId', v_company,
    'authUserId', auth.uid(),
    'companyName', COALESCE(c.name, 'Shop'),
    'companyAddress', COALESCE(c.address, ''),
    'companyPhone', COALESCE(c.phone, ''),
    'items', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'name', p.name,
        'quantity', ti.quantity,
        'unit_price', ti.unit_price,
        'subtotal', ti.quantity * ti.unit_price
      ) ORDER BY ti.id)
      FROM public.transaction_items ti
      JOIN public.products p
        ON p.id = ti.product_id AND p.company_id = v_company
      WHERE ti.transaction_id = t.id
    ), '[]'::jsonb),
    'totalAmount', t.total_amount,
    'amountPaid', t.amount_received,
    'paymentType', t.payment_type,
    'customerName', COALESCE(ct.contact_name, ''),
    'createdAt', t.created_at,
    'createdAtMs', (extract(epoch FROM t.created_at) * 1000)::bigint
  )
  INTO v_result
  FROM public.transactions t
  JOIN public.companies c ON c.id = t.company_id
  LEFT JOIN public.contacts ct
    ON ct.id = t.customer_id AND ct.company_id = v_company
  WHERE t.id = v_transaction_id
    AND t.company_id = v_company
    AND t.is_posted = true
    AND COALESCE(t.is_reversed, false) = false
    AND EXISTS (
      SELECT 1
      FROM public.profiles staff_profile
      WHERE staff_profile.id = t.staff_id
        AND staff_profile.auth_user_id = auth.uid()::text
        AND staff_profile.company_id = v_company
        AND COALESCE(staff_profile.is_active, true) = true
        AND COALESCE(staff_profile.is_deleted, false) = false
    );

  IF v_result IS NULL THEN
    RAISE EXCEPTION 'POS receipt transaction is missing or not owned by this Staff profile'
      USING ERRCODE = '40001';
  END IF;

  SELECT count(*) INTO v_item_count
  FROM public.transaction_items ti
  WHERE ti.transaction_id = v_transaction_id;
  IF jsonb_array_length(v_result->'items') <> v_item_count OR v_item_count = 0 THEN
    RAISE EXCEPTION 'POS receipt item snapshot is incomplete'
      USING ERRCODE = '40001';
  END IF;
  RETURN v_result;
END
$function$;

REVOKE ALL ON FUNCTION public.rpc_get_pos_receipt_v1(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.rpc_get_pos_receipt_v1(uuid)
  TO authenticated;
