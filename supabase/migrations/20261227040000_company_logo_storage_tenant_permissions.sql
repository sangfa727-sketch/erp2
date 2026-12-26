-- Restrict company logo writes to the authenticated user's active tenant.
-- Public reads remain enabled because company logos are displayed before login.
begin;

do $migration$
begin
  if not exists (select 1 from storage.buckets where id = 'company-logos') then
    raise exception 'Required company-logos Storage bucket is missing';
  end if;
  if to_regprocedure('public.current_company_id()') is null then
    raise exception 'Required public.current_company_id() helper is missing';
  end if;
end;
$migration$;

-- Enforce the same image constraints on the server; browser validation is UX only.
update storage.buckets
set file_size_limit = 5242880,
    allowed_mime_types = array['image/png', 'image/jpeg', 'image/webp']::text[]
where id = 'company-logos';

drop policy if exists "allow company logo upload" on storage.objects;
create policy "company logo upload active tenant"
on storage.objects
for insert
to authenticated
with check (
  bucket_id = 'company-logos'
  and auth.uid() is not null
  and public.current_company_id() is not null
  and public.fn_has_manual_permission(ARRAY['settings']::text[])
  and name like (public.current_company_id()::text || '.%')
);

drop policy if exists "allow company logo update" on storage.objects;
create policy "company logo update active tenant"
on storage.objects
for update
to authenticated
using (
  bucket_id = 'company-logos'
  and auth.uid() is not null
  and public.current_company_id() is not null
  and public.fn_has_manual_permission(ARRAY['settings']::text[])
  and name like (public.current_company_id()::text || '.%')
)
with check (
  bucket_id = 'company-logos'
  and auth.uid() is not null
  and public.current_company_id() is not null
  and public.fn_has_manual_permission(ARRAY['settings']::text[])
  and name like (public.current_company_id()::text || '.%')
);

drop policy if exists "company logo delete active tenant" on storage.objects;
create policy "company logo delete active tenant"
on storage.objects
for delete
to authenticated
using (
  bucket_id = 'company-logos'
  and auth.uid() is not null
  and public.current_company_id() is not null
  and public.fn_has_manual_permission(ARRAY['settings']::text[])
  and name like (public.current_company_id()::text || '.%')
);

commit;
