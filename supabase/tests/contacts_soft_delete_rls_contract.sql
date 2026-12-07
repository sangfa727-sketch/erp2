do $$
declare
  v_table text;
  v_policy text;
  v_qual text;
begin
  foreach v_table in array array['contacts','products','bank_accounts'] loop
    v_policy := v_table || '_select';
    select qual into v_qual
    from pg_policies
    where schemaname = 'public'
      and tablename = v_table
      and policyname = v_policy
      and cmd = 'SELECT';

    if v_qual is null then
      raise exception '% policy is missing', v_policy;
    end if;
    if position('get_my_company_id' in v_qual) = 0 then
      raise exception '% must preserve company isolation', v_policy;
    end if;
    if position('is_deleted' in v_qual) = 0 then
      raise exception '% must hide soft-deleted rows', v_policy;
    end if;
  end loop;
end;
$$;
