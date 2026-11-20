-- ERP2 Manual System security contract tests.
-- Run against an isolated Supabase development branch after applying migrations.
-- This file is read-only and fails fast when critical grants/policies regress.

do $$
declare
  v_policy text;
begin
  if has_function_privilege('anon', 'public.set_staff_company(uuid)', 'EXECUTE') then
    raise exception 'SECURITY: anon can execute set_staff_company';
  end if;
  if has_function_privilege('authenticated', 'public.set_staff_company(uuid)', 'EXECUTE') then
    raise exception 'SECURITY: authenticated can execute set_staff_company';
  end if;
  if has_function_privilege('service_role', 'public.set_staff_company(uuid)', 'EXECUTE') then
    raise exception 'SECURITY: set_staff_company remains executable by service_role';
  end if;

  if has_function_privilege('anon', 'public.verify_staff_by_company(text,text,text)', 'EXECUTE') then
    raise exception 'SECURITY: anon can execute verify_staff_by_company';
  end if;
  if not has_function_privilege('service_role', 'public.verify_staff_by_company(text,text,text)', 'EXECUTE') then
    raise exception 'FUNCTIONAL: service_role cannot execute verify_staff_by_company';
  end if;

  if has_function_privilege('anon', 'public.get_company_by_admin_email(text)', 'EXECUTE') then
    raise exception 'SECURITY: anon can enumerate companies through get_company_by_admin_email';
  end if;
  if not has_function_privilege('service_role', 'public.get_company_by_admin_email(text)', 'EXECUTE') then
    raise exception 'FUNCTIONAL: service_role cannot execute get_company_by_admin_email';
  end if;

  if has_column_privilege('authenticated', 'public.profiles', 'login_pin', 'SELECT')
     or has_column_privilege('anon', 'public.profiles', 'login_pin', 'SELECT') then
    raise exception 'SECURITY: profiles.login_pin is readable by client roles';
  end if;

  if not has_function_privilege('authenticated', 'public.verify_staff_pin(uuid,text)', 'EXECUTE')
     or has_function_privilege('anon', 'public.verify_staff_pin(uuid,text)', 'EXECUTE') then
    raise exception 'SECURITY: verify_staff_pin grants are incorrect';
  end if;

  if not has_function_privilege('authenticated', 'public.set_staff_pin(uuid,text)', 'EXECUTE')
     or has_function_privilege('anon', 'public.set_staff_pin(uuid,text)', 'EXECUTE') then
    raise exception 'SECURITY: set_staff_pin grants are incorrect';
  end if;

  if has_function_privilege('authenticated', 'public.rpc_record_sale(uuid,uuid,uuid,jsonb,text,numeric)', 'EXECUTE')
     or has_function_privilege('anon', 'public.rpc_record_sale(uuid,uuid,uuid,jsonb,text,numeric)', 'EXECUTE')
     or not has_function_privilege('service_role', 'public.rpc_record_sale(uuid,uuid,uuid,jsonb,text,numeric)', 'EXECUTE') then
    raise exception 'SECURITY: rpc_record_sale must be server-only';
  end if;

  if not exists (
    select 1 from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public'
      and c.relname = 'staff_login_rate_limits'
      and c.relrowsecurity
  ) then
    raise exception 'SECURITY: staff login rate-limit table must have RLS enabled';
  end if;

  select coalesce(qual, '') || ' ' || coalesce(with_check, '')
    into v_policy
  from pg_policies
  where schemaname = 'public'
    and tablename = 'profiles'
    and policyname = 'profiles_update';

  if v_policy is null
     or position('current_user_role' in v_policy) = 0
     or position('admin' in lower(v_policy)) = 0 then
    raise exception 'SECURITY: profiles_update must be restricted to company admins/owners';
  end if;

  select coalesce(qual, '') || ' ' || coalesce(with_check, '')
    into v_policy
  from pg_policies
  where schemaname = 'public'
    and tablename = 'companies'
    and policyname = 'companies_update';

  if v_policy is null
     or position('current_user_role' in v_policy) = 0
     or position('admin' in lower(v_policy)) = 0 then
    raise exception 'SECURITY: companies_update must be restricted to company admins/owners';
  end if;

  if has_column_privilege('authenticated', 'public.profiles', 'login_pin', 'UPDATE')
     or has_column_privilege('anon', 'public.profiles', 'login_pin', 'UPDATE') then
    raise exception 'SECURITY: client roles can write profiles.login_pin directly';
  end if;

  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public'
      and table_name = 'profiles'
      and column_name = 'login_pin'
      and (is_nullable <> 'YES' or column_default is not null)
  ) then
    raise exception 'SECURITY: new staff profiles must not receive a default PIN';
  end if;

  if exists (
    select 1 from pg_policies
    where schemaname = 'public'
      and tablename = 'companies'
      and policyname = 'companies_insert'
  ) then
    raise exception 'SECURITY: anonymous direct company insert policy remains';
  end if;

  if exists (
    select 1 from pg_policies
    where schemaname = 'public'
      and tablename = 'contacts'
      and policyname = 'anon insert contacts'
  ) then
    raise exception 'SECURITY: anonymous direct contacts insert policy remains';
  end if;

  if has_function_privilege('anon', 'public.current_company_id()', 'EXECUTE')
     or not has_function_privilege('authenticated', 'public.current_company_id()', 'EXECUTE') then
    raise exception 'SECURITY: current_company_id grants are incorrect';
  end if;

  if position('current_setting' in pg_get_functiondef('public.current_company_id()'::regprocedure)) > 0
     or position('auth.uid()' in pg_get_functiondef('public.current_company_id()'::regprocedure)) = 0 then
    raise exception 'SECURITY: current_company_id must derive context from auth.uid(), never a client GUC';
  end if;

  if position('get_company_by_admin_email' in pg_get_functiondef('public.verify_staff_by_company(text,text,text)'::regprocedure)) = 0
     or position('p.auth_user_id::uuid' in pg_get_functiondef('public.verify_staff_by_company(text,text,text)'::regprocedure)) > 0 then
    raise exception 'FUNCTIONAL: staff login must use safe company lookup for legacy text auth_user_id values';
  end if;


  if position('lower(trim(c.name))' in pg_get_functiondef('public.get_company_by_admin_email(text)'::regprocedure)) = 0 then
    raise exception 'FUNCTIONAL: company name lookup must support legacy tenants without linked Auth users';
  end if;

  if position('u.id::text = p.auth_user_id' in pg_get_functiondef('public.get_company_by_admin_email(text)'::regprocedure)) = 0
     or position('::uuid' in pg_get_functiondef('public.get_company_by_admin_email(text)'::regprocedure)) > 0 then
    raise exception 'FUNCTIONAL: company lookup must safely support legacy text auth_user_id values';
  end if;

end;
$;
