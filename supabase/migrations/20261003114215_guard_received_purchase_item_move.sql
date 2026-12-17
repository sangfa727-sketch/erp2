create or replace function public.fn_guard_received_purchase_item()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
declare
  v_old_received boolean := false;
  v_new_received boolean := false;
begin
  if tg_op in ('UPDATE','DELETE') then
    select coalesce(is_received, false) into v_old_received
    from public.purchases where id = old.purchase_id;
  end if;

  if tg_op in ('INSERT','UPDATE') then
    select coalesce(is_received, false) into v_new_received
    from public.purchases where id = new.purchase_id;
  end if;

  if v_old_received or v_new_received then
    raise exception 'Items of a received purchase cannot be modified';
  end if;

  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$$;