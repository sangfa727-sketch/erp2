-- Central database-level ledger insert and reversal integrity guard.
-- This intentionally does not impose a generic entry_group balance rule:
-- current production data includes legacy split groups whose source workflow
-- has not yet been established. New reversal groups are validated exactly.

create table if not exists public.ledger_reversal_claims (company_id uuid not null references public.companies(id) on delete cascade, original_entry_group_id uuid not null, reversal_entry_group_id uuid, created_at timestamptz not null default now(), primary key(company_id, original_entry_group_id), unique(company_id,reversal_entry_group_id));
alter table public.ledger_reversal_claims enable row level security;
revoke all on table public.ledger_reversal_claims from public, anon, authenticated, service_role;

create or replace function public.fn_guard_ledger_insert_integrity()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_account_type text;
  v_global_account_type text;
  v_is_active boolean;
  v_claimed_reversal_group uuid;
begin
  if new.company_id is null
     or new.account_code is null
     or new.entry_group_id is null
     or new.debit is null
     or new.credit is null then
    raise exception 'Ledger entry requires company, account, entry group, debit and credit'
      using errcode = '23502';
  end if;

  if new.debit < 0 or new.credit < 0
     or new.debit::text in ('NaN', 'Infinity', '-Infinity')
     or new.credit::text in ('NaN', 'Infinity', '-Infinity')
     or (new.debit = 0 and new.credit = 0)
     or (new.debit > 0 and new.credit > 0) then
    raise exception 'Ledger entry must contain one positive finite debit or credit amount'
      using errcode = '23514';
  end if;

  -- Lock the tenant parent before claim/COA rows. This follows the FK
  -- cascade order and avoids a company-delete versus posting lock inversion.
  perform 1
  from public.companies c
  where c.id = new.company_id
  for key share;

  if not found then
    raise exception 'Ledger company does not exist'
      using errcode = '23503';
  end if;

  if new.reversal_of_entry_group_id is null then
    insert into public.ledger_reversal_claims(
      company_id, original_entry_group_id
    ) values (new.company_id, new.entry_group_id)
    on conflict (company_id, original_entry_group_id) do nothing;

    select c.reversal_entry_group_id into v_claimed_reversal_group
    from public.ledger_reversal_claims c
    where c.company_id = new.company_id
      and c.original_entry_group_id = new.entry_group_id
    for update;

    if v_claimed_reversal_group is not null then
      raise exception 'A reversed original ledger group cannot receive additional rows'
        using errcode = '23505';
    end if;
    if exists (
      select 1 from public.ledger existing
      where existing.company_id = new.company_id
        and existing.entry_group_id = new.entry_group_id
        and existing.reversal_of_entry_group_id is not null
    ) then
      raise exception 'A reversal entry group cannot receive normal ledger rows'
        using errcode = '23505';
    end if;
    select c.account_type, c.is_active
      into v_company_account_type, v_is_active
    from public.company_chart_of_accounts c
    where c.company_id = new.company_id
      and c.code = new.account_code
    for share;

    if not found then
      raise exception 'Ledger account is not mapped to the entry company'
        using errcode = '23503';
    end if;

    if new.reversal_reason is not null then
      raise exception 'A non-reversal ledger entry cannot contain a reversal reason'
        using errcode = '23514';
    end if;
    if not v_is_active then
      raise exception 'Inactive company ledger accounts cannot receive new postings'
        using errcode = '23514';
    end if;

    select g.account_type into v_global_account_type
    from public.chart_of_accounts g
    where g.code = new.account_code
    for share;

    if found and v_company_account_type is distinct from v_global_account_type then
      raise exception 'Company ledger account type does not match the global account definition'
        using errcode = '23514';
    end if;
    return new;
  end if;

  if new.reversal_of_entry_group_id = new.entry_group_id
     or nullif(btrim(new.reversal_reason), '') is null then
    raise exception 'Reversal entry requires a distinct reversal group and a reason'
      using errcode = '23514';
  end if;

  if exists (
    select 1 from public.ledger existing
    where existing.company_id = new.company_id
      and existing.entry_group_id = new.entry_group_id
      and (existing.reversal_of_entry_group_id is distinct from new.reversal_of_entry_group_id
           or existing.reversal_reason is distinct from new.reversal_reason)
  ) then
    raise exception 'Ledger entry group cannot mix normal rows or different reversal targets'
      using errcode = '23514';
  end if;

  if not exists (
    select 1
    from public.ledger o
    where o.company_id = new.company_id
      and o.entry_group_id = new.reversal_of_entry_group_id
      and o.reversal_of_entry_group_id is null
  ) then
    raise exception 'Original ledger group for reversal does not exist'
      using errcode = '23503';
  end if;

  if exists (
    select 1 from public.ledger mixed
    where mixed.company_id = new.company_id
      and mixed.entry_group_id = new.reversal_of_entry_group_id
      and mixed.reversal_of_entry_group_id is not null
  ) then
    raise exception 'A reversal group cannot itself be used as an original journal'
      using errcode = '23514';
  end if;

  insert into public.ledger_reversal_claims(
    company_id, original_entry_group_id, reversal_entry_group_id
  ) values (
    new.company_id, new.reversal_of_entry_group_id, new.entry_group_id
  ) on conflict (company_id, original_entry_group_id) do nothing;

  select c.reversal_entry_group_id into v_claimed_reversal_group
  from public.ledger_reversal_claims c
  where c.company_id = new.company_id
    and c.original_entry_group_id = new.reversal_of_entry_group_id
  for update;

  if v_claimed_reversal_group is not null
     and v_claimed_reversal_group <> new.entry_group_id then
    raise exception 'Original ledger group has already been claimed by another reversal'
      using errcode = '23505';
  end if;

  if v_claimed_reversal_group is null then
    update public.ledger_reversal_claims
    set reversal_entry_group_id = new.entry_group_id
    where company_id = new.company_id
      and original_entry_group_id = new.reversal_of_entry_group_id
      and reversal_entry_group_id is null;
  end if;

  -- Historical reversals remain valid even if the account was deactivated
  -- after its original posting. The composite company/account FK still applies.
  return new;
end;
$function$;

create or replace function public.fn_validate_ledger_reversal_group()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_original_rows bigint;
  v_reversal_rows bigint;
  v_target_count bigint;
  v_reason_count bigint;
begin
  if new.reversal_of_entry_group_id is null then
    return null;
  end if;

  select count(*) into v_original_rows
  from public.ledger o
  where o.company_id = new.company_id
    and o.entry_group_id = new.reversal_of_entry_group_id
    and o.reversal_of_entry_group_id is null;

  select count(*),
         count(distinct r.reversal_of_entry_group_id),
         count(distinct r.reversal_reason)
    into v_reversal_rows, v_target_count, v_reason_count
  from public.ledger r
  where r.company_id = new.company_id
    and r.entry_group_id = new.entry_group_id;

  if v_original_rows = 0
     or v_reversal_rows = 0
     or v_original_rows <> v_reversal_rows
     or v_target_count <> 1
     or v_reason_count <> 1
     or exists (
       select 1
       from public.ledger r
       where r.company_id = new.company_id
         and r.entry_group_id = new.entry_group_id
         and (r.reversal_of_entry_group_id is distinct from new.reversal_of_entry_group_id
              or nullif(btrim(r.reversal_reason), '') is null)
     ) then
    raise exception 'Reversal group is incomplete or contains inconsistent reversal metadata'
      using errcode = '23514';
  end if;

  if not exists (
    select 1 from public.ledger_reversal_claims c
    where c.company_id = new.company_id
      and c.original_entry_group_id = new.reversal_of_entry_group_id
      and c.reversal_entry_group_id = new.entry_group_id
  ) then
    raise exception 'Reversal group does not own the unique original-group claim'
      using errcode = '23505';
  end if;

  if exists (
    select 1
    from public.ledger r
    where r.company_id = new.company_id
      and r.reversal_of_entry_group_id = new.reversal_of_entry_group_id
      and r.entry_group_id <> new.entry_group_id
  ) then
    raise exception 'Original ledger group has multiple reversal groups'
      using errcode = '23505';
  end if;

  -- EXCEPT ALL performs duplicate-aware multiset comparison. Description,
  -- ref_id and bank_account_id are deliberately excluded because source
  -- workflows may legitimately change those dimensions during reversal.
  if exists (
    (select o.account_code, o.credit as debit, o.debit as credit
     from public.ledger o
     where o.company_id = new.company_id
       and o.entry_group_id = new.reversal_of_entry_group_id
       and o.reversal_of_entry_group_id is null
     except all
     select r.account_code, r.debit, r.credit
     from public.ledger r
     where r.company_id = new.company_id
       and r.entry_group_id = new.entry_group_id)
  ) or exists (
    (select r.account_code, r.debit, r.credit
     from public.ledger r
     where r.company_id = new.company_id
       and r.entry_group_id = new.entry_group_id
     except all
     select o.account_code, o.credit, o.debit
     from public.ledger o
     where o.company_id = new.company_id
       and o.entry_group_id = new.reversal_of_entry_group_id
       and o.reversal_of_entry_group_id is null)
  ) then
    raise exception 'Reversal rows do not exactly mirror the original account and swapped debit/credit amounts'
      using errcode = '23514';
  end if;

  return null;
end;
$function$;

create or replace function public.fn_guard_grn_ledger_reversal_before_delete()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_original_rows bigint;
  v_reversal_rows bigint;
  v_reversal_groups bigint;
begin
  if old.ledger_entry_group_id is null then
    if exists (
      select 1 from public.ledger l
      where l.company_id = old.company_id
        and l.ref_id = old.id
    ) then
      raise exception 'GRN has ledger rows but no recorded ledger entry group; deletion is blocked'
        using errcode = '23514';
    end if;
    return old;
  end if;

  select count(*) into v_original_rows
  from public.ledger l
  where l.company_id = old.company_id
    and l.entry_group_id = old.ledger_entry_group_id
    and l.ref_id = old.id
    and l.reversal_of_entry_group_id is null;

  select count(*), count(distinct l.entry_group_id)
    into v_reversal_rows, v_reversal_groups
  from public.ledger l
  where l.company_id = old.company_id
    and l.reversal_of_entry_group_id = old.ledger_entry_group_id
    and l.ref_id = old.id;

  if v_original_rows = 0
     or v_reversal_rows <> v_original_rows
     or v_reversal_groups <> 1 then
    raise exception 'GRN cannot be deleted until its complete ledger journal has been reversed'
      using errcode = '23514';
  end if;

  return old;
end;
$function$;

do $preflight$
begin
  if exists (
    select 1 from public.ledger
    where reversal_of_entry_group_id is not null
    group by company_id, reversal_of_entry_group_id
    having count(distinct entry_group_id) <> 1
  ) then
    raise exception 'Existing ledger history contains multiple reversal groups for one original group';
  end if;

  if exists (
    select 1 from public.ledger
    group by company_id, entry_group_id
    having bool_or(reversal_of_entry_group_id is null)
       and bool_or(reversal_of_entry_group_id is not null)
  ) then
    raise exception 'Existing ledger history contains mixed normal and reversal rows in one entry group';
  end if;
end;
$preflight$;

do $reversal_history_preflight$
declare
  v_group record;
  v_original_rows bigint;
  v_reversal_rows bigint;
begin
  for v_group in
    select company_id, reversal_of_entry_group_id as original_group_id,
           entry_group_id as reversal_group_id
    from public.ledger
    where reversal_of_entry_group_id is not null
    group by company_id, reversal_of_entry_group_id, entry_group_id
  loop
    select count(*) into v_original_rows
    from public.ledger o
    where o.company_id = v_group.company_id
      and o.entry_group_id = v_group.original_group_id
      and o.reversal_of_entry_group_id is null;

    select count(*) into v_reversal_rows
    from public.ledger r
    where r.company_id = v_group.company_id
      and r.entry_group_id = v_group.reversal_group_id
      and r.reversal_of_entry_group_id = v_group.original_group_id
      and nullif(btrim(r.reversal_reason), '') is not null;

    if v_original_rows = 0 or v_original_rows <> v_reversal_rows
       or v_reversal_rows <> (
         select count(*) from public.ledger r
         where r.company_id = v_group.company_id
           and r.entry_group_id = v_group.reversal_group_id
       )
       or (select count(distinct r.reversal_reason)
           from public.ledger r
           where r.company_id = v_group.company_id
             and r.entry_group_id = v_group.reversal_group_id) <> 1
       or exists (
         (select o.account_code, o.credit, o.debit
          from public.ledger o
          where o.company_id = v_group.company_id
            and o.entry_group_id = v_group.original_group_id
            and o.reversal_of_entry_group_id is null
          except all
          select r.account_code, r.debit, r.credit
          from public.ledger r
          where r.company_id = v_group.company_id
            and r.entry_group_id = v_group.reversal_group_id
            and r.reversal_of_entry_group_id = v_group.original_group_id)
       )
       or exists (
         (select r.account_code, r.debit, r.credit
          from public.ledger r
          where r.company_id = v_group.company_id
            and r.entry_group_id = v_group.reversal_group_id
            and r.reversal_of_entry_group_id = v_group.original_group_id
          except all
          select o.account_code, o.credit, o.debit
          from public.ledger o
          where o.company_id = v_group.company_id
            and o.entry_group_id = v_group.original_group_id
            and o.reversal_of_entry_group_id is null)
       ) then
      raise exception 'Existing ledger reversal history failed exact row-count or swapped-amount preflight';
    end if;
  end loop;
end;
$reversal_history_preflight$;

insert into public.ledger_reversal_claims(
  company_id, original_entry_group_id, reversal_entry_group_id
)
select o.company_id, o.entry_group_id, r.entry_group_id
from (
  select distinct company_id, entry_group_id
  from public.ledger
  where reversal_of_entry_group_id is null
) o
left join (
  select distinct company_id, reversal_of_entry_group_id, entry_group_id
  from public.ledger
  where reversal_of_entry_group_id is not null
) r
  on r.company_id = o.company_id
 and r.reversal_of_entry_group_id = o.entry_group_id
on conflict (company_id, original_entry_group_id) do nothing;

drop trigger if exists trg_guard_ledger_insert_integrity on public.ledger;
create trigger trg_guard_ledger_insert_integrity
before insert on public.ledger
for each row execute function public.fn_guard_ledger_insert_integrity();

drop trigger if exists trg_validate_ledger_reversal_group on public.ledger;
create constraint trigger trg_validate_ledger_reversal_group
after insert on public.ledger
deferrable initially deferred
for each row execute function public.fn_validate_ledger_reversal_group();

drop trigger if exists trg_guard_grn_ledger_reversal_before_delete on public.grn;
create trigger trg_guard_grn_ledger_reversal_before_delete
before delete on public.grn
for each row execute function public.fn_guard_grn_ledger_reversal_before_delete();

revoke all on function public.fn_guard_ledger_insert_integrity() from public, anon, authenticated, service_role;
revoke all on function public.fn_validate_ledger_reversal_group() from public, anon, authenticated, service_role;
revoke all on function public.fn_guard_grn_ledger_reversal_before_delete() from public, anon, authenticated, service_role;
