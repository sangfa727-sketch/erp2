-- Seed shared, read-only staff role templates for every company.
-- Company-owned roles remain tenant-scoped; no cross-tenant RLS access is added.
begin;

insert into public.roles (company_id, name, permissions)
select null, seed.name, seed.permissions
from (
  values
    ('Accountant', '["dashboard","purchases","expenses","reports","customers","suppliers"]'::jsonb),
    ('Cashier', '["dashboard","pos","customers"]'::jsonb),
    ('Stock', '["dashboard","products","inventory","grn","shipments"]'::jsonb)
) as seed(name, permissions)
where not exists (
  select 1
  from public.roles existing
  where existing.company_id is null
    and lower(btrim(existing.name)) = lower(seed.name)
);

commit;
