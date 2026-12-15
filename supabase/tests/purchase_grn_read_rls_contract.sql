-- Verify Purchase-only staff can read tenant-scoped GRN details for PO
-- receiving breakdown, without gaining GRN write permission or cross-tenant reads.

create schema if not exists auth;
create or replace function public.get_my_company_id()
returns uuid language sql stable
as $fn$ select nullif(current_setting('test.company_id', true), '')::uuid $fn$;

create or replace function public.fn_has_manual_permission(p_required_permissions text[])
returns boolean language sql stable
as $fn$
  select exists (
    select 1
    from unnest(p_required_permissions) required_permission
    where required_permission = any(
      string_to_array(coalesce(current_setting('test.permissions', true), ''), ',')
    )
  )
$fn$;

create table public.grn (
  id uuid primary key,
  company_id uuid not null
);
create table public.grn_items (
  id uuid primary key,
  grn_id uuid not null references public.grn(id),
  qty_good numeric not null,
  qty_damaged numeric not null
);
alter table public.grn enable row level security;
alter table public.grn_items enable row level security;
grant select on public.grn, public.grn_items to authenticated;
grant insert, update, delete on public.grn, public.grn_items to authenticated;

create policy grn_select on public.grn
for select to authenticated
using (
  company_id = public.get_my_company_id()
  and public.fn_has_manual_permission(array['grn'])
);
create policy grn_items_select on public.grn_items
for select to authenticated
using (
  public.fn_has_manual_permission(array['grn'])
  and exists (
    select 1 from public.grn g
    where g.id = grn_items.grn_id
      and g.company_id = public.get_my_company_id()
  )
);
create policy grn_insert on public.grn
for insert to authenticated
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['grn']));
create policy grn_items_insert on public.grn_items
for insert to authenticated
with check (public.fn_has_manual_permission(array['grn']) and exists (
  select 1 from public.grn g where g.id=grn_items.grn_id and g.company_id=public.get_my_company_id()
));
create policy grn_update on public.grn
for update to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['grn']))
with check (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['grn']));
create policy grn_items_update on public.grn_items
for update to authenticated
using (public.fn_has_manual_permission(array['grn']) and exists (
  select 1 from public.grn g where g.id=grn_items.grn_id and g.company_id=public.get_my_company_id()
))
with check (public.fn_has_manual_permission(array['grn']) and exists (
  select 1 from public.grn g where g.id=grn_items.grn_id and g.company_id=public.get_my_company_id()
));
create policy grn_delete on public.grn
for delete to authenticated
using (company_id = public.get_my_company_id() and public.fn_has_manual_permission(array['grn']));
create policy grn_items_delete on public.grn_items
for delete to authenticated
using (public.fn_has_manual_permission(array['grn']) and exists (
  select 1 from public.grn g where g.id=grn_items.grn_id and g.company_id=public.get_my_company_id()
));

insert into public.grn(id,company_id) values
('10000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'),
('10000000-0000-4000-8000-000000000002','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb');
insert into public.grn_items(id,grn_id,qty_good,qty_damaged) values
('20000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001',2,5),
('20000000-0000-4000-8000-000000000002','10000000-0000-4000-8000-000000000002',4,1);

\ir ../migrations/20261216190000_allow_purchase_read_of_grn_receipts.sql

set role authenticated;
select set_config('test.company_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false);
select set_config('test.permissions','purchases',false);

do $purchase_read$
declare
  v_rows integer;
begin
  if (select count(*) from public.grn) <> 1
     or (select count(*) from public.grn_items) <> 1
     or (select sum(qty_good + qty_damaged) from public.grn_items) <> 7 then
    raise exception 'RBAC: Purchase-only staff cannot read the active tenant GRN receipt detail';
  end if;
  if exists (
    select 1 from public.grn
    where company_id <> public.get_my_company_id()
  ) then
    raise exception 'TENANT: Purchase-only staff read another company GRN';
  end if;
  begin
    insert into public.grn(id,company_id)
    values ('10000000-0000-4000-8000-000000000003',public.get_my_company_id());
    raise exception 'RBAC: Purchase-only staff inserted a GRN header';
  exception when insufficient_privilege then
    null;
  end;
  update public.grn_items set qty_good=99
  where id='20000000-0000-4000-8000-000000000001';
  get diagnostics v_rows = row_count;
  if v_rows <> 0 then
    raise exception 'RBAC: Purchase-only staff updated GRN receipt detail';
  end if;

  delete from public.grn_items
  where id='20000000-0000-4000-8000-000000000001';
  get diagnostics v_rows = row_count;
  if v_rows <> 0 then
    raise exception 'RBAC: Purchase-only staff deleted GRN receipt detail';
  end if;
end;
$purchase_read$;

reset role;
