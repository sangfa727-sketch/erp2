\set ON_ERROR_STOP on
\i supabase/tests/fx_foundation_fixture.sql
\i supabase/migrations/20261219210000_multi_currency_fx_foundation.sql
DO $t$
DECLARE c1 uuid:='10000000-0000-4000-8000-000000000001'; c2 uuid:='10000000-0000-4000-8000-000000000002'; o1 uuid:='20000000-0000-4000-8000-000000000001'; f1 uuid:='20000000-0000-4000-8000-000000000002'; f2 uuid:='20000000-0000-4000-8000-000000000003'; o2 uuid:='20000000-0000-4000-8000-000000000004'; rid uuid; r jsonb; fx record; bad boolean;
BEGIN
 INSERT INTO public.companies VALUES(c1),(c2);
 IF (SELECT minor_unit FROM public.currency_master WHERE currency_code='MMK')<>2 OR (SELECT minor_unit FROM public.currency_master WHERE currency_code='LAK')<>2 OR (SELECT minor_unit FROM public.currency_master WHERE currency_code='JPY')<>0 OR (SELECT minor_unit FROM public.currency_master WHERE currency_code='VND')<>0 THEN RAISE EXCEPTION 'ISO 4217 minor-unit seed mismatch'; END IF;
 INSERT INTO public.profiles(id,company_id,auth_user_id,role) VALUES(o1,c1,o1::text,'owner'),(f1,c1,f1::text,'finance'),(f2,c1,f2::text,'finance'),(o2,c2,o2::text,'owner');
 PERFORM set_config('test.company_id',c1::text,false); PERFORM set_config('test.user_id',o1::text,false); PERFORM set_config('test.permissions','finance',false);
 bad:=false; BEGIN PERFORM public.rpc_submit_fx_rate('USD',current_date,2,'manual',NULL,'fx-key-0001'); EXCEPTION WHEN SQLSTATE '55000' THEN bad:=true; END; IF NOT bad THEN RAISE EXCEPTION 'FX submit without functional currency accepted'; END IF;
 bad:=false; BEGIN PERFORM public.rpc_owner_set_functional_currency('MMKK'); EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END; IF NOT bad THEN RAISE EXCEPTION 'Invalid currency accepted'; END IF;
 PERFORM set_config('test.user_id',f1::text,false); bad:=false; BEGIN PERFORM public.rpc_owner_set_functional_currency('MMK'); EXCEPTION WHEN insufficient_privilege THEN bad:=true; END; IF NOT bad THEN RAISE EXCEPTION 'Non-owner set functional currency'; END IF;
 PERFORM set_config('test.user_id',o1::text,false); r:=public.rpc_owner_set_functional_currency('MMK'); IF r->>'functional_currency_code'<>'MMK' THEN RAISE EXCEPTION 'Owner currency setup failed'; END IF;
 bad:=false; BEGIN PERFORM public.rpc_owner_set_functional_currency('USD'); EXCEPTION WHEN SQLSTATE '55000' THEN bad:=true; END; IF NOT bad THEN RAISE EXCEPTION 'Functional currency changed after initial configuration'; END IF;
 PERFORM set_config('test.user_id',f1::text,false);
 bad:=false; BEGIN PERFORM public.rpc_submit_fx_rate('MMK',current_date,1,'manual',NULL,'fx-key-0002'); EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END; IF NOT bad THEN RAISE EXCEPTION 'Same-currency rate accepted'; END IF;
 bad:=false; BEGIN PERFORM public.rpc_submit_fx_rate('USD',current_date,0,'manual',NULL,'fx-key-0003'); EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END; IF NOT bad THEN RAISE EXCEPTION 'Zero rate accepted'; END IF;
 r:=public.rpc_submit_fx_rate('USD',current_date,2100.123456789012,'treasury sheet','REF-001','fx-key-0004'); rid:=(r->>'fx_rate_id')::uuid; IF r->>'status'<>'pending' THEN RAISE EXCEPTION 'FX not pending'; END IF;
 r:=public.rpc_submit_fx_rate('USD',current_date,2100.123456789012,'treasury sheet','REF-001','fx-key-0004'); IF (r->>'idempotent_replay')::boolean IS NOT TRUE THEN RAISE EXCEPTION 'Idempotent retry failed'; END IF;
 bad:=false; BEGIN PERFORM public.rpc_submit_fx_rate('USD',current_date,2101,'treasury sheet','REF-001','fx-key-0004'); EXCEPTION WHEN SQLSTATE '22023' THEN bad:=true; END; IF NOT bad THEN RAISE EXCEPTION 'Changed payload idempotency reuse accepted'; END IF;
 bad:=false; BEGIN PERFORM public.rpc_review_fx_rate(rid,true,'self approve'); EXCEPTION WHEN insufficient_privilege THEN bad:=true; END; IF NOT bad THEN RAISE EXCEPTION 'Submitter self-approved rate'; END IF;
 PERFORM set_config('test.user_id',f2::text,false); r:=public.rpc_review_fx_rate(rid,true,'Independent review'); IF r->>'status'<>'approved' THEN RAISE EXCEPTION 'Independent approval failed'; END IF;
 bad:=false; BEGIN UPDATE public.fx_rates SET rate=1 WHERE id=rid; EXCEPTION WHEN SQLSTATE '55000' THEN bad:=true; END; IF NOT bad THEN RAISE EXCEPTION 'Approved rate mutated'; END IF;
 SELECT * INTO fx FROM public.fn_resolve_approved_fx_rate(c1,'USD',current_date+1); IF fx.functional_currency_code<>'MMK' OR fx.fx_rate<>2100.123456789012 OR fx.fx_rate_date<>current_date THEN RAISE EXCEPTION 'Approved FX resolver incorrect'; END IF;
 bad:=false; BEGIN PERFORM public.rpc_review_fx_rate(rid,false,'second review'); EXCEPTION WHEN SQLSTATE '55000' THEN bad:=true; END; IF NOT bad THEN RAISE EXCEPTION 'Reviewed rate reviewed twice'; END IF;
 PERFORM set_config('test.company_id',c2::text,false); PERFORM set_config('test.user_id',o2::text,false);
 bad:=false; BEGIN PERFORM public.rpc_review_fx_rate(rid,true,'cross tenant'); EXCEPTION WHEN insufficient_privilege THEN bad:=true; END; IF NOT bad THEN RAISE EXCEPTION 'Cross-company FX review accepted'; END IF;
 IF has_table_privilege('authenticated','public.fx_rates','INSERT') OR has_table_privilege('authenticated','public.fx_rates','UPDATE') OR has_table_privilege('authenticated','public.fx_rate_events','DELETE') THEN RAISE EXCEPTION 'Direct FX table write ACL unexpectedly granted'; END IF;
 IF has_function_privilege('anon','public.rpc_owner_set_functional_currency(text)','EXECUTE') OR has_function_privilege('service_role','public.rpc_submit_fx_rate(text,date,numeric,text,text,text)','EXECUTE') THEN RAISE EXCEPTION 'Privileged FX RPC exposed'; END IF;
END $t$;
SET ROLE authenticated;
SELECT set_config('test.company_id','10000000-0000-4000-8000-000000000001',false);
SELECT set_config('test.user_id','20000000-0000-4000-8000-000000000002',false);
SELECT set_config('test.permissions','finance',false);
DO $rls$ DECLARE n integer; BEGIN SELECT count(*) INTO n FROM public.fx_rates; IF n<>1 THEN RAISE EXCEPTION 'Finance tenant FX visibility failed: %',n; END IF; SELECT count(*) INTO n FROM public.currency_master; IF n<10 THEN RAISE EXCEPTION 'Currency seed incomplete'; END IF; END $rls$;
SELECT set_config('test.company_id','10000000-0000-4000-8000-000000000002',false);
DO $tenant$ DECLARE n integer; BEGIN SELECT count(*) INTO n FROM public.fx_rates; IF n<>0 THEN RAISE EXCEPTION 'Cross-tenant FX leak'; END IF; SELECT count(*) INTO n FROM public.company_currency_settings; IF n<>0 THEN RAISE EXCEPTION 'Cross-tenant currency setting leak'; END IF; END $tenant$;
RESET ROLE;
SELECT 'multi-currency FX foundation PostgreSQL 17 runtime: PASS' AS result;
