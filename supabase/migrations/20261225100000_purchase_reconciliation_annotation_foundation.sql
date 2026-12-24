-- Immutable, company-scoped historical Purchase reconciliation annotations.
-- This records evidence and independent review only; it never posts or edits accounting data.
begin;

do $preflight$
begin
  if to_regclass('public.companies') is null
     or to_regclass('public.profiles') is null
     or to_regclass('public.purchases') is null
     or to_regclass('public.ledger') is null
     or to_regclass('public.audit_events') is null
     or to_regprocedure('public.current_company_id()') is null
     or to_regprocedure('public.fn_has_manual_permission(text[])') is null
     or to_regprocedure('extensions.digest(bytea,text)') is null then
    raise exception 'Purchase reconciliation prerequisites are missing';
  end if;
end
$preflight$;

create table public.purchase_reconciliation_annotations (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null,
  source_purchase_id uuid not null,
  source_po_no text not null,
  case_key text not null check (length(btrim(case_key)) between 1 and 120),
  revision_no integer not null check (revision_no > 0),
  supersedes_annotation_id uuid,
  request_id uuid not null,
  payload_hash text not null check (payload_hash ~ '^[0-9a-f]{64},
  source_ledger_entry_ids uuid[] not null check (cardinality(source_ledger_entry_ids) > 0),
  source_ledger_group_ids uuid[] not null check (cardinality(source_ledger_group_ids) > 0),
  evidence jsonb not null check (case when jsonb_typeof(evidence) = 'array' then jsonb_array_length(evidence) > 0 else false end),
  accounting_net_effect_conclusion text not null
    check (accounting_net_effect_conclusion in ('reconciled','not_reconciled','unresolved')),
  source_group_linkage_conclusion text not null
    check (source_group_linkage_conclusion in ('verified','unresolved')),
  rationale text not null check (length(btrim(rationale)) between 1 and 4000),
  limitations text not null default '' check (length(limitations) <= 4000),
  preparer_profile_id uuid not null,
  preparer_auth_user_id uuid not null,
  prepared_at timestamptz not null default clock_timestamp(),
  schema_version integer not null default 1 check (schema_version = 1),
  constraint purchase_recon_annotation_case_revision_uq unique(company_id,case_key,revision_no),
  constraint purchase_recon_annotation_request_uq unique(company_id,request_id),
  constraint purchase_recon_annotation_supersedes_uq unique(company_id,supersedes_annotation_id),
  constraint purchase_recon_annotation_supersedes_fk
    foreign key(supersedes_annotation_id) references public.purchase_reconciliation_annotations(id)
    on delete restrict
);

create table public.purchase_reconciliation_reviews (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null,
  annotation_id uuid not null references public.purchase_reconciliation_annotations(id) on delete restrict,
  request_id uuid not null,
  payload_hash text not null check (payload_hash ~ '^[0-9a-f]{32}$'),
  reviewer_profile_id uuid not null,
  reviewer_auth_user_id uuid not null,
  accounting_net_effect_decision text not null check (accounting_net_effect_decision in ('approved','rejected')),
  source_group_linkage_decision text not null check (source_group_linkage_decision in ('approved','rejected')),
  review_note text not null check (length(btrim(review_note)) between 1 and 4000),
  reviewed_at timestamptz not null default clock_timestamp(),
  constraint purchase_recon_review_once_uq unique(company_id,annotation_id),
  constraint purchase_recon_review_request_uq unique(company_id,request_id)
);

create index purchase_recon_annotations_purchase_history_idx
  on public.purchase_reconciliation_annotations(company_id,source_purchase_id,revision_no desc);
create index purchase_recon_reviews_annotation_idx
  on public.purchase_reconciliation_reviews(company_id,annotation_id,reviewed_at desc);

alter table public.purchase_reconciliation_annotations enable row level security;
alter table public.purchase_reconciliation_reviews enable row level security;

revoke all on table public.purchase_reconciliation_annotations
  from public, anon, authenticated, service_role;
revoke all on table public.purchase_reconciliation_reviews
  from public, anon, authenticated, service_role;

create or replace function public.fn_reject_purchase_reconciliation_mutation()
returns trigger
language plpgsql
set search_path = pg_catalog, public, pg_temp
as $function$
begin
  raise exception 'Purchase reconciliation history is append-only'
    using errcode='55000';
end;
$function$;

create trigger trg_purchase_recon_annotations_immutable
before update or delete on public.purchase_reconciliation_annotations
for each row execute function public.fn_reject_purchase_reconciliation_mutation();

create trigger trg_purchase_recon_reviews_immutable
before update or delete on public.purchase_reconciliation_reviews
for each row execute function public.fn_reject_purchase_reconciliation_mutation();

revoke all on function public.fn_reject_purchase_reconciliation_mutation()
  from public, anon, authenticated, service_role;

create or replace function public.rpc_prepare_purchase_reconciliation_v1(
  p_case_key text,
  p_request_id uuid,
  p_purchase_id uuid,
  p_source_ledger_entry_ids uuid[],
  p_source_ledger_group_ids uuid[],
  p_evidence jsonb,
  p_accounting_net_effect_conclusion text,
  p_source_group_linkage_conclusion text,
  p_rationale text,
  p_limitations text default '',
  p_supersedes_annotation_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_actor_id uuid;
  v_auth_user_id uuid := auth.uid();
  v_po_no text;
  v_payload jsonb;
  v_hash text;
  v_existing public.purchase_reconciliation_annotations%rowtype;
  v_revision integer := 1;
  v_id uuid;
  v_groups uuid[];
begin
  if auth.uid() is null or v_company_id is null then
    raise exception 'Authenticated active company context required' using errcode='42501';
  end if;
  if not public.fn_has_manual_permission(array['purchase_reconciliation_prepare']::text[]) then
    raise exception 'Purchase reconciliation preparation permission required' using errcode='42501';
  end if;
  select p.id into v_actor_id
  from public.profiles p
  where p.auth_user_id=auth.uid()::text and p.company_id=v_company_id
    and coalesce(p.is_active,true) and not coalesce(p.is_deleted,false)
  order by p.created_at nulls last,p.id limit 1;
  if v_actor_id is null then
    raise exception 'Active company profile not found' using errcode='42501';
  end if;
  if p_request_id is null or nullif(btrim(p_case_key),'') is null
     or length(btrim(p_case_key)) > 120
     or p_purchase_id is null
     or coalesce(cardinality(p_source_ledger_entry_ids),0)=0
     or coalesce(cardinality(p_source_ledger_group_ids),0)=0
     or p_evidence is null
     or case when jsonb_typeof(p_evidence)='array' then jsonb_array_length(p_evidence)=0 else true end
     or exists (
       select 1 from jsonb_array_elements(case when jsonb_typeof(p_evidence)='array' then p_evidence else '[]'::jsonb end) e
       where jsonb_typeof(e)<>'object'
          or nullif(btrim(e->>'kind'),'') is null
          or nullif(btrim(e->>'source'),'') is null
          or nullif(btrim(e->>'reference'),'') is null
          or nullif(btrim(e->>'captured_at'),'') is null
          or nullif(btrim(e->>'description'),'') is null
          or length(coalesce(e->>'description',''))>500
          or (e ? 'sha256' and (e->>'sha256') !~ '^[0-9a-fA-F]{64}$')
     )
     or p_accounting_net_effect_conclusion is null
     or p_accounting_net_effect_conclusion not in ('reconciled','not_reconciled','unresolved')
     or p_source_group_linkage_conclusion is null
     or p_source_group_linkage_conclusion not in ('verified','unresolved') then
    raise exception 'Invalid reconciliation annotation payload' using errcode='22023';
  end if;
  if cardinality(p_source_ledger_entry_ids) <> (select count(distinct x) from unnest(p_source_ledger_entry_ids) x)
     or cardinality(p_source_ledger_group_ids) <> (select count(distinct x) from unnest(p_source_ledger_group_ids) x) then
    raise exception 'Duplicate source identifiers are not allowed' using errcode='22023';
  end if;
  select p.po_no into v_po_no from public.purchases p
  where p.id=p_purchase_id and p.company_id=v_company_id;
  if v_po_no is null then
    raise exception 'Purchase not found in the active company' using errcode='42501';
  end if;
  if exists (
    select 1 from unnest(p_source_ledger_entry_ids) x(id)
    where not exists(select 1 from public.ledger l where l.id=x.id and l.company_id=v_company_id and l.ref_id=p_purchase_id)
  ) then
    raise exception 'Every source Ledger entry must belong to this company and Purchase' using errcode='42501';
  end if;
  select array_agg(distinct l.entry_group_id order by l.entry_group_id)
    into v_groups
  from public.ledger l
  where l.company_id=v_company_id and l.id=any(p_source_ledger_entry_ids)
    and l.ref_id=p_purchase_id and l.entry_group_id is not null;
  if v_groups is null or v_groups is distinct from
     (select array_agg(x order by x) from unnest(p_source_ledger_group_ids) x) then
    raise exception 'Source Ledger groups must exactly match the referenced Ledger entries' using errcode='22023';
  end if;

  v_payload := jsonb_build_object(
    'case_key',btrim(p_case_key),'purchase_id',p_purchase_id,
    'ledger_entry_ids',to_jsonb(p_source_ledger_entry_ids),
    'ledger_group_ids',to_jsonb(p_source_ledger_group_ids),
    'evidence',p_evidence,
    'accounting_conclusion',p_accounting_net_effect_conclusion,
    'linkage_conclusion',p_source_group_linkage_conclusion,
    'rationale',btrim(p_rationale),'limitations',coalesce(p_limitations,''),
    'supersedes_annotation_id',p_supersedes_annotation_id
  );
  v_hash := encode(extensions.digest(convert_to(v_payload::text,'UTF8'),'sha256'),'hex');
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':'||p_request_id::text,0));
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':case:'||btrim(p_case_key),0));
  select * into v_existing from public.purchase_reconciliation_annotations
  where company_id=v_company_id and request_id=p_request_id;
  if found then
    if v_existing.payload_hash<>v_hash then
      raise exception 'Request ID reused with a different payload' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'annotation_id',v_existing.id,'revision_no',v_existing.revision_no,'idempotent_replay',true);
  end if;

  if p_supersedes_annotation_id is not null then
    select a.revision_no+1 into v_revision
    from public.purchase_reconciliation_annotations a
    where a.id=p_supersedes_annotation_id and a.company_id=v_company_id
      and a.source_purchase_id=p_purchase_id and a.case_key=btrim(p_case_key)
    for update;
    if v_revision is null then
      raise exception 'Superseded annotation must be in the same company, case, and Purchase' using errcode='42501';
    end if;
  elsif exists(select 1 from public.purchase_reconciliation_annotations a
               where a.company_id=v_company_id and a.case_key=btrim(p_case_key)) then
    raise exception 'Existing case requires an explicit supersedes reference' using errcode='55000';
  end if;

  insert into public.purchase_reconciliation_annotations(
    company_id,source_purchase_id,source_po_no,case_key,revision_no,
    supersedes_annotation_id,request_id,payload_hash,source_ledger_entry_ids,
    source_ledger_group_ids,evidence,accounting_net_effect_conclusion,
    source_group_linkage_conclusion,rationale,limitations,preparer_profile_id,preparer_auth_user_id
  ) values (
    v_company_id,p_purchase_id,v_po_no,btrim(p_case_key),v_revision,
    p_supersedes_annotation_id,p_request_id,v_hash,p_source_ledger_entry_ids,
    p_source_ledger_group_ids,p_evidence,p_accounting_net_effect_conclusion,
    p_source_group_linkage_conclusion,btrim(p_rationale),coalesce(p_limitations,''),v_actor_id,v_auth_user_id
  ) returning id into v_id;

  insert into public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  values(v_company_id,v_actor_id,p_request_id,'purchase_reconciliation_prepared',
    jsonb_build_object('annotation_id',v_id,'purchase_id',p_purchase_id,
      'case_key',btrim(p_case_key),'revision_no',v_revision,
      'accounting_net_effect_conclusion',p_accounting_net_effect_conclusion,
      'source_group_linkage_conclusion',p_source_group_linkage_conclusion,
      'supersedes_annotation_id',p_supersedes_annotation_id,
      'financial_posting_created',false));
  return jsonb_build_object('success',true,'annotation_id',v_id,'revision_no',v_revision,'idempotent_replay',false);
end;
$function$;

create or replace function public.rpc_review_purchase_reconciliation_v1(
  p_annotation_id uuid,
  p_request_id uuid,
  p_accounting_net_effect_decision text,
  p_source_group_linkage_decision text,
  p_review_note text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_reviewer_id uuid;
  v_reviewer_auth_user_id uuid := auth.uid();
  v_preparer_id uuid;
  v_preparer_auth_user_id uuid;
  v_payload_hash text;
  v_existing public.purchase_reconciliation_reviews%rowtype;
  v_review_id uuid;
begin
  if auth.uid() is null or v_company_id is null then
    raise exception 'Authenticated active company context required' using errcode='42501';
  end if;
  if not public.fn_has_manual_permission(array['purchase_reconciliation_review']::text[]) then
    raise exception 'Purchase reconciliation review permission required' using errcode='42501';
  end if;
  select p.id into v_reviewer_id
  from public.profiles p
  where p.auth_user_id=auth.uid()::text and p.company_id=v_company_id
    and coalesce(p.is_active,true) and not coalesce(p.is_deleted,false)
  order by p.created_at nulls last,p.id limit 1;
  if v_reviewer_id is null then
    raise exception 'Active company profile not found' using errcode='42501';
  end if;
  if p_request_id is null or p_annotation_id is null
     or p_accounting_net_effect_decision is null or p_accounting_net_effect_decision not in ('approved','rejected')
     or p_source_group_linkage_decision is null or p_source_group_linkage_decision not in ('approved','rejected')
     or nullif(btrim(p_review_note),'') is null or length(p_review_note)>4000 then
    raise exception 'Invalid reconciliation review payload' using errcode='22023';
  end if;
  v_payload_hash := encode(extensions.digest(convert_to(jsonb_build_object('annotation_id',p_annotation_id,'accounting_decision',p_accounting_net_effect_decision,'linkage_decision',p_source_group_linkage_decision,'note',btrim(p_review_note))::text,'UTF8'),'sha256'),'hex');
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':'||p_request_id::text,0));
  select * into v_existing from public.purchase_reconciliation_reviews
  where company_id=v_company_id and request_id=p_request_id;
  if found then
    if v_existing.payload_hash<>v_payload_hash then
      raise exception 'Review request ID reused with a different payload' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'review_id',v_existing.id,'idempotent_replay',true);
  end if;
  select a.preparer_profile_id,a.preparer_auth_user_id into v_preparer_id,v_preparer_auth_user_id
  from public.purchase_reconciliation_annotations a
  where a.id=p_annotation_id and a.company_id=v_company_id
  for update;
  if v_preparer_id is null then
    raise exception 'Annotation not found in the active company' using errcode='42501';
  end if;
  if v_preparer_id=v_reviewer_id or v_preparer_auth_user_id=v_reviewer_auth_user_id then
    raise exception 'Preparer cannot review their own annotation' using errcode='42501';
  end if;
  insert into public.purchase_reconciliation_reviews(
    company_id,annotation_id,request_id,payload_hash,reviewer_profile_id,reviewer_auth_user_id,accounting_net_effect_decision,source_group_linkage_decision,review_note
  ) values(v_company_id,p_annotation_id,p_request_id,v_payload_hash,v_reviewer_id,v_reviewer_auth_user_id,p_accounting_net_effect_decision,p_source_group_linkage_decision,btrim(p_review_note))
  returning id into v_review_id;
  insert into public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  values(v_company_id,v_reviewer_id,p_request_id,'purchase_reconciliation_reviewed',
    jsonb_build_object('annotation_id',p_annotation_id,'review_id',v_review_id,
      'accounting_net_effect_decision',p_accounting_net_effect_decision,
      'source_group_linkage_decision',p_source_group_linkage_decision,'preparer_profile_id',v_preparer_id,
      'financial_posting_created',false));
  return jsonb_build_object('success',true,'review_id',v_review_id,'idempotent_replay',false);
end;
$function$;

revoke all on function public.rpc_prepare_purchase_reconciliation_v1(text,uuid,uuid,uuid[],uuid[],jsonb,text,text,text,text,uuid)
  from public,anon,service_role;
revoke all on function public.rpc_review_purchase_reconciliation_v1(uuid,uuid,text,text,text)
  from public,anon,service_role;
grant execute on function public.rpc_prepare_purchase_reconciliation_v1(text,uuid,uuid,uuid[],uuid[],jsonb,text,text,text,text,uuid)
  to authenticated;
grant execute on function public.rpc_review_purchase_reconciliation_v1(uuid,uuid,text,text,text)
  to authenticated;

commit;
)
     )
     or nullif(btrim(p_rationale),'') is null or length(p_rationale)>4000
     or length(coalesce(p_limitations,''))>4000
     or p_accounting_net_effect_conclusion is null
     or p_accounting_net_effect_conclusion not in ('reconciled','not_reconciled','unresolved')
     or p_source_group_linkage_conclusion is null
     or p_source_group_linkage_conclusion not in ('verified','unresolved') then
    raise exception 'Invalid reconciliation annotation payload' using errcode='22023';
  end if;
  if cardinality(p_source_ledger_entry_ids) <> (select count(distinct x) from unnest(p_source_ledger_entry_ids) x)
     or cardinality(p_source_ledger_group_ids) <> (select count(distinct x) from unnest(p_source_ledger_group_ids) x) then
    raise exception 'Duplicate source identifiers are not allowed' using errcode='22023';
  end if;
  select p.po_no into v_po_no from public.purchases p
  where p.id=p_purchase_id and p.company_id=v_company_id;
  if v_po_no is null then
    raise exception 'Purchase not found in the active company' using errcode='42501';
  end if;
  if exists (
    select 1 from unnest(p_source_ledger_entry_ids) x(id)
    where not exists(select 1 from public.ledger l where l.id=x.id and l.company_id=v_company_id and l.ref_id=p_purchase_id)
  ) then
    raise exception 'Every source Ledger entry must belong to this company and Purchase' using errcode='42501';
  end if;
  select array_agg(distinct l.entry_group_id order by l.entry_group_id)
    into v_groups
  from public.ledger l
  where l.company_id=v_company_id and l.id=any(p_source_ledger_entry_ids)
    and l.ref_id=p_purchase_id and l.entry_group_id is not null;
  if v_groups is null or v_groups is distinct from
     (select array_agg(x order by x) from unnest(p_source_ledger_group_ids) x) then
    raise exception 'Source Ledger groups must exactly match the referenced Ledger entries' using errcode='22023';
  end if;

  v_payload := jsonb_build_object(
    'case_key',btrim(p_case_key),'purchase_id',p_purchase_id,
    'ledger_entry_ids',to_jsonb(p_source_ledger_entry_ids),
    'ledger_group_ids',to_jsonb(p_source_ledger_group_ids),
    'evidence',p_evidence,
    'accounting_conclusion',p_accounting_net_effect_conclusion,
    'linkage_conclusion',p_source_group_linkage_conclusion,
    'rationale',btrim(p_rationale),'limitations',coalesce(p_limitations,''),
    'supersedes_annotation_id',p_supersedes_annotation_id
  );
  v_hash := md5(v_payload::text);
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':'||p_request_id::text,0));
  select * into v_existing from public.purchase_reconciliation_annotations
  where company_id=v_company_id and request_id=p_request_id;
  if found then
    if v_existing.payload_hash<>v_hash then
      raise exception 'Request ID reused with a different payload' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'annotation_id',v_existing.id,'revision_no',v_existing.revision_no,'idempotent_replay',true);
  end if;

  if p_supersedes_annotation_id is not null then
    select a.revision_no+1 into v_revision
    from public.purchase_reconciliation_annotations a
    where a.id=p_supersedes_annotation_id and a.company_id=v_company_id
      and a.source_purchase_id=p_purchase_id and a.case_key=btrim(p_case_key)
    for update;
    if v_revision is null then
      raise exception 'Superseded annotation must be in the same company, case, and Purchase' using errcode='42501';
    end if;
  elsif exists(select 1 from public.purchase_reconciliation_annotations a
               where a.company_id=v_company_id and a.case_key=btrim(p_case_key)) then
    raise exception 'Existing case requires an explicit supersedes reference' using errcode='55000';
  end if;

  insert into public.purchase_reconciliation_annotations(
    company_id,source_purchase_id,source_po_no,case_key,revision_no,
    supersedes_annotation_id,request_id,payload_hash,source_ledger_entry_ids,
    source_ledger_group_ids,evidence,accounting_net_effect_conclusion,
    source_group_linkage_conclusion,rationale,limitations,preparer_profile_id
  ) values (
    v_company_id,p_purchase_id,v_po_no,btrim(p_case_key),v_revision,
    p_supersedes_annotation_id,p_request_id,v_hash,p_source_ledger_entry_ids,
    p_source_ledger_group_ids,p_evidence,p_accounting_net_effect_conclusion,
    p_source_group_linkage_conclusion,btrim(p_rationale),coalesce(p_limitations,''),v_actor_id
  ) returning id into v_id;

  insert into public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  values(v_company_id,v_actor_id,p_request_id,'purchase_reconciliation_prepared',
    jsonb_build_object('annotation_id',v_id,'purchase_id',p_purchase_id,
      'case_key',btrim(p_case_key),'revision_no',v_revision,
      'accounting_net_effect_conclusion',p_accounting_net_effect_conclusion,
      'source_group_linkage_conclusion',p_source_group_linkage_conclusion,
      'supersedes_annotation_id',p_supersedes_annotation_id,
      'financial_posting_created',false));
  return jsonb_build_object('success',true,'annotation_id',v_id,'revision_no',v_revision,'idempotent_replay',false);
end;
$function$;

create or replace function public.rpc_review_purchase_reconciliation_v1(
  p_annotation_id uuid,
  p_request_id uuid,
  p_decision text,
  p_review_note text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_reviewer_id uuid;
  v_preparer_id uuid;
  v_payload_hash text;
  v_existing public.purchase_reconciliation_reviews%rowtype;
  v_review_id uuid;
begin
  if auth.uid() is null or v_company_id is null then
    raise exception 'Authenticated active company context required' using errcode='42501';
  end if;
  if not public.fn_has_manual_permission(array['purchase_reconciliation_review']::text[]) then
    raise exception 'Purchase reconciliation review permission required' using errcode='42501';
  end if;
  select p.id into v_reviewer_id
  from public.profiles p
  where p.auth_user_id=auth.uid()::text and p.company_id=v_company_id
    and coalesce(p.is_active,true) and not coalesce(p.is_deleted,false)
  order by p.created_at nulls last,p.id limit 1;
  if v_reviewer_id is null then
    raise exception 'Active company profile not found' using errcode='42501';
  end if;
  if p_request_id is null or p_annotation_id is null
     or p_decision is null or p_decision not in ('approved','rejected')
     or nullif(btrim(p_review_note),'') is null or length(p_review_note)>4000 then
    raise exception 'Invalid reconciliation review payload' using errcode='22023';
  end if;
  v_payload_hash := md5(jsonb_build_object('annotation_id',p_annotation_id,'decision',p_decision,'note',btrim(p_review_note))::text);
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':'||p_request_id::text,0));
  select * into v_existing from public.purchase_reconciliation_reviews
  where company_id=v_company_id and request_id=p_request_id;
  if found then
    if v_existing.payload_hash<>v_payload_hash then
      raise exception 'Review request ID reused with a different payload' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'review_id',v_existing.id,'idempotent_replay',true);
  end if;
  select a.preparer_profile_id into v_preparer_id
  from public.purchase_reconciliation_annotations a
  where a.id=p_annotation_id and a.company_id=v_company_id
  for update;
  if v_preparer_id is null then
    raise exception 'Annotation not found in the active company' using errcode='42501';
  end if;
  if v_preparer_id=v_reviewer_id then
    raise exception 'Preparer cannot review their own annotation' using errcode='42501';
  end if;
  insert into public.purchase_reconciliation_reviews(
    company_id,annotation_id,request_id,payload_hash,reviewer_profile_id,decision,review_note
  ) values(v_company_id,p_annotation_id,p_request_id,v_payload_hash,v_reviewer_id,p_decision,btrim(p_review_note))
  returning id into v_review_id;
  insert into public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  values(v_company_id,v_reviewer_id,p_request_id,'purchase_reconciliation_reviewed',
    jsonb_build_object('annotation_id',p_annotation_id,'review_id',v_review_id,
      'decision',p_decision,'preparer_profile_id',v_preparer_id,
      'financial_posting_created',false));
  return jsonb_build_object('success',true,'review_id',v_review_id,'idempotent_replay',false);
end;
$function$;

revoke all on function public.rpc_prepare_purchase_reconciliation_v1(text,uuid,uuid,uuid[],uuid[],jsonb,text,text,text,text,uuid)
  from public,anon,service_role;
revoke all on function public.rpc_review_purchase_reconciliation_v1(uuid,uuid,text,text,text)
  from public,anon,service_role;
grant execute on function public.rpc_prepare_purchase_reconciliation_v1(text,uuid,uuid,uuid[],uuid[],jsonb,text,text,text,text,uuid)
  to authenticated;
grant execute on function public.rpc_review_purchase_reconciliation_v1(uuid,uuid,text,text,text)
  to authenticated;

commit;
)
     )
     or length(coalesce(p_limitations,''))>4000
     or p_accounting_net_effect_conclusion is null
     or p_accounting_net_effect_conclusion not in ('reconciled','not_reconciled','unresolved')
     or p_source_group_linkage_conclusion is null
     or p_source_group_linkage_conclusion not in ('verified','unresolved') then
    raise exception 'Invalid reconciliation annotation payload' using errcode='22023';
  end if;
  if cardinality(p_source_ledger_entry_ids) <> (select count(distinct x) from unnest(p_source_ledger_entry_ids) x)
     or cardinality(p_source_ledger_group_ids) <> (select count(distinct x) from unnest(p_source_ledger_group_ids) x) then
    raise exception 'Duplicate source identifiers are not allowed' using errcode='22023';
  end if;
  select p.po_no into v_po_no from public.purchases p
  where p.id=p_purchase_id and p.company_id=v_company_id;
  if v_po_no is null then
    raise exception 'Purchase not found in the active company' using errcode='42501';
  end if;
  if exists (
    select 1 from unnest(p_source_ledger_entry_ids) x(id)
    where not exists(select 1 from public.ledger l where l.id=x.id and l.company_id=v_company_id and l.ref_id=p_purchase_id)
  ) then
    raise exception 'Every source Ledger entry must belong to this company and Purchase' using errcode='42501';
  end if;
  select array_agg(distinct l.entry_group_id order by l.entry_group_id)
    into v_groups
  from public.ledger l
  where l.company_id=v_company_id and l.id=any(p_source_ledger_entry_ids)
    and l.ref_id=p_purchase_id and l.entry_group_id is not null;
  if v_groups is null or v_groups is distinct from
     (select array_agg(x order by x) from unnest(p_source_ledger_group_ids) x) then
    raise exception 'Source Ledger groups must exactly match the referenced Ledger entries' using errcode='22023';
  end if;

  v_payload := jsonb_build_object(
    'case_key',btrim(p_case_key),'purchase_id',p_purchase_id,
    'ledger_entry_ids',to_jsonb(p_source_ledger_entry_ids),
    'ledger_group_ids',to_jsonb(p_source_ledger_group_ids),
    'evidence',p_evidence,
    'accounting_conclusion',p_accounting_net_effect_conclusion,
    'linkage_conclusion',p_source_group_linkage_conclusion,
    'rationale',btrim(p_rationale),'limitations',coalesce(p_limitations,''),
    'supersedes_annotation_id',p_supersedes_annotation_id
  );
  v_hash := md5(v_payload::text);
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':'||p_request_id::text,0));
  select * into v_existing from public.purchase_reconciliation_annotations
  where company_id=v_company_id and request_id=p_request_id;
  if found then
    if v_existing.payload_hash<>v_hash then
      raise exception 'Request ID reused with a different payload' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'annotation_id',v_existing.id,'revision_no',v_existing.revision_no,'idempotent_replay',true);
  end if;

  if p_supersedes_annotation_id is not null then
    select a.revision_no+1 into v_revision
    from public.purchase_reconciliation_annotations a
    where a.id=p_supersedes_annotation_id and a.company_id=v_company_id
      and a.source_purchase_id=p_purchase_id and a.case_key=btrim(p_case_key)
    for update;
    if v_revision is null then
      raise exception 'Superseded annotation must be in the same company, case, and Purchase' using errcode='42501';
    end if;
  elsif exists(select 1 from public.purchase_reconciliation_annotations a
               where a.company_id=v_company_id and a.case_key=btrim(p_case_key)) then
    raise exception 'Existing case requires an explicit supersedes reference' using errcode='55000';
  end if;

  insert into public.purchase_reconciliation_annotations(
    company_id,source_purchase_id,source_po_no,case_key,revision_no,
    supersedes_annotation_id,request_id,payload_hash,source_ledger_entry_ids,
    source_ledger_group_ids,evidence,accounting_net_effect_conclusion,
    source_group_linkage_conclusion,rationale,limitations,preparer_profile_id
  ) values (
    v_company_id,p_purchase_id,v_po_no,btrim(p_case_key),v_revision,
    p_supersedes_annotation_id,p_request_id,v_hash,p_source_ledger_entry_ids,
    p_source_ledger_group_ids,p_evidence,p_accounting_net_effect_conclusion,
    p_source_group_linkage_conclusion,btrim(p_rationale),coalesce(p_limitations,''),v_actor_id
  ) returning id into v_id;

  insert into public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  values(v_company_id,v_actor_id,p_request_id,'purchase_reconciliation_prepared',
    jsonb_build_object('annotation_id',v_id,'purchase_id',p_purchase_id,
      'case_key',btrim(p_case_key),'revision_no',v_revision,
      'accounting_net_effect_conclusion',p_accounting_net_effect_conclusion,
      'source_group_linkage_conclusion',p_source_group_linkage_conclusion,
      'supersedes_annotation_id',p_supersedes_annotation_id,
      'financial_posting_created',false));
  return jsonb_build_object('success',true,'annotation_id',v_id,'revision_no',v_revision,'idempotent_replay',false);
end;
$function$;

create or replace function public.rpc_review_purchase_reconciliation_v1(
  p_annotation_id uuid,
  p_request_id uuid,
  p_decision text,
  p_review_note text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_reviewer_id uuid;
  v_preparer_id uuid;
  v_payload_hash text;
  v_existing public.purchase_reconciliation_reviews%rowtype;
  v_review_id uuid;
begin
  if auth.uid() is null or v_company_id is null then
    raise exception 'Authenticated active company context required' using errcode='42501';
  end if;
  if not public.fn_has_manual_permission(array['purchase_reconciliation_review']::text[]) then
    raise exception 'Purchase reconciliation review permission required' using errcode='42501';
  end if;
  select p.id into v_reviewer_id
  from public.profiles p
  where p.auth_user_id=auth.uid()::text and p.company_id=v_company_id
    and coalesce(p.is_active,true) and not coalesce(p.is_deleted,false)
  order by p.created_at nulls last,p.id limit 1;
  if v_reviewer_id is null then
    raise exception 'Active company profile not found' using errcode='42501';
  end if;
  if p_request_id is null or p_annotation_id is null
     or p_decision is null or p_decision not in ('approved','rejected')
     or nullif(btrim(p_review_note),'') is null or length(p_review_note)>4000 then
    raise exception 'Invalid reconciliation review payload' using errcode='22023';
  end if;
  v_payload_hash := md5(jsonb_build_object('annotation_id',p_annotation_id,'decision',p_decision,'note',btrim(p_review_note))::text);
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':'||p_request_id::text,0));
  select * into v_existing from public.purchase_reconciliation_reviews
  where company_id=v_company_id and request_id=p_request_id;
  if found then
    if v_existing.payload_hash<>v_payload_hash then
      raise exception 'Review request ID reused with a different payload' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'review_id',v_existing.id,'idempotent_replay',true);
  end if;
  select a.preparer_profile_id into v_preparer_id
  from public.purchase_reconciliation_annotations a
  where a.id=p_annotation_id and a.company_id=v_company_id
  for update;
  if v_preparer_id is null then
    raise exception 'Annotation not found in the active company' using errcode='42501';
  end if;
  if v_preparer_id=v_reviewer_id then
    raise exception 'Preparer cannot review their own annotation' using errcode='42501';
  end if;
  insert into public.purchase_reconciliation_reviews(
    company_id,annotation_id,request_id,payload_hash,reviewer_profile_id,decision,review_note
  ) values(v_company_id,p_annotation_id,p_request_id,v_payload_hash,v_reviewer_id,p_decision,btrim(p_review_note))
  returning id into v_review_id;
  insert into public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  values(v_company_id,v_reviewer_id,p_request_id,'purchase_reconciliation_reviewed',
    jsonb_build_object('annotation_id',p_annotation_id,'review_id',v_review_id,
      'decision',p_decision,'preparer_profile_id',v_preparer_id,
      'financial_posting_created',false));
  return jsonb_build_object('success',true,'review_id',v_review_id,'idempotent_replay',false);
end;
$function$;

revoke all on function public.rpc_prepare_purchase_reconciliation_v1(text,uuid,uuid,uuid[],uuid[],jsonb,text,text,text,text,uuid)
  from public,anon,service_role;
revoke all on function public.rpc_review_purchase_reconciliation_v1(uuid,uuid,text,text,text)
  from public,anon,service_role;
grant execute on function public.rpc_prepare_purchase_reconciliation_v1(text,uuid,uuid,uuid[],uuid[],jsonb,text,text,text,text,uuid)
  to authenticated;
grant execute on function public.rpc_review_purchase_reconciliation_v1(uuid,uuid,text,text,text)
  to authenticated;

commit;
)
     )
     or nullif(btrim(p_rationale),'') is null or length(p_rationale)>4000
     or length(coalesce(p_limitations,''))>4000
     or p_accounting_net_effect_conclusion is null
     or p_accounting_net_effect_conclusion not in ('reconciled','not_reconciled','unresolved')
     or p_source_group_linkage_conclusion is null
     or p_source_group_linkage_conclusion not in ('verified','unresolved') then
    raise exception 'Invalid reconciliation annotation payload' using errcode='22023';
  end if;
  if cardinality(p_source_ledger_entry_ids) <> (select count(distinct x) from unnest(p_source_ledger_entry_ids) x)
     or cardinality(p_source_ledger_group_ids) <> (select count(distinct x) from unnest(p_source_ledger_group_ids) x) then
    raise exception 'Duplicate source identifiers are not allowed' using errcode='22023';
  end if;
  select p.po_no into v_po_no from public.purchases p
  where p.id=p_purchase_id and p.company_id=v_company_id;
  if v_po_no is null then
    raise exception 'Purchase not found in the active company' using errcode='42501';
  end if;
  if exists (
    select 1 from unnest(p_source_ledger_entry_ids) x(id)
    where not exists(select 1 from public.ledger l where l.id=x.id and l.company_id=v_company_id and l.ref_id=p_purchase_id)
  ) then
    raise exception 'Every source Ledger entry must belong to this company and Purchase' using errcode='42501';
  end if;
  select array_agg(distinct l.entry_group_id order by l.entry_group_id)
    into v_groups
  from public.ledger l
  where l.company_id=v_company_id and l.id=any(p_source_ledger_entry_ids)
    and l.ref_id=p_purchase_id and l.entry_group_id is not null;
  if v_groups is null or v_groups is distinct from
     (select array_agg(x order by x) from unnest(p_source_ledger_group_ids) x) then
    raise exception 'Source Ledger groups must exactly match the referenced Ledger entries' using errcode='22023';
  end if;

  v_payload := jsonb_build_object(
    'case_key',btrim(p_case_key),'purchase_id',p_purchase_id,
    'ledger_entry_ids',to_jsonb(p_source_ledger_entry_ids),
    'ledger_group_ids',to_jsonb(p_source_ledger_group_ids),
    'evidence',p_evidence,
    'accounting_conclusion',p_accounting_net_effect_conclusion,
    'linkage_conclusion',p_source_group_linkage_conclusion,
    'rationale',btrim(p_rationale),'limitations',coalesce(p_limitations,''),
    'supersedes_annotation_id',p_supersedes_annotation_id
  );
  v_hash := md5(v_payload::text);
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':'||p_request_id::text,0));
  select * into v_existing from public.purchase_reconciliation_annotations
  where company_id=v_company_id and request_id=p_request_id;
  if found then
    if v_existing.payload_hash<>v_hash then
      raise exception 'Request ID reused with a different payload' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'annotation_id',v_existing.id,'revision_no',v_existing.revision_no,'idempotent_replay',true);
  end if;

  if p_supersedes_annotation_id is not null then
    select a.revision_no+1 into v_revision
    from public.purchase_reconciliation_annotations a
    where a.id=p_supersedes_annotation_id and a.company_id=v_company_id
      and a.source_purchase_id=p_purchase_id and a.case_key=btrim(p_case_key)
    for update;
    if v_revision is null then
      raise exception 'Superseded annotation must be in the same company, case, and Purchase' using errcode='42501';
    end if;
  elsif exists(select 1 from public.purchase_reconciliation_annotations a
               where a.company_id=v_company_id and a.case_key=btrim(p_case_key)) then
    raise exception 'Existing case requires an explicit supersedes reference' using errcode='55000';
  end if;

  insert into public.purchase_reconciliation_annotations(
    company_id,source_purchase_id,source_po_no,case_key,revision_no,
    supersedes_annotation_id,request_id,payload_hash,source_ledger_entry_ids,
    source_ledger_group_ids,evidence,accounting_net_effect_conclusion,
    source_group_linkage_conclusion,rationale,limitations,preparer_profile_id
  ) values (
    v_company_id,p_purchase_id,v_po_no,btrim(p_case_key),v_revision,
    p_supersedes_annotation_id,p_request_id,v_hash,p_source_ledger_entry_ids,
    p_source_ledger_group_ids,p_evidence,p_accounting_net_effect_conclusion,
    p_source_group_linkage_conclusion,btrim(p_rationale),coalesce(p_limitations,''),v_actor_id
  ) returning id into v_id;

  insert into public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  values(v_company_id,v_actor_id,p_request_id,'purchase_reconciliation_prepared',
    jsonb_build_object('annotation_id',v_id,'purchase_id',p_purchase_id,
      'case_key',btrim(p_case_key),'revision_no',v_revision,
      'accounting_net_effect_conclusion',p_accounting_net_effect_conclusion,
      'source_group_linkage_conclusion',p_source_group_linkage_conclusion,
      'supersedes_annotation_id',p_supersedes_annotation_id,
      'financial_posting_created',false));
  return jsonb_build_object('success',true,'annotation_id',v_id,'revision_no',v_revision,'idempotent_replay',false);
end;
$function$;

create or replace function public.rpc_review_purchase_reconciliation_v1(
  p_annotation_id uuid,
  p_request_id uuid,
  p_decision text,
  p_review_note text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_reviewer_id uuid;
  v_preparer_id uuid;
  v_payload_hash text;
  v_existing public.purchase_reconciliation_reviews%rowtype;
  v_review_id uuid;
begin
  if auth.uid() is null or v_company_id is null then
    raise exception 'Authenticated active company context required' using errcode='42501';
  end if;
  if not public.fn_has_manual_permission(array['purchase_reconciliation_review']::text[]) then
    raise exception 'Purchase reconciliation review permission required' using errcode='42501';
  end if;
  select p.id into v_reviewer_id
  from public.profiles p
  where p.auth_user_id=auth.uid()::text and p.company_id=v_company_id
    and coalesce(p.is_active,true) and not coalesce(p.is_deleted,false)
  order by p.created_at nulls last,p.id limit 1;
  if v_reviewer_id is null then
    raise exception 'Active company profile not found' using errcode='42501';
  end if;
  if p_request_id is null or p_annotation_id is null
     or p_decision is null or p_decision not in ('approved','rejected')
     or nullif(btrim(p_review_note),'') is null or length(p_review_note)>4000 then
    raise exception 'Invalid reconciliation review payload' using errcode='22023';
  end if;
  v_payload_hash := md5(jsonb_build_object('annotation_id',p_annotation_id,'decision',p_decision,'note',btrim(p_review_note))::text);
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':'||p_request_id::text,0));
  select * into v_existing from public.purchase_reconciliation_reviews
  where company_id=v_company_id and request_id=p_request_id;
  if found then
    if v_existing.payload_hash<>v_payload_hash then
      raise exception 'Review request ID reused with a different payload' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'review_id',v_existing.id,'idempotent_replay',true);
  end if;
  select a.preparer_profile_id into v_preparer_id
  from public.purchase_reconciliation_annotations a
  where a.id=p_annotation_id and a.company_id=v_company_id
  for update;
  if v_preparer_id is null then
    raise exception 'Annotation not found in the active company' using errcode='42501';
  end if;
  if v_preparer_id=v_reviewer_id then
    raise exception 'Preparer cannot review their own annotation' using errcode='42501';
  end if;
  insert into public.purchase_reconciliation_reviews(
    company_id,annotation_id,request_id,payload_hash,reviewer_profile_id,decision,review_note
  ) values(v_company_id,p_annotation_id,p_request_id,v_payload_hash,v_reviewer_id,p_decision,btrim(p_review_note))
  returning id into v_review_id;
  insert into public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  values(v_company_id,v_reviewer_id,p_request_id,'purchase_reconciliation_reviewed',
    jsonb_build_object('annotation_id',p_annotation_id,'review_id',v_review_id,
      'decision',p_decision,'preparer_profile_id',v_preparer_id,
      'financial_posting_created',false));
  return jsonb_build_object('success',true,'review_id',v_review_id,'idempotent_replay',false);
end;
$function$;

revoke all on function public.rpc_prepare_purchase_reconciliation_v1(text,uuid,uuid,uuid[],uuid[],jsonb,text,text,text,text,uuid)
  from public,anon,service_role;
revoke all on function public.rpc_review_purchase_reconciliation_v1(uuid,uuid,text,text,text)
  from public,anon,service_role;
grant execute on function public.rpc_prepare_purchase_reconciliation_v1(text,uuid,uuid,uuid[],uuid[],jsonb,text,text,text,text,uuid)
  to authenticated;
grant execute on function public.rpc_review_purchase_reconciliation_v1(uuid,uuid,text,text,text)
  to authenticated;

commit;
),
  source_ledger_entry_ids uuid[] not null check (cardinality(source_ledger_entry_ids) > 0),
  source_ledger_group_ids uuid[] not null check (cardinality(source_ledger_group_ids) > 0),
  evidence jsonb not null check (case when jsonb_typeof(evidence) = 'array' then jsonb_array_length(evidence) > 0 else false end),
  accounting_net_effect_conclusion text not null
    check (accounting_net_effect_conclusion in ('reconciled','not_reconciled','unresolved')),
  source_group_linkage_conclusion text not null
    check (source_group_linkage_conclusion in ('verified','unresolved')),
  rationale text not null check (length(btrim(rationale)) between 1 and 4000),
  limitations text not null default '' check (length(limitations) <= 4000),
  preparer_profile_id uuid not null,
  preparer_auth_user_id uuid not null,
  prepared_at timestamptz not null default clock_timestamp(),
  schema_version integer not null default 1 check (schema_version = 1),
  constraint purchase_recon_annotation_case_revision_uq unique(company_id,case_key,revision_no),
  constraint purchase_recon_annotation_request_uq unique(company_id,request_id),
  constraint purchase_recon_annotation_supersedes_uq unique(company_id,supersedes_annotation_id),
  constraint purchase_recon_annotation_supersedes_fk
    foreign key(supersedes_annotation_id) references public.purchase_reconciliation_annotations(id)
    on delete restrict
);

create table public.purchase_reconciliation_reviews (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null,
  annotation_id uuid not null references public.purchase_reconciliation_annotations(id) on delete restrict,
  request_id uuid not null,
  payload_hash text not null check (payload_hash ~ '^[0-9a-f]{64},
  reviewer_profile_id uuid not null,
  reviewer_auth_user_id uuid not null,
  accounting_net_effect_decision text not null check (accounting_net_effect_decision in ('approved','rejected')),
  source_group_linkage_decision text not null check (source_group_linkage_decision in ('approved','rejected')),
  review_note text not null check (length(btrim(review_note)) between 1 and 4000),
  reviewed_at timestamptz not null default clock_timestamp(),
  constraint purchase_recon_review_once_uq unique(company_id,annotation_id),
  constraint purchase_recon_review_request_uq unique(company_id,request_id)
);

create index purchase_recon_annotations_purchase_history_idx
  on public.purchase_reconciliation_annotations(company_id,source_purchase_id,revision_no desc);
create index purchase_recon_reviews_annotation_idx
  on public.purchase_reconciliation_reviews(company_id,annotation_id,reviewed_at desc);

alter table public.purchase_reconciliation_annotations enable row level security;
alter table public.purchase_reconciliation_reviews enable row level security;

revoke all on table public.purchase_reconciliation_annotations
  from public, anon, authenticated, service_role;
revoke all on table public.purchase_reconciliation_reviews
  from public, anon, authenticated, service_role;

create or replace function public.fn_reject_purchase_reconciliation_mutation()
returns trigger
language plpgsql
set search_path = pg_catalog, public, pg_temp
as $function$
begin
  raise exception 'Purchase reconciliation history is append-only'
    using errcode='55000';
end;
$function$;

create trigger trg_purchase_recon_annotations_immutable
before update or delete on public.purchase_reconciliation_annotations
for each row execute function public.fn_reject_purchase_reconciliation_mutation();

create trigger trg_purchase_recon_reviews_immutable
before update or delete on public.purchase_reconciliation_reviews
for each row execute function public.fn_reject_purchase_reconciliation_mutation();

revoke all on function public.fn_reject_purchase_reconciliation_mutation()
  from public, anon, authenticated, service_role;

create or replace function public.rpc_prepare_purchase_reconciliation_v1(
  p_case_key text,
  p_request_id uuid,
  p_purchase_id uuid,
  p_source_ledger_entry_ids uuid[],
  p_source_ledger_group_ids uuid[],
  p_evidence jsonb,
  p_accounting_net_effect_conclusion text,
  p_source_group_linkage_conclusion text,
  p_rationale text,
  p_limitations text default '',
  p_supersedes_annotation_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_actor_id uuid;
  v_auth_user_id uuid := auth.uid();
  v_po_no text;
  v_payload jsonb;
  v_hash text;
  v_existing public.purchase_reconciliation_annotations%rowtype;
  v_revision integer := 1;
  v_id uuid;
  v_groups uuid[];
begin
  if auth.uid() is null or v_company_id is null then
    raise exception 'Authenticated active company context required' using errcode='42501';
  end if;
  if not public.fn_has_manual_permission(array['purchase_reconciliation_prepare']::text[]) then
    raise exception 'Purchase reconciliation preparation permission required' using errcode='42501';
  end if;
  select p.id into v_actor_id
  from public.profiles p
  where p.auth_user_id=auth.uid()::text and p.company_id=v_company_id
    and coalesce(p.is_active,true) and not coalesce(p.is_deleted,false)
  order by p.created_at nulls last,p.id limit 1;
  if v_actor_id is null then
    raise exception 'Active company profile not found' using errcode='42501';
  end if;
  if p_request_id is null or nullif(btrim(p_case_key),'') is null
     or length(btrim(p_case_key)) > 120
     or p_purchase_id is null
     or coalesce(cardinality(p_source_ledger_entry_ids),0)=0
     or coalesce(cardinality(p_source_ledger_group_ids),0)=0
     or p_evidence is null
     or case when jsonb_typeof(p_evidence)='array' then jsonb_array_length(p_evidence)=0 else true end
     or exists (
       select 1 from jsonb_array_elements(case when jsonb_typeof(p_evidence)='array' then p_evidence else '[]'::jsonb end) e
       where jsonb_typeof(e)<>'object'
          or nullif(btrim(e->>'kind'),'') is null
          or nullif(btrim(e->>'source'),'') is null
          or nullif(btrim(e->>'reference'),'') is null
          or nullif(btrim(e->>'captured_at'),'') is null
          or nullif(btrim(e->>'description'),'') is null
          or length(coalesce(e->>'description',''))>500
          or (e ? 'sha256' and (e->>'sha256') !~ '^[0-9a-fA-F]{64}$')
     )
     or p_accounting_net_effect_conclusion is null
     or p_accounting_net_effect_conclusion not in ('reconciled','not_reconciled','unresolved')
     or p_source_group_linkage_conclusion is null
     or p_source_group_linkage_conclusion not in ('verified','unresolved') then
    raise exception 'Invalid reconciliation annotation payload' using errcode='22023';
  end if;
  if cardinality(p_source_ledger_entry_ids) <> (select count(distinct x) from unnest(p_source_ledger_entry_ids) x)
     or cardinality(p_source_ledger_group_ids) <> (select count(distinct x) from unnest(p_source_ledger_group_ids) x) then
    raise exception 'Duplicate source identifiers are not allowed' using errcode='22023';
  end if;
  select p.po_no into v_po_no from public.purchases p
  where p.id=p_purchase_id and p.company_id=v_company_id;
  if v_po_no is null then
    raise exception 'Purchase not found in the active company' using errcode='42501';
  end if;
  if exists (
    select 1 from unnest(p_source_ledger_entry_ids) x(id)
    where not exists(select 1 from public.ledger l where l.id=x.id and l.company_id=v_company_id and l.ref_id=p_purchase_id)
  ) then
    raise exception 'Every source Ledger entry must belong to this company and Purchase' using errcode='42501';
  end if;
  select array_agg(distinct l.entry_group_id order by l.entry_group_id)
    into v_groups
  from public.ledger l
  where l.company_id=v_company_id and l.id=any(p_source_ledger_entry_ids)
    and l.ref_id=p_purchase_id and l.entry_group_id is not null;
  if v_groups is null or v_groups is distinct from
     (select array_agg(x order by x) from unnest(p_source_ledger_group_ids) x) then
    raise exception 'Source Ledger groups must exactly match the referenced Ledger entries' using errcode='22023';
  end if;

  v_payload := jsonb_build_object(
    'case_key',btrim(p_case_key),'purchase_id',p_purchase_id,
    'ledger_entry_ids',to_jsonb(p_source_ledger_entry_ids),
    'ledger_group_ids',to_jsonb(p_source_ledger_group_ids),
    'evidence',p_evidence,
    'accounting_conclusion',p_accounting_net_effect_conclusion,
    'linkage_conclusion',p_source_group_linkage_conclusion,
    'rationale',btrim(p_rationale),'limitations',coalesce(p_limitations,''),
    'supersedes_annotation_id',p_supersedes_annotation_id
  );
  v_hash := md5(v_payload::text);
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':'||p_request_id::text,0));
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':case:'||btrim(p_case_key),0));
  select * into v_existing from public.purchase_reconciliation_annotations
  where company_id=v_company_id and request_id=p_request_id;
  if found then
    if v_existing.payload_hash<>v_hash then
      raise exception 'Request ID reused with a different payload' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'annotation_id',v_existing.id,'revision_no',v_existing.revision_no,'idempotent_replay',true);
  end if;

  if p_supersedes_annotation_id is not null then
    select a.revision_no+1 into v_revision
    from public.purchase_reconciliation_annotations a
    where a.id=p_supersedes_annotation_id and a.company_id=v_company_id
      and a.source_purchase_id=p_purchase_id and a.case_key=btrim(p_case_key)
    for update;
    if v_revision is null then
      raise exception 'Superseded annotation must be in the same company, case, and Purchase' using errcode='42501';
    end if;
  elsif exists(select 1 from public.purchase_reconciliation_annotations a
               where a.company_id=v_company_id and a.case_key=btrim(p_case_key)) then
    raise exception 'Existing case requires an explicit supersedes reference' using errcode='55000';
  end if;

  insert into public.purchase_reconciliation_annotations(
    company_id,source_purchase_id,source_po_no,case_key,revision_no,
    supersedes_annotation_id,request_id,payload_hash,source_ledger_entry_ids,
    source_ledger_group_ids,evidence,accounting_net_effect_conclusion,
    source_group_linkage_conclusion,rationale,limitations,preparer_profile_id,preparer_auth_user_id
  ) values (
    v_company_id,p_purchase_id,v_po_no,btrim(p_case_key),v_revision,
    p_supersedes_annotation_id,p_request_id,v_hash,p_source_ledger_entry_ids,
    p_source_ledger_group_ids,p_evidence,p_accounting_net_effect_conclusion,
    p_source_group_linkage_conclusion,btrim(p_rationale),coalesce(p_limitations,''),v_actor_id,v_auth_user_id
  ) returning id into v_id;

  insert into public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  values(v_company_id,v_actor_id,p_request_id,'purchase_reconciliation_prepared',
    jsonb_build_object('annotation_id',v_id,'purchase_id',p_purchase_id,
      'case_key',btrim(p_case_key),'revision_no',v_revision,
      'accounting_net_effect_conclusion',p_accounting_net_effect_conclusion,
      'source_group_linkage_conclusion',p_source_group_linkage_conclusion,
      'supersedes_annotation_id',p_supersedes_annotation_id,
      'financial_posting_created',false));
  return jsonb_build_object('success',true,'annotation_id',v_id,'revision_no',v_revision,'idempotent_replay',false);
end;
$function$;

create or replace function public.rpc_review_purchase_reconciliation_v1(
  p_annotation_id uuid,
  p_request_id uuid,
  p_accounting_net_effect_decision text,
  p_source_group_linkage_decision text,
  p_review_note text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_reviewer_id uuid;
  v_reviewer_auth_user_id uuid := auth.uid();
  v_preparer_id uuid;
  v_preparer_auth_user_id uuid;
  v_payload_hash text;
  v_existing public.purchase_reconciliation_reviews%rowtype;
  v_review_id uuid;
begin
  if auth.uid() is null or v_company_id is null then
    raise exception 'Authenticated active company context required' using errcode='42501';
  end if;
  if not public.fn_has_manual_permission(array['purchase_reconciliation_review']::text[]) then
    raise exception 'Purchase reconciliation review permission required' using errcode='42501';
  end if;
  select p.id into v_reviewer_id
  from public.profiles p
  where p.auth_user_id=auth.uid()::text and p.company_id=v_company_id
    and coalesce(p.is_active,true) and not coalesce(p.is_deleted,false)
  order by p.created_at nulls last,p.id limit 1;
  if v_reviewer_id is null then
    raise exception 'Active company profile not found' using errcode='42501';
  end if;
  if p_request_id is null or p_annotation_id is null
     or p_accounting_net_effect_decision is null or p_accounting_net_effect_decision not in ('approved','rejected')
     or p_source_group_linkage_decision is null or p_source_group_linkage_decision not in ('approved','rejected')
     or nullif(btrim(p_review_note),'') is null or length(p_review_note)>4000 then
    raise exception 'Invalid reconciliation review payload' using errcode='22023';
  end if;
  v_payload_hash := md5(jsonb_build_object('annotation_id',p_annotation_id,'accounting_decision',p_accounting_net_effect_decision,'linkage_decision',p_source_group_linkage_decision,'note',btrim(p_review_note))::text);
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':'||p_request_id::text,0));
  select * into v_existing from public.purchase_reconciliation_reviews
  where company_id=v_company_id and request_id=p_request_id;
  if found then
    if v_existing.payload_hash<>v_payload_hash then
      raise exception 'Review request ID reused with a different payload' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'review_id',v_existing.id,'idempotent_replay',true);
  end if;
  select a.preparer_profile_id,a.preparer_auth_user_id into v_preparer_id,v_preparer_auth_user_id
  from public.purchase_reconciliation_annotations a
  where a.id=p_annotation_id and a.company_id=v_company_id
  for update;
  if v_preparer_id is null then
    raise exception 'Annotation not found in the active company' using errcode='42501';
  end if;
  if v_preparer_id=v_reviewer_id or v_preparer_auth_user_id=v_reviewer_auth_user_id then
    raise exception 'Preparer cannot review their own annotation' using errcode='42501';
  end if;
  insert into public.purchase_reconciliation_reviews(
    company_id,annotation_id,request_id,payload_hash,reviewer_profile_id,reviewer_auth_user_id,accounting_net_effect_decision,source_group_linkage_decision,review_note
  ) values(v_company_id,p_annotation_id,p_request_id,v_payload_hash,v_reviewer_id,v_reviewer_auth_user_id,p_accounting_net_effect_decision,p_source_group_linkage_decision,btrim(p_review_note))
  returning id into v_review_id;
  insert into public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  values(v_company_id,v_reviewer_id,p_request_id,'purchase_reconciliation_reviewed',
    jsonb_build_object('annotation_id',p_annotation_id,'review_id',v_review_id,
      'accounting_net_effect_decision',p_accounting_net_effect_decision,
      'source_group_linkage_decision',p_source_group_linkage_decision,'preparer_profile_id',v_preparer_id,
      'financial_posting_created',false));
  return jsonb_build_object('success',true,'review_id',v_review_id,'idempotent_replay',false);
end;
$function$;

revoke all on function public.rpc_prepare_purchase_reconciliation_v1(text,uuid,uuid,uuid[],uuid[],jsonb,text,text,text,text,uuid)
  from public,anon,service_role;
revoke all on function public.rpc_review_purchase_reconciliation_v1(uuid,uuid,text,text,text)
  from public,anon,service_role;
grant execute on function public.rpc_prepare_purchase_reconciliation_v1(text,uuid,uuid,uuid[],uuid[],jsonb,text,text,text,text,uuid)
  to authenticated;
grant execute on function public.rpc_review_purchase_reconciliation_v1(uuid,uuid,text,text,text)
  to authenticated;

commit;
)
     )
     or nullif(btrim(p_rationale),'') is null or length(p_rationale)>4000
     or length(coalesce(p_limitations,''))>4000
     or p_accounting_net_effect_conclusion is null
     or p_accounting_net_effect_conclusion not in ('reconciled','not_reconciled','unresolved')
     or p_source_group_linkage_conclusion is null
     or p_source_group_linkage_conclusion not in ('verified','unresolved') then
    raise exception 'Invalid reconciliation annotation payload' using errcode='22023';
  end if;
  if cardinality(p_source_ledger_entry_ids) <> (select count(distinct x) from unnest(p_source_ledger_entry_ids) x)
     or cardinality(p_source_ledger_group_ids) <> (select count(distinct x) from unnest(p_source_ledger_group_ids) x) then
    raise exception 'Duplicate source identifiers are not allowed' using errcode='22023';
  end if;
  select p.po_no into v_po_no from public.purchases p
  where p.id=p_purchase_id and p.company_id=v_company_id;
  if v_po_no is null then
    raise exception 'Purchase not found in the active company' using errcode='42501';
  end if;
  if exists (
    select 1 from unnest(p_source_ledger_entry_ids) x(id)
    where not exists(select 1 from public.ledger l where l.id=x.id and l.company_id=v_company_id and l.ref_id=p_purchase_id)
  ) then
    raise exception 'Every source Ledger entry must belong to this company and Purchase' using errcode='42501';
  end if;
  select array_agg(distinct l.entry_group_id order by l.entry_group_id)
    into v_groups
  from public.ledger l
  where l.company_id=v_company_id and l.id=any(p_source_ledger_entry_ids)
    and l.ref_id=p_purchase_id and l.entry_group_id is not null;
  if v_groups is null or v_groups is distinct from
     (select array_agg(x order by x) from unnest(p_source_ledger_group_ids) x) then
    raise exception 'Source Ledger groups must exactly match the referenced Ledger entries' using errcode='22023';
  end if;

  v_payload := jsonb_build_object(
    'case_key',btrim(p_case_key),'purchase_id',p_purchase_id,
    'ledger_entry_ids',to_jsonb(p_source_ledger_entry_ids),
    'ledger_group_ids',to_jsonb(p_source_ledger_group_ids),
    'evidence',p_evidence,
    'accounting_conclusion',p_accounting_net_effect_conclusion,
    'linkage_conclusion',p_source_group_linkage_conclusion,
    'rationale',btrim(p_rationale),'limitations',coalesce(p_limitations,''),
    'supersedes_annotation_id',p_supersedes_annotation_id
  );
  v_hash := md5(v_payload::text);
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':'||p_request_id::text,0));
  select * into v_existing from public.purchase_reconciliation_annotations
  where company_id=v_company_id and request_id=p_request_id;
  if found then
    if v_existing.payload_hash<>v_hash then
      raise exception 'Request ID reused with a different payload' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'annotation_id',v_existing.id,'revision_no',v_existing.revision_no,'idempotent_replay',true);
  end if;

  if p_supersedes_annotation_id is not null then
    select a.revision_no+1 into v_revision
    from public.purchase_reconciliation_annotations a
    where a.id=p_supersedes_annotation_id and a.company_id=v_company_id
      and a.source_purchase_id=p_purchase_id and a.case_key=btrim(p_case_key)
    for update;
    if v_revision is null then
      raise exception 'Superseded annotation must be in the same company, case, and Purchase' using errcode='42501';
    end if;
  elsif exists(select 1 from public.purchase_reconciliation_annotations a
               where a.company_id=v_company_id and a.case_key=btrim(p_case_key)) then
    raise exception 'Existing case requires an explicit supersedes reference' using errcode='55000';
  end if;

  insert into public.purchase_reconciliation_annotations(
    company_id,source_purchase_id,source_po_no,case_key,revision_no,
    supersedes_annotation_id,request_id,payload_hash,source_ledger_entry_ids,
    source_ledger_group_ids,evidence,accounting_net_effect_conclusion,
    source_group_linkage_conclusion,rationale,limitations,preparer_profile_id
  ) values (
    v_company_id,p_purchase_id,v_po_no,btrim(p_case_key),v_revision,
    p_supersedes_annotation_id,p_request_id,v_hash,p_source_ledger_entry_ids,
    p_source_ledger_group_ids,p_evidence,p_accounting_net_effect_conclusion,
    p_source_group_linkage_conclusion,btrim(p_rationale),coalesce(p_limitations,''),v_actor_id
  ) returning id into v_id;

  insert into public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  values(v_company_id,v_actor_id,p_request_id,'purchase_reconciliation_prepared',
    jsonb_build_object('annotation_id',v_id,'purchase_id',p_purchase_id,
      'case_key',btrim(p_case_key),'revision_no',v_revision,
      'accounting_net_effect_conclusion',p_accounting_net_effect_conclusion,
      'source_group_linkage_conclusion',p_source_group_linkage_conclusion,
      'supersedes_annotation_id',p_supersedes_annotation_id,
      'financial_posting_created',false));
  return jsonb_build_object('success',true,'annotation_id',v_id,'revision_no',v_revision,'idempotent_replay',false);
end;
$function$;

create or replace function public.rpc_review_purchase_reconciliation_v1(
  p_annotation_id uuid,
  p_request_id uuid,
  p_decision text,
  p_review_note text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_reviewer_id uuid;
  v_preparer_id uuid;
  v_payload_hash text;
  v_existing public.purchase_reconciliation_reviews%rowtype;
  v_review_id uuid;
begin
  if auth.uid() is null or v_company_id is null then
    raise exception 'Authenticated active company context required' using errcode='42501';
  end if;
  if not public.fn_has_manual_permission(array['purchase_reconciliation_review']::text[]) then
    raise exception 'Purchase reconciliation review permission required' using errcode='42501';
  end if;
  select p.id into v_reviewer_id
  from public.profiles p
  where p.auth_user_id=auth.uid()::text and p.company_id=v_company_id
    and coalesce(p.is_active,true) and not coalesce(p.is_deleted,false)
  order by p.created_at nulls last,p.id limit 1;
  if v_reviewer_id is null then
    raise exception 'Active company profile not found' using errcode='42501';
  end if;
  if p_request_id is null or p_annotation_id is null
     or p_decision is null or p_decision not in ('approved','rejected')
     or nullif(btrim(p_review_note),'') is null or length(p_review_note)>4000 then
    raise exception 'Invalid reconciliation review payload' using errcode='22023';
  end if;
  v_payload_hash := md5(jsonb_build_object('annotation_id',p_annotation_id,'decision',p_decision,'note',btrim(p_review_note))::text);
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':'||p_request_id::text,0));
  select * into v_existing from public.purchase_reconciliation_reviews
  where company_id=v_company_id and request_id=p_request_id;
  if found then
    if v_existing.payload_hash<>v_payload_hash then
      raise exception 'Review request ID reused with a different payload' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'review_id',v_existing.id,'idempotent_replay',true);
  end if;
  select a.preparer_profile_id into v_preparer_id
  from public.purchase_reconciliation_annotations a
  where a.id=p_annotation_id and a.company_id=v_company_id
  for update;
  if v_preparer_id is null then
    raise exception 'Annotation not found in the active company' using errcode='42501';
  end if;
  if v_preparer_id=v_reviewer_id then
    raise exception 'Preparer cannot review their own annotation' using errcode='42501';
  end if;
  insert into public.purchase_reconciliation_reviews(
    company_id,annotation_id,request_id,payload_hash,reviewer_profile_id,decision,review_note
  ) values(v_company_id,p_annotation_id,p_request_id,v_payload_hash,v_reviewer_id,p_decision,btrim(p_review_note))
  returning id into v_review_id;
  insert into public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  values(v_company_id,v_reviewer_id,p_request_id,'purchase_reconciliation_reviewed',
    jsonb_build_object('annotation_id',p_annotation_id,'review_id',v_review_id,
      'decision',p_decision,'preparer_profile_id',v_preparer_id,
      'financial_posting_created',false));
  return jsonb_build_object('success',true,'review_id',v_review_id,'idempotent_replay',false);
end;
$function$;

revoke all on function public.rpc_prepare_purchase_reconciliation_v1(text,uuid,uuid,uuid[],uuid[],jsonb,text,text,text,text,uuid)
  from public,anon,service_role;
revoke all on function public.rpc_review_purchase_reconciliation_v1(uuid,uuid,text,text,text)
  from public,anon,service_role;
grant execute on function public.rpc_prepare_purchase_reconciliation_v1(text,uuid,uuid,uuid[],uuid[],jsonb,text,text,text,text,uuid)
  to authenticated;
grant execute on function public.rpc_review_purchase_reconciliation_v1(uuid,uuid,text,text,text)
  to authenticated;

commit;
)
     )
     or length(coalesce(p_limitations,''))>4000
     or p_accounting_net_effect_conclusion is null
     or p_accounting_net_effect_conclusion not in ('reconciled','not_reconciled','unresolved')
     or p_source_group_linkage_conclusion is null
     or p_source_group_linkage_conclusion not in ('verified','unresolved') then
    raise exception 'Invalid reconciliation annotation payload' using errcode='22023';
  end if;
  if cardinality(p_source_ledger_entry_ids) <> (select count(distinct x) from unnest(p_source_ledger_entry_ids) x)
     or cardinality(p_source_ledger_group_ids) <> (select count(distinct x) from unnest(p_source_ledger_group_ids) x) then
    raise exception 'Duplicate source identifiers are not allowed' using errcode='22023';
  end if;
  select p.po_no into v_po_no from public.purchases p
  where p.id=p_purchase_id and p.company_id=v_company_id;
  if v_po_no is null then
    raise exception 'Purchase not found in the active company' using errcode='42501';
  end if;
  if exists (
    select 1 from unnest(p_source_ledger_entry_ids) x(id)
    where not exists(select 1 from public.ledger l where l.id=x.id and l.company_id=v_company_id and l.ref_id=p_purchase_id)
  ) then
    raise exception 'Every source Ledger entry must belong to this company and Purchase' using errcode='42501';
  end if;
  select array_agg(distinct l.entry_group_id order by l.entry_group_id)
    into v_groups
  from public.ledger l
  where l.company_id=v_company_id and l.id=any(p_source_ledger_entry_ids)
    and l.ref_id=p_purchase_id and l.entry_group_id is not null;
  if v_groups is null or v_groups is distinct from
     (select array_agg(x order by x) from unnest(p_source_ledger_group_ids) x) then
    raise exception 'Source Ledger groups must exactly match the referenced Ledger entries' using errcode='22023';
  end if;

  v_payload := jsonb_build_object(
    'case_key',btrim(p_case_key),'purchase_id',p_purchase_id,
    'ledger_entry_ids',to_jsonb(p_source_ledger_entry_ids),
    'ledger_group_ids',to_jsonb(p_source_ledger_group_ids),
    'evidence',p_evidence,
    'accounting_conclusion',p_accounting_net_effect_conclusion,
    'linkage_conclusion',p_source_group_linkage_conclusion,
    'rationale',btrim(p_rationale),'limitations',coalesce(p_limitations,''),
    'supersedes_annotation_id',p_supersedes_annotation_id
  );
  v_hash := md5(v_payload::text);
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':'||p_request_id::text,0));
  select * into v_existing from public.purchase_reconciliation_annotations
  where company_id=v_company_id and request_id=p_request_id;
  if found then
    if v_existing.payload_hash<>v_hash then
      raise exception 'Request ID reused with a different payload' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'annotation_id',v_existing.id,'revision_no',v_existing.revision_no,'idempotent_replay',true);
  end if;

  if p_supersedes_annotation_id is not null then
    select a.revision_no+1 into v_revision
    from public.purchase_reconciliation_annotations a
    where a.id=p_supersedes_annotation_id and a.company_id=v_company_id
      and a.source_purchase_id=p_purchase_id and a.case_key=btrim(p_case_key)
    for update;
    if v_revision is null then
      raise exception 'Superseded annotation must be in the same company, case, and Purchase' using errcode='42501';
    end if;
  elsif exists(select 1 from public.purchase_reconciliation_annotations a
               where a.company_id=v_company_id and a.case_key=btrim(p_case_key)) then
    raise exception 'Existing case requires an explicit supersedes reference' using errcode='55000';
  end if;

  insert into public.purchase_reconciliation_annotations(
    company_id,source_purchase_id,source_po_no,case_key,revision_no,
    supersedes_annotation_id,request_id,payload_hash,source_ledger_entry_ids,
    source_ledger_group_ids,evidence,accounting_net_effect_conclusion,
    source_group_linkage_conclusion,rationale,limitations,preparer_profile_id
  ) values (
    v_company_id,p_purchase_id,v_po_no,btrim(p_case_key),v_revision,
    p_supersedes_annotation_id,p_request_id,v_hash,p_source_ledger_entry_ids,
    p_source_ledger_group_ids,p_evidence,p_accounting_net_effect_conclusion,
    p_source_group_linkage_conclusion,btrim(p_rationale),coalesce(p_limitations,''),v_actor_id
  ) returning id into v_id;

  insert into public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  values(v_company_id,v_actor_id,p_request_id,'purchase_reconciliation_prepared',
    jsonb_build_object('annotation_id',v_id,'purchase_id',p_purchase_id,
      'case_key',btrim(p_case_key),'revision_no',v_revision,
      'accounting_net_effect_conclusion',p_accounting_net_effect_conclusion,
      'source_group_linkage_conclusion',p_source_group_linkage_conclusion,
      'supersedes_annotation_id',p_supersedes_annotation_id,
      'financial_posting_created',false));
  return jsonb_build_object('success',true,'annotation_id',v_id,'revision_no',v_revision,'idempotent_replay',false);
end;
$function$;

create or replace function public.rpc_review_purchase_reconciliation_v1(
  p_annotation_id uuid,
  p_request_id uuid,
  p_decision text,
  p_review_note text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_reviewer_id uuid;
  v_preparer_id uuid;
  v_payload_hash text;
  v_existing public.purchase_reconciliation_reviews%rowtype;
  v_review_id uuid;
begin
  if auth.uid() is null or v_company_id is null then
    raise exception 'Authenticated active company context required' using errcode='42501';
  end if;
  if not public.fn_has_manual_permission(array['purchase_reconciliation_review']::text[]) then
    raise exception 'Purchase reconciliation review permission required' using errcode='42501';
  end if;
  select p.id into v_reviewer_id
  from public.profiles p
  where p.auth_user_id=auth.uid()::text and p.company_id=v_company_id
    and coalesce(p.is_active,true) and not coalesce(p.is_deleted,false)
  order by p.created_at nulls last,p.id limit 1;
  if v_reviewer_id is null then
    raise exception 'Active company profile not found' using errcode='42501';
  end if;
  if p_request_id is null or p_annotation_id is null
     or p_decision is null or p_decision not in ('approved','rejected')
     or nullif(btrim(p_review_note),'') is null or length(p_review_note)>4000 then
    raise exception 'Invalid reconciliation review payload' using errcode='22023';
  end if;
  v_payload_hash := md5(jsonb_build_object('annotation_id',p_annotation_id,'decision',p_decision,'note',btrim(p_review_note))::text);
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':'||p_request_id::text,0));
  select * into v_existing from public.purchase_reconciliation_reviews
  where company_id=v_company_id and request_id=p_request_id;
  if found then
    if v_existing.payload_hash<>v_payload_hash then
      raise exception 'Review request ID reused with a different payload' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'review_id',v_existing.id,'idempotent_replay',true);
  end if;
  select a.preparer_profile_id into v_preparer_id
  from public.purchase_reconciliation_annotations a
  where a.id=p_annotation_id and a.company_id=v_company_id
  for update;
  if v_preparer_id is null then
    raise exception 'Annotation not found in the active company' using errcode='42501';
  end if;
  if v_preparer_id=v_reviewer_id then
    raise exception 'Preparer cannot review their own annotation' using errcode='42501';
  end if;
  insert into public.purchase_reconciliation_reviews(
    company_id,annotation_id,request_id,payload_hash,reviewer_profile_id,decision,review_note
  ) values(v_company_id,p_annotation_id,p_request_id,v_payload_hash,v_reviewer_id,p_decision,btrim(p_review_note))
  returning id into v_review_id;
  insert into public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  values(v_company_id,v_reviewer_id,p_request_id,'purchase_reconciliation_reviewed',
    jsonb_build_object('annotation_id',p_annotation_id,'review_id',v_review_id,
      'decision',p_decision,'preparer_profile_id',v_preparer_id,
      'financial_posting_created',false));
  return jsonb_build_object('success',true,'review_id',v_review_id,'idempotent_replay',false);
end;
$function$;

revoke all on function public.rpc_prepare_purchase_reconciliation_v1(text,uuid,uuid,uuid[],uuid[],jsonb,text,text,text,text,uuid)
  from public,anon,service_role;
revoke all on function public.rpc_review_purchase_reconciliation_v1(uuid,uuid,text,text,text)
  from public,anon,service_role;
grant execute on function public.rpc_prepare_purchase_reconciliation_v1(text,uuid,uuid,uuid[],uuid[],jsonb,text,text,text,text,uuid)
  to authenticated;
grant execute on function public.rpc_review_purchase_reconciliation_v1(uuid,uuid,text,text,text)
  to authenticated;

commit;
)
     )
     or nullif(btrim(p_rationale),'') is null or length(p_rationale)>4000
     or length(coalesce(p_limitations,''))>4000
     or p_accounting_net_effect_conclusion is null
     or p_accounting_net_effect_conclusion not in ('reconciled','not_reconciled','unresolved')
     or p_source_group_linkage_conclusion is null
     or p_source_group_linkage_conclusion not in ('verified','unresolved') then
    raise exception 'Invalid reconciliation annotation payload' using errcode='22023';
  end if;
  if cardinality(p_source_ledger_entry_ids) <> (select count(distinct x) from unnest(p_source_ledger_entry_ids) x)
     or cardinality(p_source_ledger_group_ids) <> (select count(distinct x) from unnest(p_source_ledger_group_ids) x) then
    raise exception 'Duplicate source identifiers are not allowed' using errcode='22023';
  end if;
  select p.po_no into v_po_no from public.purchases p
  where p.id=p_purchase_id and p.company_id=v_company_id;
  if v_po_no is null then
    raise exception 'Purchase not found in the active company' using errcode='42501';
  end if;
  if exists (
    select 1 from unnest(p_source_ledger_entry_ids) x(id)
    where not exists(select 1 from public.ledger l where l.id=x.id and l.company_id=v_company_id and l.ref_id=p_purchase_id)
  ) then
    raise exception 'Every source Ledger entry must belong to this company and Purchase' using errcode='42501';
  end if;
  select array_agg(distinct l.entry_group_id order by l.entry_group_id)
    into v_groups
  from public.ledger l
  where l.company_id=v_company_id and l.id=any(p_source_ledger_entry_ids)
    and l.ref_id=p_purchase_id and l.entry_group_id is not null;
  if v_groups is null or v_groups is distinct from
     (select array_agg(x order by x) from unnest(p_source_ledger_group_ids) x) then
    raise exception 'Source Ledger groups must exactly match the referenced Ledger entries' using errcode='22023';
  end if;

  v_payload := jsonb_build_object(
    'case_key',btrim(p_case_key),'purchase_id',p_purchase_id,
    'ledger_entry_ids',to_jsonb(p_source_ledger_entry_ids),
    'ledger_group_ids',to_jsonb(p_source_ledger_group_ids),
    'evidence',p_evidence,
    'accounting_conclusion',p_accounting_net_effect_conclusion,
    'linkage_conclusion',p_source_group_linkage_conclusion,
    'rationale',btrim(p_rationale),'limitations',coalesce(p_limitations,''),
    'supersedes_annotation_id',p_supersedes_annotation_id
  );
  v_hash := md5(v_payload::text);
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':'||p_request_id::text,0));
  select * into v_existing from public.purchase_reconciliation_annotations
  where company_id=v_company_id and request_id=p_request_id;
  if found then
    if v_existing.payload_hash<>v_hash then
      raise exception 'Request ID reused with a different payload' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'annotation_id',v_existing.id,'revision_no',v_existing.revision_no,'idempotent_replay',true);
  end if;

  if p_supersedes_annotation_id is not null then
    select a.revision_no+1 into v_revision
    from public.purchase_reconciliation_annotations a
    where a.id=p_supersedes_annotation_id and a.company_id=v_company_id
      and a.source_purchase_id=p_purchase_id and a.case_key=btrim(p_case_key)
    for update;
    if v_revision is null then
      raise exception 'Superseded annotation must be in the same company, case, and Purchase' using errcode='42501';
    end if;
  elsif exists(select 1 from public.purchase_reconciliation_annotations a
               where a.company_id=v_company_id and a.case_key=btrim(p_case_key)) then
    raise exception 'Existing case requires an explicit supersedes reference' using errcode='55000';
  end if;

  insert into public.purchase_reconciliation_annotations(
    company_id,source_purchase_id,source_po_no,case_key,revision_no,
    supersedes_annotation_id,request_id,payload_hash,source_ledger_entry_ids,
    source_ledger_group_ids,evidence,accounting_net_effect_conclusion,
    source_group_linkage_conclusion,rationale,limitations,preparer_profile_id
  ) values (
    v_company_id,p_purchase_id,v_po_no,btrim(p_case_key),v_revision,
    p_supersedes_annotation_id,p_request_id,v_hash,p_source_ledger_entry_ids,
    p_source_ledger_group_ids,p_evidence,p_accounting_net_effect_conclusion,
    p_source_group_linkage_conclusion,btrim(p_rationale),coalesce(p_limitations,''),v_actor_id
  ) returning id into v_id;

  insert into public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  values(v_company_id,v_actor_id,p_request_id,'purchase_reconciliation_prepared',
    jsonb_build_object('annotation_id',v_id,'purchase_id',p_purchase_id,
      'case_key',btrim(p_case_key),'revision_no',v_revision,
      'accounting_net_effect_conclusion',p_accounting_net_effect_conclusion,
      'source_group_linkage_conclusion',p_source_group_linkage_conclusion,
      'supersedes_annotation_id',p_supersedes_annotation_id,
      'financial_posting_created',false));
  return jsonb_build_object('success',true,'annotation_id',v_id,'revision_no',v_revision,'idempotent_replay',false);
end;
$function$;

create or replace function public.rpc_review_purchase_reconciliation_v1(
  p_annotation_id uuid,
  p_request_id uuid,
  p_decision text,
  p_review_note text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_reviewer_id uuid;
  v_preparer_id uuid;
  v_payload_hash text;
  v_existing public.purchase_reconciliation_reviews%rowtype;
  v_review_id uuid;
begin
  if auth.uid() is null or v_company_id is null then
    raise exception 'Authenticated active company context required' using errcode='42501';
  end if;
  if not public.fn_has_manual_permission(array['purchase_reconciliation_review']::text[]) then
    raise exception 'Purchase reconciliation review permission required' using errcode='42501';
  end if;
  select p.id into v_reviewer_id
  from public.profiles p
  where p.auth_user_id=auth.uid()::text and p.company_id=v_company_id
    and coalesce(p.is_active,true) and not coalesce(p.is_deleted,false)
  order by p.created_at nulls last,p.id limit 1;
  if v_reviewer_id is null then
    raise exception 'Active company profile not found' using errcode='42501';
  end if;
  if p_request_id is null or p_annotation_id is null
     or p_decision is null or p_decision not in ('approved','rejected')
     or nullif(btrim(p_review_note),'') is null or length(p_review_note)>4000 then
    raise exception 'Invalid reconciliation review payload' using errcode='22023';
  end if;
  v_payload_hash := md5(jsonb_build_object('annotation_id',p_annotation_id,'decision',p_decision,'note',btrim(p_review_note))::text);
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':'||p_request_id::text,0));
  select * into v_existing from public.purchase_reconciliation_reviews
  where company_id=v_company_id and request_id=p_request_id;
  if found then
    if v_existing.payload_hash<>v_payload_hash then
      raise exception 'Review request ID reused with a different payload' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'review_id',v_existing.id,'idempotent_replay',true);
  end if;
  select a.preparer_profile_id into v_preparer_id
  from public.purchase_reconciliation_annotations a
  where a.id=p_annotation_id and a.company_id=v_company_id
  for update;
  if v_preparer_id is null then
    raise exception 'Annotation not found in the active company' using errcode='42501';
  end if;
  if v_preparer_id=v_reviewer_id then
    raise exception 'Preparer cannot review their own annotation' using errcode='42501';
  end if;
  insert into public.purchase_reconciliation_reviews(
    company_id,annotation_id,request_id,payload_hash,reviewer_profile_id,decision,review_note
  ) values(v_company_id,p_annotation_id,p_request_id,v_payload_hash,v_reviewer_id,p_decision,btrim(p_review_note))
  returning id into v_review_id;
  insert into public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  values(v_company_id,v_reviewer_id,p_request_id,'purchase_reconciliation_reviewed',
    jsonb_build_object('annotation_id',p_annotation_id,'review_id',v_review_id,
      'decision',p_decision,'preparer_profile_id',v_preparer_id,
      'financial_posting_created',false));
  return jsonb_build_object('success',true,'review_id',v_review_id,'idempotent_replay',false);
end;
$function$;

revoke all on function public.rpc_prepare_purchase_reconciliation_v1(text,uuid,uuid,uuid[],uuid[],jsonb,text,text,text,text,uuid)
  from public,anon,service_role;
revoke all on function public.rpc_review_purchase_reconciliation_v1(uuid,uuid,text,text,text)
  from public,anon,service_role;
grant execute on function public.rpc_prepare_purchase_reconciliation_v1(text,uuid,uuid,uuid[],uuid[],jsonb,text,text,text,text,uuid)
  to authenticated;
grant execute on function public.rpc_review_purchase_reconciliation_v1(uuid,uuid,text,text,text)
  to authenticated;

commit;
),
  reviewer_profile_id uuid not null,
  reviewer_auth_user_id uuid not null,
  accounting_net_effect_decision text not null check (accounting_net_effect_decision in ('approved','rejected')),
  source_group_linkage_decision text not null check (source_group_linkage_decision in ('approved','rejected')),
  review_note text not null check (length(btrim(review_note)) between 1 and 4000),
  reviewed_at timestamptz not null default clock_timestamp(),
  constraint purchase_recon_review_once_uq unique(company_id,annotation_id),
  constraint purchase_recon_review_request_uq unique(company_id,request_id)
);

create index purchase_recon_annotations_purchase_history_idx
  on public.purchase_reconciliation_annotations(company_id,source_purchase_id,revision_no desc);
create index purchase_recon_reviews_annotation_idx
  on public.purchase_reconciliation_reviews(company_id,annotation_id,reviewed_at desc);

alter table public.purchase_reconciliation_annotations enable row level security;
alter table public.purchase_reconciliation_reviews enable row level security;

revoke all on table public.purchase_reconciliation_annotations
  from public, anon, authenticated, service_role;
revoke all on table public.purchase_reconciliation_reviews
  from public, anon, authenticated, service_role;

create or replace function public.fn_reject_purchase_reconciliation_mutation()
returns trigger
language plpgsql
set search_path = pg_catalog, public, pg_temp
as $function$
begin
  raise exception 'Purchase reconciliation history is append-only'
    using errcode='55000';
end;
$function$;

create trigger trg_purchase_recon_annotations_immutable
before update or delete on public.purchase_reconciliation_annotations
for each row execute function public.fn_reject_purchase_reconciliation_mutation();

create trigger trg_purchase_recon_reviews_immutable
before update or delete on public.purchase_reconciliation_reviews
for each row execute function public.fn_reject_purchase_reconciliation_mutation();

revoke all on function public.fn_reject_purchase_reconciliation_mutation()
  from public, anon, authenticated, service_role;

create or replace function public.rpc_prepare_purchase_reconciliation_v1(
  p_case_key text,
  p_request_id uuid,
  p_purchase_id uuid,
  p_source_ledger_entry_ids uuid[],
  p_source_ledger_group_ids uuid[],
  p_evidence jsonb,
  p_accounting_net_effect_conclusion text,
  p_source_group_linkage_conclusion text,
  p_rationale text,
  p_limitations text default '',
  p_supersedes_annotation_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_actor_id uuid;
  v_auth_user_id uuid := auth.uid();
  v_po_no text;
  v_payload jsonb;
  v_hash text;
  v_existing public.purchase_reconciliation_annotations%rowtype;
  v_revision integer := 1;
  v_id uuid;
  v_groups uuid[];
begin
  if auth.uid() is null or v_company_id is null then
    raise exception 'Authenticated active company context required' using errcode='42501';
  end if;
  if not public.fn_has_manual_permission(array['purchase_reconciliation_prepare']::text[]) then
    raise exception 'Purchase reconciliation preparation permission required' using errcode='42501';
  end if;
  select p.id into v_actor_id
  from public.profiles p
  where p.auth_user_id=auth.uid()::text and p.company_id=v_company_id
    and coalesce(p.is_active,true) and not coalesce(p.is_deleted,false)
  order by p.created_at nulls last,p.id limit 1;
  if v_actor_id is null then
    raise exception 'Active company profile not found' using errcode='42501';
  end if;
  if p_request_id is null or nullif(btrim(p_case_key),'') is null
     or length(btrim(p_case_key)) > 120
     or p_purchase_id is null
     or coalesce(cardinality(p_source_ledger_entry_ids),0)=0
     or coalesce(cardinality(p_source_ledger_group_ids),0)=0
     or p_evidence is null
     or case when jsonb_typeof(p_evidence)='array' then jsonb_array_length(p_evidence)=0 else true end
     or exists (
       select 1 from jsonb_array_elements(case when jsonb_typeof(p_evidence)='array' then p_evidence else '[]'::jsonb end) e
       where jsonb_typeof(e)<>'object'
          or nullif(btrim(e->>'kind'),'') is null
          or nullif(btrim(e->>'source'),'') is null
          or nullif(btrim(e->>'reference'),'') is null
          or nullif(btrim(e->>'captured_at'),'') is null
          or nullif(btrim(e->>'description'),'') is null
          or length(coalesce(e->>'description',''))>500
          or (e ? 'sha256' and (e->>'sha256') !~ '^[0-9a-fA-F]{64}$')
     )
     or p_accounting_net_effect_conclusion is null
     or p_accounting_net_effect_conclusion not in ('reconciled','not_reconciled','unresolved')
     or p_source_group_linkage_conclusion is null
     or p_source_group_linkage_conclusion not in ('verified','unresolved') then
    raise exception 'Invalid reconciliation annotation payload' using errcode='22023';
  end if;
  if cardinality(p_source_ledger_entry_ids) <> (select count(distinct x) from unnest(p_source_ledger_entry_ids) x)
     or cardinality(p_source_ledger_group_ids) <> (select count(distinct x) from unnest(p_source_ledger_group_ids) x) then
    raise exception 'Duplicate source identifiers are not allowed' using errcode='22023';
  end if;
  select p.po_no into v_po_no from public.purchases p
  where p.id=p_purchase_id and p.company_id=v_company_id;
  if v_po_no is null then
    raise exception 'Purchase not found in the active company' using errcode='42501';
  end if;
  if exists (
    select 1 from unnest(p_source_ledger_entry_ids) x(id)
    where not exists(select 1 from public.ledger l where l.id=x.id and l.company_id=v_company_id and l.ref_id=p_purchase_id)
  ) then
    raise exception 'Every source Ledger entry must belong to this company and Purchase' using errcode='42501';
  end if;
  select array_agg(distinct l.entry_group_id order by l.entry_group_id)
    into v_groups
  from public.ledger l
  where l.company_id=v_company_id and l.id=any(p_source_ledger_entry_ids)
    and l.ref_id=p_purchase_id and l.entry_group_id is not null;
  if v_groups is null or v_groups is distinct from
     (select array_agg(x order by x) from unnest(p_source_ledger_group_ids) x) then
    raise exception 'Source Ledger groups must exactly match the referenced Ledger entries' using errcode='22023';
  end if;

  v_payload := jsonb_build_object(
    'case_key',btrim(p_case_key),'purchase_id',p_purchase_id,
    'ledger_entry_ids',to_jsonb(p_source_ledger_entry_ids),
    'ledger_group_ids',to_jsonb(p_source_ledger_group_ids),
    'evidence',p_evidence,
    'accounting_conclusion',p_accounting_net_effect_conclusion,
    'linkage_conclusion',p_source_group_linkage_conclusion,
    'rationale',btrim(p_rationale),'limitations',coalesce(p_limitations,''),
    'supersedes_annotation_id',p_supersedes_annotation_id
  );
  v_hash := md5(v_payload::text);
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':'||p_request_id::text,0));
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':case:'||btrim(p_case_key),0));
  select * into v_existing from public.purchase_reconciliation_annotations
  where company_id=v_company_id and request_id=p_request_id;
  if found then
    if v_existing.payload_hash<>v_hash then
      raise exception 'Request ID reused with a different payload' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'annotation_id',v_existing.id,'revision_no',v_existing.revision_no,'idempotent_replay',true);
  end if;

  if p_supersedes_annotation_id is not null then
    select a.revision_no+1 into v_revision
    from public.purchase_reconciliation_annotations a
    where a.id=p_supersedes_annotation_id and a.company_id=v_company_id
      and a.source_purchase_id=p_purchase_id and a.case_key=btrim(p_case_key)
    for update;
    if v_revision is null then
      raise exception 'Superseded annotation must be in the same company, case, and Purchase' using errcode='42501';
    end if;
  elsif exists(select 1 from public.purchase_reconciliation_annotations a
               where a.company_id=v_company_id and a.case_key=btrim(p_case_key)) then
    raise exception 'Existing case requires an explicit supersedes reference' using errcode='55000';
  end if;

  insert into public.purchase_reconciliation_annotations(
    company_id,source_purchase_id,source_po_no,case_key,revision_no,
    supersedes_annotation_id,request_id,payload_hash,source_ledger_entry_ids,
    source_ledger_group_ids,evidence,accounting_net_effect_conclusion,
    source_group_linkage_conclusion,rationale,limitations,preparer_profile_id,preparer_auth_user_id
  ) values (
    v_company_id,p_purchase_id,v_po_no,btrim(p_case_key),v_revision,
    p_supersedes_annotation_id,p_request_id,v_hash,p_source_ledger_entry_ids,
    p_source_ledger_group_ids,p_evidence,p_accounting_net_effect_conclusion,
    p_source_group_linkage_conclusion,btrim(p_rationale),coalesce(p_limitations,''),v_actor_id,v_auth_user_id
  ) returning id into v_id;

  insert into public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  values(v_company_id,v_actor_id,p_request_id,'purchase_reconciliation_prepared',
    jsonb_build_object('annotation_id',v_id,'purchase_id',p_purchase_id,
      'case_key',btrim(p_case_key),'revision_no',v_revision,
      'accounting_net_effect_conclusion',p_accounting_net_effect_conclusion,
      'source_group_linkage_conclusion',p_source_group_linkage_conclusion,
      'supersedes_annotation_id',p_supersedes_annotation_id,
      'financial_posting_created',false));
  return jsonb_build_object('success',true,'annotation_id',v_id,'revision_no',v_revision,'idempotent_replay',false);
end;
$function$;

create or replace function public.rpc_review_purchase_reconciliation_v1(
  p_annotation_id uuid,
  p_request_id uuid,
  p_accounting_net_effect_decision text,
  p_source_group_linkage_decision text,
  p_review_note text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_reviewer_id uuid;
  v_reviewer_auth_user_id uuid := auth.uid();
  v_preparer_id uuid;
  v_preparer_auth_user_id uuid;
  v_payload_hash text;
  v_existing public.purchase_reconciliation_reviews%rowtype;
  v_review_id uuid;
begin
  if auth.uid() is null or v_company_id is null then
    raise exception 'Authenticated active company context required' using errcode='42501';
  end if;
  if not public.fn_has_manual_permission(array['purchase_reconciliation_review']::text[]) then
    raise exception 'Purchase reconciliation review permission required' using errcode='42501';
  end if;
  select p.id into v_reviewer_id
  from public.profiles p
  where p.auth_user_id=auth.uid()::text and p.company_id=v_company_id
    and coalesce(p.is_active,true) and not coalesce(p.is_deleted,false)
  order by p.created_at nulls last,p.id limit 1;
  if v_reviewer_id is null then
    raise exception 'Active company profile not found' using errcode='42501';
  end if;
  if p_request_id is null or p_annotation_id is null
     or p_accounting_net_effect_decision is null or p_accounting_net_effect_decision not in ('approved','rejected')
     or p_source_group_linkage_decision is null or p_source_group_linkage_decision not in ('approved','rejected')
     or nullif(btrim(p_review_note),'') is null or length(p_review_note)>4000 then
    raise exception 'Invalid reconciliation review payload' using errcode='22023';
  end if;
  v_payload_hash := md5(jsonb_build_object('annotation_id',p_annotation_id,'accounting_decision',p_accounting_net_effect_decision,'linkage_decision',p_source_group_linkage_decision,'note',btrim(p_review_note))::text);
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':'||p_request_id::text,0));
  select * into v_existing from public.purchase_reconciliation_reviews
  where company_id=v_company_id and request_id=p_request_id;
  if found then
    if v_existing.payload_hash<>v_payload_hash then
      raise exception 'Review request ID reused with a different payload' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'review_id',v_existing.id,'idempotent_replay',true);
  end if;
  select a.preparer_profile_id,a.preparer_auth_user_id into v_preparer_id,v_preparer_auth_user_id
  from public.purchase_reconciliation_annotations a
  where a.id=p_annotation_id and a.company_id=v_company_id
  for update;
  if v_preparer_id is null then
    raise exception 'Annotation not found in the active company' using errcode='42501';
  end if;
  if v_preparer_id=v_reviewer_id or v_preparer_auth_user_id=v_reviewer_auth_user_id then
    raise exception 'Preparer cannot review their own annotation' using errcode='42501';
  end if;
  insert into public.purchase_reconciliation_reviews(
    company_id,annotation_id,request_id,payload_hash,reviewer_profile_id,reviewer_auth_user_id,accounting_net_effect_decision,source_group_linkage_decision,review_note
  ) values(v_company_id,p_annotation_id,p_request_id,v_payload_hash,v_reviewer_id,v_reviewer_auth_user_id,p_accounting_net_effect_decision,p_source_group_linkage_decision,btrim(p_review_note))
  returning id into v_review_id;
  insert into public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  values(v_company_id,v_reviewer_id,p_request_id,'purchase_reconciliation_reviewed',
    jsonb_build_object('annotation_id',p_annotation_id,'review_id',v_review_id,
      'accounting_net_effect_decision',p_accounting_net_effect_decision,
      'source_group_linkage_decision',p_source_group_linkage_decision,'preparer_profile_id',v_preparer_id,
      'financial_posting_created',false));
  return jsonb_build_object('success',true,'review_id',v_review_id,'idempotent_replay',false);
end;
$function$;

revoke all on function public.rpc_prepare_purchase_reconciliation_v1(text,uuid,uuid,uuid[],uuid[],jsonb,text,text,text,text,uuid)
  from public,anon,service_role;
revoke all on function public.rpc_review_purchase_reconciliation_v1(uuid,uuid,text,text,text)
  from public,anon,service_role;
grant execute on function public.rpc_prepare_purchase_reconciliation_v1(text,uuid,uuid,uuid[],uuid[],jsonb,text,text,text,text,uuid)
  to authenticated;
grant execute on function public.rpc_review_purchase_reconciliation_v1(uuid,uuid,text,text,text)
  to authenticated;

commit;
)
     )
     or nullif(btrim(p_rationale),'') is null or length(p_rationale)>4000
     or length(coalesce(p_limitations,''))>4000
     or p_accounting_net_effect_conclusion is null
     or p_accounting_net_effect_conclusion not in ('reconciled','not_reconciled','unresolved')
     or p_source_group_linkage_conclusion is null
     or p_source_group_linkage_conclusion not in ('verified','unresolved') then
    raise exception 'Invalid reconciliation annotation payload' using errcode='22023';
  end if;
  if cardinality(p_source_ledger_entry_ids) <> (select count(distinct x) from unnest(p_source_ledger_entry_ids) x)
     or cardinality(p_source_ledger_group_ids) <> (select count(distinct x) from unnest(p_source_ledger_group_ids) x) then
    raise exception 'Duplicate source identifiers are not allowed' using errcode='22023';
  end if;
  select p.po_no into v_po_no from public.purchases p
  where p.id=p_purchase_id and p.company_id=v_company_id;
  if v_po_no is null then
    raise exception 'Purchase not found in the active company' using errcode='42501';
  end if;
  if exists (
    select 1 from unnest(p_source_ledger_entry_ids) x(id)
    where not exists(select 1 from public.ledger l where l.id=x.id and l.company_id=v_company_id and l.ref_id=p_purchase_id)
  ) then
    raise exception 'Every source Ledger entry must belong to this company and Purchase' using errcode='42501';
  end if;
  select array_agg(distinct l.entry_group_id order by l.entry_group_id)
    into v_groups
  from public.ledger l
  where l.company_id=v_company_id and l.id=any(p_source_ledger_entry_ids)
    and l.ref_id=p_purchase_id and l.entry_group_id is not null;
  if v_groups is null or v_groups is distinct from
     (select array_agg(x order by x) from unnest(p_source_ledger_group_ids) x) then
    raise exception 'Source Ledger groups must exactly match the referenced Ledger entries' using errcode='22023';
  end if;

  v_payload := jsonb_build_object(
    'case_key',btrim(p_case_key),'purchase_id',p_purchase_id,
    'ledger_entry_ids',to_jsonb(p_source_ledger_entry_ids),
    'ledger_group_ids',to_jsonb(p_source_ledger_group_ids),
    'evidence',p_evidence,
    'accounting_conclusion',p_accounting_net_effect_conclusion,
    'linkage_conclusion',p_source_group_linkage_conclusion,
    'rationale',btrim(p_rationale),'limitations',coalesce(p_limitations,''),
    'supersedes_annotation_id',p_supersedes_annotation_id
  );
  v_hash := md5(v_payload::text);
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':'||p_request_id::text,0));
  select * into v_existing from public.purchase_reconciliation_annotations
  where company_id=v_company_id and request_id=p_request_id;
  if found then
    if v_existing.payload_hash<>v_hash then
      raise exception 'Request ID reused with a different payload' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'annotation_id',v_existing.id,'revision_no',v_existing.revision_no,'idempotent_replay',true);
  end if;

  if p_supersedes_annotation_id is not null then
    select a.revision_no+1 into v_revision
    from public.purchase_reconciliation_annotations a
    where a.id=p_supersedes_annotation_id and a.company_id=v_company_id
      and a.source_purchase_id=p_purchase_id and a.case_key=btrim(p_case_key)
    for update;
    if v_revision is null then
      raise exception 'Superseded annotation must be in the same company, case, and Purchase' using errcode='42501';
    end if;
  elsif exists(select 1 from public.purchase_reconciliation_annotations a
               where a.company_id=v_company_id and a.case_key=btrim(p_case_key)) then
    raise exception 'Existing case requires an explicit supersedes reference' using errcode='55000';
  end if;

  insert into public.purchase_reconciliation_annotations(
    company_id,source_purchase_id,source_po_no,case_key,revision_no,
    supersedes_annotation_id,request_id,payload_hash,source_ledger_entry_ids,
    source_ledger_group_ids,evidence,accounting_net_effect_conclusion,
    source_group_linkage_conclusion,rationale,limitations,preparer_profile_id
  ) values (
    v_company_id,p_purchase_id,v_po_no,btrim(p_case_key),v_revision,
    p_supersedes_annotation_id,p_request_id,v_hash,p_source_ledger_entry_ids,
    p_source_ledger_group_ids,p_evidence,p_accounting_net_effect_conclusion,
    p_source_group_linkage_conclusion,btrim(p_rationale),coalesce(p_limitations,''),v_actor_id
  ) returning id into v_id;

  insert into public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  values(v_company_id,v_actor_id,p_request_id,'purchase_reconciliation_prepared',
    jsonb_build_object('annotation_id',v_id,'purchase_id',p_purchase_id,
      'case_key',btrim(p_case_key),'revision_no',v_revision,
      'accounting_net_effect_conclusion',p_accounting_net_effect_conclusion,
      'source_group_linkage_conclusion',p_source_group_linkage_conclusion,
      'supersedes_annotation_id',p_supersedes_annotation_id,
      'financial_posting_created',false));
  return jsonb_build_object('success',true,'annotation_id',v_id,'revision_no',v_revision,'idempotent_replay',false);
end;
$function$;

create or replace function public.rpc_review_purchase_reconciliation_v1(
  p_annotation_id uuid,
  p_request_id uuid,
  p_decision text,
  p_review_note text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_reviewer_id uuid;
  v_preparer_id uuid;
  v_payload_hash text;
  v_existing public.purchase_reconciliation_reviews%rowtype;
  v_review_id uuid;
begin
  if auth.uid() is null or v_company_id is null then
    raise exception 'Authenticated active company context required' using errcode='42501';
  end if;
  if not public.fn_has_manual_permission(array['purchase_reconciliation_review']::text[]) then
    raise exception 'Purchase reconciliation review permission required' using errcode='42501';
  end if;
  select p.id into v_reviewer_id
  from public.profiles p
  where p.auth_user_id=auth.uid()::text and p.company_id=v_company_id
    and coalesce(p.is_active,true) and not coalesce(p.is_deleted,false)
  order by p.created_at nulls last,p.id limit 1;
  if v_reviewer_id is null then
    raise exception 'Active company profile not found' using errcode='42501';
  end if;
  if p_request_id is null or p_annotation_id is null
     or p_decision is null or p_decision not in ('approved','rejected')
     or nullif(btrim(p_review_note),'') is null or length(p_review_note)>4000 then
    raise exception 'Invalid reconciliation review payload' using errcode='22023';
  end if;
  v_payload_hash := md5(jsonb_build_object('annotation_id',p_annotation_id,'decision',p_decision,'note',btrim(p_review_note))::text);
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':'||p_request_id::text,0));
  select * into v_existing from public.purchase_reconciliation_reviews
  where company_id=v_company_id and request_id=p_request_id;
  if found then
    if v_existing.payload_hash<>v_payload_hash then
      raise exception 'Review request ID reused with a different payload' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'review_id',v_existing.id,'idempotent_replay',true);
  end if;
  select a.preparer_profile_id into v_preparer_id
  from public.purchase_reconciliation_annotations a
  where a.id=p_annotation_id and a.company_id=v_company_id
  for update;
  if v_preparer_id is null then
    raise exception 'Annotation not found in the active company' using errcode='42501';
  end if;
  if v_preparer_id=v_reviewer_id then
    raise exception 'Preparer cannot review their own annotation' using errcode='42501';
  end if;
  insert into public.purchase_reconciliation_reviews(
    company_id,annotation_id,request_id,payload_hash,reviewer_profile_id,decision,review_note
  ) values(v_company_id,p_annotation_id,p_request_id,v_payload_hash,v_reviewer_id,p_decision,btrim(p_review_note))
  returning id into v_review_id;
  insert into public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  values(v_company_id,v_reviewer_id,p_request_id,'purchase_reconciliation_reviewed',
    jsonb_build_object('annotation_id',p_annotation_id,'review_id',v_review_id,
      'decision',p_decision,'preparer_profile_id',v_preparer_id,
      'financial_posting_created',false));
  return jsonb_build_object('success',true,'review_id',v_review_id,'idempotent_replay',false);
end;
$function$;

revoke all on function public.rpc_prepare_purchase_reconciliation_v1(text,uuid,uuid,uuid[],uuid[],jsonb,text,text,text,text,uuid)
  from public,anon,service_role;
revoke all on function public.rpc_review_purchase_reconciliation_v1(uuid,uuid,text,text,text)
  from public,anon,service_role;
grant execute on function public.rpc_prepare_purchase_reconciliation_v1(text,uuid,uuid,uuid[],uuid[],jsonb,text,text,text,text,uuid)
  to authenticated;
grant execute on function public.rpc_review_purchase_reconciliation_v1(uuid,uuid,text,text,text)
  to authenticated;

commit;
)
     )
     or length(coalesce(p_limitations,''))>4000
     or p_accounting_net_effect_conclusion is null
     or p_accounting_net_effect_conclusion not in ('reconciled','not_reconciled','unresolved')
     or p_source_group_linkage_conclusion is null
     or p_source_group_linkage_conclusion not in ('verified','unresolved') then
    raise exception 'Invalid reconciliation annotation payload' using errcode='22023';
  end if;
  if cardinality(p_source_ledger_entry_ids) <> (select count(distinct x) from unnest(p_source_ledger_entry_ids) x)
     or cardinality(p_source_ledger_group_ids) <> (select count(distinct x) from unnest(p_source_ledger_group_ids) x) then
    raise exception 'Duplicate source identifiers are not allowed' using errcode='22023';
  end if;
  select p.po_no into v_po_no from public.purchases p
  where p.id=p_purchase_id and p.company_id=v_company_id;
  if v_po_no is null then
    raise exception 'Purchase not found in the active company' using errcode='42501';
  end if;
  if exists (
    select 1 from unnest(p_source_ledger_entry_ids) x(id)
    where not exists(select 1 from public.ledger l where l.id=x.id and l.company_id=v_company_id and l.ref_id=p_purchase_id)
  ) then
    raise exception 'Every source Ledger entry must belong to this company and Purchase' using errcode='42501';
  end if;
  select array_agg(distinct l.entry_group_id order by l.entry_group_id)
    into v_groups
  from public.ledger l
  where l.company_id=v_company_id and l.id=any(p_source_ledger_entry_ids)
    and l.ref_id=p_purchase_id and l.entry_group_id is not null;
  if v_groups is null or v_groups is distinct from
     (select array_agg(x order by x) from unnest(p_source_ledger_group_ids) x) then
    raise exception 'Source Ledger groups must exactly match the referenced Ledger entries' using errcode='22023';
  end if;

  v_payload := jsonb_build_object(
    'case_key',btrim(p_case_key),'purchase_id',p_purchase_id,
    'ledger_entry_ids',to_jsonb(p_source_ledger_entry_ids),
    'ledger_group_ids',to_jsonb(p_source_ledger_group_ids),
    'evidence',p_evidence,
    'accounting_conclusion',p_accounting_net_effect_conclusion,
    'linkage_conclusion',p_source_group_linkage_conclusion,
    'rationale',btrim(p_rationale),'limitations',coalesce(p_limitations,''),
    'supersedes_annotation_id',p_supersedes_annotation_id
  );
  v_hash := md5(v_payload::text);
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':'||p_request_id::text,0));
  select * into v_existing from public.purchase_reconciliation_annotations
  where company_id=v_company_id and request_id=p_request_id;
  if found then
    if v_existing.payload_hash<>v_hash then
      raise exception 'Request ID reused with a different payload' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'annotation_id',v_existing.id,'revision_no',v_existing.revision_no,'idempotent_replay',true);
  end if;

  if p_supersedes_annotation_id is not null then
    select a.revision_no+1 into v_revision
    from public.purchase_reconciliation_annotations a
    where a.id=p_supersedes_annotation_id and a.company_id=v_company_id
      and a.source_purchase_id=p_purchase_id and a.case_key=btrim(p_case_key)
    for update;
    if v_revision is null then
      raise exception 'Superseded annotation must be in the same company, case, and Purchase' using errcode='42501';
    end if;
  elsif exists(select 1 from public.purchase_reconciliation_annotations a
               where a.company_id=v_company_id and a.case_key=btrim(p_case_key)) then
    raise exception 'Existing case requires an explicit supersedes reference' using errcode='55000';
  end if;

  insert into public.purchase_reconciliation_annotations(
    company_id,source_purchase_id,source_po_no,case_key,revision_no,
    supersedes_annotation_id,request_id,payload_hash,source_ledger_entry_ids,
    source_ledger_group_ids,evidence,accounting_net_effect_conclusion,
    source_group_linkage_conclusion,rationale,limitations,preparer_profile_id
  ) values (
    v_company_id,p_purchase_id,v_po_no,btrim(p_case_key),v_revision,
    p_supersedes_annotation_id,p_request_id,v_hash,p_source_ledger_entry_ids,
    p_source_ledger_group_ids,p_evidence,p_accounting_net_effect_conclusion,
    p_source_group_linkage_conclusion,btrim(p_rationale),coalesce(p_limitations,''),v_actor_id
  ) returning id into v_id;

  insert into public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  values(v_company_id,v_actor_id,p_request_id,'purchase_reconciliation_prepared',
    jsonb_build_object('annotation_id',v_id,'purchase_id',p_purchase_id,
      'case_key',btrim(p_case_key),'revision_no',v_revision,
      'accounting_net_effect_conclusion',p_accounting_net_effect_conclusion,
      'source_group_linkage_conclusion',p_source_group_linkage_conclusion,
      'supersedes_annotation_id',p_supersedes_annotation_id,
      'financial_posting_created',false));
  return jsonb_build_object('success',true,'annotation_id',v_id,'revision_no',v_revision,'idempotent_replay',false);
end;
$function$;

create or replace function public.rpc_review_purchase_reconciliation_v1(
  p_annotation_id uuid,
  p_request_id uuid,
  p_decision text,
  p_review_note text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_reviewer_id uuid;
  v_preparer_id uuid;
  v_payload_hash text;
  v_existing public.purchase_reconciliation_reviews%rowtype;
  v_review_id uuid;
begin
  if auth.uid() is null or v_company_id is null then
    raise exception 'Authenticated active company context required' using errcode='42501';
  end if;
  if not public.fn_has_manual_permission(array['purchase_reconciliation_review']::text[]) then
    raise exception 'Purchase reconciliation review permission required' using errcode='42501';
  end if;
  select p.id into v_reviewer_id
  from public.profiles p
  where p.auth_user_id=auth.uid()::text and p.company_id=v_company_id
    and coalesce(p.is_active,true) and not coalesce(p.is_deleted,false)
  order by p.created_at nulls last,p.id limit 1;
  if v_reviewer_id is null then
    raise exception 'Active company profile not found' using errcode='42501';
  end if;
  if p_request_id is null or p_annotation_id is null
     or p_decision is null or p_decision not in ('approved','rejected')
     or nullif(btrim(p_review_note),'') is null or length(p_review_note)>4000 then
    raise exception 'Invalid reconciliation review payload' using errcode='22023';
  end if;
  v_payload_hash := md5(jsonb_build_object('annotation_id',p_annotation_id,'decision',p_decision,'note',btrim(p_review_note))::text);
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':'||p_request_id::text,0));
  select * into v_existing from public.purchase_reconciliation_reviews
  where company_id=v_company_id and request_id=p_request_id;
  if found then
    if v_existing.payload_hash<>v_payload_hash then
      raise exception 'Review request ID reused with a different payload' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'review_id',v_existing.id,'idempotent_replay',true);
  end if;
  select a.preparer_profile_id into v_preparer_id
  from public.purchase_reconciliation_annotations a
  where a.id=p_annotation_id and a.company_id=v_company_id
  for update;
  if v_preparer_id is null then
    raise exception 'Annotation not found in the active company' using errcode='42501';
  end if;
  if v_preparer_id=v_reviewer_id then
    raise exception 'Preparer cannot review their own annotation' using errcode='42501';
  end if;
  insert into public.purchase_reconciliation_reviews(
    company_id,annotation_id,request_id,payload_hash,reviewer_profile_id,decision,review_note
  ) values(v_company_id,p_annotation_id,p_request_id,v_payload_hash,v_reviewer_id,p_decision,btrim(p_review_note))
  returning id into v_review_id;
  insert into public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  values(v_company_id,v_reviewer_id,p_request_id,'purchase_reconciliation_reviewed',
    jsonb_build_object('annotation_id',p_annotation_id,'review_id',v_review_id,
      'decision',p_decision,'preparer_profile_id',v_preparer_id,
      'financial_posting_created',false));
  return jsonb_build_object('success',true,'review_id',v_review_id,'idempotent_replay',false);
end;
$function$;

revoke all on function public.rpc_prepare_purchase_reconciliation_v1(text,uuid,uuid,uuid[],uuid[],jsonb,text,text,text,text,uuid)
  from public,anon,service_role;
revoke all on function public.rpc_review_purchase_reconciliation_v1(uuid,uuid,text,text,text)
  from public,anon,service_role;
grant execute on function public.rpc_prepare_purchase_reconciliation_v1(text,uuid,uuid,uuid[],uuid[],jsonb,text,text,text,text,uuid)
  to authenticated;
grant execute on function public.rpc_review_purchase_reconciliation_v1(uuid,uuid,text,text,text)
  to authenticated;

commit;
)
     )
     or nullif(btrim(p_rationale),'') is null or length(p_rationale)>4000
     or length(coalesce(p_limitations,''))>4000
     or p_accounting_net_effect_conclusion is null
     or p_accounting_net_effect_conclusion not in ('reconciled','not_reconciled','unresolved')
     or p_source_group_linkage_conclusion is null
     or p_source_group_linkage_conclusion not in ('verified','unresolved') then
    raise exception 'Invalid reconciliation annotation payload' using errcode='22023';
  end if;
  if cardinality(p_source_ledger_entry_ids) <> (select count(distinct x) from unnest(p_source_ledger_entry_ids) x)
     or cardinality(p_source_ledger_group_ids) <> (select count(distinct x) from unnest(p_source_ledger_group_ids) x) then
    raise exception 'Duplicate source identifiers are not allowed' using errcode='22023';
  end if;
  select p.po_no into v_po_no from public.purchases p
  where p.id=p_purchase_id and p.company_id=v_company_id;
  if v_po_no is null then
    raise exception 'Purchase not found in the active company' using errcode='42501';
  end if;
  if exists (
    select 1 from unnest(p_source_ledger_entry_ids) x(id)
    where not exists(select 1 from public.ledger l where l.id=x.id and l.company_id=v_company_id and l.ref_id=p_purchase_id)
  ) then
    raise exception 'Every source Ledger entry must belong to this company and Purchase' using errcode='42501';
  end if;
  select array_agg(distinct l.entry_group_id order by l.entry_group_id)
    into v_groups
  from public.ledger l
  where l.company_id=v_company_id and l.id=any(p_source_ledger_entry_ids)
    and l.ref_id=p_purchase_id and l.entry_group_id is not null;
  if v_groups is null or v_groups is distinct from
     (select array_agg(x order by x) from unnest(p_source_ledger_group_ids) x) then
    raise exception 'Source Ledger groups must exactly match the referenced Ledger entries' using errcode='22023';
  end if;

  v_payload := jsonb_build_object(
    'case_key',btrim(p_case_key),'purchase_id',p_purchase_id,
    'ledger_entry_ids',to_jsonb(p_source_ledger_entry_ids),
    'ledger_group_ids',to_jsonb(p_source_ledger_group_ids),
    'evidence',p_evidence,
    'accounting_conclusion',p_accounting_net_effect_conclusion,
    'linkage_conclusion',p_source_group_linkage_conclusion,
    'rationale',btrim(p_rationale),'limitations',coalesce(p_limitations,''),
    'supersedes_annotation_id',p_supersedes_annotation_id
  );
  v_hash := md5(v_payload::text);
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':'||p_request_id::text,0));
  select * into v_existing from public.purchase_reconciliation_annotations
  where company_id=v_company_id and request_id=p_request_id;
  if found then
    if v_existing.payload_hash<>v_hash then
      raise exception 'Request ID reused with a different payload' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'annotation_id',v_existing.id,'revision_no',v_existing.revision_no,'idempotent_replay',true);
  end if;

  if p_supersedes_annotation_id is not null then
    select a.revision_no+1 into v_revision
    from public.purchase_reconciliation_annotations a
    where a.id=p_supersedes_annotation_id and a.company_id=v_company_id
      and a.source_purchase_id=p_purchase_id and a.case_key=btrim(p_case_key)
    for update;
    if v_revision is null then
      raise exception 'Superseded annotation must be in the same company, case, and Purchase' using errcode='42501';
    end if;
  elsif exists(select 1 from public.purchase_reconciliation_annotations a
               where a.company_id=v_company_id and a.case_key=btrim(p_case_key)) then
    raise exception 'Existing case requires an explicit supersedes reference' using errcode='55000';
  end if;

  insert into public.purchase_reconciliation_annotations(
    company_id,source_purchase_id,source_po_no,case_key,revision_no,
    supersedes_annotation_id,request_id,payload_hash,source_ledger_entry_ids,
    source_ledger_group_ids,evidence,accounting_net_effect_conclusion,
    source_group_linkage_conclusion,rationale,limitations,preparer_profile_id
  ) values (
    v_company_id,p_purchase_id,v_po_no,btrim(p_case_key),v_revision,
    p_supersedes_annotation_id,p_request_id,v_hash,p_source_ledger_entry_ids,
    p_source_ledger_group_ids,p_evidence,p_accounting_net_effect_conclusion,
    p_source_group_linkage_conclusion,btrim(p_rationale),coalesce(p_limitations,''),v_actor_id
  ) returning id into v_id;

  insert into public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  values(v_company_id,v_actor_id,p_request_id,'purchase_reconciliation_prepared',
    jsonb_build_object('annotation_id',v_id,'purchase_id',p_purchase_id,
      'case_key',btrim(p_case_key),'revision_no',v_revision,
      'accounting_net_effect_conclusion',p_accounting_net_effect_conclusion,
      'source_group_linkage_conclusion',p_source_group_linkage_conclusion,
      'supersedes_annotation_id',p_supersedes_annotation_id,
      'financial_posting_created',false));
  return jsonb_build_object('success',true,'annotation_id',v_id,'revision_no',v_revision,'idempotent_replay',false);
end;
$function$;

create or replace function public.rpc_review_purchase_reconciliation_v1(
  p_annotation_id uuid,
  p_request_id uuid,
  p_decision text,
  p_review_note text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_company_id uuid := public.current_company_id();
  v_reviewer_id uuid;
  v_preparer_id uuid;
  v_payload_hash text;
  v_existing public.purchase_reconciliation_reviews%rowtype;
  v_review_id uuid;
begin
  if auth.uid() is null or v_company_id is null then
    raise exception 'Authenticated active company context required' using errcode='42501';
  end if;
  if not public.fn_has_manual_permission(array['purchase_reconciliation_review']::text[]) then
    raise exception 'Purchase reconciliation review permission required' using errcode='42501';
  end if;
  select p.id into v_reviewer_id
  from public.profiles p
  where p.auth_user_id=auth.uid()::text and p.company_id=v_company_id
    and coalesce(p.is_active,true) and not coalesce(p.is_deleted,false)
  order by p.created_at nulls last,p.id limit 1;
  if v_reviewer_id is null then
    raise exception 'Active company profile not found' using errcode='42501';
  end if;
  if p_request_id is null or p_annotation_id is null
     or p_decision is null or p_decision not in ('approved','rejected')
     or nullif(btrim(p_review_note),'') is null or length(p_review_note)>4000 then
    raise exception 'Invalid reconciliation review payload' using errcode='22023';
  end if;
  v_payload_hash := md5(jsonb_build_object('annotation_id',p_annotation_id,'decision',p_decision,'note',btrim(p_review_note))::text);
  perform pg_advisory_xact_lock(hashtextextended(v_company_id::text||':'||p_request_id::text,0));
  select * into v_existing from public.purchase_reconciliation_reviews
  where company_id=v_company_id and request_id=p_request_id;
  if found then
    if v_existing.payload_hash<>v_payload_hash then
      raise exception 'Review request ID reused with a different payload' using errcode='22023';
    end if;
    return jsonb_build_object('success',true,'review_id',v_existing.id,'idempotent_replay',true);
  end if;
  select a.preparer_profile_id into v_preparer_id
  from public.purchase_reconciliation_annotations a
  where a.id=p_annotation_id and a.company_id=v_company_id
  for update;
  if v_preparer_id is null then
    raise exception 'Annotation not found in the active company' using errcode='42501';
  end if;
  if v_preparer_id=v_reviewer_id then
    raise exception 'Preparer cannot review their own annotation' using errcode='42501';
  end if;
  insert into public.purchase_reconciliation_reviews(
    company_id,annotation_id,request_id,payload_hash,reviewer_profile_id,decision,review_note
  ) values(v_company_id,p_annotation_id,p_request_id,v_payload_hash,v_reviewer_id,p_decision,btrim(p_review_note))
  returning id into v_review_id;
  insert into public.audit_events(company_id,user_id,request_id,event_name,payload_json)
  values(v_company_id,v_reviewer_id,p_request_id,'purchase_reconciliation_reviewed',
    jsonb_build_object('annotation_id',p_annotation_id,'review_id',v_review_id,
      'decision',p_decision,'preparer_profile_id',v_preparer_id,
      'financial_posting_created',false));
  return jsonb_build_object('success',true,'review_id',v_review_id,'idempotent_replay',false);
end;
$function$;

revoke all on function public.rpc_prepare_purchase_reconciliation_v1(text,uuid,uuid,uuid[],uuid[],jsonb,text,text,text,text,uuid)
  from public,anon,service_role;
revoke all on function public.rpc_review_purchase_reconciliation_v1(uuid,uuid,text,text,text)
  from public,anon,service_role;
grant execute on function public.rpc_prepare_purchase_reconciliation_v1(text,uuid,uuid,uuid[],uuid[],jsonb,text,text,text,text,uuid)
  to authenticated;
grant execute on function public.rpc_review_purchase_reconciliation_v1(uuid,uuid,text,text,text)
  to authenticated;

commit;
