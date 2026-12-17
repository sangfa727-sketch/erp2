do $$ begin
  if exists (select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='fn_purchase_master_logic') then
    execute 'revoke execute on function public.fn_purchase_master_logic() from anon';
    execute 'revoke execute on function public.fn_purchase_master_logic() from authenticated';
  end if;
end $$;