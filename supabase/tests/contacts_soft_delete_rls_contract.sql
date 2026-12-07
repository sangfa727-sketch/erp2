do $$
declare
  v_qual text;
begin
  select qual into v_qual
  from pg_policies
  where schemaname = 'public'
    and tablename = 'contacts'
    and policyname = 'contacts_select'
    and cmd = 'SELECT';

  if v_qual is null then
    raise exception 'contacts_select policy is missing';
  end if;
  if position('get_my_company_id' in v_qual) = 0 then
    raise exception 'contacts_select must preserve company isolation';
  end if;
  if position('is_deleted' in v_qual) = 0 then
    raise exception 'contacts_select must hide soft-deleted contacts';
  end if;
end;
$$;
