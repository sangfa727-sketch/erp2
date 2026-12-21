import fs from 'node:fs';
import assert from 'node:assert/strict';

const page = fs.readFileSync('src/app/employees/page.tsx', 'utf8');

assert.match(page, /EMPLOYEE_PAGE_SIZE = 50/, 'Employee reads must use a bounded page size');
assert.match(page, /select\('id,full_name,position,phone,join_date,notes,is_active',\s*\{\s*count:\s*'exact'\s*\}\)/, 'Employee directory reads must exclude confidential salary fields');
assert.match(page, /from\('employee_salary_profiles'\)[\s\S]*?select\('employee_id,base_salary,effective_from,change_reason'/, 'Salary data must be fetched from the separately protected HR Salary table');
assert.match(page, /\.range\(start, start \+ EMPLOYEE_PAGE_SIZE - 1\)/, 'Employee rows must be paginated at the database');
assert.match(page, /\.eq\('company_id', cid\)/, 'Employee page reads must be tenant-scoped');
assert.match(page, /select\('id',\s*\{\s*count:\s*'exact',\s*head:\s*true\s*\}\)[\s\S]*?\.eq\('is_active', true\)/, 'Active employee count must be computed across the company without loading all rows');
assert.match(page, /full_name\.ilike\.%\$\{safeSearch\}%/, 'Name search must be performed by the database');
assert.match(page, /position\.ilike\.%\$\{safeSearch\}%/, 'Position search must be performed by the database');
assert.match(page, /debouncedSearch\.trim\(\) && !safeSearch[\s\S]*?eq\('id', '00000000-0000-0000-0000-000000000000'\)/, 'Symbol-only searches must not fall back to an unfiltered list');
assert.match(page, /requestSequenceRef/, 'Out-of-order employee reads must not overwrite newer state');
assert.match(page, /setTimeout\(\(\) => \{[\s\S]*setDebouncedSearch/, 'Employee search must be debounced');
assert.match(page, /\.order\('full_name'[\s\S]*\.order\('id'/, 'Employee pages must have deterministic ordering');
assert.doesNotMatch(page, /from\('employees'\)\.select\('\*'\)/, 'Employee page must not fetch every column');
assert.match(page, /setPage\(current => Math\.min\(totalPages - 1, current \+ 1\)\)/, 'Employee page navigation must remain within the result bounds');

console.log('Employees server-side pagination source contract: passed');
