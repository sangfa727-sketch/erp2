-- Require both Customer and Supplier capabilities for shared Both-contact writes.
-- Shared contacts remain readable through their existing module-scoped SELECT policy.
begin;

drop policy if exists contacts_insert on public.contacts;
create policy contacts_insert on public.contacts
for insert to authenticated
with check (
  company_id = public.get_my_company_id()
  and (
    (
      lower(coalesce(contact_type, '')) = 'customer'
      and public.fn_has_manual_permission(array['customers','ar']::text[])
    )
    or (
      lower(coalesce(contact_type, '')) = 'supplier'
      and public.fn_has_manual_permission(array['suppliers','ap','damaged_stock']::text[])
    )
    or (
      lower(coalesce(contact_type, '')) = 'both'
      and public.fn_has_manual_permission(array['customers']::text[])
      and public.fn_has_manual_permission(array['suppliers']::text[])
    )
  )
);

drop policy if exists contacts_update on public.contacts;
create policy contacts_update on public.contacts
for update to authenticated
using (
  company_id = public.get_my_company_id()
  and (
    (
      lower(coalesce(contact_type, '')) = 'customer'
      and public.fn_has_manual_permission(array['customers','ar']::text[])
    )
    or (
      lower(coalesce(contact_type, '')) = 'supplier'
      and public.fn_has_manual_permission(array['suppliers','ap','damaged_stock']::text[])
    )
    or (
      lower(coalesce(contact_type, '')) = 'both'
      and public.fn_has_manual_permission(array['customers']::text[])
      and public.fn_has_manual_permission(array['suppliers']::text[])
    )
  )
)
with check (
  company_id = public.get_my_company_id()
  and (
    (
      lower(coalesce(contact_type, '')) = 'customer'
      and public.fn_has_manual_permission(array['customers','ar']::text[])
    )
    or (
      lower(coalesce(contact_type, '')) = 'supplier'
      and public.fn_has_manual_permission(array['suppliers','ap','damaged_stock']::text[])
    )
    or (
      lower(coalesce(contact_type, '')) = 'both'
      and public.fn_has_manual_permission(array['customers']::text[])
      and public.fn_has_manual_permission(array['suppliers']::text[])
    )
  )
);

drop policy if exists contacts_delete on public.contacts;
create policy contacts_delete on public.contacts
for delete to authenticated
using (
  company_id = public.get_my_company_id()
  and (
    (
      lower(coalesce(contact_type, '')) = 'customer'
      and public.fn_has_manual_permission(array['customers']::text[])
    )
    or (
      lower(coalesce(contact_type, '')) = 'supplier'
      and public.fn_has_manual_permission(array['suppliers']::text[])
    )
    or (
      lower(coalesce(contact_type, '')) = 'both'
      and public.fn_has_manual_permission(array['customers']::text[])
      and public.fn_has_manual_permission(array['suppliers']::text[])
    )
  )
);

commit;
