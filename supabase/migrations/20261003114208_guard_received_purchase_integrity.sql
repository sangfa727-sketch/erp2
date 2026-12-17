create or replace function public.fn_guard_received_purchase()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if tg_op = 'DELETE' then
    if coalesce(old.is_received, false) then
      raise exception 'Received purchase cannot be deleted';
    end if;
    return old;
  end if;

  if tg_op = 'UPDATE' then
    if coalesce(old.is_received, false) then
      raise exception 'Received purchase cannot be modified';
    end if;

    if coalesce(new.is_received, false) then
      if new.company_id is distinct from old.company_id
         or new.supplier_id is distinct from old.supplier_id
         or new.po_no is distinct from old.po_no
         or new.transport_fee is distinct from old.transport_fee
         or new.items_total is distinct from old.items_total
         or new.amount_paid is distinct from old.amount_paid
         or new.grand_total is distinct from old.grand_total then
        raise exception 'Purchase fields cannot change while receiving';
      end if;
    end if;
    return new;
  end if;

  return new;
end;
$$;

drop trigger if exists trg_guard_received_purchase on public.purchases;
create trigger trg_guard_received_purchase
before update or delete on public.purchases
for each row execute function public.fn_guard_received_purchase();

create or replace function public.fn_guard_received_purchase_item()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
declare
  v_received boolean;
begin
  select coalesce(is_received, false) into v_received
  from public.purchases
  where id = case when tg_op = 'DELETE' then old.purchase_id else new.purchase_id end;

  if coalesce(v_received, false) then
    raise exception 'Items of a received purchase cannot be modified';
  end if;

  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$$;

drop trigger if exists trg_guard_received_purchase_item on public.purchase_items;
create trigger trg_guard_received_purchase_item
before insert or update or delete on public.purchase_items
for each row execute function public.fn_guard_received_purchase_item();

revoke execute on function public.fn_guard_received_purchase() from public;
revoke execute on function public.fn_guard_received_purchase_item() from public;