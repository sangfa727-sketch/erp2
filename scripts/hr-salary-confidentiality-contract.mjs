import fs from 'node:fs';
import assert from 'node:assert/strict';

const page = fs.readFileSync('src/app/employees/page.tsx', 'utf8');
const settings = fs.readFileSync('src/app/settings/page.tsx', 'utf8');
const migration = fs.readFileSync('supabase/migrations/20261222100000_hr_salary_confidentiality_foundation.sql', 'utf8');

assert.match(page, /select\('id,full_name,position,phone,join_date,notes,is_active'/, 'Employee directory query must not select salary');
assert.match(page, /from\('employee_salary_profiles'\)[\s\S]*?select\('employee_id,base_salary,effective_from,change_reason'/, 'Salary reads must use the protected salary table');
assert.match(page, /permissions\.includes\('hr_salary'\)/, 'Salary data must be permission-gated in the UI');
assert.match(page, /if \(canManageSalary\)[\s\S]*?from\('employee_salary_profiles'\)\.upsert/, 'Salary writes must be permission-gated and use the salary table');
assert.match(page, /canManageSalary && <div>/, 'Salary editing controls must be hidden without HR Salary permission');
assert.match(page, /canPaySalary && <button/, 'Legacy payment action must require both HR Salary and Expense permissions');
assert.match(page, /supabase\.rpc\('rpc_record_expense_v2'/, 'Actual salary payments must use the protected idempotent expense posting RPC');
assert.doesNotMatch(page, /supabase\.from\('expenses'\)\.insert/, 'Salary payments must not bypass the protected expense posting RPC');
assert.doesNotMatch(page, /\['salary','bonus','deduction'\]/, 'Deductions must not be posted as positive cash expenses');
assert.match(page, /from\('employee_salary_history'\)[\s\S]*?limit\(50\)/, 'Salary history UI must use a bounded, permission-protected history query');
assert.match(page, /permissions\.includes\('bank_accounts'\)/, 'Bank salary payments must require Bank Accounts permission');
assert.doesNotMatch(page, /from\('employees'\)[\s\S]{0,220}base_salary/, 'No employee directory query may select the removed salary column');

assert.match(settings, /hr: \{ label: 'HR Admin', permissions: \['employees','hr_salary'\] \}/, 'HR Admin template must include the distinct HR Salary permission');
assert.match(settings, /key: 'hr_salary'.*HR Salary & Payroll/, 'Owner permission controls must expose HR Salary as a separate grant');

assert.match(page, /permissions\.includes\('employees'\) && permissions\.includes\('hr_salary'\)/, 'UI salary access must require both employee and HR Salary grants');
assert.match(migration, /fn_has_manual_permission\\(array\\['hr_salary'\\]::text\\[\\]\\)[\\s\\S]*?fn_has_manual_permission\\(array\\['expenses'\\]::text\\[\\]\\)/, 'Employee-linked expenses must require HR Salary and Expenses permissions');
assert.match(migration, /fn_has_manual_permission\\(array\\['bank_accounts'\\]::text\\[\\]\\)/, 'Bank-paid employee expenses must require Bank Accounts permission');
assert.match(migration, /fn_guard_employee_salary_expense/, 'Employee-linked expenses must have a database-level HR permission guard');
assert.match(migration, /new\.company_id[\s\S]*?new\.ref_id/, 'Employee-linked expenses must be checked against the active company');
assert.match(migration, /create table public\.employee_salary_profiles/, 'Protected current salary table must be created');
assert.match(migration, /create table public\.employee_salary_history/, 'Append-only salary history must be created');
assert.match(migration, /for select to authenticated[\s\S]*?fn_has_manual_permission\(array\['hr_salary'\]::text\[\]\)/, 'Salary data must use its own HR Salary permission without requiring employee directory access');
assert.match(migration, /revoke all on table public\.employees from public, anon, authenticated/, 'Legacy employee table-wide grants must be removed');
assert.match(migration, /alter table public\.employees drop column base_salary/, 'Sensitive salary column must be removed from employee directory');
assert.match(migration, /for select to authenticated[\s\S]*employee_salary_history/, 'Salary history must be protected by authenticated RLS');

console.log('HR salary confidentiality source contract: passed');
