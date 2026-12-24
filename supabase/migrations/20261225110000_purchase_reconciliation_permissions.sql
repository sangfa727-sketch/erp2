-- Extend the existing Owner Admin module allow-list without assuming
-- optional Purchase-currency migrations have already been applied.
begin;
do $patch$
declare
  v_definition text;
begin
  v_definition := pg_get_functiondef('public.rpc_owner_set_admin_permissions(uuid,text[])'::regprocedure);
  if position('support_contacts' in v_definition)=0 then
    raise exception 'Expected current Admin permission allow-list marker was not found';
  end if;
  v_definition := replace(
    v_definition,
    '''support_contacts''',
    '''support_contacts'',''purchase_currency_classify'',''purchase_reconciliation_prepare'',''purchase_reconciliation_review'''
  );
  execute v_definition;
end
$patch$;
commit;
