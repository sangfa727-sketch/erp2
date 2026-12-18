-- ERP2 Manual System security contract tests.
-- Run after the production security migrations are applied.
-- The integration section uses synthetic rows inside a transaction and rolls everything back.

do $manual_test$
declare
  v_policy text;
  v_company_id uuid;
  v_company_name text;
  v_company_lookup jsonb;
  v_delete_function text;
  v_telegram_function text;
  v_missing_company_tables text;
begin
  -- Company deletion must clean up tenant-owned Auth users without deleting a
  -- shared identity that is still linked to another company.
  select pg_get_functiondef('public.fn_delete_own_account()'::regprocedure)
    into v_delete_function;
  if position('delete from auth.users' in lower(v_delete_function)) = 0
     or position('auth_user_id' in lower(v_delete_function)) = 0
     or position('company_id <> v_company_id' in lower(v_delete_function)) = 0
     or position('v_company_auth_user_ids' in lower(v_delete_function)) = 0
     or position('storage.objects' in lower(v_delete_function)) = 0
     or position('owner_id' in lower(v_delete_function)) = 0
     or position('company-logos' in lower(v_delete_function)) = 0
     or position('delete from public.ai_config' in lower(v_delete_function)) = 0
     or position('delete from public.support_pending_orders' in lower(v_delete_function)) = 0
     or position('delete from public.support_tickets' in lower(v_delete_function)) = 0
     or position('delete from public.support_conversations' in lower(v_delete_function)) = 0
     or position('delete from public.support_pending_orders' in lower(v_delete_function))
        > position('delete from auth.users' in lower(v_delete_function)) then
    raise exception 'SECURITY/PRIVACY: company deletion must remove only Auth identities exclusively owned by the deleted tenant';
  end if;
  select string_agg(t.table_name, ', ' order by t.table_name)
    into v_missing_company_tables
  from (
    select distinct c.table_name
    from information_schema.columns c
    join information_schema.tables bt
      on bt.table_schema = c.table_schema and bt.table_name = c.table_name
    where c.table_schema = 'public'
      and c.column_name = 'company_id'
      and bt.table_type = 'BASE TABLE'
  ) t
  where position(('delete from public.' || t.table_name) in lower(v_delete_function)) = 0;
  if v_missing_company_tables is not null then
    raise exception 'DATA INTEGRITY: company deletion is missing tenant tables: %', v_missing_company_tables;
  end if;

  if position('delete from public.damaged_stock_dispositions' in lower(v_delete_function)) = 0
     or position('delete from public.damaged_stock_dispositions' in lower(v_delete_function))
        > position('delete from public.transactions' in lower(v_delete_function))
     or position('delete from public.damaged_stock_dispositions' in lower(v_delete_function))
        > position('delete from public.damaged_stock' in lower(v_delete_function))
     or position('delete from public.grn_product_cost_snapshots' in lower(v_delete_function))
        > position('delete from public.grn' in lower(v_delete_function))
     or position('delete from public.purchase_shipment_costs' in lower(v_delete_function))
        > position('delete from public.expenses' in lower(v_delete_function))
     or position('delete from public.shipment_requests' in lower(v_delete_function))
        > position('delete from public.shipments' in lower(v_delete_function)) then
    raise exception 'DATA INTEGRITY: company deletion must remove PR #20 child journals before referenced tenant rows';
  end if;

  select pg_get_functiondef('public.rpc_link_telegram_to_profile(text)'::regprocedure)
    into v_telegram_function;
  if position('auth.uid()::text' in lower(v_telegram_function)) = 0
     or position('company_id = v_company_id' in lower(v_telegram_function)) = 0
     or position('is_active' in lower(v_telegram_function)) = 0
     or position('is_deleted' in lower(v_telegram_function)) = 0
     or position('set search_path' in lower(v_telegram_function)) = 0
     or has_function_privilege('anon', 'public.rpc_link_telegram_to_profile(text)', 'EXECUTE')
     or has_function_privilege('authenticated', 'public.rpc_link_telegram_to_profile(text)', 'EXECUTE')
     or has_function_privilege('service_role', 'public.rpc_link_telegram_to_profile(text)', 'EXECUTE') then
    raise exception 'SECURITY: Telegram profile linking must use the caller active profile and a fixed search_path';
  end if;

  -- Category write policies must retain the Products module permission after
  -- all later policy replacement blocks in this migration.
  if not exists (
    select 1 from pg_policy
    where polrelid = 'public.categories'::regclass
      and polname = 'categories_insert'
      and polcmd = 'a'
      and position('fn_has_manual_permission' in coalesce(pg_get_expr(polwithcheck, polrelid), '')) > 0
  ) or not exists (
    select 1 from pg_policy
    where polrelid = 'public.categories'::regclass
      and polname = 'categories_update'
      and polcmd = 'w'
      and position('fn_has_manual_permission' in coalesce(pg_get_expr(polqual, polrelid), '')) > 0
      and position('fn_has_manual_permission' in coalesce(pg_get_expr(polwithcheck, polrelid), '')) > 0
  ) or not exists (
    select 1 from pg_policy
    where polrelid = 'public.categories'::regclass
      and polname = 'categories_delete'
      and polcmd = 'd'
      and position('fn_has_manual_permission' in coalesce(pg_get_expr(polqual, polrelid), '')) > 0
  ) then
    raise exception 'RBAC: categories INSERT/UPDATE/DELETE must require Products module permission';
  end if;

  if exists (
    select 1 from pg_policy
    where polrelid = 'public.expenses'::regclass and polcmd = 'a'
  ) or has_table_privilege('authenticated', 'public.expenses', 'INSERT') then
    raise exception 'SECURITY: expenses must be created only through the guarded posting RPC';
  end if;
  if exists (
    select 1 from pg_policy
    where polrelid in ('public.ledger'::regclass, 'public.sales_returns'::regclass,
                       'public.ar_payments'::regclass, 'public.ap_payments'::regclass)
      and polcmd in ('a', 'w', '*')
  ) then
    raise exception 'SECURITY: accounting rows must not be directly writable by authenticated users';
  end if;

  if not has_table_privilege('authenticated', 'public.transactions', 'SELECT')
     or not has_table_privilege('authenticated', 'public.transaction_items', 'SELECT')
     or not has_table_privilege('authenticated', 'public.ledger', 'SELECT')
     or not has_table_privilege('authenticated', 'public.ar_payments', 'SELECT')
     or not has_table_privilege('authenticated', 'public.ap_payments', 'SELECT')
     or not has_table_privilege('authenticated', 'public.sales_returns', 'SELECT') then
    raise exception 'FUNCTIONAL: authenticated tenant users must be able to read accounting history';
  end if;
  if has_table_privilege('anon', 'public.ar_payments', 'SELECT')
     or has_table_privilege('anon', 'public.ap_payments', 'SELECT')
     or has_table_privilege('anon', 'public.sales_returns', 'SELECT')
     or has_table_privilege('authenticated', 'public.ar_payments', 'INSERT')
     or has_table_privilege('authenticated', 'public.ap_payments', 'INSERT')
     or has_table_privilege('authenticated', 'public.sales_returns', 'INSERT')
     or has_table_privilege('authenticated', 'public.ledger', 'INSERT') then
    raise exception 'SECURITY: accounting tables must be tenant-readable but not anonymously readable or directly writable';
  end if;

  if has_column_privilege('authenticated', 'public.bank_accounts', 'current_balance', 'UPDATE')
     or has_column_privilege('authenticated', 'public.bank_accounts', 'opening_balance', 'UPDATE')
     or has_column_privilege('authenticated', 'public.bank_accounts', 'company_id', 'UPDATE')
     or not has_column_privilege('authenticated', 'public.bank_accounts', 'account_name', 'UPDATE')
     or not has_column_privilege('authenticated', 'public.bank_accounts', 'is_deleted', 'UPDATE') then
    raise exception 'SECURITY: bank account clients may edit metadata but must not alter balances or tenant ownership';
  end if;

  if has_column_privilege('authenticated', 'public.contacts', 'current_balance', 'UPDATE')
     or has_column_privilege('authenticated', 'public.contacts', 'current_balance', 'INSERT')
     or has_column_privilege('authenticated', 'public.contacts', 'company_id', 'UPDATE')
     or has_column_privilege('authenticated', 'public.products', 'stock_qty', 'UPDATE')
     or has_column_privilege('authenticated', 'public.products', 'stock_qty', 'INSERT')
     or has_column_privilege('authenticated', 'public.products', 'id', 'INSERT')
     or has_column_privilege('anon', 'public.products', 'stock_qty', 'INSERT')
     or has_table_privilege('authenticated', 'public.products', 'INSERT')
     or not has_column_privilege('authenticated', 'public.products', 'name', 'INSERT')
     or has_table_privilege('authenticated', 'public.expenses', 'INSERT') then
    raise exception 'SECURITY: client roles must not directly alter receivable/payable balances, stock, or create unposted expenses';
  end if;
  if not has_function_privilege('authenticated', 'public.rpc_receive_purchase(uuid,uuid,text)', 'EXECUTE')
     or has_function_privilege('anon', 'public.rpc_receive_purchase(uuid,uuid,text)', 'EXECUTE')
     or has_function_privilege('service_role', 'public.rpc_receive_purchase(uuid,uuid,text)', 'EXECUTE') then
    raise exception 'SECURITY: purchase receiving must be executable only by authenticated staff';
  end if;

  if not has_function_privilege('authenticated', 'public.rpc_save_purchase_draft_v2(uuid,uuid,jsonb,numeric)', 'EXECUTE')
     or has_function_privilege('anon', 'public.rpc_save_purchase_draft_v2(uuid,uuid,jsonb,numeric)', 'EXECUTE')
     or has_function_privilege('service_role', 'public.rpc_save_purchase_draft_v2(uuid,uuid,jsonb,numeric)', 'EXECUTE')
     or position('fn_assert_manual_permission' in lower(pg_get_functiondef('public.rpc_save_purchase_draft_v2(uuid,uuid,jsonb,numeric)'::regprocedure))) = 0
     or position('current_company_id()' in lower(pg_get_functiondef('public.rpc_save_purchase_draft_v2(uuid,uuid,jsonb,numeric)'::regprocedure))) = 0 then
    raise exception 'SECURITY/INTEGRITY: purchase draft save must be atomic, tenant-scoped and authenticated-only';
  end if;

  if not has_function_privilege('authenticated', 'public.rpc_delete_purchase_draft_v2(uuid)', 'EXECUTE')
     or has_function_privilege('anon', 'public.rpc_delete_purchase_draft_v2(uuid)', 'EXECUTE')
     or has_function_privilege('service_role', 'public.rpc_delete_purchase_draft_v2(uuid)', 'EXECUTE')
     or position('fn_assert_manual_permission' in lower(pg_get_functiondef('public.rpc_delete_purchase_draft_v2(uuid)'::regprocedure))) = 0
     or position('is_received' in lower(pg_get_functiondef('public.rpc_delete_purchase_draft_v2(uuid)'::regprocedure))) = 0 then
    raise exception 'SECURITY/INTEGRITY: purchase draft deletion must be tenant-scoped, permission-checked and refuse received purchases';
  end if;

  if not has_function_privilege('authenticated', 'public.rpc_post_inventory_adjustment(uuid,text,uuid,numeric,timestamptz,text)', 'EXECUTE')
     or has_function_privilege('anon', 'public.rpc_post_inventory_adjustment(uuid,text,uuid,numeric,timestamptz,text)', 'EXECUTE')
     or has_function_privilege('service_role', 'public.rpc_post_inventory_adjustment(uuid,text,uuid,numeric,timestamptz,text)', 'EXECUTE')
     or has_function_privilege('authenticated', 'public.rpc_adjust_product_stock_v2(uuid,numeric,text)', 'EXECUTE') then
    raise exception 'SECURITY: journal-backed inventory adjustment RPC grants are incorrect or legacy quantity-only RPC remains callable';
  end if;
  if not has_function_privilege('authenticated', 'public.rpc_record_sales_return_v2(text,uuid,uuid,jsonb,numeric,text,uuid,text)', 'EXECUTE')
     or has_function_privilege('anon', 'public.rpc_record_sales_return_v2(text,uuid,uuid,jsonb,numeric,text,uuid,text)', 'EXECUTE')
     or not exists (select 1 from pg_indexes where schemaname='public' and indexname='sales_returns_company_idempotency_uidx') then
    raise exception 'SECURITY/INTEGRITY: sales return idempotency grants or index are incorrect';
  end if;
  if not has_function_privilege('authenticated', 'public.rpc_create_manual_ar(text,uuid,numeric,date,text)', 'EXECUTE')
     or has_function_privilege('anon', 'public.rpc_create_manual_ar(text,uuid,numeric,date,text)', 'EXECUTE')
     or not exists (select 1 from pg_indexes where schemaname='public' and indexname='transactions_company_idempotency_uidx') then
    raise exception 'SECURITY/INTEGRITY: manual AR idempotency grants or index are incorrect';
  end if;
  if not has_function_privilege('authenticated', 'public.rpc_record_ap_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text)', 'EXECUTE')
     or has_function_privilege('anon', 'public.rpc_record_ap_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text)', 'EXECUTE')
     or not has_function_privilege('authenticated', 'public.rpc_record_ar_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text)', 'EXECUTE')
     or has_function_privilege('anon', 'public.rpc_record_ar_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text)', 'EXECUTE')
     or not has_function_privilege('authenticated', 'public.rpc_record_expense_v2(text,date,text,text,numeric,text,uuid,text,uuid)', 'EXECUTE')
     or has_function_privilege('anon', 'public.rpc_record_expense_v2(text,date,text,text,numeric,text,uuid,text,uuid)', 'EXECUTE') then
    raise exception 'SECURITY: idempotent finance RPC grants are incorrect';
  end if;
  if not exists (select 1 from pg_indexes where schemaname='public' and indexname='ap_payments_company_idempotency_uidx')
     or not exists (select 1 from pg_indexes where schemaname='public' and indexname='ar_payments_company_idempotency_uidx')
     or not exists (select 1 from pg_indexes where schemaname='public' and indexname='expenses_company_idempotency_uidx') then
    raise exception 'INTEGRITY: finance idempotency unique indexes are missing';
  end if;

  if has_table_privilege('anon', 'public.grn', 'SELECT')
     or has_table_privilege('anon', 'public.grn_items', 'SELECT')
     or has_table_privilege('authenticated', 'public.grn', 'INSERT')
     or has_table_privilege('authenticated', 'public.grn', 'UPDATE')
     or has_table_privilege('authenticated', 'public.grn', 'DELETE')
     or has_table_privilege('authenticated', 'public.grn_items', 'INSERT')
     or has_table_privilege('authenticated', 'public.grn_items', 'UPDATE')
     or has_table_privilege('authenticated', 'public.grn_items', 'DELETE')
     or not has_table_privilege('authenticated', 'public.grn', 'SELECT')
     or not has_function_privilege('authenticated', 'public.rpc_create_grn_v2(text,uuid,date,text,text,text,jsonb,uuid)', 'EXECUTE')
     or not has_function_privilege('authenticated', 'public.rpc_delete_grn_v2(uuid)', 'EXECUTE')
     or has_function_privilege('anon', 'public.rpc_create_grn_v2(text,uuid,date,text,text,text,jsonb,uuid)', 'EXECUTE')
     or has_function_privilege('anon', 'public.rpc_delete_grn_v2(uuid)', 'EXECUTE')
     or not exists (select 1 from pg_indexes where schemaname='public' and indexname='grn_company_grn_no_uidx')
     or not exists (select 1 from information_schema.columns where table_schema='public' and table_name='grn' and column_name='request_hash')
      or has_table_privilege('authenticated', 'public.grn_receipt_tombstones', 'SELECT')
      or has_table_privilege('authenticated', 'public.grn_receipt_tombstones', 'INSERT') then
    raise exception 'SECURITY/INTEGRITY: GRN writes must be atomic, idempotent and company-unique';
  end if;
  if not exists (
    select 1 from pg_policy
    where polrelid = 'public.roles'::regclass
      and polname = 'roles_update'
      and position('current_user_role' in pg_get_expr(polqual, polrelid)) > 0
  ) then
    raise exception 'SECURITY: role permission updates must be Admin/Owner-only';
  end if;

  if has_function_privilege('anon', 'public.rpc_create_manual_ar(text,uuid,numeric,date,text)', 'EXECUTE')
     or not has_function_privilege('authenticated', 'public.rpc_create_manual_ar(text,uuid,numeric,date,text)', 'EXECUTE')
     or position('fn_assert_manual_permission' in pg_get_functiondef('public.rpc_create_manual_ar(text,uuid,numeric,date,text)'::regprocedure)) = 0 then
    raise exception 'SECURITY: manual AR must be an authenticated, permission-guarded RPC';
  end if;
  if exists (
    select 1 from pg_policy
    where polrelid = 'public.transactions'::regclass
      and polcmd in ('a', 'w', '*')
  ) then
    raise exception 'SECURITY: transactions must not be directly writable by authenticated clients';
  end if;

  if not exists (
    select 1 from pg_trigger t
    join pg_class c on c.oid = t.tgrelid
    join pg_proc p on p.oid = t.tgfoid
    where c.oid = 'public.companies'::regclass
      and t.tgname = 'trg_seed_company_chart_accounts'
      and p.proname = 'fn_seed_company_chart_accounts'
      and not t.tgisinternal
  ) then
    raise exception 'FUNCTIONAL: new companies must receive a default chart of accounts';
  end if;
  if exists (
    select 1
    from public.companies c
    cross join (values ('1001'),('1100'),('1200'),('2100'),('3000'),('4000'),('4100'),('5000'),('5100'),('5110'),('5200'),('6000')) required(code)
    where not exists (
      select 1 from public.company_chart_of_accounts coa
      where coa.company_id = c.id and coa.code = required.code
    )
  ) then
    raise exception 'DATA INTEGRITY: one or more existing companies are missing required ledger account codes';
  end if;

  begin
    select c.id, c.name into v_company_id, v_company_name
    from public.companies c
    join public.profiles p on p.company_id = c.id
    where lower(coalesce(p.role, '')) in ('admin', 'owner')
      and coalesce(p.is_active, true) = true
      and coalesce(p.is_deleted, false) = false
      and coalesce(c.is_active, true) = true
    order by c.created_at nulls last, c.id
    limit 1;

    if v_company_id is not null then
      v_company_lookup := public.get_company_by_admin_email(v_company_name);
      if coalesce(v_company_lookup->>'found', 'false') <> 'true'
         or (v_company_lookup->>'company_id')::uuid <> v_company_id then
        raise exception 'FUNCTIONAL: exact company-name staff login lookup failed';
      end if;
    end if;
  end;

  if not has_function_privilege('authenticated', 'public.fn_assert_manual_permission(text[])', 'EXECUTE')
     or has_function_privilege('anon', 'public.fn_assert_manual_permission(text[])', 'EXECUTE') then
    raise exception 'SECURITY: manual permission guard grants are incorrect';
  end if;

  if position('''all'' = any(v_profile_permissions)' in pg_get_functiondef('public.fn_has_manual_permission(text[])'::regprocedure)) = 0
     or position('v_role_permissions ? ''all''' in pg_get_functiondef('public.fn_has_manual_permission(text[])'::regprocedure)) = 0 then
    raise exception 'RBAC: explicit all permission must behave consistently across profile and role grants';
  end if;

  if position('fn_assert_manual_permission' in pg_get_functiondef('public.rpc_post_pos_sale_from_draft_v2(uuid,text,jsonb)'::regprocedure)) = 0
     or position('credit' in pg_get_functiondef('public.rpc_post_pos_sale_from_draft_v2(uuid,text,jsonb)'::regprocedure)) = 0
     or position('split' in pg_get_functiondef('public.rpc_post_pos_sale_from_draft_v2(uuid,text,jsonb)'::regprocedure)) = 0 then
    raise exception 'FUNCTIONAL/SECURITY: POS must enforce module permission and support credit/split sales';
  end if;

  if has_function_privilege('anon', 'public.rpc_post_pos_sale_from_draft_v2(uuid,text,jsonb)', 'EXECUTE')
     or has_function_privilege('service_role', 'public.rpc_post_pos_sale_from_draft_v2(uuid,text,jsonb)', 'EXECUTE')
     or not has_function_privilege('authenticated', 'public.rpc_post_pos_sale_from_draft_v2(uuid,text,jsonb)', 'EXECUTE') then
    raise exception 'SECURITY: POS v2 RPC must be executable only by authenticated users';
  end if;

  if position('fn_assert_manual_permission' in pg_get_functiondef('public.rpc_record_expense_v2(text,date,text,text,numeric,text,uuid,text,uuid)'::regprocedure)) = 0
     or position('fn_assert_manual_permission' in pg_get_functiondef('public.rpc_record_ar_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text)'::regprocedure)) = 0
     or position('is_posted=true' in pg_get_functiondef('public.rpc_record_ar_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text)'::regprocedure)) = 0
     or position('fn_assert_manual_permission' in pg_get_functiondef('public.rpc_record_ap_payment_v2(text,uuid,numeric,text,uuid,uuid,date,text)'::regprocedure)) = 0
     or position('fn_assert_manual_permission' in pg_get_functiondef('public.rpc_receive_purchase(uuid,uuid,text)'::regprocedure)) = 0
     or position('fn_assert_manual_permission' in pg_get_functiondef('public.rpc_record_sales_return_v2(text,uuid,uuid,jsonb,numeric,text,uuid,text)'::regprocedure)) = 0 then
    raise exception 'SECURITY: manual finance, GRN and return RPCs must enforce module permissions';
  end if;

  if position('public.current_company_id()' in pg_get_functiondef('public.rpc_receive_purchase(uuid,uuid,text)'::regprocedure)) = 0
     or position('received_by = v_received_by' in pg_get_functiondef('public.rpc_receive_purchase(uuid,uuid,text)'::regprocedure)) = 0 then
    raise exception 'SECURITY: purchase receipt audit identity must come from the authenticated tenant profile';
  end if;

  if not exists (
    select 1
    from pg_trigger t
    join pg_class c on c.oid = t.tgrelid
    join pg_proc p on p.oid = t.tgfoid
    where c.oid = 'public.profiles'::regclass
      and t.tgname = 'trg_profiles_guard_owner_role'
      and not t.tgisinternal
      and p.proname = 'fn_guard_profile_role_changes'
  ) then
    raise exception 'SECURITY: profile role hierarchy trigger is missing';
  end if;
  if not has_function_privilege('authenticated', 'public.fn_guard_profile_role_changes()', 'EXECUTE')
     or has_function_privilege('anon', 'public.fn_guard_profile_role_changes()', 'EXECUTE') then
    raise exception 'SECURITY: profile guard trigger function must be executable by authenticated triggers only';
  end if;

  if has_function_privilege('anon', 'public.set_staff_company(uuid)', 'EXECUTE') then
    raise exception 'SECURITY: anon can execute set_staff_company';
  end if;
  if has_function_privilege('authenticated', 'public.set_staff_company(uuid)', 'EXECUTE') then
    raise exception 'SECURITY: authenticated can execute set_staff_company';
  end if;
  if has_function_privilege('anon', 'public.verify_staff_by_company(text,text,text)', 'EXECUTE') then
    raise exception 'SECURITY: anon can execute verify_staff_by_company';
  end if;
  if not has_function_privilege('service_role', 'public.verify_staff_by_company(text,text,text)', 'EXECUTE') then
    raise exception 'FUNCTIONAL: service_role cannot execute verify_staff_by_company';
  end if;

  if has_function_privilege('anon', 'public.get_company_by_admin_email(text)', 'EXECUTE') then
    raise exception 'SECURITY: anon can enumerate companies through get_company_by_admin_email';
  end if;
  if not has_function_privilege('service_role', 'public.get_company_by_admin_email(text)', 'EXECUTE') then
    raise exception 'FUNCTIONAL: service_role cannot execute get_company_by_admin_email';
  end if;

  if has_column_privilege('authenticated', 'public.profiles', 'login_pin', 'SELECT')
     or has_column_privilege('anon', 'public.profiles', 'login_pin', 'SELECT') then
    raise exception 'SECURITY: profiles.login_pin is readable by client roles';
  end if;

  if not has_function_privilege('authenticated', 'public.verify_staff_pin(uuid,text)', 'EXECUTE')
     or has_function_privilege('anon', 'public.verify_staff_pin(uuid,text)', 'EXECUTE') then
    raise exception 'SECURITY: verify_staff_pin grants are incorrect';
  end if;

  if position('rpc_staff_login_rate_limit' in pg_get_functiondef('public.verify_staff_pin(uuid,text)'::regprocedure)) = 0
     or position('rpc_reset_staff_login_rate_limit' in pg_get_functiondef('public.verify_staff_pin(uuid,text)'::regprocedure)) = 0 then
    raise exception 'SECURITY: in-app PIN unlock must enforce persistent rate limiting';
  end if;

  if not has_function_privilege('authenticated', 'public.set_staff_pin(uuid,text)', 'EXECUTE')
     or has_function_privilege('anon', 'public.set_staff_pin(uuid,text)', 'EXECUTE') then
    raise exception 'SECURITY: set_staff_pin grants are incorrect';
  end if;

  if has_function_privilege('authenticated', 'public.rpc_record_sale(uuid,uuid,uuid,jsonb,text,numeric)', 'EXECUTE')
     or has_function_privilege('anon', 'public.rpc_record_sale(uuid,uuid,uuid,jsonb,text,numeric)', 'EXECUTE')
     or not has_function_privilege('service_role', 'public.rpc_record_sale(uuid,uuid,uuid,jsonb,text,numeric)', 'EXECUTE') then
    raise exception 'SECURITY: rpc_record_sale must be server-only';
  end if;

  if not exists (
    select 1 from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public'
      and c.relname = 'staff_login_rate_limits'
      and c.relrowsecurity
  ) then
    raise exception 'SECURITY: staff login rate-limit table must have RLS enabled';
  end if;

  select coalesce(qual, '') || ' ' || coalesce(with_check, '')
    into v_policy
  from pg_policies
  where schemaname = 'public'
    and tablename = 'profiles'
    and policyname = 'profiles_update';

  if v_policy is null
     or position('current_user_role' in v_policy) = 0
     or position('admin' in lower(v_policy)) = 0 then
    raise exception 'SECURITY: profiles_update must be restricted to company admins/owners';
  end if;

  select coalesce(qual, '') || ' ' || coalesce(with_check, '')
    into v_policy
  from pg_policies
  where schemaname = 'public'
    and tablename = 'companies'
    and policyname = 'companies_update';

  if v_policy is null
     or position('current_user_role' in v_policy) = 0
     or position('admin' in lower(v_policy)) = 0 then
    raise exception 'SECURITY: companies_update must be restricted to company admins/owners';
  end if;

  if has_column_privilege('authenticated', 'public.profiles', 'auth_user_id', 'UPDATE')
     or has_column_privilege('authenticated', 'public.profiles', 'company_id', 'UPDATE') then
    raise exception 'SECURITY: client roles can rebind a profile identity or tenant';
  end if;

  if has_column_privilege('authenticated', 'public.profiles', 'login_pin', 'UPDATE')
     or has_column_privilege('anon', 'public.profiles', 'login_pin', 'UPDATE') then
    raise exception 'SECURITY: client roles can write profiles.login_pin directly';
  end if;

  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public'
      and table_name = 'profiles'
      and column_name = 'login_pin'
      and (is_nullable <> 'YES' or column_default is not null)
  ) then
    raise exception 'SECURITY: new staff profiles must not receive a default PIN';
  end if;

  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public'
      and table_name = 'profiles'
      and column_name = 'auth_user_id'
      and is_nullable <> 'YES'
  ) then
    raise exception 'FUNCTIONAL: staff profiles must support an initially unlinked Auth identity';
  end if;

  if exists (
    select 1 from pg_policies
    where schemaname = 'public'
      and tablename = 'companies'
      and policyname = 'companies_insert'
  ) then
    raise exception 'SECURITY: anonymous direct company insert policy remains';
  end if;

  if exists (
    select 1 from pg_policies
    where schemaname = 'public'
      and tablename = 'contacts'
      and policyname = 'anon insert contacts'
  ) then
    raise exception 'SECURITY: anonymous direct contacts insert policy remains';
  end if;

  if has_function_privilege('anon', 'public.current_company_id()', 'EXECUTE')
     or not has_function_privilege('authenticated', 'public.current_company_id()', 'EXECUTE') then
    raise exception 'SECURITY: current_company_id grants are incorrect';
  end if;

  if position('auth.uid()' in pg_get_functiondef('public.current_company_id()'::regprocedure)) = 0
     or position('auth.jwt()' in pg_get_functiondef('public.current_company_id()'::regprocedure)) = 0
     or position('service_role' in pg_get_functiondef('public.current_company_id()'::regprocedure)) = 0 then
    raise exception 'SECURITY: current_company_id must bind user calls to auth.uid() and reserve GUC fallback for service_role';
  end if;

  if position('rpc_staff_login_rate_limit' in pg_get_functiondef('public.verify_staff_by_company(text,text,text)'::regprocedure)) = 0
     or position('rpc_reset_staff_login_rate_limit' in pg_get_functiondef('public.verify_staff_by_company(text,text,text)'::regprocedure)) = 0 then
    raise exception 'SECURITY: direct legacy PIN verification must be database-rate-limited';
  end if;

  if position('get_company_by_admin_email' in pg_get_functiondef('public.verify_staff_by_company(text,text,text)'::regprocedure)) = 0
     or position('p.auth_user_id::uuid' in pg_get_functiondef('public.verify_staff_by_company(text,text,text)'::regprocedure)) > 0 then
    raise exception 'FUNCTIONAL: staff login must use safe company lookup for legacy text auth_user_id values';
  end if;


  if position('lower(trim(c.name))' in pg_get_functiondef('public.get_company_by_admin_email(text)'::regprocedure)) = 0 then
    raise exception 'FUNCTIONAL: company name lookup must support legacy tenants without linked Auth users';
  end if;

  if position('u.id::text = p.auth_user_id' in pg_get_functiondef('public.get_company_by_admin_email(text)'::regprocedure)) = 0
     or position('::uuid' in pg_get_functiondef('public.get_company_by_admin_email(text)'::regprocedure)) > 0 then
    raise exception 'FUNCTIONAL: company lookup must safely support legacy text auth_user_id values';
  end if;


  if has_function_privilege('anon', 'public.fn_delete_own_account()', 'EXECUTE')
     or not has_function_privilege('authenticated', 'public.fn_delete_own_account()', 'EXECUTE')
     or has_function_privilege('service_role', 'public.fn_delete_own_account()', 'EXECUTE') then
    raise exception 'SECURITY: company deletion must be authenticated and role-guarded';
  end if;
  if position('current_user_role' in pg_get_functiondef('public.fn_delete_own_account()'::regprocedure)) = 0 then
    raise exception 'SECURITY: company deletion must verify the caller role';
  end if;

  if has_function_privilege('anon', 'public.fn_signup_create_company(text,text,text)', 'EXECUTE')
     or has_function_privilege('authenticated', 'public.fn_signup_create_company(text,text,text)', 'EXECUTE')
     or not has_function_privilege('service_role', 'public.fn_signup_create_company(text,text,text)', 'EXECUTE') then
    raise exception 'SECURITY: legacy signup helper must be server-only';
  end if;

  if has_function_privilege('anon', 'public.rpc_link_telegram_to_profile(text)', 'EXECUTE')
     or has_function_privilege('authenticated', 'public.rpc_link_telegram_to_profile(text)', 'EXECUTE')
     or has_function_privilege('service_role', 'public.rpc_link_telegram_to_profile(text)', 'EXECUTE') then
    raise exception 'SECURITY: unverified Telegram profile linking must remain disabled';
  end if;

  if has_function_privilege('anon', 'public.set_staff_company(uuid)', 'EXECUTE')
     or has_function_privilege('authenticated', 'public.set_staff_company(uuid)', 'EXECUTE')
     or not has_function_privilege('service_role', 'public.set_staff_company(uuid)', 'EXECUTE') then
    raise exception 'SECURITY: client tenant setter must be denied while trusted server routes retain access';
  end if;

  if has_function_privilege('anon', 'public.rpc_post_pos_sale_from_draft(uuid,text,jsonb)', 'EXECUTE')
     or has_function_privilege('authenticated', 'public.rpc_post_pos_sale_from_draft(uuid,text,jsonb)', 'EXECUTE')
     or not has_function_privilege('service_role', 'public.rpc_post_pos_sale_from_draft(uuid,text,jsonb)', 'EXECUTE') then
    raise exception 'SECURITY: base POS draft RPC must be server-only while retaining trusted server access';
  end if;

  if position('current_company_id' in pg_get_functiondef('public.get_my_company_id()'::regprocedure)) = 0
     or position('current_setting' in pg_get_functiondef('public.get_my_company_id()'::regprocedure)) > 0 then
    raise exception 'SECURITY: RLS tenant resolver must use the Auth-bound company context';
  end if;

  if has_function_privilege('anon', 'public.get_my_company_id()', 'EXECUTE')
     or not has_function_privilege('authenticated', 'public.get_my_company_id()', 'EXECUTE') then
    raise exception 'SECURITY: tenant helper must not be anonymously callable';
  end if;

  if has_function_privilege('anon', 'public.rpc_create_product(uuid,text,text,text,numeric,numeric,numeric,numeric)', 'EXECUTE')
     or has_function_privilege('authenticated', 'public.rpc_create_product(uuid,text,text,text,numeric,numeric,numeric,numeric)', 'EXECUTE')
     or not has_function_privilege('service_role', 'public.rpc_create_product(uuid,text,text,text,numeric,numeric,numeric,numeric)', 'EXECUTE') then
    raise exception 'SECURITY: legacy product creation RPC must be server-only';
  end if;

  if has_function_privilege('anon', 'public.rpc_create_contact(uuid,text,text,text,text,numeric,integer)', 'EXECUTE')
     or has_function_privilege('authenticated', 'public.rpc_create_contact(uuid,text,text,text,text,numeric,integer)', 'EXECUTE')
     or not has_function_privilege('service_role', 'public.rpc_create_contact(uuid,text,text,text,text,numeric,integer)', 'EXECUTE') then
    raise exception 'SECURITY: legacy contact creation RPC must be server-only';
  end if;

  if has_function_privilege('anon', 'public.rpc_record_purchase(uuid,uuid,jsonb,text,numeric,numeric,boolean,text)', 'EXECUTE')
     or has_function_privilege('authenticated', 'public.rpc_record_purchase(uuid,uuid,jsonb,text,numeric,numeric,boolean,text)', 'EXECUTE')
     or not has_function_privilege('service_role', 'public.rpc_record_purchase(uuid,uuid,jsonb,text,numeric,numeric,boolean,text)', 'EXECUTE') then
    raise exception 'SECURITY: legacy purchase RPC must be server-only';
  end if;

  if has_function_privilege('anon', 'public.rpc_record_expense(uuid,text,numeric,text,date,text)', 'EXECUTE')
     or has_function_privilege('authenticated', 'public.rpc_record_expense(uuid,text,numeric,text,date,text)', 'EXECUTE')
     or not has_function_privilege('service_role', 'public.rpc_record_expense(uuid,text,numeric,text,date,text)', 'EXECUTE') then
    raise exception 'SECURITY: legacy expense RPC must be server-only';
  end if;

  if has_function_privilege('anon', 'public.rpc_record_ar_payment(uuid,uuid,numeric,text,uuid,date,text)', 'EXECUTE')
     or has_function_privilege('authenticated', 'public.rpc_record_ar_payment(uuid,uuid,numeric,text,uuid,date,text)', 'EXECUTE')
     or not has_function_privilege('service_role', 'public.rpc_record_ar_payment(uuid,uuid,numeric,text,uuid,date,text)', 'EXECUTE') then
    raise exception 'SECURITY: legacy AR payment RPC must be server-only';
  end if;

  if has_function_privilege('anon', 'public.rpc_record_ap_payment(uuid,uuid,numeric,text,uuid,date,text)', 'EXECUTE')
     or has_function_privilege('authenticated', 'public.rpc_record_ap_payment(uuid,uuid,numeric,text,uuid,date,text)', 'EXECUTE')
     or not has_function_privilege('service_role', 'public.rpc_record_ap_payment(uuid,uuid,numeric,text,uuid,date,text)', 'EXECUTE') then
    raise exception 'SECURITY: legacy AP payment RPC must be server-only';
  end if;

  if has_function_privilege('anon', 'public.rpc_update_contact(uuid,uuid,text,text,text,numeric,integer)', 'EXECUTE')
     or has_function_privilege('authenticated', 'public.rpc_update_contact(uuid,uuid,text,text,text,numeric,integer)', 'EXECUTE')
     or not has_function_privilege('service_role', 'public.rpc_update_contact(uuid,uuid,text,text,text,numeric,integer)', 'EXECUTE') then
    raise exception 'SECURITY: legacy contact update RPC must be server-only';
  end if;

  if has_function_privilege('anon', 'public.rpc_deactivate_contact(uuid,uuid)', 'EXECUTE')
     or has_function_privilege('authenticated', 'public.rpc_deactivate_contact(uuid,uuid)', 'EXECUTE')
     or not has_function_privilege('service_role', 'public.rpc_deactivate_contact(uuid,uuid)', 'EXECUTE') then
    raise exception 'SECURITY: legacy contact deactivation RPC must be server-only';
  end if;

  if position('current_user_role' in pg_get_functiondef('public.rpc_reconcile_company_money_flow()'::regprocedure)) = 0 then
    raise exception 'SECURITY: financial reconciliation must be restricted to admins';
  end if;

  if position('current_company_id' in pg_get_functiondef('public.get_staff_company()'::regprocedure)) = 0
     or position('current_setting' in pg_get_functiondef('public.get_staff_company()'::regprocedure)) > 0 then
    raise exception 'SECURITY: reporting tenant resolver must derive from Auth, not session GUC';
  end if;

  if position('auth.jwt()' in pg_get_functiondef('public.current_company_id()'::regprocedure)) = 0
     or position('service_role' in pg_get_functiondef('public.current_company_id()'::regprocedure)) = 0
     or position('current_setting' in pg_get_functiondef('public.current_company_id()'::regprocedure)) = 0 then
    raise exception 'SECURITY: only trusted service_role may use the server-side tenant context';
  end if;

  if exists (
    select 1 from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public'
      and c.relname in ('view_account_balances','v_best_sellers','v_ap_outstanding','v_monthly_revenue','v_ar_outstanding')
      and not ('security_invoker=true' = any(coalesce(c.reloptions, array[]::text[])))
  ) then
    raise exception 'SECURITY: financial reporting views must use security_invoker=true';
  end if;

  if has_table_privilege('authenticated', 'public.view_account_balances', 'UPDATE')
     or has_table_privilege('authenticated', 'public.view_account_balances', 'INSERT')
     or not has_table_privilege('authenticated', 'public.view_account_balances', 'SELECT') then
    raise exception 'SECURITY: financial view privileges must be read-only';
  end if;

  if exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.prokind = 'f'
      and not exists (
        select 1 from unnest(coalesce(p.proconfig, array[]::text[])) x
        where x like 'search_path=%'
      )
  ) then
    raise exception 'SECURITY: public functions must have a fixed search_path';
  end if;

  if has_function_privilege('anon', 'public.fn_signup_create_company(text,text,text)', 'EXECUTE')
     or has_function_privilege('anon', 'public.fn_delete_own_account()', 'EXECUTE')
     or has_function_privilege('anon', 'public.handle_new_user()', 'EXECUTE')
     or has_function_privilege('anon', 'public.rpc_link_telegram_to_profile(text)', 'EXECUTE') then
    raise exception 'SECURITY: anonymous role can execute a privileged account/identity SECURITY DEFINER function';
  end if;

  if exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.prosecdef = true
      and has_function_privilege('anon', p.oid, 'EXECUTE')
  ) then
    raise exception 'SECURITY: at least one public SECURITY DEFINER function remains executable by anon';
  end if;

end;
$manual_test$;


-- Transactional RLS/tenant-isolation integration test.
-- Creates synthetic rows, exercises authenticated role policies, then rolls back all data.
begin;

select set_config('request.jwt.claim.role', 'service_role', true);
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

do $seed$
declare
  v_company_a uuid := gen_random_uuid();
  v_company_b uuid := gen_random_uuid();
  v_admin_a uuid := gen_random_uuid();
  v_staff_a uuid := gen_random_uuid();
  v_admin_b uuid := gen_random_uuid();
  v_role_a uuid := gen_random_uuid();
  v_role_b uuid := gen_random_uuid();
  v_customer_a uuid := gen_random_uuid();
  v_supplier_a uuid := gen_random_uuid();
  v_customer_b uuid := gen_random_uuid();
  v_supplier_b uuid := gen_random_uuid();
  v_purchase_a uuid := gen_random_uuid();
  v_product_a uuid := gen_random_uuid();
  v_bank_a uuid := gen_random_uuid();
  v_admin_profile_a uuid;
  v_company_name text;
  v_staff_profile_a uuid;
  v_identity_rate_key text;
  v_profile_rate_key text;
  v_login_result jsonb;
  v_attempt integer;
begin
  insert into public.companies(id, name, is_active)
  values
    (v_company_a, 'ERP2_TEST_TENANT_A_' || v_company_a::text, true),
    (v_company_b, 'ERP2_TEST_TENANT_B_' || v_company_b::text, true);

  perform set_config('app.current_company_id', v_company_a::text, true);
  if public.current_company_id() <> v_company_a then
    raise exception 'SECURITY: trusted service-role tenant context was not resolved';
  end if;

  if not exists (
    select 1 from public.company_chart_of_accounts
    where company_id = v_company_a and code = '1100'
  ) or not exists (
    select 1 from public.company_chart_of_accounts
    where company_id = v_company_a and code = '4000'
  ) or not exists (
    select 1 from public.company_chart_of_accounts
    where company_id = v_company_a and code = '3000' and account_type = 'Equity'
  ) or not exists (
    select 1 from public.company_chart_of_accounts
    where company_id = v_company_a and code = '4100' and account_type = 'Revenue'
  ) or not exists (
    select 1 from public.company_chart_of_accounts
    where company_id = v_company_a and code = '5110' and account_type = 'Expense'
  ) then
    raise exception 'FUNCTIONAL: company insert trigger did not seed financial accounts';
  end if;

  insert into public.profiles(auth_user_id, company_id, full_name, username, role, login_pin, is_active, is_deleted, permissions)
  values
    (v_admin_a::text, v_company_a, 'ERP2 Test Admin A', null, 'Admin', null, true, false, null),
    (v_staff_a::text, v_company_a, 'ERP2 Test Staff A', 'ERP2_TEST_STAFF_A', 'Staff', '1234', true, false, array['pos']::text[]),
    (v_admin_b::text, v_company_b, 'ERP2 Test Admin B', null, 'Admin', null, true, false, null);

  select c.name into v_company_name from public.companies c where c.id = v_company_a;
  select p.id into v_staff_profile_a from public.profiles p where p.auth_user_id = v_staff_a::text and p.company_id = v_company_a;
  perform set_config('erp2_test.admin_a', v_admin_a::text, true);
  perform set_config('erp2_test.staff_a', v_staff_a::text, true);

  v_login_result := public.verify_staff_by_company(v_company_name, 'ERP2_TEST_STAFF_A', '1234');
  if coalesce(v_login_result->>'success', 'false') <> 'true' then
    raise exception 'FUNCTIONAL: valid legacy staff PIN/company-name login failed: %', v_login_result;
  end if;

  v_identity_rate_key := encode(
    extensions.digest('erp2-direct-staff-login|' || lower(trim(v_company_name)) || '|erp2_test_staff_a', 'sha256'),
    'hex'
  );
  v_profile_rate_key := encode(
    extensions.digest('erp2-profile-staff-login|' || v_company_a::text || '|' || v_staff_profile_a::text, 'sha256'),
    'hex'
  );

  for v_attempt in 1..9 loop
    v_login_result := public.verify_staff_by_company(v_company_name, 'ERP2_TEST_STAFF_A', '0000');
  end loop;

  -- Explicit usernames must not silently fall back to a different full-name identifier.
  v_login_result := public.verify_staff_by_company(v_company_name, 'ERP2 Test Staff A', '0000');
  if coalesce(v_login_result->>'error', '') <> 'Invalid credentials' then
    raise exception 'SECURITY: full-name fallback must not shadow an explicitly assigned username';
  end if;

  -- Clear only the identifier bucket to prove the profile bucket independently
  -- blocks the next attempt, even if an attacker changes request identifiers.
  delete from public.staff_login_rate_limits where key_hash = v_identity_rate_key;
  v_login_result := public.verify_staff_by_company(v_company_name, 'ERP2_TEST_STAFF_A', '0000');
  if coalesce(v_login_result->>'error', '') <> 'Too many login attempts' then
    raise exception 'SECURITY: profile-level PIN rate limit was bypassed after identifier bucket reset';
  end if;
  if not exists (
    select 1 from public.staff_login_rate_limits
    where key_hash = v_profile_rate_key and blocked_until > now()
  ) then
    raise exception 'SECURITY: profile-level PIN rate limit was not persisted';
  end if;

  v_login_result := public.verify_staff_by_company(v_company_name, 'ERP2_TEST_STAFF_A', '1234');
  if coalesce(v_login_result->>'error', '') <> 'Too many login attempts' then
    raise exception 'SECURITY: valid PIN bypassed an active account lockout';
  end if;

  insert into public.roles(id, company_id, name, permissions)
  values
    (v_role_a, v_company_a, 'ERP2_TEST_ROLE_A', '["expenses"]'::jsonb),
    (v_role_b, v_company_b, 'ERP2_TEST_ROLE_B', '["expenses"]'::jsonb);

  -- Profile-level permissions override the assigned role; role-only grants must not leak through.
  update public.profiles set role_id = v_role_a where id = v_staff_profile_a;
  perform public.rpc_reset_staff_login_rate_limit(array[v_identity_rate_key, v_profile_rate_key]);
  v_login_result := public.verify_staff_by_company(v_company_name, 'ERP2_TEST_STAFF_A', '1234');
  if coalesce(v_login_result->>'success', 'false') <> 'true'
     or not (coalesce(v_login_result->'permissions', '[]'::jsonb) ? 'pos')
     or (coalesce(v_login_result->'permissions', '[]'::jsonb) ? 'expenses') then
    raise exception 'RBAC: login payload did not honor the profile permission override';
  end if;

  -- NULL profile permissions explicitly inherit the assigned role's grants.
  update public.profiles set permissions = null where id = v_staff_profile_a;
  perform public.rpc_reset_staff_login_rate_limit(array[v_identity_rate_key, v_profile_rate_key]);
  v_login_result := public.verify_staff_by_company(v_company_name, 'ERP2_TEST_STAFF_A', '1234');
  if coalesce(v_login_result->>'success', 'false') <> 'true'
     or not (coalesce(v_login_result->'permissions', '[]'::jsonb) ? 'expenses')
     or (coalesce(v_login_result->'permissions', '[]'::jsonb) ? 'pos') then
    raise exception 'RBAC: login payload did not inherit role permissions when profile override is NULL';
  end if;
  update public.profiles set permissions = array['pos']::text[] where id = v_staff_profile_a;
  perform public.rpc_reset_staff_login_rate_limit(array[v_identity_rate_key, v_profile_rate_key]);

  -- PIN/RLS checks run in a separate authenticated-role block after seed data is committed to this transaction.

  insert into public.contacts(id, company_id, contact_name, contact_type, current_balance, is_deleted)
  values (v_customer_a, v_company_a, 'ERP2_TEST_CUSTOMER_A', 'Customer', 0, false);

  insert into public.contacts(id, company_id, contact_name, contact_type, current_balance, is_deleted)
  values (v_supplier_a, v_company_a, 'ERP2_TEST_SUPPLIER_A', 'Supplier', 200, false);

  insert into public.contacts(id, company_id, contact_name, contact_type, current_balance, is_deleted)
  values
    (v_customer_b, v_company_b, 'ERP2_TEST_CUSTOMER_B', 'Customer', 100, false),
    (v_supplier_b, v_company_b, 'ERP2_TEST_SUPPLIER_B', 'Supplier', 200, false);

  insert into public.purchases(id, company_id, supplier_id, po_no, items_total, amount_paid, is_received)
  values (v_purchase_a, v_company_a, v_supplier_a, 'ERP2_TEST_PO_' || v_purchase_a::text, 80, 0, false);

  insert into public.products(id, company_id, sku, name, base_cost, landing_cost, selling_price, stock_qty, is_deleted)
  values (v_product_a, v_company_a, 'ERP2_TEST_SKU_' || v_product_a::text, 'ERP2_TEST_PRODUCT', 40, 40, 100, 10, false);

  insert into public.bank_accounts(id, company_id, account_name, opening_balance, current_balance, is_active, is_deleted)
  values (v_bank_a, v_company_a, 'ERP2_TEST_BANK', 0, 0, true, false);

  select id into v_admin_profile_a from public.profiles where auth_user_id = v_admin_a::text and company_id = v_company_a;
  perform set_config('erp2_test.admin_profile_a', v_admin_profile_a::text, true);

  insert into public.uom(company_id, name, is_default)
  values
    (v_company_a, 'ERP2_TEST_UOM_A_' || v_company_a::text, false),
    (v_company_b, 'ERP2_TEST_UOM_B_' || v_company_b::text, false);

  perform set_config('erp2_test.company_a', v_company_a::text, true);
  perform set_config('erp2_test.company_b', v_company_b::text, true);
  perform set_config('erp2_test.admin_a', v_admin_a::text, true);
  perform set_config('erp2_test.role_a', v_role_a::text, true);
  perform set_config('erp2_test.role_b', v_role_b::text, true);
  perform set_config('erp2_test.customer_a', v_customer_a::text, true);
  perform set_config('erp2_test.supplier_a', v_supplier_a::text, true);
  perform set_config('erp2_test.purchase_a', v_purchase_a::text, true);
  perform set_config('erp2_test.product_a', v_product_a::text, true);
  perform set_config('erp2_test.bank_a', v_bank_a::text, true);
  perform set_config('erp2_test.staff_a', v_staff_a::text, true);
  perform set_config('erp2_test.staff_profile_a', v_staff_profile_a::text, true);
end;
$seed$;

reset role;
set local role authenticated;
select set_config('request.jwt.claim.role', 'authenticated', true);
select set_config(
  'request.jwt.claims',
  jsonb_build_object('role', 'authenticated', 'sub', current_setting('erp2_test.admin_a'))::text,
  true
);
select set_config('request.jwt.claim.sub', current_setting('erp2_test.admin_a'), true);

do $pin_test$
declare
  v_staff_profile_a uuid := current_setting('erp2_test.staff_profile_a')::uuid;
  v_staff_a uuid := current_setting('erp2_test.staff_a')::uuid;
  v_admin_a uuid := current_setting('erp2_test.admin_a')::uuid;
  v_pin_result jsonb;
  v_unlock_result jsonb;
begin
  -- Execute the setter as the authenticated Admin, matching the real PostgREST grant.
  v_pin_result := public.set_staff_pin(v_staff_profile_a, '4321');
  if coalesce(v_pin_result->>'success', 'false') <> 'true'
     or v_pin_result->>'profile_id' <> v_staff_profile_a::text then
    raise exception 'AUTH: Admin PIN update did not confirm the exact target profile';
  end if;

  begin
    perform public.set_staff_pin(gen_random_uuid(), '4321');
    raise exception 'SECURITY: PIN setter accepted a non-existent profile';
  exception when insufficient_privilege then
    null;
  end;

  -- Switch only the JWT subject to the staff identity and verify the newly saved bcrypt hash.
  perform set_config('request.jwt.claims',
    jsonb_build_object('role', 'authenticated', 'sub', v_staff_a::text)::text, true);
  perform set_config('request.jwt.claim.sub', v_staff_a::text, true);
  v_unlock_result := public.verify_staff_pin(v_staff_profile_a, '4321');
  if coalesce(v_unlock_result->>'success', 'false') <> 'true' then
    raise exception 'AUTH: newly saved staff PIN did not verify for the target identity';
  end if;
  if not public.fn_has_manual_permission(array['pos'])
     or public.fn_has_manual_permission(array['expenses']) then
    raise exception 'RBAC: individual profile permissions did not override role permissions';
  end if;

  -- Restore the Admin identity for the tenant isolation and accounting tests below.
  perform set_config('request.jwt.claims',
    jsonb_build_object('role', 'authenticated', 'sub', v_admin_a::text)::text, true);
  perform set_config('request.jwt.claim.sub', v_admin_a::text, true);
end;
$pin_test$;

select set_config('app.current_company_id', current_setting('erp2_test.company_b'), true);

do $tenant$
declare
  v_company_a uuid := current_setting('erp2_test.company_a')::uuid;
  v_company_b uuid := current_setting('erp2_test.company_b')::uuid;
  v_rows integer;
  v_price_rejected boolean := false;
  v_price_result jsonb;
  v_price_stock_before numeric;
  v_bank_request_id uuid := gen_random_uuid();
  v_bank_key text := 'erp2-test-bank-' || gen_random_uuid()::text;
  v_split_request_id uuid := gen_random_uuid();
  v_split_key text := 'erp2-test-split-' || gen_random_uuid()::text;
  v_duplicate_result jsonb;
  v_sales_return_source uuid;
  v_sales_return_result jsonb;
  v_sales_return_id uuid;
  v_sales_return_group uuid;
  v_sales_return_bank_before numeric;
  v_sales_return_stock_before numeric;
  v_staff_profile_a uuid := current_setting('erp2_test.staff_profile_a')::uuid;
  v_pin_result jsonb;
  v_unlock_result jsonb;
begin
  if public.current_company_id() <> v_company_a then
    raise exception 'TENANT ISOLATION: current_company_id trusted the client GUC or resolved the wrong company';
  end if;
  if (select count(*) from public.companies where id = v_company_a) <> 1 then
    raise exception 'TENANT ISOLATION: authenticated admin cannot read own company';
  end if;
  if (select count(*) from public.companies where id = v_company_b) <> 0 then
    raise exception 'TENANT ISOLATION: Company A can read Company B';
  end if;

  -- An Admin must not assign a role owned by another company to a local profile.
  begin
    update public.profiles
      set role_id = current_setting('erp2_test.role_b')::uuid
      where id = v_staff_profile_a;
    raise exception 'TENANT ISOLATION: cross-company role assignment was accepted';
  exception when insufficient_privilege then
    null;
  end;

  -- An Admin cannot promote staff, create another Admin, or grant the reserved all bypass.
  begin
    update public.profiles set role = 'Admin' where id = v_staff_profile_a;
    raise exception 'SECURITY: company Admin promoted a staff profile to Admin';
  exception when insufficient_privilege then
    null;
  end;
  begin
    insert into public.profiles(company_id, full_name, role)
    values (v_company_a, 'ERP2_TEST_FORBIDDEN_ADMIN', 'Admin');
    raise exception 'SECURITY: company Admin created another Admin profile';
  exception when insufficient_privilege then
    null;
  end;
  begin
    update public.profiles set permissions = array['all']::text[] where id = v_staff_profile_a;
    raise exception 'SECURITY: company Admin granted the reserved all permission directly';
  exception when insufficient_privilege then
    null;
  end;
  begin
    insert into public.roles(company_id, name, permissions)
    values (v_company_a, 'ERP2_TEST_FORBIDDEN_ALL_ROLE', '["all"]'::jsonb);
    raise exception 'SECURITY: company Admin created a role with the reserved all permission';
  exception when insufficient_privilege then
    null;
  end;
  begin
    update public.roles set permissions = '["all"]'::jsonb
    where id = current_setting('erp2_test.role_a')::uuid;
    raise exception 'SECURITY: company Admin added the reserved all permission to an existing role';
  exception when insufficient_privilege then
    null;
  end;

  if exists (
    select 1 from pg_class c join pg_namespace n on n.oid=c.relnamespace
    where n.nspname='public' and c.relkind='v'
      and c.relname in ('v_ap_outstanding','v_ar_outstanding','v_best_sellers','v_monthly_revenue','view_account_balances')
      and not coalesce(c.reloptions, array[]::text[]) @> array['security_invoker=true']::text[]
  ) then
    raise exception 'SECURITY: reporting views must run with caller privileges and underlying RLS';
  end if;
  if has_table_privilege('anon','public.v_ap_outstanding','SELECT')
     or has_table_privilege('anon','public.v_ar_outstanding','SELECT')
     or has_table_privilege('anon','public.v_best_sellers','SELECT')
     or has_table_privilege('anon','public.v_monthly_revenue','SELECT')
     or has_table_privilege('anon','public.view_account_balances','SELECT') then
    raise exception 'SECURITY: anonymous users must not read reporting views';
  end if;
  if exists (select 1 from public.v_ap_outstanding where company_id=v_company_b)
     or exists (select 1 from public.v_ar_outstanding where company_id=v_company_b) then
    raise exception 'TENANT ISOLATION: reporting views exposed Company B contact balances to Company A';
  end if;

  -- Company admins create an unlinked staff profile; the trusted login route provisions Auth later.
  insert into public.profiles(auth_user_id, company_id, full_name, role)
  values (null, v_company_a, 'ERP2 Test Unlinked Staff', 'Staff');
  get diagnostics v_rows = row_count;
  if v_rows <> 1 then
    raise exception 'FUNCTIONAL: admin could not create an unlinked staff profile';
  end if;
  if (select count(*) from public.profiles where company_id = v_company_b) <> 0 then
    raise exception 'TENANT ISOLATION: Company A can read Company B profiles';
  end if;
  if (select count(*) from public.uom where company_id = v_company_b) <> 0 then
    raise exception 'TENANT ISOLATION: Company A can read Company B UOM rows';
  end if;

  update public.uom set name = 'ERP2_TEST_UOM_TAMPERED' where company_id = v_company_b;
  get diagnostics v_rows = row_count;
  if v_rows <> 0 then
    raise exception 'TENANT ISOLATION: Company A updated Company B UOM rows';
  end if;

  perform public.fn_assert_manual_permission(array['expenses', 'ar', 'ap', 'pos']);

  -- Manual AR must create a posted transaction, update the customer balance and balance the ledger atomically.
  perform public.rpc_create_manual_ar(
    'erp2-test-manual-ar-rollback-001',
    current_setting('erp2_test.customer_a')::uuid,
     1234.50,
    current_date,
    'ERP2 rollback test'
  );
  if (select count(*) from public.transactions
      where customer_id = current_setting('erp2_test.customer_a')::uuid
        and is_posted = true and payment_type = 'credit' and total_amount = 1234.50) <> 1 then
    raise exception 'FUNCTIONAL: manual AR transaction was not posted correctly';
  end if;
  if (select current_balance from public.contacts
      where id = current_setting('erp2_test.customer_a')::uuid) <> 1234.50 then
    raise exception 'FUNCTIONAL: manual AR did not update customer balance';
  end if;
  if (select coalesce(sum(debit),0) from public.ledger
      where ref_id = (select id from public.transactions
        where customer_id = current_setting('erp2_test.customer_a')::uuid
          and total_amount = 1234.50 order by created_at desc limit 1))
     <> (select coalesce(sum(credit),0) from public.ledger
      where ref_id = (select id from public.transactions
        where customer_id = current_setting('erp2_test.customer_a')::uuid
          and total_amount = 1234.50 order by created_at desc limit 1)) then
    raise exception 'FUNCTIONAL: manual AR ledger is not balanced';
  end if;

  -- POS cash, credit and bank+credit split postings must balance stock, AR and bank ledgers.
  v_sales_return_result := public.rpc_post_pos_sale_from_draft_v2(
    gen_random_uuid(), 'erp2-test-cash-' || gen_random_uuid()::text,
    jsonb_build_object(
      'parties', jsonb_build_object('customer_id', current_setting('erp2_test.customer_a'), 'staff_profile_id', ''),
      'totals', jsonb_build_object('grand_total', 100, 'amount_paid', 100),
      'payment', jsonb_build_object('payment_type', 'cash', 'bank_account_id', ''),
      'lines', jsonb_build_array(jsonb_build_object('product_id', current_setting('erp2_test.product_a'), 'qty', 1, 'unit_price', 100))
    )
  );
  v_sales_return_source := (v_sales_return_result->>'transaction_id')::uuid;

  perform public.rpc_post_pos_sale_from_draft_v2(
    v_bank_request_id, v_bank_key,
    jsonb_build_object(
      'parties', jsonb_build_object('customer_id', current_setting('erp2_test.customer_a'), 'staff_profile_id', ''),
      'totals', jsonb_build_object('grand_total', 100, 'amount_paid', 100),
      'payment', jsonb_build_object('payment_type', 'bank', 'bank_account_id', current_setting('erp2_test.bank_a')),
      'lines', jsonb_build_array(jsonb_build_object('product_id', current_setting('erp2_test.product_a'), 'qty', 1, 'unit_price', 100))
    )
  );

  perform public.rpc_post_pos_sale_from_draft_v2(
    gen_random_uuid(), 'erp2-test-credit-' || gen_random_uuid()::text,
    jsonb_build_object(
      'parties', jsonb_build_object('customer_id', current_setting('erp2_test.customer_a'), 'staff_profile_id', ''),
      'totals', jsonb_build_object('grand_total', 100, 'amount_paid', 0),
      'payment', jsonb_build_object('payment_type', 'credit', 'bank_account_id', ''),
      'lines', jsonb_build_array(jsonb_build_object('product_id', current_setting('erp2_test.product_a'), 'qty', 1, 'unit_price', 100))
    )
  );

  perform public.rpc_post_pos_sale_from_draft_v2(
    v_split_request_id, v_split_key,
    jsonb_build_object(
      'parties', jsonb_build_object('customer_id', current_setting('erp2_test.customer_a'), 'staff_profile_id', ''),
      'totals', jsonb_build_object('grand_total', 100, 'amount_paid', 50),
      'payment', jsonb_build_object('payment_type', 'split', 'bank_account_id', current_setting('erp2_test.bank_a')),
      'lines', jsonb_build_array(jsonb_build_object('product_id', current_setting('erp2_test.product_a'), 'qty', 1, 'unit_price', 100))
    )
  );

  v_duplicate_result := public.rpc_post_pos_sale_from_draft_v2(
    v_split_request_id, v_split_key,
    jsonb_build_object(
      'parties', jsonb_build_object('customer_id', current_setting('erp2_test.customer_a'), 'staff_profile_id', ''),
      'totals', jsonb_build_object('grand_total', 100, 'amount_paid', 50),
      'payment', jsonb_build_object('payment_type', 'split', 'bank_account_id', current_setting('erp2_test.bank_a')),
      'lines', jsonb_build_array(jsonb_build_object('product_id', current_setting('erp2_test.product_a'), 'qty', 1, 'unit_price', 100))
    )
  );
  if coalesce(v_duplicate_result->>'status', '') <> 'DUPLICATE' then
    raise exception 'FUNCTIONAL: POS idempotency retry was not rejected as duplicate';
  end if;

  if (select stock_qty from public.products where id = current_setting('erp2_test.product_a')::uuid) <> 6 then
    raise exception 'FUNCTIONAL: POS cash/credit/split did not decrement stock exactly once per sale';
  end if;
  if (select current_balance from public.bank_accounts where id = current_setting('erp2_test.bank_a')::uuid) <> 150 then
    raise exception 'FUNCTIONAL: split bank payment did not update bank balance exactly once';
  end if;
  if (select current_balance from public.contacts where id = current_setting('erp2_test.customer_a')::uuid) <> 1384.50 then
    raise exception 'FUNCTIONAL: POS credit/split did not update customer AR balance correctly';
  end if;
  if (select count(*) from public.transactions
      where company_id = current_setting('erp2_test.company_a')::uuid
        and staff_id = current_setting('erp2_test.admin_profile_a')::uuid
        and total_amount = 100
        and payment_type in ('cash','bank','credit','split')) <> 4 then
    raise exception 'FUNCTIONAL: POS did not bind transactions to the authenticated staff profile';
  end if;
  if exists (
    select 1 from public.transactions t
    where t.company_id = current_setting('erp2_test.company_a')::uuid
      and t.payment_type in ('cash','credit','split')
      and abs(
        (select coalesce(sum(l.debit),0) from public.ledger l where l.ref_id=t.id and l.company_id=t.company_id)
        -
        (select coalesce(sum(l.credit),0) from public.ledger l where l.ref_id=t.id and l.company_id=t.company_id)
      ) > 0.01
  ) then
    raise exception 'FUNCTIONAL: POS cash/credit/split ledger is unbalanced';
  end if;

  -- Sales return must reject duplicate product lines and be retry-safe.
  begin
    perform public.rpc_record_sales_return_v2(
      'erp2-test-return-duplicate-001',
      v_sales_return_source,
      current_setting('erp2_test.customer_a')::uuid,
      jsonb_build_array(
        jsonb_build_object('product_id', current_setting('erp2_test.product_a'), 'return_qty', 1, 'unit_price', 100),
        jsonb_build_object('product_id', upper(current_setting('erp2_test.product_a')), 'return_qty', 1, 'unit_price', 100)
      ),
      200, 'cash', current_setting('erp2_test.bank_a')::uuid, 'ERP2 duplicate line regression'
    );
    raise exception 'DATA INTEGRITY: sales return accepted duplicate product lines';
  exception when sqlstate '22023' then null;
  end;

  select current_balance into v_sales_return_bank_before
  from public.bank_accounts where id=current_setting('erp2_test.bank_a')::uuid;
  select stock_qty into v_sales_return_stock_before
  from public.products where id=current_setting('erp2_test.product_a')::uuid;
  v_sales_return_result := public.rpc_record_sales_return_v2(
    'erp2-test-sales-return-001',
    v_sales_return_source,
    current_setting('erp2_test.customer_a')::uuid,
    jsonb_build_array(jsonb_build_object(
      'product_id', current_setting('erp2_test.product_a'), 'return_qty', 1, 'unit_price', 100
    )),
    100, 'cash', current_setting('erp2_test.bank_a')::uuid, 'ERP2 sales return regression'
  );
  v_sales_return_id := (v_sales_return_result->>'sales_return_id')::uuid;
  v_sales_return_group := (v_sales_return_result->>'ledger_entry_group_id')::uuid;
  v_sales_return_result := public.rpc_record_sales_return_v2(
    'erp2-test-sales-return-001',
    v_sales_return_source,
    current_setting('erp2_test.customer_a')::uuid,
    jsonb_build_array(jsonb_build_object(
      'product_id', current_setting('erp2_test.product_a'), 'return_qty', 1, 'unit_price', 100
    )),
    100, 'cash', current_setting('erp2_test.bank_a')::uuid, 'ERP2 sales return regression'
  );
  if (v_sales_return_result->>'sales_return_id')::uuid <> v_sales_return_id
     or coalesce(v_sales_return_result->>'idempotent_replay','false') <> 'true'
     or (select current_balance from public.bank_accounts where id=current_setting('erp2_test.bank_a')::uuid) <> v_sales_return_bank_before-100
     or (select stock_qty from public.products where id=current_setting('erp2_test.product_a')::uuid) <> v_sales_return_stock_before+1
     or (select count(*) from public.sales_returns where id=v_sales_return_id) <> 1
     or (select count(*) from public.ledger where entry_group_id=v_sales_return_group) <> 4
     or (select coalesce(sum(debit),0)-sum(credit) from public.ledger where entry_group_id=v_sales_return_group) <> 0 then
    raise exception 'IDEMPOTENCY/ACCOUNTING: sales return retry duplicated stock, refund, record or ledger';
  end if;

  begin
    perform public.rpc_post_pos_sale_from_draft_v2(
      gen_random_uuid(), 'erp2-test-price-' || gen_random_uuid()::text,
      jsonb_build_object(
        'parties', jsonb_build_object('customer_id', current_setting('erp2_test.customer_a'), 'staff_profile_id', ''),
        'totals', jsonb_build_object('grand_total', 99, 'amount_paid', 99),
        'payment', jsonb_build_object('payment_type', 'cash', 'bank_account_id', ''),
        'lines', jsonb_build_array(jsonb_build_object('product_id', current_setting('erp2_test.product_a'), 'qty', 1, 'unit_price', 99))
      )
    );
  exception when raise_exception then
    v_price_rejected := true;
  end;
  if not v_price_rejected then
    raise exception 'SECURITY: POS accepted an unauthorized product price override';
  end if;

  -- The existing company setting is the single server-side gate. When enabled,
  -- an authorized POS user may apply a custom price, including below cost.
  -- Run this positive-path assertion in a PL/pgSQL subtransaction so its test
  -- sale, stock movement and setting change are rolled back before later tests.
  begin
    update public.companies set allow_price_edit = true where id = v_company_a;
    select stock_qty into v_price_stock_before
    from public.products where id = current_setting('erp2_test.product_a')::uuid;
    v_price_result := public.rpc_post_pos_sale_from_draft_v2(
      gen_random_uuid(),
      'erp2-test-price-enabled-' || gen_random_uuid()::text,
      jsonb_build_object(
        'parties', jsonb_build_object('customer_id', current_setting('erp2_test.customer_a'), 'staff_profile_id', ''),
        'totals', jsonb_build_object('grand_total', 30, 'amount_paid', 30),
        'payment', jsonb_build_object('payment_type', 'cash', 'bank_account_id', ''),
        'lines', jsonb_build_array(jsonb_build_object(
          'product_id', current_setting('erp2_test.product_a'), 'qty', 1, 'unit_price', 30
        ))
      )
    );
    if coalesce(v_price_result->>'status', '') <> 'POSTED'
       or (select stock_qty from public.products where id = current_setting('erp2_test.product_a')::uuid) <> v_price_stock_before - 1 then
      raise exception 'FUNCTIONAL/ACCOUNTING: enabled company price-edit setting did not allow and post a below-cost POS override: %', v_price_result;
    end if;
    raise exception 'ERP2_TEST_ROLLBACK_PRICE_OVERRIDE';
  exception when others then
    if sqlerrm <> 'ERP2_TEST_ROLLBACK_PRICE_OVERRIDE' then
      raise;
    end if;
  end;

  -- Company admins may manage staff, but cannot forge or rebind Auth identities.
  begin
    update public.profiles
       set auth_user_id = gen_random_uuid()::text
     where auth_user_id = current_setting('erp2_test.admin_a');
    raise exception 'SECURITY: company admin rebound a profile to an arbitrary Auth identity';
  exception when insufficient_privilege then
    null;
  end;

  begin
    insert into public.profiles(auth_user_id, company_id, full_name, role)
    values (gen_random_uuid()::text, current_setting('erp2_test.company_a')::uuid, 'ERP2 Test Forged Auth Link', 'Staff');
    raise exception 'SECURITY: company admin created a profile bound to an arbitrary Auth identity';
  exception when insufficient_privilege then
    null;
  end;

  -- Company admins may manage staff, but must not grant or assume Owner.
  begin
    update public.profiles set role = 'Owner' where auth_user_id = current_setting('erp2_test.admin_a');
    get diagnostics v_rows = row_count;
    if v_rows <> 0 then
      raise exception 'RBAC: company admin promoted self to Owner';
    end if;
  exception when insufficient_privilege then
    null;
  end;

  begin
    insert into public.profiles(auth_user_id, company_id, full_name, role)
    values (gen_random_uuid()::text, current_setting('erp2_test.company_a')::uuid, 'ERP2 Test Owner Escalation', 'Owner');
    raise exception 'RBAC: company admin created an Owner profile';
  exception when insufficient_privilege then
    null;
  end;

  update public.companies set name = 'ERP2_TEST_COMPANY_B_TAMPERED' where id = v_company_b;
  get diagnostics v_rows = row_count;
  if v_rows <> 0 then
    raise exception 'TENANT ISOLATION: Company A updated Company B';
  end if;
end;
$tenant$;

select set_config(
  'request.jwt.claims',
  jsonb_build_object('role', 'authenticated', 'sub', current_setting('erp2_test.staff_a'))::text,
  true
);
select set_config('request.jwt.claim.sub', current_setting('erp2_test.staff_a'), true);
select set_config('app.current_company_id', current_setting('erp2_test.company_b'), true);

do $staff$
declare
  v_staff uuid := current_setting('erp2_test.staff_a')::uuid;
  v_admin uuid := current_setting('erp2_test.admin_a')::uuid;
  v_staff_profile uuid;
  v_unlock_result jsonb;
  v_attempt integer;
  v_rows integer;
  v_ar_result jsonb;
  v_ar_transaction uuid;
  v_ar_group uuid;
  v_debit numeric;
  v_credit numeric;
  v_balance numeric;
  v_balance_before numeric;
  v_supplier_balance_before numeric;
  v_payment_result jsonb;
  v_payment_id uuid;
  v_payment_group uuid;
  v_bank_balance_before numeric;
  v_stock_result jsonb;
  v_stock_before numeric;
  v_stock_audit_count integer;
  v_grn_result jsonb;
  v_grn_id uuid;
  v_grn_no text;
  v_grn_audit_count integer;
  v_category_id integer;
  v_category_denied boolean := false;
  v_purchase_result jsonb;
  v_purchase_id uuid;
  v_purchase_item_id uuid;
  v_purchase_items_count integer;
  v_purchase_rejected boolean := false;
  v_purchase_stock_before numeric;
begin
  select id into v_staff_profile from public.profiles where auth_user_id = v_staff::text;
  if v_staff_profile is null then
    raise exception 'FUNCTIONAL: authenticated staff profile was not found for PIN unlock test';
  end if;

  -- Create a category as the tenant admin, then prove a POS-only staff member
  -- cannot write categories through direct PostgREST table access.
  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  insert into public.categories(company_id, name)
  values (current_setting('erp2_test.company_a')::uuid, 'ERP2_TEST_CATEGORY_' || gen_random_uuid()::text)
  returning id into v_category_id;
  perform set_config('request.jwt.claim.sub', v_staff::text, true);

  begin
    insert into public.categories(company_id, name)
    values (current_setting('erp2_test.company_a')::uuid, 'ERP2_TEST_DENIED_CATEGORY_' || gen_random_uuid()::text);
  exception when insufficient_privilege then
    v_category_denied := true;
  end;
  if not v_category_denied then
    raise exception 'RBAC: POS-only staff inserted a category without Products permission';
  end if;

  update public.categories set name = name || '_TAMPERED' where id = v_category_id;
  get diagnostics v_rows = row_count;
  if v_rows <> 0 then
    raise exception 'RBAC: POS-only staff updated a category without Products permission';
  end if;

  delete from public.categories where id = v_category_id;
  get diagnostics v_rows = row_count;
  if v_rows <> 0 or not exists (select 1 from public.categories where id = v_category_id) then
    raise exception 'RBAC: POS-only staff deleted a category without Products permission';
  end if;

  -- Purchase draft save/update/delete must be atomic and module-scoped.
  begin
    perform public.rpc_save_purchase_draft_v2(
      null,
      current_setting('erp2_test.supplier_a')::uuid,
      jsonb_build_array(jsonb_build_object(
        'product_id', current_setting('erp2_test.product_a'),
        'qty', 1,
        'unit_price', 25
      )),
      0
    );
    raise exception 'RBAC: POS-only staff saved a purchase draft';
  exception when insufficient_privilege then
    null;
  end;

  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  update public.profiles set permissions = array['purchases']::text[]
   where auth_user_id = v_staff::text
     and company_id = current_setting('erp2_test.company_a')::uuid;
  perform set_config('request.jwt.claim.sub', v_staff::text, true);
  select stock_qty into v_purchase_stock_before
  from public.products where id = current_setting('erp2_test.product_a')::uuid;

  v_purchase_result := public.rpc_save_purchase_draft_v2(
    null,
    current_setting('erp2_test.supplier_a')::uuid,
    jsonb_build_array(jsonb_build_object(
      'product_id', current_setting('erp2_test.product_a'),
      'qty', 1,
      'unit_price', 25
    )),
    0
  );
  v_purchase_id := (v_purchase_result->>'purchase_id')::uuid;
  select count(*) into v_purchase_items_count
  from public.purchase_items where purchase_id = v_purchase_id;
  if coalesce(v_purchase_result->>'success', 'false') <> 'true'
     or v_purchase_items_count <> 1
     or not exists (
       select 1 from public.purchases
       where id = v_purchase_id
         and company_id = current_setting('erp2_test.company_a')::uuid
         and is_received = false
         and items_total = 25
     )
     or (select stock_qty from public.products where id=current_setting('erp2_test.product_a')::uuid) <> v_purchase_stock_before then
    raise exception 'FUNCTIONAL: atomic purchase draft creation changed header/items/stock incorrectly';
  end if;

  begin
    perform public.rpc_save_purchase_draft_v2(
      v_purchase_id,
      current_setting('erp2_test.supplier_a')::uuid,
      jsonb_build_array(jsonb_build_object(
        'product_id', gen_random_uuid(),
        'qty', 3,
        'unit_price', 99
      )),
      0
    );
  exception when others then
    v_purchase_rejected := true;
  end;
  select count(*) into v_purchase_items_count
  from public.purchase_items where purchase_id = v_purchase_id;
  if not v_purchase_rejected
     or v_purchase_items_count <> 1
     or (select items_total from public.purchases where id=v_purchase_id) <> 25 then
    raise exception 'INTEGRITY: failed purchase edit partially changed existing draft';
  end if;

  v_purchase_result := public.rpc_save_purchase_draft_v2(
    v_purchase_id,
    current_setting('erp2_test.supplier_a')::uuid,
    jsonb_build_array(jsonb_build_object(
      'product_id', current_setting('erp2_test.product_a'),
      'qty', 2,
      'unit_price', 30
    )),
    10
  );
  select count(*) into v_purchase_items_count
  from public.purchase_items where purchase_id = v_purchase_id;
  if coalesce(v_purchase_result->>'success', 'false') <> 'true'
     or v_purchase_items_count <> 1
     or (select items_total from public.purchases where id=v_purchase_id) <> 60
     or (select amount_paid from public.purchases where id=v_purchase_id) <> 10 then
    raise exception 'FUNCTIONAL: atomic purchase draft edit did not replace header and items together';
  end if;

  v_purchase_result := public.rpc_delete_purchase_draft_v2(v_purchase_id);
  if coalesce(v_purchase_result->>'success', 'false') <> 'true'
     or exists (select 1 from public.purchases where id=v_purchase_id)
     or exists (select 1 from public.purchase_items where purchase_id=v_purchase_id) then
    raise exception 'INTEGRITY: atomic purchase draft deletion left header or item rows behind';
  end if;
  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  update public.profiles set permissions = array['pos']::text[]
   where auth_user_id = v_staff::text
     and company_id = current_setting('erp2_test.company_a')::uuid;
  perform set_config('request.jwt.claim.sub', v_staff::text, true);

  -- The profile permission override must also be used by the in-app unlock verifier.
  v_unlock_result := public.verify_staff_pin(v_staff_profile, '4321');
  if coalesce(v_unlock_result->>'success', 'false') <> 'true'
     or not (coalesce(v_unlock_result->'permissions', '[]'::jsonb) ? 'pos')
     or (coalesce(v_unlock_result->'permissions', '[]'::jsonb) ? 'expenses') then
    raise exception 'RBAC: PIN unlock payload did not honor the profile permission override';
  end if;

  -- Six failed attempts lock the authenticated user's in-app PIN unlock,
  -- and a correct PIN cannot bypass the active lockout.
  for v_attempt in 1..6 loop
    v_unlock_result := public.verify_staff_pin(v_staff_profile, '0000');
  end loop;
  if coalesce(v_unlock_result->>'error', '') <> 'Too many unlock attempts' then
    raise exception 'SECURITY: in-app PIN unlock did not enforce persistent rate limiting';
  end if;
  v_unlock_result := public.verify_staff_pin(v_staff_profile, '4321');
  if coalesce(v_unlock_result->>'error', '') <> 'Too many unlock attempts' then
    raise exception 'SECURITY: correct PIN bypassed an active in-app unlock lockout';
  end if;
  begin
    perform public.rpc_create_manual_ar(
      'erp2-unauth-manual-ar-001',
      current_setting('erp2_test.customer_a')::uuid,
       1,
      current_date,
      'Unauthorized test'
    );
    raise exception 'RBAC: POS-only staff created a manual AR entry';
  exception when insufficient_privilege then
    null;
  end;

  perform public.fn_assert_manual_permission(array['pos']);
  begin
    perform public.fn_assert_manual_permission(array['expenses']);
    raise exception 'RBAC: staff without expenses permission recorded an expense';
  exception when insufficient_privilege then
    null;
  end;

  update public.roles set permissions = '["expenses"]'::jsonb
  where id = current_setting('erp2_test.role_a')::uuid;
  get diagnostics v_rows = row_count;
  if v_rows <> 0 then
    raise exception 'RBAC: staff modified company role permissions';
  end if;

  begin
    insert into public.expenses(company_id, category, amount)
    values (current_setting('erp2_test.company_a')::uuid, 'Unauthorized', 1);
    raise exception 'RBAC: POS-only staff inserted an expense directly';
  exception when insufficient_privilege then
    null;
  end;

  begin
    update public.products set stock_qty = 999
    where id = current_setting('erp2_test.product_a')::uuid;
    raise exception 'SECURITY: POS-only staff directly changed stock quantity';
  exception when insufficient_privilege then
    null;
  end;

  begin
    update public.contacts set current_balance = 999
    where id = current_setting('erp2_test.customer_a')::uuid;
    raise exception 'SECURITY: POS-only staff directly changed customer balance';
  exception when insufficient_privilege then
    null;
  end;

  begin
    insert into public.transactions(company_id, customer_id, total_amount, amount_received, is_posted, payment_type)
    values (
      current_setting('erp2_test.company_a')::uuid,
      current_setting('erp2_test.customer_a')::uuid,
      1, 0, false, 'credit'
    );
    raise exception 'SECURITY: staff inserted an unposted transaction directly';
  exception when insufficient_privilege then
    null;
  end;

  -- A POS-only staff member must not invoke finance, GRN or sales-return posting RPCs.
  begin
    perform public.rpc_receive_purchase(current_setting('erp2_test.company_a')::uuid, gen_random_uuid(), null);
    raise exception 'RBAC: POS-only staff received a purchase without GRN/Purchases permission';
  exception when insufficient_privilege then
    null;
  end;

  begin
    perform public.rpc_record_ap_payment_v2('erp2-unauth-ap-0001', null, 1, 'cash', null, null, current_date, null);
    raise exception 'RBAC: POS-only staff posted an AP payment';
  exception when insufficient_privilege then
    null;
  end;

  begin
    perform public.rpc_record_ar_payment_v2('erp2-unauth-ar-0001', null, 1, 'cash', null, null, current_date, null);
    raise exception 'RBAC: POS-only staff posted an AR payment';
  exception when insufficient_privilege then
    null;
  end;

  begin
    perform public.rpc_record_expense_v2('erp2-unauth-exp-0001', current_date, 'Unauthorized', 'Unauthorized', 1, 'cash', null, 'general', null);
    raise exception 'RBAC: POS-only staff posted an expense';
  exception when insufficient_privilege then
    null;
  end;

  begin
    perform public.rpc_record_sales_return_v2('erp2-unauth-return-001', null, null, '[]'::jsonb, 1, 'credit', null, null);
    raise exception 'RBAC: POS-only staff posted a sales return';
  exception when insufficient_privilege then
    null;
  end;

  if lower(public.current_user_role()) <> 'staff' then
    raise exception 'RBAC: authenticated staff role was not resolved';
  end if;

  update public.profiles set role = 'Admin' where auth_user_id = v_staff::text;
  get diagnostics v_rows = row_count;
  if v_rows <> 0 then
    raise exception 'RBAC: staff promoted their own profile';
  end if;

  update public.profiles set role = 'Staff' where auth_user_id = v_admin::text;
  get diagnostics v_rows = row_count;
  if v_rows <> 0 then
    raise exception 'RBAC: staff modified another profile';
  end if;

  -- Positive-path accounting regression: an AR-authorized staff profile creates
  -- one posted receivable, updates the customer balance, and writes balanced ledger rows.
  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  update public.profiles
     set permissions = array['ar']::text[]
   where auth_user_id = v_staff::text
     and company_id = current_setting('erp2_test.company_a')::uuid;
  get diagnostics v_rows = row_count;
  if v_rows <> 1 then
    raise exception 'FUNCTIONAL: admin could not assign AR permission to test staff';
  end if;
  select current_balance into v_balance_before
  from public.contacts
  where id = current_setting('erp2_test.customer_a')::uuid
    and company_id = current_setting('erp2_test.company_a')::uuid
    and contact_name = 'ERP2_TEST_CUSTOMER_A';
  if not found then
    raise exception 'FUNCTIONAL: isolated AR test customer was not found';
  end if;

  perform set_config('request.jwt.claim.sub', v_staff::text, true);
  v_ar_result := public.rpc_create_manual_ar(
    'erp2-test-manual-ar-001',
    current_setting('erp2_test.customer_a')::uuid,
    25,
    current_date,
    'ERP2 manual AR regression'
  );
  if coalesce(v_ar_result->>'success', 'false') <> 'true' then
    raise exception 'FUNCTIONAL: authorized staff could not create manual AR: %', v_ar_result;
  end if;
  -- Switch to the company admin for verification because AR-only staff may not have
  -- the separate Contacts module's read permission.
  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  v_ar_transaction := (v_ar_result->>'transaction_id')::uuid;
  v_ar_group := (v_ar_result->>'ledger_entry_group_id')::uuid;

  if not exists (
    select 1 from public.transactions
    where id = v_ar_transaction
      and company_id = current_setting('erp2_test.company_a')::uuid
      and customer_id = current_setting('erp2_test.customer_a')::uuid
      and is_posted = true
      and total_amount = 25
      and amount_received = 0
      and ledger_entry_group_id = v_ar_group
  ) then
    raise exception 'ACCOUNTING: manual AR transaction was not posted correctly';
  end if;

  select coalesce(sum(debit), 0), coalesce(sum(credit), 0), count(*)
    into v_debit, v_credit, v_rows
  from public.ledger
  where company_id = current_setting('erp2_test.company_a')::uuid
    and entry_group_id = v_ar_group;
  if v_rows <> 2 or v_debit <> 25 or v_credit <> 25 then
    raise exception 'ACCOUNTING: manual AR ledger is not balanced (rows %, debit %, credit %)', v_rows, v_debit, v_credit;
  end if;

  select current_balance into v_balance
  from public.contacts
  where id = current_setting('erp2_test.customer_a')::uuid
    and company_id = current_setting('erp2_test.company_a')::uuid;
  if v_balance <> v_balance_before + 25 then
    raise exception 'ACCOUNTING: manual AR customer balance was not incremented exactly once (before %, after %)', v_balance_before, v_balance;
  end if;

  v_ar_result := public.rpc_create_manual_ar(
    'erp2-test-manual-ar-001',
    current_setting('erp2_test.customer_a')::uuid,
    25,
    current_date,
    'ERP2 manual AR regression'
  );
  if (v_ar_result->>'transaction_id')::uuid <> v_ar_transaction
     or coalesce(v_ar_result->>'idempotent_replay','false') <> 'true'
     or (select current_balance from public.contacts where id=current_setting('erp2_test.customer_a')::uuid) <> v_balance_before+25
     or (select count(*) from public.ledger where entry_group_id=v_ar_group) <> 2 then
    raise exception 'IDEMPOTENCY: manual AR retry duplicated customer or ledger mutations';
  end if;

  -- Positive-path AR receipt tests: cash and bank receipts must reduce customer AR,
  -- increase bank balance only for bank receipts, and create balanced ledger groups.
  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  update public.profiles set permissions = array['ar']::text[]
   where auth_user_id = v_staff::text and company_id = current_setting('erp2_test.company_a')::uuid;
  perform set_config('request.jwt.claim.sub', v_staff::text, true);
  select current_balance into v_balance_before from public.contacts
   where id = current_setting('erp2_test.customer_a')::uuid;
  v_payment_result := public.rpc_record_ar_payment_v2(
    'erp2-test-ar-cash-001', current_setting('erp2_test.customer_a')::uuid, 10, 'cash', null, null, current_date, 'ERP2 AR cash regression'
  );
  v_payment_id := (v_payment_result->>'payment_id')::uuid;
  v_payment_group := (v_payment_result->>'ledger_entry_group_id')::uuid;
  select count(*) into v_rows from public.ar_payments where id=v_payment_id;
  if v_rows <> 1 then raise exception 'RBAC: AR-authorized staff cannot read its tenant AR payment'; end if;
  if coalesce(v_payment_result->>'success','false') <> 'true'
     or (select current_balance from public.contacts where id=current_setting('erp2_test.customer_a')::uuid) <> v_balance_before-10
     or (select coalesce(sum(debit),0)-sum(credit) from public.ledger where entry_group_id=v_payment_group) <> 0
     or (select count(*) from public.ledger where entry_group_id=v_payment_group) <> 2 then
    raise exception 'ACCOUNTING: AR cash receipt failed balance, customer or ledger verification';
  end if;

  -- Replaying the same AR request must return the original posting without another mutation.
  v_payment_result := public.rpc_record_ar_payment_v2(
    'erp2-test-ar-cash-001', current_setting('erp2_test.customer_a')::uuid, 10, 'cash', null, null, current_date, 'ERP2 AR cash regression'
  );
  if (v_payment_result->>'payment_id')::uuid <> v_payment_id
     or coalesce(v_payment_result->>'idempotent_replay','false') <> 'true'
     or (select current_balance from public.contacts where id=current_setting('erp2_test.customer_a')::uuid) <> v_balance_before-10
     or (select count(*) from public.ledger where entry_group_id=v_payment_group) <> 2 then
    raise exception 'IDEMPOTENCY: AR payment retry duplicated or changed the original posting';
  end if;
  begin
    perform public.rpc_record_ar_payment_v2(
      'erp2-test-ar-cash-001', current_setting('erp2_test.customer_a')::uuid, 11, 'cash', null, null, current_date, 'ERP2 AR cash regression'
    );
    raise exception 'IDEMPOTENCY: AR key reuse with a different payload was accepted';
  exception when sqlstate '22023' then null;
  end;

  select current_balance into v_bank_balance_before from public.bank_accounts where id=current_setting('erp2_test.bank_a')::uuid;
  v_payment_result := public.rpc_record_ar_payment_v2(
    'erp2-test-ar-bank-001', current_setting('erp2_test.customer_a')::uuid, 5, 'bank', null,
    current_setting('erp2_test.bank_a')::uuid, current_date, 'ERP2 AR bank regression'
  );
  v_payment_id := (v_payment_result->>'payment_id')::uuid;
  v_payment_group := (v_payment_result->>'ledger_entry_group_id')::uuid;
  if coalesce(v_payment_result->>'success','false') <> 'true'
     or (select current_balance from public.bank_accounts where id=current_setting('erp2_test.bank_a')::uuid) <> v_bank_balance_before+5
     or (select coalesce(sum(debit),0)-sum(credit) from public.ledger where entry_group_id=v_payment_group) <> 0 then
    raise exception 'ACCOUNTING: AR bank receipt failed bank or ledger verification';
  end if;

  -- Positive-path AP disbursements must reduce supplier payable and bank cash consistently.
  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  update public.profiles set permissions = array['ap']::text[]
   where auth_user_id = v_staff::text and company_id = current_setting('erp2_test.company_a')::uuid;
  perform set_config('request.jwt.claim.sub', v_staff::text, true);
  select current_balance into v_supplier_balance_before from public.contacts where id=current_setting('erp2_test.supplier_a')::uuid;
  v_payment_result := public.rpc_record_ap_payment_v2(
    'erp2-test-ap-cash-001', current_setting('erp2_test.supplier_a')::uuid, 30, 'cash', current_setting('erp2_test.purchase_a')::uuid, null, current_date, 'ERP2 AP cash regression'
  );
  v_payment_id := (v_payment_result->>'payment_id')::uuid;
  v_payment_group := (v_payment_result->>'ledger_entry_group_id')::uuid;
  select count(*) into v_rows from public.ap_payments where id=v_payment_id;
  if v_rows <> 1 then raise exception 'RBAC: AP-authorized staff cannot read its tenant AP payment'; end if;
  if coalesce(v_payment_result->>'success','false') <> 'true'
     or (select current_balance from public.contacts where id=current_setting('erp2_test.supplier_a')::uuid) <> v_supplier_balance_before-30
     or (select coalesce(sum(debit),0)-sum(credit) from public.ledger where entry_group_id=v_payment_group) <> 0
     or (select count(*) from public.ledger where entry_group_id=v_payment_group) <> 2 then
    raise exception 'ACCOUNTING: AP cash payment failed supplier or ledger verification';
  end if;

  v_payment_result := public.rpc_record_ap_payment_v2(
    'erp2-test-ap-cash-001', current_setting('erp2_test.supplier_a')::uuid, 30, 'cash',
    current_setting('erp2_test.purchase_a')::uuid, null, current_date, 'ERP2 AP cash regression'
  );
  if (v_payment_result->>'payment_id')::uuid <> v_payment_id
     or coalesce(v_payment_result->>'idempotent_replay','false') <> 'true'
     or (select current_balance from public.contacts where id=current_setting('erp2_test.supplier_a')::uuid) <> v_supplier_balance_before-30
     or (select amount_paid from public.purchases where id=current_setting('erp2_test.purchase_a')::uuid) <> 30
     or (select count(*) from public.ledger where entry_group_id=v_payment_group) <> 2 then
    raise exception 'IDEMPOTENCY: AP payment retry duplicated supplier/purchase/ledger mutations';
  end if;

  select current_balance into v_bank_balance_before from public.bank_accounts where id=current_setting('erp2_test.bank_a')::uuid;
  v_payment_result := public.rpc_record_ap_payment_v2(
    'erp2-test-ap-bank-001', current_setting('erp2_test.supplier_a')::uuid, 20, 'bank', current_setting('erp2_test.purchase_a')::uuid,
    current_setting('erp2_test.bank_a')::uuid, current_date, 'ERP2 AP bank regression'
  );
  v_payment_id := (v_payment_result->>'payment_id')::uuid;
  v_payment_group := (v_payment_result->>'ledger_entry_group_id')::uuid;
  if coalesce(v_payment_result->>'success','false') <> 'true'
     or (select current_balance from public.contacts where id=current_setting('erp2_test.supplier_a')::uuid) <> v_supplier_balance_before-50
     or (select amount_paid from public.purchases where id=current_setting('erp2_test.purchase_a')::uuid) <> 50
     or (select current_balance from public.bank_accounts where id=current_setting('erp2_test.bank_a')::uuid) <> v_bank_balance_before-20
     or (select coalesce(sum(debit),0)-sum(credit) from public.ledger where entry_group_id=v_payment_group) <> 0 then
    raise exception 'ACCOUNTING: AP bank payment failed supplier, bank or ledger verification';
  end if;

  -- Positive-path expense posting verifies the expense record, bank decrease and balanced journal.
  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  update public.profiles set permissions = array['expenses']::text[]
   where auth_user_id = v_staff::text and company_id = current_setting('erp2_test.company_a')::uuid;
  perform set_config('request.jwt.claim.sub', v_staff::text, true);
  select current_balance into v_bank_balance_before from public.bank_accounts where id=current_setting('erp2_test.bank_a')::uuid;
  v_payment_result := public.rpc_record_expense_v2(
    'erp2-test-expense-bank-001', current_date, 'ERP2_TEST', 'ERP2 expense regression', 15, 'bank',
    current_setting('erp2_test.bank_a')::uuid, 'general', null
  );
  v_payment_id := (v_payment_result->>'expense_id')::uuid;
  v_payment_group := (v_payment_result->>'ledger_entry_group_id')::uuid;
  select count(*) into v_rows from public.expenses where id=v_payment_id;
  if v_rows <> 1 then raise exception 'RBAC: Expenses-authorized staff cannot read its tenant expense'; end if;
  if coalesce(v_payment_result->>'success','false') <> 'true'
     or (select current_balance from public.bank_accounts where id=current_setting('erp2_test.bank_a')::uuid) <> v_bank_balance_before-15
     or (select coalesce(sum(debit),0)-sum(credit) from public.ledger where entry_group_id=v_payment_group) <> 0
     or (select count(*) from public.ledger where entry_group_id=v_payment_group) <> 2 then
    raise exception 'ACCOUNTING: bank expense failed record, bank or ledger verification';
  end if;

  v_payment_result := public.rpc_record_expense_v2(
    'erp2-test-expense-bank-001', current_date, 'ERP2_TEST', 'ERP2 expense regression', 15, 'bank',
    current_setting('erp2_test.bank_a')::uuid, 'general', null
  );
  if (v_payment_result->>'expense_id')::uuid <> v_payment_id
     or coalesce(v_payment_result->>'idempotent_replay','false') <> 'true'
     or (select current_balance from public.bank_accounts where id=current_setting('erp2_test.bank_a')::uuid) <> v_bank_balance_before-15
     or (select count(*) from public.ledger where entry_group_id=v_payment_group) <> 2 then
    raise exception 'IDEMPOTENCY: expense retry duplicated bank/ledger mutations';
  end if;
  update public.expenses set amount = 999 where id = v_payment_id;
  get diagnostics v_rows = row_count;
  if v_rows <> 0 then raise exception 'SECURITY: posted expense was editable outside reversal flow'; end if;
  delete from public.expenses where id = v_payment_id;
  get diagnostics v_rows = row_count;
  if v_rows <> 0 then raise exception 'SECURITY: posted expense was deletable outside reversal flow'; end if;

  -- Inventory stock is adjusted atomically by an audited RPC, not a direct table update.
  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  update public.profiles set permissions = array['products']::text[]
   where auth_user_id = v_staff::text and company_id = current_setting('erp2_test.company_a')::uuid;
  perform set_config('request.jwt.claim.sub', v_staff::text, true);

  -- Products-authorized staff must retain the full category CRUD path.
  insert into public.categories(company_id, name)
  values (current_setting('erp2_test.company_a')::uuid, 'ERP2_TEST_ALLOWED_CATEGORY_' || gen_random_uuid()::text)
  returning id into v_category_id;
  update public.categories set name = name || '_UPDATED' where id = v_category_id;
  get diagnostics v_rows = row_count;
  if v_rows <> 1 then
    raise exception 'FUNCTIONAL: Products-authorized staff could not update a category';
  end if;
  delete from public.categories where id = v_category_id;
  get diagnostics v_rows = row_count;
  if v_rows <> 1 then
    raise exception 'FUNCTIONAL: Products-authorized staff could not delete a category';
  end if;

  -- Manual surplus/shrinkage requires a verified landed-cost basis and a journal.
  update public.products set landing_cost=coalesce(landing_cost,base_cost,1)
   where id=current_setting('erp2_test.product_a')::uuid
     and company_id=current_setting('erp2_test.company_a')::uuid;
  select stock_qty into v_stock_before from public.products where id=current_setting('erp2_test.product_a')::uuid;
  v_stock_result := public.rpc_post_inventory_adjustment(
    gen_random_uuid(),'manual-sec-adjust-'||gen_random_uuid(),
    current_setting('erp2_test.product_a')::uuid,2,now(),'ERP2 stock adjustment regression'
  );
  if coalesce(v_stock_result->>'success','false') <> 'true'
     or (v_stock_result->>'new_quantity')::numeric <> v_stock_before+2
     or (select count(*) from public.ledger where ref_id=(v_stock_result->>'adjustment_id')::uuid)<>2 then
    raise exception 'FUNCTIONAL: authorized journal-backed stock adjustment RPC failed: %', v_stock_result;
  end if;
  begin
    perform public.rpc_post_inventory_adjustment(
      gen_random_uuid(),'manual-sec-adjust-overdraw-'||gen_random_uuid(),
      current_setting('erp2_test.product_a')::uuid,-999,now(),'ERP2 negative stock regression'
    );
    raise exception 'SECURITY: inventory adjustment RPC allowed negative inventory';
  exception when sqlstate '22023' then
    null;
  end;
  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  select count(*) into v_stock_audit_count from public.audit_events
   where company_id = current_setting('erp2_test.company_a')::uuid
     and user_id = v_staff_profile and event_name = 'inventory_adjustment_posted'
     and payload_json->>'product_id' = current_setting('erp2_test.product_a');
  if v_stock_audit_count <> 1
     or (select stock_qty from public.products where id=current_setting('erp2_test.product_a')::uuid) <> v_stock_before+2 then
    raise exception 'ACCOUNTING: stock adjustment did not persist quantity, journal and audit record exactly once';
  end if;

  -- Every new GRN must link to a Purchase Order. Partial receipt posts stock,
  -- AP and cash proportionally; retry, over-receipt, reversal and tombstone are checked.
  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  select current_balance into v_supplier_balance_before
  from public.contacts where id = current_setting('erp2_test.supplier_a')::uuid
    and company_id = current_setting('erp2_test.company_a')::uuid;

  v_purchase_result := public.rpc_save_purchase_draft_v2(
    null,
    current_setting('erp2_test.supplier_a')::uuid,
    jsonb_build_array(jsonb_build_object(
      'product_id', current_setting('erp2_test.product_a'),
      'qty', 5,
      'unit_price', 40
    )),
    10
  );
  v_purchase_id := (v_purchase_result->>'purchase_id')::uuid;
  select id into v_purchase_item_id
  from public.purchase_items where purchase_id = v_purchase_id;
  if coalesce(v_purchase_result->>'success','false') <> 'true'
     or v_purchase_item_id is null then
    raise exception 'FUNCTIONAL: synthetic PO for partial GRN regression was not created';
  end if;

  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  update public.profiles set permissions = array['grn']::text[]
   where auth_user_id = v_staff::text and company_id = current_setting('erp2_test.company_a')::uuid;
  perform set_config('request.jwt.claim.sub', v_staff::text, true);

  -- GRN-only staff cannot receive against a PO without Purchases permission.
  begin
    perform public.rpc_create_grn_v2(
      'ERP2_TEST_GRN_RBAC_' || gen_random_uuid()::text,
      current_setting('erp2_test.supplier_a')::uuid,
      current_date, null, null, 'GRN Purchases permission regression',
      jsonb_build_array(jsonb_build_object(
        'purchase_item_id', v_purchase_item_id,
        'product_id', current_setting('erp2_test.product_a'),
        'qty_received', 1, 'unit_cost', 40
      )),
      v_purchase_id
    );
    raise exception 'RBAC: GRN-only staff received a PO without Purchases permission';
  exception when insufficient_privilege then
    null;
  end;

  -- Standalone GRNs are rejected so a PO delivery cannot bypass its receipt link.
  begin
    perform public.rpc_create_grn_v2(
      'ERP2_TEST_GRN_UNLINKED_' || gen_random_uuid()::text,
      current_setting('erp2_test.supplier_a')::uuid,
      current_date, null, null, 'Unlinked GRN rejection regression',
      jsonb_build_array(jsonb_build_object(
        'product_id', current_setting('erp2_test.product_a'),
        'qty_received', 1, 'unit_cost', 40
      ))
    );
    raise exception 'INTEGRITY: unlinked GRN receipt was accepted';
  exception when sqlstate '22023' then
    null;
  end;

  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  update public.profiles set permissions = array['grn','purchases']::text[]
   where auth_user_id = v_staff::text and company_id = current_setting('erp2_test.company_a')::uuid;
  perform set_config('request.jwt.claim.sub', v_staff::text, true);

  -- PostgreSQL numeric accepts NaN/Infinity; linked GRN must reject both.
  begin
    perform public.rpc_create_grn_v2(
      'ERP2_TEST_GRN_NAN_' || gen_random_uuid()::text,
      current_setting('erp2_test.supplier_a')::uuid,
      current_date, null, null, 'GRN finite quantity regression',
      jsonb_build_array(jsonb_build_object(
        'purchase_item_id', v_purchase_item_id,
        'product_id', current_setting('erp2_test.product_a'),
        'qty_received', 'NaN', 'unit_cost', 40
      )),
      v_purchase_id
    );
    raise exception 'SECURITY: GRN accepted NaN quantity';
  exception when sqlstate '22023' then
    null;
  end;
  begin
    perform public.rpc_create_grn_v2(
      'ERP2_TEST_GRN_INFINITY_' || gen_random_uuid()::text,
      current_setting('erp2_test.supplier_a')::uuid,
      current_date, null, null, 'GRN finite cost regression',
      jsonb_build_array(jsonb_build_object(
        'purchase_item_id', v_purchase_item_id,
        'product_id', current_setting('erp2_test.product_a'),
        'qty_received', 1, 'unit_cost', 'Infinity'
      )),
      v_purchase_id
    );
    raise exception 'SECURITY: GRN accepted infinite unit cost';
  exception when sqlstate '22023' then
    null;
  end;

  v_grn_no := 'ERP2_TEST_GRN_' || gen_random_uuid()::text;
  v_grn_result := public.rpc_create_grn_v2(
    v_grn_no,
    current_setting('erp2_test.supplier_a')::uuid,
    current_date,
    null,
    null,
    'ERP2 partial GRN regression',
    jsonb_build_array(jsonb_build_object(
      'purchase_item_id', v_purchase_item_id,
      'product_id', current_setting('erp2_test.product_a'),
      'qty_received', 3,
      'unit_cost', 40,
      'batch_no', v_grn_no
    )),
    v_purchase_id
  );
  v_grn_id := (v_grn_result->>'grn_id')::uuid;
  if coalesce(v_grn_result->>'success','false') <> 'true'
     or not exists (select 1 from public.grn where id=v_grn_id
       and company_id=current_setting('erp2_test.company_a')::uuid
       and purchase_id=v_purchase_id)
     or (select stock_qty from public.products where id=current_setting('erp2_test.product_a')::uuid) <> v_stock_before+5
     or (select received_qty from public.purchase_items where id=v_purchase_item_id) <> 3
     or (select is_received from public.purchases where id=v_purchase_id) then
    raise exception 'FUNCTIONAL: partial GRN did not update PO progress and stock exactly once';
  end if;
  if abs((select current_balance from public.contacts where id=current_setting('erp2_test.supplier_a')::uuid)
      - (coalesce(v_supplier_balance_before,0) + 114)) > 0.01 then
    raise exception 'ACCOUNTING: partial GRN did not allocate AP and prepayment proportionally';
  end if;
  if (select coalesce(sum(debit),0) from public.ledger
      where ref_id=v_grn_id and account_code='1200') <> 120
     or (select coalesce(sum(credit),0) from public.ledger
      where ref_id=v_grn_id and account_code='2100') <> 114
     or (select coalesce(sum(credit),0) from public.ledger
      where ref_id=v_grn_id and account_code='1001') <> 6 then
    raise exception 'ACCOUNTING: partial GRN Inventory/AP/Cash allocation is incorrect';
  end if;

  -- Retry with the same GRN number and payload returns the original receipt without posting twice.
  v_grn_result := public.rpc_create_grn_v2(
    v_grn_no,
    current_setting('erp2_test.supplier_a')::uuid,
    current_date,
    null,
    null,
    'ERP2 partial GRN regression',
    jsonb_build_array(jsonb_build_object(
      'purchase_item_id', v_purchase_item_id,
      'product_id', current_setting('erp2_test.product_a'),
      'qty_received', 3,
      'unit_cost', 40,
      'batch_no', v_grn_no
    )),
    v_purchase_id
  );
  if (v_grn_result->>'grn_id')::uuid <> v_grn_id
     or coalesce(v_grn_result->>'idempotent_replay','false') <> 'true'
     or (select stock_qty from public.products where id=current_setting('erp2_test.product_a')::uuid) <> v_stock_before+5
     or (select count(*) from public.ledger where ref_id=v_grn_id) <> 3 then
    raise exception 'IDEMPOTENCY: GRN retry duplicated receipt, stock or accounting';
  end if;

  begin
    perform public.rpc_create_grn_v2(
      v_grn_no,
      current_setting('erp2_test.supplier_a')::uuid,
      current_date, null, null, 'ERP2 partial GRN regression',
      jsonb_build_array(jsonb_build_object(
        'purchase_item_id', v_purchase_item_id,
        'product_id', current_setting('erp2_test.product_a'),
        'qty_received', 4, 'unit_cost', 40, 'batch_no', v_grn_no
      )),
      v_purchase_id
    );
    raise exception 'IDEMPOTENCY: GRN number was reused for a different receipt payload';
  exception when sqlstate '22023' then null;
  end;

  -- Over-receipt is rejected even with a new GRN number.
  begin
    perform public.rpc_create_grn_v2(
      'ERP2_TEST_GRN_OVER_' || gen_random_uuid()::text,
      current_setting('erp2_test.supplier_a')::uuid,
      current_date, null, null, 'GRN over-receipt regression',
      jsonb_build_array(jsonb_build_object(
        'purchase_item_id', v_purchase_item_id,
        'product_id', current_setting('erp2_test.product_a'),
        'qty_received', 3, 'unit_cost', 40
      )),
      v_purchase_id
    );
    raise exception 'INTEGRITY: GRN accepted quantity above PO remaining quantity';
  exception when sqlstate '22023' then null;
  end;

  -- A GRN cannot be reversed after its received stock has been consumed.
  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  update public.profiles set permissions = array['products','grn','purchases']::text[]
   where auth_user_id = v_staff::text and company_id = current_setting('erp2_test.company_a')::uuid;
  perform set_config('request.jwt.claim.sub', v_staff::text, true);
  perform public.rpc_post_inventory_adjustment(
    gen_random_uuid(),'manual-sec-grn-consume-'||gen_random_uuid(),
    current_setting('erp2_test.product_a')::uuid,-10,now(),'ERP2 GRN consumption regression'
  );
  begin
    perform public.rpc_delete_grn_v2(v_grn_id);
    raise exception 'SECURITY: GRN reversal allowed stock to become negative';
  exception when sqlstate '22023' then
    null;
  end;
  if not exists (select 1 from public.grn where id=v_grn_id)
     or (select stock_qty from public.products where id=current_setting('erp2_test.product_a')::uuid) <> v_stock_before-5 then
    raise exception 'DATA INTEGRITY: rejected GRN reversal changed the GRN or stock';
  end if;
  perform public.rpc_post_inventory_adjustment(
    gen_random_uuid(),'manual-sec-grn-restore-'||gen_random_uuid(),
    current_setting('erp2_test.product_a')::uuid,10,now(),'ERP2 GRN restore regression'
  );

  -- GRN history must be hidden from a tenant user without GRN module permission.
  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  update public.profiles set permissions = array['pos']::text[]
   where auth_user_id = v_staff::text and company_id = current_setting('erp2_test.company_a')::uuid;
  perform set_config('request.jwt.claim.sub', v_staff::text, true);
  select count(*) into v_rows from public.grn where id=v_grn_id;
  if v_rows <> 0 then raise exception 'RBAC: POS-only staff read GRN header'; end if;
  select count(*) into v_rows from public.grn_items where grn_id=v_grn_id;
  if v_rows <> 0 then raise exception 'RBAC: POS-only staff read GRN items'; end if;

  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  update public.profiles set permissions = array['grn','purchases']::text[]
   where auth_user_id = v_staff::text and company_id = current_setting('erp2_test.company_a')::uuid;
  perform set_config('request.jwt.claim.sub', v_staff::text, true);
  perform public.rpc_delete_grn_v2(v_grn_id);
  if exists (select 1 from public.grn where id=v_grn_id)
     or (select stock_qty from public.products where id=current_setting('erp2_test.product_a')::uuid) <> v_stock_before+2
     or (select received_qty from public.purchase_items where id=v_purchase_item_id) <> 0
     or abs((select current_balance from public.contacts where id=current_setting('erp2_test.supplier_a')::uuid)
       - coalesce(v_supplier_balance_before,0)) > 0.01 then
    raise exception 'FUNCTIONAL: partial GRN reversal did not restore stock, PO counters and supplier balance';
  end if;
  -- The tombstone table is intentionally inaccessible to authenticated clients.
  -- The delayed retry below verifies the tombstone through the public GRN RPC boundary.

  -- A delayed retry after deletion must not recreate the reversed GRN.
  begin
    perform public.rpc_create_grn_v2(
      v_grn_no,
      current_setting('erp2_test.supplier_a')::uuid,
      current_date, null, null, 'ERP2 partial GRN regression',
      jsonb_build_array(jsonb_build_object(
        'purchase_item_id', v_purchase_item_id,
        'product_id', current_setting('erp2_test.product_a'),
        'qty_received', 3, 'unit_cost', 40, 'batch_no', v_grn_no
      )),
      v_purchase_id
    );
    raise exception 'IDEMPOTENCY: reversed GRN was recreated by a delayed retry';
  exception when sqlstate '22023' then null;
  end;

  -- Two partial receipts must finalize the PO once and post the full ledger total once.
  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  v_purchase_result := public.rpc_save_purchase_draft_v2(
    null,
    current_setting('erp2_test.supplier_a')::uuid,
    jsonb_build_array(jsonb_build_object(
      'product_id', current_setting('erp2_test.product_a'),
      'qty', 2, 'unit_price', 40
    )),
    10
  );
  v_purchase_id := (v_purchase_result->>'purchase_id')::uuid;
  select id into v_purchase_item_id from public.purchase_items where purchase_id=v_purchase_id;

  update public.profiles set permissions = array['grn','purchases']::text[]
   where auth_user_id = v_staff::text and company_id = current_setting('erp2_test.company_a')::uuid;
  perform set_config('request.jwt.claim.sub', v_staff::text, true);

  v_grn_no := 'ERP2_TEST_GRN_PART1_' || gen_random_uuid()::text;
  v_grn_result := public.rpc_create_grn_v2(
    v_grn_no, current_setting('erp2_test.supplier_a')::uuid, current_date,
    null, null, 'First partial receipt',
    jsonb_build_array(jsonb_build_object(
      'purchase_item_id', v_purchase_item_id,
      'product_id', current_setting('erp2_test.product_a'),
      'qty_received', 1, 'unit_cost', 40, 'batch_no', v_grn_no
    )),
    v_purchase_id
  );
  if (select is_received from public.purchases where id=v_purchase_id)
     or (select received_qty from public.purchase_items where id=v_purchase_item_id) <> 1 then
    raise exception 'FUNCTIONAL: first partial receipt finalized the PO prematurely';
  end if;

  -- A later AP payment increases amount_paid but must not be re-booked as GRN cash.
  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  perform public.rpc_record_ap_payment_v2(
    'ERP2_TEST_AP_' || gen_random_uuid()::text,
    current_setting('erp2_test.supplier_a')::uuid,
    10,
    'cash',
    v_purchase_id,
    null,
    current_date,
    'AP partial receipt regression'
  );
  if (select amount_paid from public.purchases where id=v_purchase_id) <> 20
     or (select prepaid_amount from public.purchases where id=v_purchase_id) <> 10 then
    raise exception 'ACCOUNTING: AP payment was not separated from original PO prepayment';
  end if;
  perform set_config('request.jwt.claim.sub', v_staff::text, true);

  begin
    perform public.rpc_create_grn_v2(
      'ERP2_TEST_GRN_OVER_PART2_' || gen_random_uuid()::text,
      current_setting('erp2_test.supplier_a')::uuid, current_date,
      null, null, 'Over receipt regression',
      jsonb_build_array(jsonb_build_object(
        'purchase_item_id', v_purchase_item_id,
        'product_id', current_setting('erp2_test.product_a'),
        'qty_received', 2, 'unit_cost', 40
      )),
      v_purchase_id
    );
    raise exception 'INTEGRITY: second partial receipt exceeded PO balance';
  exception when sqlstate '22023' then null;
  end;

  v_grn_no := 'ERP2_TEST_GRN_PART2_' || gen_random_uuid()::text;
  v_grn_result := public.rpc_create_grn_v2(
    v_grn_no, current_setting('erp2_test.supplier_a')::uuid, current_date,
    null, null, 'Final partial receipt',
    jsonb_build_array(jsonb_build_object(
      'purchase_item_id', v_purchase_item_id,
      'product_id', current_setting('erp2_test.product_a'),
      'qty_received', 1, 'unit_cost', 40, 'batch_no', v_grn_no
    )),
    v_purchase_id
  );
  if not (select is_received from public.purchases where id=v_purchase_id)
     or (select received_qty from public.purchase_items where id=v_purchase_item_id) <> 2
     or (select ledger_entry_group_id from public.purchases where id=v_purchase_id) is null then
    raise exception 'FUNCTIONAL: final partial receipt did not finalize PO and preserve its ledger group';
  end if;
  if abs((
    select coalesce(sum(debit),0)-coalesce(sum(credit),0)
    from public.ledger
    where entry_group_id=(select ledger_entry_group_id from public.purchases where id=v_purchase_id)
  )) > 0.01
     or (select coalesce(sum(debit),0) from public.ledger
       where entry_group_id=(select ledger_entry_group_id from public.purchases where id=v_purchase_id)
         and account_code='1200') <> 80
     or (select coalesce(sum(credit),0) from public.ledger
       where entry_group_id=(select ledger_entry_group_id from public.purchases where id=v_purchase_id)
         and account_code='2100') <> 70
     or (select coalesce(sum(credit),0) from public.ledger
       where entry_group_id=(select ledger_entry_group_id from public.purchases where id=v_purchase_id)
         and account_code='1001') <> 10
     or (select current_balance from public.contacts where id=current_setting('erp2_test.supplier_a')::uuid)
       <> coalesce(v_supplier_balance_before,0) + 60 then
    raise exception 'ACCOUNTING: AP payment was double-counted as GRN cash or ledger totals are incorrect';
  end if;

  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  update public.profiles set permissions = array['pos']::text[]
   where auth_user_id = v_staff::text and company_id = current_setting('erp2_test.company_a')::uuid;
  perform set_config('request.jwt.claim.sub', v_staff::text, true);

  -- POS-only staff must not read finance history merely by calling PostgREST directly.
  select count(*) into v_rows from public.ar_payments where company_id = current_setting('erp2_test.company_a')::uuid;
  if v_rows <> 0 then raise exception 'RBAC: POS-only staff read AR payment history'; end if;
  select count(*) into v_rows from public.ap_payments where company_id = current_setting('erp2_test.company_a')::uuid;
  if v_rows <> 0 then raise exception 'RBAC: POS-only staff read AP payment history'; end if;
  select count(*) into v_rows from public.sales_returns where company_id = current_setting('erp2_test.company_a')::uuid;
  if v_rows <> 0 then raise exception 'RBAC: POS-only staff read sales-return history'; end if;
  select count(*) into v_rows from public.expenses where company_id = current_setting('erp2_test.company_a')::uuid;
  if v_rows <> 0 then raise exception 'RBAC: POS-only staff read expense history'; end if;

  -- A normal Staff profile must never be able to invoke company-wide deletion.
  begin
    perform public.fn_delete_own_account();
    raise exception 'SECURITY: non-admin staff invoked company-wide account deletion';
  exception when sqlstate '42501' then
    null;
  end;
  if not exists (
    select 1 from public.companies
    where id = current_setting('erp2_test.company_a')::uuid
  ) or not exists (
    select 1 from public.profiles
    where auth_user_id = auth.uid()::text
      and company_id = current_setting('erp2_test.company_a')::uuid
      and coalesce(is_active, true) = true
      and coalesce(is_deleted, false) = false
  ) then
    raise exception 'DATA INTEGRITY: denied company deletion changed tenant records';
  end if;
end;
$staff$;

reset role;
rollback;

-- Staff login / Admin-managed credentials contract. These assertions verify
-- the server-only verifier boundary and authenticated Admin PIN update RPC.
do $staff_auth_contract$
declare
  v_pin_function text;
  v_login_function text;
  v_company_lookup text;
  v_check text;
  v_username_index text;
begin
  if has_function_privilege('authenticated',
       'public.verify_staff_by_company(text,text,text)'::regprocedure,'EXECUTE')
     or has_function_privilege('anon',
       'public.verify_staff_by_company(text,text,text)'::regprocedure,'EXECUTE')
     or not has_function_privilege('service_role',
       'public.verify_staff_by_company(text,text,text)'::regprocedure,'EXECUTE') then
    raise exception 'STAFF AUTH: credential verifier must be service-role-only';
  end if;

  if not has_function_privilege('authenticated',
       'public.set_staff_pin(uuid,text)'::regprocedure,'EXECUTE')
     or has_function_privilege('anon',
       'public.set_staff_pin(uuid,text)'::regprocedure,'EXECUTE') then
    raise exception 'STAFF AUTH: PIN update RPC grants are incorrect';
  end if;

  if not has_column_privilege('authenticated','public.profiles','username','INSERT')
     or has_column_privilege('authenticated','public.profiles','login_pin','INSERT')
     or has_column_privilege('authenticated','public.profiles','login_pin','UPDATE') then
    raise exception 'STAFF AUTH: username insert grant or protected PIN column privileges are incorrect';
  end if;

  v_pin_function := pg_get_functiondef('public.set_staff_pin(uuid,text)'::regprocedure);
  foreach v_check in array array[
    'auth.uid()',
    'current_company_id()',
    'only an active company admin',
    'p.company_id = v_company_id',
    'p_pin !~',
    'extensions.crypt(p_pin, extensions.gen_salt(''bf''))',
    'get diagnostics v_updated_rows = row_count',
    'v_updated_rows <> 1'
  ] loop
    if position(lower(v_check) in lower(v_pin_function)) = 0 then
      raise exception 'STAFF AUTH: PIN RPC missing security/persistence contract: %',v_check;
    end if;
  end loop;

  v_login_function := pg_get_functiondef(
    'public.verify_staff_by_company(text,text,text)'::regprocedure
  );
  foreach v_check in array array[
    'v_match_count',
    'v_match_count <> 1',
    'lower(btrim(p.username)) = lower(v_login_identifier)',
    '(p.username is null or btrim(p.username) =',
    'lower(btrim(p.full_name)) = lower(v_login_identifier)',
    'extensions.crypt(p_pin, v_profile.login_pin)',
    'coalesce(p.is_active, true) = true',
    'coalesce(p.is_deleted, false) = false',
    'public.get_company_by_admin_email(p_admin_email)'
  ] loop
    if position(lower(v_check) in lower(v_login_function)) = 0 then
      raise exception 'STAFF AUTH: Login verifier missing username/PIN/tenant contract: %',v_check;
    end if;
  end loop;

  v_company_lookup := pg_get_functiondef(
    'public.get_company_by_admin_email(text)'::regprocedure
  );
  if position('lower(trim(c.name)) = v_identifier' in lower(v_company_lookup)) = 0
     or position('v_matches <> 1' in lower(v_company_lookup)) = 0 then
    raise exception 'STAFF AUTH: company email/name lookup must resolve only one exact active company';
  end if;

  select indexdef into v_username_index
  from pg_indexes
  where schemaname='public'
    and tablename='profiles'
    and indexname='profiles_username_company_idx';
  if v_username_index is null
     or position('unique index' in lower(v_username_index)) = 0
     or position('(company_id, username)' in lower(v_username_index)) = 0 then
    raise exception 'STAFF AUTH: company-scoped unique username index is missing';
  end if;

  select indexdef into v_username_index
  from pg_indexes
  where schemaname='public'
    and tablename='profiles'
    and indexname='profiles_company_username_normalized_uidx';
  if v_username_index is null
     or position('unique index' in lower(v_username_index)) = 0
     or position('lower(btrim(username))' in lower(v_username_index)) = 0 then
    raise exception 'STAFF AUTH: case-insensitive company username index is missing';
  end if;
end;
$staff_auth_contract$;

