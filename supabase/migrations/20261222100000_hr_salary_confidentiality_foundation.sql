-- HR Phase 1: isolate salary data from the employee directory.
-- Salary access requires BOTH employee-directory and HR Salary permissions.
begin;

create unique index if not exists employees_company_id_id_uidx
  on public.employees(company_id, id);

create table public.employee_salary_profiles (
  company_id uuid not null references public.companies(id) on delete cascade,
  employee_id uuid not null,
  base_salary numeric not null default 0,
  effective_from date not null default current_date,
  change_reason text,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  constraint employee_salary_profiles_pkey primary key (employee_id),
  constraint employee_salary_profiles_company_employee_fkey
    foreign key (company_id, employee_id)
    references public.employees(company_id, id) on delete cascade,
  constraint employee_salary_profiles_amount_check
    check (
      base_salary >= 0
      and base_salary::text not in ('NaN', 'Infinity', '-Infinity')
    ),
  constraint employee_salary_profiles_reason_check
    check (change_reason is null or length(change_reason) <= 500)
);

create table public.employee_salary_history (
  id bigint generated always as identity primary key,
  company_id uuid not null references public.companies(id) on delete cascade,
  employee_id uuid not null,
  employee_name text not null,
  base_salary numeric not null,
  effective_from date not null,
  change_reason text,
  changed_by uuid,
  created_at timestamptz not null default clock_timestamp(),
  constraint employee_salary_history_amount_check
    check (
      base_salary >= 0
      and base_salary::text not in ('NaN', 'Infinity', '-Infinity')
    )
);

alter table public.employee_salary_profiles enable row level security;
alter table public.employee_salary_history enable row level security;

drop policy if exists employee_salary_profiles_select on public.employee_salary_profiles;
create policy employee_salary_profiles_select on public.employee_salary_profiles
for select to authenticated
using (
  company_id = public.get_my_company_id()
  and (public.fn_has_manual_permission(array['employees']::text[]) and public.fn_has_manual_permission(array['hr_salary']::text[]))
  and exists (
    select 1 from public.employees e
    where e.id = employee_salary_profiles.employee_id
      and e.company_id = employee_salary_profiles.company_id
  )
);

drop policy if exists employee_salary_profiles_insert on public.employee_salary_profiles;
create policy employee_salary_profiles_insert on public.employee_salary_profiles
for insert to authenticated
with check (
  company_id = public.get_my_company_id()
  and (public.fn_has_manual_permission(array['employees']::text[]) and public.fn_has_manual_permission(array['hr_salary']::text[]))
  and exists (
    select 1 from public.employees e
    where e.id = employee_salary_profiles.employee_id
      and e.company_id = employee_salary_profiles.company_id
  )
);

drop policy if exists employee_salary_profiles_update on public.employee_salary_profiles;
create policy employee_salary_profiles_update on public.employee_salary_profiles
for update to authenticated
using (
  company_id = public.get_my_company_id()
  and (public.fn_has_manual_permission(array['employees']::text[]) and public.fn_has_manual_permission(array['hr_salary']::text[]))
)
with check (
  company_id = public.get_my_company_id()
  and (public.fn_has_manual_permission(array['employees']::text[]) and public.fn_has_manual_permission(array['hr_salary']::text[]))
  and exists (
    select 1 from public.employees e
    where e.id = employee_salary_profiles.employee_id
      and e.company_id = employee_salary_profiles.company_id
  )
);

drop policy if exists employee_salary_history_select on public.employee_salary_history;
create policy employee_salary_history_select on public.employee_salary_history
for select to authenticated
using (
  company_id = public.get_my_company_id()
  and (public.fn_has_manual_permission(array['employees']::text[]) and public.fn_has_manual_permission(array['hr_salary']::text[]))
);

revoke all on public.employee_salary_profiles, public.employee_salary_history from public, anon, authenticated;
grant select on public.employee_salary_profiles to authenticated;
grant insert (company_id, employee_id, base_salary, effective_from, change_reason)
  on public.employee_salary_profiles to authenticated;
grant update (base_salary, effective_from, change_reason)
  on public.employee_salary_profiles to authenticated;
grant select on public.employee_salary_history to authenticated;
revoke all on sequence public.employee_salary_history_id_seq from public, anon, authenticated;

-- History is append-only for API callers. This narrowly scoped trigger is the
-- only authenticated write path into the history table.
create or replace function public.fn_log_employee_salary_history()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_employee_name text;
begin
  if tg_op = 'UPDATE'
     and (new.company_id is distinct from old.company_id or new.employee_id is distinct from old.employee_id) then
    raise exception 'Employee salary ownership keys are immutable' using errcode = '42501';
  end if;

  if tg_op = 'UPDATE'
     and new.base_salary is not distinct from old.base_salary
     and new.effective_from is not distinct from old.effective_from
     and new.change_reason is not distinct from old.change_reason then
    new.updated_at := clock_timestamp();
    return new;
  end if;

  select e.full_name into v_employee_name
  from public.employees e
  where e.id = new.employee_id
    and e.company_id = new.company_id;

  if v_employee_name is null then
    raise exception 'Employee salary record has no matching employee'
      using errcode = '23503';
  end if;

  insert into public.employee_salary_history (
    company_id, employee_id, employee_name, base_salary,
    effective_from, change_reason, changed_by
  ) values (
    new.company_id, new.employee_id, v_employee_name, new.base_salary,
    new.effective_from, new.change_reason, auth.uid()
  );

  new.updated_at := clock_timestamp();
  return new;
end;
$function$;

revoke all on function public.fn_log_employee_salary_history() from public, anon, authenticated;

drop trigger if exists trg_employee_salary_history on public.employee_salary_profiles;
create trigger trg_employee_salary_history
before insert or update on public.employee_salary_profiles
for each row execute function public.fn_log_employee_salary_history();

-- Employee-linked expense entries are salary/bonus disbursements. Enforce HR
-- Salary permission at the database boundary even when callers invoke the
-- generic expense RPC directly instead of the Employees UI.
create or replace function public.fn_guard_employee_salary_expense()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
begin
  if lower(coalesce(new.ref_type, '')) = 'employee' then
    if not public.fn_has_manual_permission(array['employees']::text[])
       or not public.fn_has_manual_permission(array['hr_salary']::text[]) then
      raise exception 'HR Salary permission is required for employee-linked expenses'
        using errcode = '42501';
    end if;

    if new.ref_id is null or not exists (
      select 1
      from public.employees e
      where e.id = new.ref_id
        and e.company_id = new.company_id
    ) then
      raise exception 'Employee-linked expense must reference an employee in the same company'
        using errcode = '23503';
    end if;
  end if;

  return new;
end;
$function$;

revoke all on function public.fn_guard_employee_salary_expense() from public, anon, authenticated;

drop trigger if exists trg_guard_employee_salary_expense on public.expenses;
create trigger trg_guard_employee_salary_expense
before insert or update of company_id, ref_type, ref_id on public.expenses
for each row execute function public.fn_guard_employee_salary_expense();

-- Preserve existing salary values before removing the sensitive directory column.
insert into public.employee_salary_profiles (
  company_id, employee_id, base_salary, effective_from, change_reason
)
select
  e.company_id,
  e.id,
  coalesce(e.base_salary, 0),
  coalesce(e.join_date, current_date),
  'Migrated from employees.base_salary'
from public.employees e
where e.company_id is not null
on conflict (employee_id) do nothing;

-- Remove broad table-level grants and re-grant only the safe directory columns.
-- Salary is now available exclusively through the HR Salary protected table.
revoke all on table public.employees from public, anon, authenticated;
grant select (
  id, company_id, full_name, position, phone, join_date, notes, is_active, created_at
) on public.employees to authenticated;
grant insert (
  company_id, full_name, position, phone, join_date, notes, is_active
) on public.employees to authenticated;
grant update (
  full_name, position, phone, join_date, notes, is_active
) on public.employees to authenticated;
grant delete on public.employees to authenticated;

alter table public.employees drop column base_salary;

commit;
