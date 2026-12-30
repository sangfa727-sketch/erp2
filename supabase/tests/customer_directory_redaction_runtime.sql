-- Response-minimization assertions for the Customer directory read model.
DO $contract$
DECLARE
  v_def text := pg_get_functiondef(
    'public.rpc_contacts_page_v1(uuid,text,text,boolean,integer,integer)'::regprocedure
  );
BEGIN
  IF position('SECURITY INVOKER' in upper(v_def))=0
     OR position('fn_has_manual_permission' in v_def)=0
     OR position('CASE WHEN v_can_read_ar THEN c.current_balance ELSE NULL END' in v_def)=0
     OR position('CASE WHEN v_can_read_ar THEN c.credit_limit ELSE NULL END' in v_def)=0
     OR position('CASE WHEN v_can_read_ar THEN c.credit_days ELSE NULL END' in v_def)=0
     OR position('CASE WHEN v_can_read_ar THEN c.is_blacklisted ELSE NULL END' in v_def)=0
     OR position('ELSE NULL END' in v_def)=0 THEN
    RAISE EXCEPTION 'Customer directory does not redact finance and blacklist fields without AR';
  END IF;
  IF has_function_privilege('anon',
      'public.rpc_contacts_page_v1(uuid,text,text,boolean,integer,integer)','EXECUTE') THEN
    RAISE EXCEPTION 'Anonymous execution must remain denied';
  END IF;
END;
$contract$;
