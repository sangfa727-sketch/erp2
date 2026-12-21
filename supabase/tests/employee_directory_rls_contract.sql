-- Contract test: employee SELECT must enforce tenant and HR module permission.
do $$
declare
  v_select text;
  v_insert text;
  v_update text;
  v_delete text;
begin
  select qual into v_select
  from pg_policies
  where schemaname='public' and tablename='employees'
    and policyname='employees_select' and cmd='SELECT';

  select with_check into v_insert
  from pg_policies
  where schemaname='public' and tablename='employees'
    and policyname='employees_insert' and cmd='INSERT';

  select qual into v_update
  from pg_policies
  where schemaname='public' and tablename='employees'
    and policyname='employees_update' and cmd='UPDATE';

  select qual into v_delete
  from pg_policies
  where schemaname='public' and tablename='employees'
    and policyname='employees_delete' and cmd='DELETE';

  if v_select is null
     or position('get_my_company_id' in v_select)=0
     or position('fn_has_manual_permission' in v_select)=0
     or position('employees' in v_select)=0 then
    raise exception 'RLS: employee SELECT must require active tenant and employees permission';
  end if;

  if v_insert is null or position('fn_has_manual_permission' in v_insert)=0
     or position('employees' in v_insert)=0 then
    raise exception 'RLS: employee INSERT must require employees permission';
  end if;

  if v_update is null or position('fn_has_manual_permission' in v_update)=0
     or position('employees' in v_update)=0 then
    raise exception 'RLS: employee UPDATE must require employees permission';
  end if;

  if v_delete is null or position('fn_has_manual_permission' in v_delete)=0
     or position('employees' in v_delete)=0 then
    raise exception 'RLS: employee DELETE must require employees permission';
  end if;

  -- A second permissive SELECT policy would OR-bypass the guarded policy.
  if exists (
    select 1 from pg_policies
    where schemaname='public' and tablename='employees'
      and cmd='SELECT' and policyname <> 'employees_select'
  ) then
    raise exception 'RLS: additional employee SELECT policy can bypass module authorization';
  end if;
end;
$$;
