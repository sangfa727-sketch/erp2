BEGIN;
DO $p$ BEGIN
 IF to_regclass('public.companies') IS NULL OR to_regclass('public.profiles') IS NULL OR to_regclass('public.audit_events') IS NULL OR to_regprocedure('public.current_company_id()') IS NULL OR to_regprocedure('public.fn_has_manual_permission(text[])') IS NULL THEN RAISE EXCEPTION 'FX foundation prerequisites are missing'; END IF;
END $p$;
CREATE TABLE public.currency_master(currency_code text PRIMARY KEY,currency_name text NOT NULL,minor_unit smallint NOT NULL,is_active boolean NOT NULL DEFAULT true,created_at timestamptz NOT NULL DEFAULT clock_timestamp(),CHECK(currency_code~'^[A-Z]{3}$'),CHECK(length(btrim(currency_name)) BETWEEN 1 AND 100),CHECK(minor_unit BETWEEN 0 AND 6));
INSERT INTO public.currency_master(currency_code,currency_name,minor_unit) VALUES
('MMK','Myanmar Kyat',0),('USD','US Dollar',2),('THB','Thai Baht',2),('SGD','Singapore Dollar',2),('CNY','Chinese Yuan',2),('EUR','Euro',2),('GBP','Pound Sterling',2),('JPY','Japanese Yen',0),('INR','Indian Rupee',2),('MYR','Malaysian Ringgit',2),('LAK','Lao Kip',0),('VND','Vietnamese Dong',0),('IDR','Indonesian Rupiah',2),('AED','UAE Dirham',2),('KRW','South Korean Won',0) ON CONFLICT(currency_code) DO NOTHING;
CREATE TABLE public.company_currency_settings(company_id uuid PRIMARY KEY REFERENCES public.companies(id) ON DELETE RESTRICT,functional_currency_code text NOT NULL REFERENCES public.currency_master(currency_code) ON DELETE RESTRICT,configured_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,configured_at timestamptz NOT NULL DEFAULT clock_timestamp(),UNIQUE(company_id,functional_currency_code));
CREATE TABLE public.fx_rates(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE RESTRICT,
 source_currency_code text NOT NULL REFERENCES public.currency_master(currency_code) ON DELETE RESTRICT,
 functional_currency_code text NOT NULL REFERENCES public.currency_master(currency_code) ON DELETE RESTRICT,
 effective_date date NOT NULL,rate numeric(24,12) NOT NULL,rate_source text NOT NULL,source_reference text,
 status text NOT NULL DEFAULT 'pending',submitted_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
 submitted_at timestamptz NOT NULL DEFAULT clock_timestamp(),reviewed_by uuid REFERENCES public.profiles(id) ON DELETE RESTRICT,
 reviewed_at timestamptz,review_reason text,idempotency_key text NOT NULL,request_hash text NOT NULL,
 UNIQUE(company_id,id),UNIQUE(company_id,idempotency_key),
 CHECK(source_currency_code<>functional_currency_code),CHECK(rate>0 AND rate::text NOT IN('NaN','Infinity','-Infinity')),
 CHECK(length(btrim(rate_source)) BETWEEN 2 AND 120),CHECK(source_reference IS NULL OR length(source_reference)<=240),
 CHECK(status IN('pending','approved','rejected')),
 CHECK((status='pending' AND reviewed_by IS NULL AND reviewed_at IS NULL AND review_reason IS NULL) OR (status IN('approved','rejected') AND reviewed_by IS NOT NULL AND reviewed_at IS NOT NULL AND review_reason IS NOT NULL)),
 CHECK(length(btrim(idempotency_key)) BETWEEN 8 AND 128),CHECK(length(request_hash)=64 AND request_hash !~ '[^0-9a-f]')
);
CREATE UNIQUE INDEX fx_rates_one_pending_per_day ON public.fx_rates(company_id,source_currency_code,functional_currency_code,effective_date) WHERE status='pending';
CREATE UNIQUE INDEX fx_rates_one_approved_per_day ON public.fx_rates(company_id,source_currency_code,functional_currency_code,effective_date) WHERE status='approved';
CREATE INDEX fx_rates_lookup_idx ON public.fx_rates(company_id,source_currency_code,functional_currency_code,effective_date DESC) WHERE status='approved';
CREATE TABLE public.fx_rate_events(id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE RESTRICT,fx_rate_id uuid NOT NULL,event_type text NOT NULL CHECK(event_type IN('submitted','approved','rejected')),actor_profile_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,reason text NOT NULL,snapshot jsonb NOT NULL CHECK(jsonb_typeof(snapshot)='object'),created_at timestamptz NOT NULL DEFAULT clock_timestamp(),FOREIGN KEY(company_id,fx_rate_id) REFERENCES public.fx_rates(company_id,id) ON DELETE RESTRICT);
CREATE OR REPLACE FUNCTION public.fn_fx_reject_immutable_history() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,public,pg_temp AS $f$ BEGIN RAISE EXCEPTION 'FX configuration and reviewed-rate history is immutable' USING ERRCODE='55000'; END $f$;
CREATE TRIGGER company_currency_settings_immutable BEFORE UPDATE OR DELETE ON public.company_currency_settings FOR EACH ROW EXECUTE FUNCTION public.fn_fx_reject_immutable_history();
CREATE TRIGGER fx_rate_events_immutable BEFORE UPDATE OR DELETE ON public.fx_rate_events FOR EACH ROW EXECUTE FUNCTION public.fn_fx_reject_immutable_history();
CREATE OR REPLACE FUNCTION public.fn_fx_rate_guard() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,public,pg_temp AS $f$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'FX rate records cannot be deleted' USING ERRCODE='55000'; END IF;
 IF OLD.status<>'pending' THEN RAISE EXCEPTION 'Reviewed FX rates are immutable' USING ERRCODE='55000'; END IF;
 IF NEW.id IS DISTINCT FROM OLD.id OR NEW.company_id IS DISTINCT FROM OLD.company_id OR NEW.source_currency_code IS DISTINCT FROM OLD.source_currency_code OR NEW.functional_currency_code IS DISTINCT FROM OLD.functional_currency_code OR NEW.effective_date IS DISTINCT FROM OLD.effective_date OR NEW.rate IS DISTINCT FROM OLD.rate OR NEW.rate_source IS DISTINCT FROM OLD.rate_source OR NEW.source_reference IS DISTINCT FROM OLD.source_reference OR NEW.submitted_by IS DISTINCT FROM OLD.submitted_by OR NEW.submitted_at IS DISTINCT FROM OLD.submitted_at OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key OR NEW.request_hash IS DISTINCT FROM OLD.request_hash THEN RAISE EXCEPTION 'Submitted FX payload is immutable; submit a new rate request' USING ERRCODE='55000'; END IF;
 RETURN NEW;
END $f$;
CREATE TRIGGER fx_rates_guard BEFORE UPDATE OR DELETE ON public.fx_rates FOR EACH ROW EXECUTE FUNCTION public.fn_fx_rate_guard();
CREATE OR REPLACE FUNCTION public.fn_fx_active_profile(p_company_id uuid) RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $f$
 SELECT p.id FROM public.profiles p WHERE p.auth_user_id=auth.uid()::text AND p.company_id=p_company_id AND coalesce(p.is_active,true) AND NOT coalesce(p.is_deleted,false) ORDER BY p.created_at NULLS LAST,p.id LIMIT 1
$f$;
REVOKE ALL ON FUNCTION public.fn_fx_active_profile(uuid) FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION public.rpc_owner_set_functional_currency(p_currency_code text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $f$
DECLARE v_company uuid:=public.current_company_id(); v_profile uuid; v_code text:=upper(btrim(coalesce(p_currency_code,'')));
BEGIN
 IF auth.uid() IS NULL OR v_company IS NULL THEN RAISE EXCEPTION 'Authenticated active company context required' USING ERRCODE='42501'; END IF;
 SELECT p.id INTO v_profile FROM public.profiles p WHERE p.auth_user_id=auth.uid()::text AND p.company_id=v_company AND lower(btrim(coalesce(p.role,'')))='owner' AND coalesce(p.is_active,true) AND NOT coalesce(p.is_deleted,false) ORDER BY p.created_at NULLS LAST,p.id LIMIT 1;
 IF v_profile IS NULL THEN RAISE EXCEPTION 'Only active Company Owner may configure functional currency' USING ERRCODE='42501'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.currency_master c WHERE c.currency_code=v_code AND c.is_active) THEN RAISE EXCEPTION 'Currency is not supported or active' USING ERRCODE='22023'; END IF;
 INSERT INTO public.company_currency_settings(company_id,functional_currency_code,configured_by) VALUES(v_company,v_code,v_profile) ON CONFLICT(company_id) DO NOTHING;
 IF NOT FOUND THEN RAISE EXCEPTION 'Functional currency already configured and cannot be changed; use separately approved correction workflow' USING ERRCODE='55000'; END IF;
 INSERT INTO public.audit_events(company_id,user_id,event_name,payload_json) VALUES(v_company,v_profile,'company_functional_currency_configured',jsonb_build_object('functional_currency_code',v_code,'policy','one_time_owner_configuration'));
 RETURN jsonb_build_object('success',true,'company_id',v_company,'functional_currency_code',v_code);
END $f$;
REVOKE ALL ON FUNCTION public.rpc_owner_set_functional_currency(text) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.rpc_owner_set_functional_currency(text) TO authenticated;
CREATE OR REPLACE FUNCTION public.rpc_submit_fx_rate(p_source_currency_code text,p_effective_date date,p_rate numeric,p_rate_source text,p_source_reference text,p_idempotency_key text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $f$
DECLARE v_company uuid:=public.current_company_id(); v_profile uuid; v_functional text; v_source_code text:=upper(btrim(coalesce(p_source_currency_code,''))); v_source text:=nullif(btrim(p_rate_source),''); v_ref text:=nullif(btrim(p_source_reference),''); v_key text:=btrim(coalesce(p_idempotency_key,'')); v_hash text; v_existing public.fx_rates%rowtype; v_id uuid:=gen_random_uuid();
BEGIN
 IF auth.uid() IS NULL OR v_company IS NULL THEN RAISE EXCEPTION 'Authenticated active company context required' USING ERRCODE='42501'; END IF;
 IF NOT public.fn_has_manual_permission(ARRAY['finance']) THEN RAISE EXCEPTION 'Finance permission required' USING ERRCODE='42501'; END IF;
 v_profile:=public.fn_fx_active_profile(v_company); IF v_profile IS NULL THEN RAISE EXCEPTION 'Active company profile not found' USING ERRCODE='42501'; END IF;
 SELECT s.functional_currency_code INTO v_functional FROM public.company_currency_settings s WHERE s.company_id=v_company;
 IF v_functional IS NULL THEN RAISE EXCEPTION 'Owner must configure functional currency before FX rates' USING ERRCODE='55000'; END IF;
 IF v_source_code=v_functional THEN RAISE EXCEPTION 'Same-currency transactions do not require an FX rate' USING ERRCODE='22023'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.currency_master c WHERE c.currency_code=v_source_code AND c.is_active) THEN RAISE EXCEPTION 'Source currency unsupported or inactive' USING ERRCODE='22023'; END IF;
 IF p_effective_date IS NULL OR p_rate IS NULL OR p_rate<=0 OR p_rate::text IN('NaN','Infinity','-Infinity') OR v_source IS NULL OR length(v_source)>120 OR length(v_key) NOT BETWEEN 8 AND 128 THEN RAISE EXCEPTION 'Valid effective date, finite positive rate, source and idempotency key required' USING ERRCODE='22023'; END IF;
 IF v_ref IS NOT NULL AND length(v_ref)>240 THEN RAISE EXCEPTION 'Source reference too long' USING ERRCODE='22023'; END IF;
 v_hash:=encode(extensions.digest(jsonb_build_object('currency',v_source_code,'functional',v_functional,'date',p_effective_date,'rate',p_rate,'source',v_source,'reference',v_ref)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended(v_company::text||':fx-rate:'||v_key,0));
 SELECT * INTO v_existing FROM public.fx_rates WHERE company_id=v_company AND idempotency_key=v_key FOR UPDATE;
 IF FOUND THEN IF v_existing.request_hash<>v_hash THEN RAISE EXCEPTION 'FX idempotency key reused with different payload' USING ERRCODE='22023'; END IF; RETURN jsonb_build_object('success',true,'fx_rate_id',v_existing.id,'status',v_existing.status,'idempotent_replay',true); END IF;
 INSERT INTO public.fx_rates(id,company_id,source_currency_code,functional_currency_code,effective_date,rate,rate_source,source_reference,submitted_by,idempotency_key,request_hash) VALUES(v_id,v_company,v_source_code,v_functional,p_effective_date,p_rate,v_source,v_ref,v_profile,v_key,v_hash);
 INSERT INTO public.fx_rate_events(company_id,fx_rate_id,event_type,actor_profile_id,reason,snapshot) VALUES(v_company,v_id,'submitted',v_profile,'FX rate submitted',jsonb_build_object('source_currency_code',v_source_code,'functional_currency_code',v_functional,'effective_date',p_effective_date,'rate',p_rate,'rate_source',v_source,'source_reference',v_ref));
 RETURN jsonb_build_object('success',true,'fx_rate_id',v_id,'status','pending','idempotent_replay',false);
END $f$;
REVOKE ALL ON FUNCTION public.rpc_submit_fx_rate(text,date,numeric,text,text,text) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.rpc_submit_fx_rate(text,date,numeric,text,text,text) TO authenticated;
CREATE OR REPLACE FUNCTION public.rpc_review_fx_rate(p_fx_rate_id uuid,p_approve boolean,p_reason text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $f$
DECLARE v_company uuid:=public.current_company_id(); v_profile uuid; v_rate public.fx_rates%rowtype; v_reason text:=nullif(btrim(p_reason),''); v_status text;
BEGIN
 IF auth.uid() IS NULL OR v_company IS NULL THEN RAISE EXCEPTION 'Authenticated active company context required' USING ERRCODE='42501'; END IF;
 IF NOT public.fn_has_manual_permission(ARRAY['finance']) THEN RAISE EXCEPTION 'Finance permission required' USING ERRCODE='42501'; END IF;
 v_profile:=public.fn_fx_active_profile(v_company); IF v_profile IS NULL THEN RAISE EXCEPTION 'Active company profile not found' USING ERRCODE='42501'; END IF;
 IF v_reason IS NULL OR length(v_reason)>500 THEN RAISE EXCEPTION 'Review reason required (max 500 characters)' USING ERRCODE='22023'; END IF;
 SELECT * INTO v_rate FROM public.fx_rates WHERE id=p_fx_rate_id AND company_id=v_company FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'FX rate not found in active company' USING ERRCODE='42501'; END IF;
 IF v_rate.status<>'pending' THEN RAISE EXCEPTION 'Only pending FX rates can be reviewed' USING ERRCODE='55000'; END IF;
 IF v_rate.submitted_by=v_profile THEN RAISE EXCEPTION 'Submitter cannot review their own FX rate' USING ERRCODE='42501'; END IF;
 v_status:=CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END;
 UPDATE public.fx_rates SET status=v_status,reviewed_by=v_profile,reviewed_at=clock_timestamp(),review_reason=v_reason WHERE id=p_fx_rate_id AND company_id=v_company;
 INSERT INTO public.fx_rate_events(company_id,fx_rate_id,event_type,actor_profile_id,reason,snapshot) VALUES(v_company,p_fx_rate_id,v_status,v_profile,v_reason,jsonb_build_object('source_currency_code',v_rate.source_currency_code,'functional_currency_code',v_rate.functional_currency_code,'effective_date',v_rate.effective_date,'rate',v_rate.rate,'status',v_status));
 INSERT INTO public.audit_events(company_id,user_id,event_name,payload_json) VALUES(v_company,v_profile,'fx_rate_'||v_status,jsonb_build_object('fx_rate_id',p_fx_rate_id,'reason',v_reason));
 RETURN jsonb_build_object('success',true,'fx_rate_id',p_fx_rate_id,'status',v_status);
END $f$;
REVOKE ALL ON FUNCTION public.rpc_review_fx_rate(uuid,boolean,text) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.rpc_review_fx_rate(uuid,boolean,text) TO authenticated;
CREATE OR REPLACE FUNCTION public.fn_resolve_approved_fx_rate(p_company_id uuid,p_source_currency_code text,p_effective_date date) RETURNS TABLE(functional_currency_code text,fx_rate numeric,fx_rate_date date,fx_source text) LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $f$
 SELECT r.functional_currency_code,r.rate,r.effective_date,concat(r.rate_source,CASE WHEN r.source_reference IS NULL THEN '' ELSE ' / '||r.source_reference END) FROM public.fx_rates r WHERE r.company_id=p_company_id AND r.source_currency_code=upper(btrim(p_source_currency_code)) AND r.effective_date<=p_effective_date AND r.status='approved' ORDER BY r.effective_date DESC,r.reviewed_at DESC LIMIT 1
$f$;
REVOKE ALL ON FUNCTION public.fn_resolve_approved_fx_rate(uuid,text,date) FROM PUBLIC,anon,authenticated,service_role;
ALTER TABLE public.currency_master ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.company_currency_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.fx_rates ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.fx_rate_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.currency_master,public.company_currency_settings,public.fx_rates,public.fx_rate_events FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON public.currency_master TO authenticated;
GRANT SELECT ON public.company_currency_settings,public.fx_rates,public.fx_rate_events TO authenticated;
CREATE POLICY currency_master_read_active ON public.currency_master FOR SELECT TO authenticated USING(is_active);
CREATE POLICY company_currency_settings_tenant_read ON public.company_currency_settings FOR SELECT TO authenticated USING(company_id=(SELECT public.current_company_id()));
CREATE POLICY fx_rates_tenant_read ON public.fx_rates FOR SELECT TO authenticated USING(company_id=(SELECT public.current_company_id()) AND (SELECT public.fn_has_manual_permission(ARRAY['finance'])));
CREATE POLICY fx_rate_events_tenant_read ON public.fx_rate_events FOR SELECT TO authenticated USING(company_id=(SELECT public.current_company_id()) AND (SELECT public.fn_has_manual_permission(ARRAY['finance'])));
COMMIT;