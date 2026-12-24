-- Expose reconciliation actions as explicit grants; never grant them by default.
begin;
do $patch$
declare
  v_definition text;
begin
  v_definition := pg_get_functiondef('public.rpc_owner_set_admin_permissions(uuid,text[])'::regprocedure);
  if position('purchase_currency_classify' in v_definition)=0 then
    raise exception 'Expected current Admin permission allow-list was not found';
  end if;
  v_definition := replace(
    v_definition,
    '''purchase_currency_classify''',
    '''purchase_currency_classify'',''purchase_reconciliation_prepare'',''purchase_reconciliation_review'''
  );
  execute v_definition;
end
$patch$;
commit;
