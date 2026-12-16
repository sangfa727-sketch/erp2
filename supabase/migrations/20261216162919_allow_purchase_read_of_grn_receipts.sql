-- Allow Purchase-module users to inspect the GRN receipt detail that backs
-- PO progress (received / sellable / damaged) without granting GRN write access.
-- Both parent and child reads remain bound to the active tenant.
--
-- Keep the existing GRN-module policies intact. PostgreSQL's permissive SELECT
-- policies combine with OR, so this adds a narrowly-scoped read path for
-- purchases permission while all INSERT/UPDATE/DELETE policies remain unchanged.

drop policy if exists grn_purchase_read on public.grn;
create policy grn_purchase_read on public.grn
for select to authenticated
using (
  company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['purchases'])
);

drop policy if exists grn_items_purchase_read on public.grn_items;
create policy grn_items_purchase_read on public.grn_items
for select to authenticated
using (
  public.fn_has_manual_permission(array['purchases'])
  and exists (
    select 1
    from public.grn g
    where g.id = grn_items.grn_id
      and g.company_id = public.get_my_company_id()
  )
);
