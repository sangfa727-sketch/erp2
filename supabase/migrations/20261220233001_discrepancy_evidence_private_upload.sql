BEGIN;
ALTER TABLE public.discrepancy_evidence ADD COLUMN IF NOT EXISTS file_name text;
ALTER TABLE public.discrepancy_evidence ADD COLUMN IF NOT EXISTS mime_type text;
ALTER TABLE public.discrepancy_evidence ADD COLUMN IF NOT EXISTS file_size_bytes bigint;
ALTER TABLE public.discrepancy_evidence ADD CONSTRAINT discrepancy_evidence_file_size_check CHECK (file_size_bytes IS NULL OR file_size_bytes BETWEEN 1 AND 10485760);
ALTER TABLE public.discrepancy_evidence ADD CONSTRAINT discrepancy_evidence_mime_type_check CHECK (mime_type IS NULL OR mime_type IN ('application/pdf','image/jpeg','image/png'));
ALTER TABLE public.discrepancy_evidence ADD CONSTRAINT discrepancy_evidence_file_name_check CHECK (file_name IS NULL OR (length(file_name) BETWEEN 1 AND 180 AND position('/' in file_name)=0 AND position(chr(92) in file_name)=0));
CREATE UNIQUE INDEX discrepancy_evidence_storage_uri_unique ON public.discrepancy_evidence(storage_uri)
 WHERE storage_uri IS NOT NULL AND storage_uri LIKE 'storage://discrepancy-evidence/%';
INSERT INTO storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
VALUES ('discrepancy-evidence','discrepancy-evidence',false,10485760,ARRAY['application/pdf','image/jpeg','image/png']::text[])
ON CONFLICT (id) DO UPDATE SET public=false,file_size_limit=10485760,allowed_mime_types=EXCLUDED.allowed_mime_types;
DROP POLICY IF EXISTS discrepancy_evidence_storage_tenant_guard ON storage.objects;
CREATE POLICY discrepancy_evidence_storage_tenant_guard ON storage.objects
AS RESTRICTIVE FOR ALL TO anon,authenticated
USING (bucket_id <> 'discrepancy-evidence' OR (
 name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.](pdf|jpg|jpeg|png)$'
 AND split_part(name,'/',1)=public.get_my_company_id()::text
 AND public.fn_has_manual_permission(ARRAY['money_flow']::text[])
 AND EXISTS (SELECT 1 FROM public.discrepancy_cases c WHERE c.id::text=split_part(name,'/',2) AND c.company_id=public.get_my_company_id())
))
WITH CHECK (bucket_id <> 'discrepancy-evidence' OR (
 name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.](pdf|jpg|jpeg|png)$'
 AND split_part(name,'/',1)=public.get_my_company_id()::text
 AND public.fn_has_manual_permission(ARRAY['money_flow']::text[])
 AND EXISTS (SELECT 1 FROM public.discrepancy_cases c WHERE c.id::text=split_part(name,'/',2) AND c.company_id=public.get_my_company_id())
));
DROP POLICY IF EXISTS discrepancy_evidence_storage_no_update ON storage.objects;
CREATE POLICY discrepancy_evidence_storage_no_update ON storage.objects
AS RESTRICTIVE FOR UPDATE TO authenticated
USING (bucket_id <> 'discrepancy-evidence')
WITH CHECK (bucket_id <> 'discrepancy-evidence');
DROP POLICY IF EXISTS discrepancy_evidence_storage_delete_guard ON storage.objects;
CREATE POLICY discrepancy_evidence_storage_delete_guard ON storage.objects
AS RESTRICTIVE FOR DELETE TO authenticated
USING (bucket_id <> 'discrepancy-evidence' OR (
 owner_id=auth.uid()::text
 AND split_part(name,'/',1)=public.get_my_company_id()::text
 AND public.fn_has_manual_permission(ARRAY['money_flow']::text[])
 AND NOT EXISTS (SELECT 1 FROM public.discrepancy_evidence e WHERE e.storage_uri='storage://discrepancy-evidence/'||name)
));

DROP POLICY IF EXISTS discrepancy_evidence_storage_upload ON storage.objects;
CREATE POLICY discrepancy_evidence_storage_upload ON storage.objects FOR INSERT TO authenticated
WITH CHECK (bucket_id='discrepancy-evidence'
 AND name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.](pdf|jpg|jpeg|png)$'
 AND split_part(name,'/',1)=public.get_my_company_id()::text
 AND public.fn_has_manual_permission(ARRAY['money_flow']::text[])
 AND EXISTS (SELECT 1 FROM public.discrepancy_cases c WHERE c.id::text=split_part(name,'/',2) AND c.company_id=public.get_my_company_id()));
DROP POLICY IF EXISTS discrepancy_evidence_storage_read ON storage.objects;
CREATE POLICY discrepancy_evidence_storage_read ON storage.objects FOR SELECT TO authenticated
USING (
 bucket_id='discrepancy-evidence'
 AND name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.](pdf|jpg|jpeg|png)$'
 AND split_part(name,'/',1)=public.get_my_company_id()::text
 AND public.fn_has_manual_permission(ARRAY['money_flow']::text[])
 AND EXISTS (
   SELECT 1 FROM public.discrepancy_cases c
   WHERE c.id::text=split_part(name,'/',2) AND c.company_id=public.get_my_company_id()
 )
 AND (
   owner_id=auth.uid()::text
   OR EXISTS (
     SELECT 1 FROM public.discrepancy_evidence e
     WHERE e.storage_uri='storage://discrepancy-evidence/'||name
   )
 )
);
DROP POLICY IF EXISTS discrepancy_evidence_storage_cleanup ON storage.objects;
CREATE POLICY discrepancy_evidence_storage_cleanup ON storage.objects FOR DELETE TO authenticated
USING (bucket_id='discrepancy-evidence'
 AND owner_id=auth.uid()::text
 AND split_part(name,'/',1)=public.get_my_company_id()::text
 AND public.fn_has_manual_permission(ARRAY['money_flow']::text[])
 AND NOT EXISTS (SELECT 1 FROM public.discrepancy_evidence e
   WHERE e.storage_uri='storage://discrepancy-evidence/'||name));

CREATE OR REPLACE FUNCTION public.fn_guard_discrepancy_evidence_storage_insert()
RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,public,pg_temp
AS $guard$
BEGIN
 IF NEW.storage_uri IS NOT NULL AND (auth.jwt()->>'role') IS DISTINCT FROM 'service_role' THEN
  RAISE EXCEPTION 'File evidence must be finalized by the trusted verifier' USING ERRCODE='42501';
 END IF;
 IF NEW.storage_uri IS NULL AND NEW.evidence_type <> 'note' THEN
  RAISE EXCEPTION 'Non-note evidence requires verified private storage' USING ERRCODE='42501';
 END IF;
 RETURN NEW;
END;
$guard$;
DROP TRIGGER IF EXISTS trg_discrepancy_evidence_storage_insert ON public.discrepancy_evidence;
CREATE TRIGGER trg_discrepancy_evidence_storage_insert
 BEFORE INSERT ON public.discrepancy_evidence
 FOR EACH ROW EXECUTE FUNCTION public.fn_guard_discrepancy_evidence_storage_insert();
REVOKE ALL ON FUNCTION public.fn_guard_discrepancy_evidence_storage_insert() FROM PUBLIC,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION public.rpc_finalize_discrepancy_evidence(
 p_company_id uuid,p_case_id uuid,p_added_by uuid,p_storage_uri text,p_content_sha256 text,
 p_caption text,p_evidence_type text,p_file_name text,p_mime_type text,p_file_size_bytes bigint
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,extensions,public,pg_temp
AS $function$
DECLARE v_id uuid; v_existing public.discrepancy_evidence%rowtype; v_object_path text; v_object_owner text;
BEGIN
 IF (auth.jwt()->>'role') IS DISTINCT FROM 'service_role' OR p_company_id IS NULL OR p_case_id IS NULL OR p_added_by IS NULL THEN
  RAISE EXCEPTION 'Trusted evidence finalization required' USING ERRCODE='42501';
 END IF;
 IF p_storage_uri IS NULL
  OR p_storage_uri !~ ('^storage://discrepancy-evidence/'||p_company_id::text||'/'||p_case_id::text||'/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.](pdf|jpg|jpeg|png)$')
  OR p_content_sha256 !~ '^[0-9a-f]{64}$'
  OR p_caption IS NULL OR length(btrim(p_caption)) NOT BETWEEN 1 AND 1000
  OR p_evidence_type NOT IN ('document','image')
  OR p_file_name IS NULL OR length(p_file_name) NOT BETWEEN 1 AND 180 OR position('/' in p_file_name)>0 OR position(chr(92) in p_file_name)>0
  OR p_mime_type NOT IN ('application/pdf','image/jpeg','image/png')
  OR p_file_size_bytes NOT BETWEEN 1 AND 10485760 THEN
  RAISE EXCEPTION 'Invalid verified evidence metadata' USING ERRCODE='22023';
 END IF;
 IF NOT EXISTS (SELECT 1 FROM public.discrepancy_cases WHERE id=p_case_id AND company_id=p_company_id) THEN
  RAISE EXCEPTION 'Discrepancy case not found in tenant' USING ERRCODE='42501';
 END IF;
 v_object_path := substring(p_storage_uri from length('storage://discrepancy-evidence/')+1);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_storage_uri,0));
 SELECT o.owner_id INTO v_object_owner FROM storage.objects o
 WHERE o.bucket_id='discrepancy-evidence' AND o.name=v_object_path
 FOR UPDATE;
 IF NOT FOUND OR v_object_owner IS DISTINCT FROM p_added_by::text THEN
  RAISE EXCEPTION 'Uploaded object must exist and belong to the finalizing user' USING ERRCODE='42501';
 END IF;
 SELECT * INTO v_existing FROM public.discrepancy_evidence WHERE storage_uri=p_storage_uri;
 IF FOUND THEN
  IF v_existing.company_id=p_company_id AND v_existing.case_id=p_case_id AND v_existing.added_by=p_added_by
   AND v_existing.content_sha256=p_content_sha256 AND v_existing.file_size_bytes=p_file_size_bytes
   AND v_existing.evidence_type=p_evidence_type AND v_existing.file_name=p_file_name
   AND v_existing.mime_type=p_mime_type AND v_existing.caption=btrim(p_caption) THEN RETURN v_existing.id; END IF;
  RAISE EXCEPTION 'Evidence object already finalized with different metadata' USING ERRCODE='23505';
 END IF;
 INSERT INTO public.discrepancy_evidence(company_id,case_id,evidence_type,storage_uri,content_sha256,caption,added_by,file_name,mime_type,file_size_bytes)
 VALUES(p_company_id,p_case_id,p_evidence_type,p_storage_uri,p_content_sha256,btrim(p_caption),p_added_by,p_file_name,p_mime_type,p_file_size_bytes)
 RETURNING id INTO v_id;
 INSERT INTO public.discrepancy_case_events(company_id,case_id,event_type,actor_id,reason,payload)
 VALUES(p_company_id,p_case_id,'evidence_added',p_added_by,btrim(p_caption),
  jsonb_build_object('evidence_id',v_id,'evidence_type',p_evidence_type,'content_sha256',p_content_sha256,
   'file_name',p_file_name,'mime_type',p_mime_type,'file_size_bytes',p_file_size_bytes,'hash_verified_server_side',true));
 RETURN v_id;
END;
$function$;
REVOKE ALL ON FUNCTION public.rpc_finalize_discrepancy_evidence(uuid,uuid,uuid,text,text,text,text,text,text,bigint) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_finalize_discrepancy_evidence(uuid,uuid,uuid,text,text,text,text,text,text,bigint) TO service_role;
COMMIT;

 AND split_part(name,'/',1)=public.get_my_company_id()::text
 AND public.fn_has_manual_permission(ARRAY['money_flow']::text[])
 AND EXISTS (SELECT 1 FROM public.discrepancy_cases c WHERE c.id::text=split_part(name,'/',2) AND c.company_id=public.get_my_company_id())
 AND (owner_id=auth.uid()::text OR EXISTS (
   SELECT 1 FROM public.discrepancy_evidence e
   WHERE e.storage_uri='storage://discrepancy-evidence/'||name
 )));
DROP POLICY IF EXISTS discrepancy_evidence_storage_cleanup ON storage.objects;
CREATE POLICY discrepancy_evidence_storage_cleanup ON storage.objects FOR DELETE TO authenticated
USING (bucket_id='discrepancy-evidence'
 AND owner_id=auth.uid()::text
 AND split_part(name,'/',1)=public.get_my_company_id()::text
 AND public.fn_has_manual_permission(ARRAY['money_flow']::text[])
 AND NOT EXISTS (SELECT 1 FROM public.discrepancy_evidence e
   WHERE e.storage_uri='storage://discrepancy-evidence/'||name));

CREATE OR REPLACE FUNCTION public.fn_guard_discrepancy_evidence_storage_insert()
RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,public,pg_temp
AS $guard$
BEGIN
 IF NEW.storage_uri IS NOT NULL AND (auth.jwt()->>'role') IS DISTINCT FROM 'service_role' THEN
  RAISE EXCEPTION 'File evidence must be finalized by the trusted verifier' USING ERRCODE='42501';
 END IF;
 IF NEW.storage_uri IS NULL AND NEW.evidence_type <> 'note' THEN
  RAISE EXCEPTION 'Non-note evidence requires verified private storage' USING ERRCODE='42501';
 END IF;
 RETURN NEW;
END;
$guard$;
DROP TRIGGER IF EXISTS trg_discrepancy_evidence_storage_insert ON public.discrepancy_evidence;
CREATE TRIGGER trg_discrepancy_evidence_storage_insert
 BEFORE INSERT ON public.discrepancy_evidence
 FOR EACH ROW EXECUTE FUNCTION public.fn_guard_discrepancy_evidence_storage_insert();
REVOKE ALL ON FUNCTION public.fn_guard_discrepancy_evidence_storage_insert() FROM PUBLIC,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION public.rpc_finalize_discrepancy_evidence(
 p_company_id uuid,p_case_id uuid,p_added_by uuid,p_storage_uri text,p_content_sha256 text,
 p_caption text,p_evidence_type text,p_file_name text,p_mime_type text,p_file_size_bytes bigint
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,extensions,public,pg_temp
AS $function$
DECLARE v_id uuid; v_existing public.discrepancy_evidence%rowtype;
BEGIN
 IF (auth.jwt()->>'role') IS DISTINCT FROM 'service_role' OR p_company_id IS NULL OR p_case_id IS NULL OR p_added_by IS NULL THEN
  RAISE EXCEPTION 'Trusted evidence finalization required' USING ERRCODE='42501';
 END IF;
 IF p_storage_uri IS NULL
  OR p_storage_uri !~ ('^storage://discrepancy-evidence/'||p_company_id::text||'/'||p_case_id::text||'/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.](pdf|jpg|jpeg|png)$')
  OR p_content_sha256 !~ '^[0-9a-f]{64}$'
  OR p_caption IS NULL OR length(btrim(p_caption)) NOT BETWEEN 1 AND 1000
  OR p_evidence_type NOT IN ('document','image')
  OR p_file_name IS NULL OR length(p_file_name) NOT BETWEEN 1 AND 180 OR position('/' in p_file_name)>0 OR position(chr(92) in p_file_name)>0
  OR p_mime_type NOT IN ('application/pdf','image/jpeg','image/png')
  OR p_file_size_bytes NOT BETWEEN 1 AND 10485760 THEN
  RAISE EXCEPTION 'Invalid verified evidence metadata' USING ERRCODE='22023';
 END IF;
 IF NOT EXISTS (SELECT 1 FROM public.discrepancy_cases WHERE id=p_case_id AND company_id=p_company_id) THEN
  RAISE EXCEPTION 'Discrepancy case not found in tenant' USING ERRCODE='42501';
 END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(p_storage_uri,0));
 SELECT * INTO v_existing FROM public.discrepancy_evidence WHERE storage_uri=p_storage_uri;
 IF FOUND THEN
  IF v_existing.company_id=p_company_id AND v_existing.case_id=p_case_id AND v_existing.added_by=p_added_by
   AND v_existing.content_sha256=p_content_sha256 AND v_existing.file_size_bytes=p_file_size_bytes
   AND v_existing.evidence_type=p_evidence_type AND v_existing.file_name=p_file_name
   AND v_existing.mime_type=p_mime_type AND v_existing.caption=btrim(p_caption) THEN RETURN v_existing.id; END IF;
  RAISE EXCEPTION 'Evidence object already finalized with different metadata' USING ERRCODE='23505';
 END IF;
 INSERT INTO public.discrepancy_evidence(company_id,case_id,evidence_type,storage_uri,content_sha256,caption,added_by,file_name,mime_type,file_size_bytes)
 VALUES(p_company_id,p_case_id,p_evidence_type,p_storage_uri,p_content_sha256,btrim(p_caption),p_added_by,p_file_name,p_mime_type,p_file_size_bytes)
 RETURNING id INTO v_id;
 INSERT INTO public.discrepancy_case_events(company_id,case_id,event_type,actor_id,reason,payload)
 VALUES(p_company_id,p_case_id,'evidence_added',p_added_by,btrim(p_caption),
  jsonb_build_object('evidence_id',v_id,'evidence_type',p_evidence_type,'content_sha256',p_content_sha256,
   'file_name',p_file_name,'mime_type',p_mime_type,'file_size_bytes',p_file_size_bytes,'hash_verified_server_side',true));
 RETURN v_id;
END;
$function$;
REVOKE ALL ON FUNCTION public.rpc_finalize_discrepancy_evidence(uuid,uuid,uuid,text,text,text,text,text,text,bigint) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_finalize_discrepancy_evidence(uuid,uuid,uuid,text,text,text,text,text,text,bigint) TO service_role;
COMMIT;
