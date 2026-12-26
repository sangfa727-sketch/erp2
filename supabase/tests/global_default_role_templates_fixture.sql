\set ON_ERROR_STOP on
create extension if not exists "uuid-ossp";
create table public.roles (
  id uuid primary key default uuid_generate_v4(),
  company_id uuid,
  name text not null,
  permissions jsonb default '[]'::jsonb,
  created_at timestamptz default now()
);

-- Existing global Sales template must be preserved.
insert into public.roles (company_id, name, permissions)
values (null, 'Sales', '["pos","customers","reports"]'::jsonb);

-- Existing tenant-owned templates must remain untouched and tenant-scoped.
insert into public.roles (company_id, name, permissions)
values
  ('11111111-1111-4111-8111-111111111111', 'Accountant', '["legacy-company-permission"]'::jsonb),
  ('11111111-1111-4111-8111-111111111111', 'Cashier', '["legacy-cashier-permission"]'::jsonb);
