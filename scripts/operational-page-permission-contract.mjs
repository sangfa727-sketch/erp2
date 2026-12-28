import fs from 'node:fs'
import assert from 'node:assert/strict'

const cases = [
  { path: 'src/app/admin/products/page.tsx', permission: 'products', rows: ['setProducts([])', 'setCategories([])', 'setOpeningEntries([])'], sequence: 'fetchRequestRef.current' },
  { path: 'src/app/inventory/page.tsx', permission: 'inventory', rows: ['setProducts([])', 'setAdjustments([])', 'setLowStockPreview([])'], sequence: 'requestSequence.current' },
  { path: 'src/app/shipments/page.tsx', permission: 'shipments', rows: ['setShipments([])', 'setPurchaseOrders([])', 'setCurrencies([])', 'setSales([])'], sequence: 'fetchRequestRef.current' },
  { path: 'src/app/employees/page.tsx', permission: 'employees', rows: ['setEmployees([])', 'setSalaryBankAccounts([])', 'setSalaryHistoryModal(null)', 'setSalaryModal(null)'], sequence: 'requestSequenceRef.current' },
]

for (const item of cases) {
  const source = fs.readFileSync(item.path, 'utf8')
  assert.match(source, /import \{ usePagePermission \} from '@\/lib\/use-page-permission'/, item.path + ': permission hook must be imported')
  assert.ok(source.includes(`usePagePermission('${item.permission}')`), item.path + ': must require its exact page permission')
  assert.match(source, /pageAccessRef\.current = pageAccess/, item.path + ': async work must observe current permission state')
  const readyGate = source.indexOf('if (!pageAccess.ready) return')
  const deniedGate = source.indexOf('if (!pageAccess.allowed) return')
  const pageMount = source.indexOf('\n  return (\n    <AppLayout>')
  assert.ok(readyGate >= 0 && deniedGate > readyGate && pageMount > deniedGate, item.path + ': direct route must fail closed before protected page mounts')
  assert.match(source, item.permission === 'employees' ? /if \(!permissionsReady \|\| !pageAccessRef\.current\.ready \|\| !pageAccessRef\.current\.allowed\) return/ : /if \(!pageAccessRef\.current\.ready \|\| !pageAccessRef\.current\.allowed\) return/, item.path + ': data reads must stop when permission is missing')
  assert.match(source, new RegExp(item.sequence.replace(/[.*+?^${}()|[\]\\]/g, '\\$&') + ' \\+= 1'), item.path + ': in-flight reads must be invalidated')
  for (const row of item.rows) assert.ok(source.includes(row), item.path + ': permission loss must clear ' + row)
  assert.match(source, /if \(!pageAccess\.ready \|\| !pageAccess\.allowed\)[\s\S]{0,1100}return/, item.path + ': effect must not initiate protected reads before authorization')
}

const salesReport = fs.readFileSync('src/app/reports/sales/page.tsx', 'utf8')
assert.match(salesReport, /import \{ usePagePermission \} from '@\/lib\/use-page-permission'/, 'Sales Report must import the page permission hook')
assert.match(salesReport, /usePagePermission\('reports'\)/, 'Sales Report must require the exact reports grant')
assert.match(salesReport, /pageAccessRef\.current = pageAccess/, 'Sales Report async work must observe current permission state')
assert.match(salesReport, /if \(!pageAccessRef\.current\.ready \|\| !pageAccessRef\.current\.allowed\) return/, 'Sales Report reads must be blocked until authorized')
assert.match(salesReport, /requestSequenceRef\.current \+= 1/, 'Sales Report permission loss must invalidate in-flight reads')
assert.match(salesReport, /if \(!pageAccess\.allowed\) return <AppLayout>/, 'Sales Report direct route must fail closed for denied users')
assert.match(salesReport, /requestSequence !== requestSequenceRef\.current \|\| !pageAccessRef\.current\.ready \|\| !pageAccessRef\.current\.allowed/, 'Sales Report stale responses must not repopulate protected data')

const permissionHook = fs.readFileSync('src/lib/use-page-permission.ts', 'utf8')
assert.match(permissionHook, /context\.isOwner \|\| context\.permissions\.includes\('all'\) \|\| context\.permissions\.includes\(permission\)/, 'Owner/all/exact grant semantics must be preserved')
assert.match(permissionHook, /permissions-updated/, 'grant changes must refresh page permission')
assert.match(permissionHook, /SIGNED_OUT/, 'logout must refresh page permission')

const employees = fs.readFileSync('src/app/employees/page.tsx', 'utf8')
assert.match(employees, /permissions\.includes\('employees'\) && permissions\.includes\('hr_salary'\)/, 'salary access must remain a separate employees + hr_salary capability')
assert.match(employees, /if \(canManageSalary && \(data \|\| \[\]\)\.length > 0\)/, 'salary tables must not be queried for employees-only Staff')
assert.match(employees, /delete safeEmployee\.base_salary/, 'salary fields must be stripped when salary permission refreshes')
assert.match(employees, /salaryHistoryRequestRef\.current \+= 1/, 'permission refresh and page denial must invalidate pending salary-history reads')
assert.match(employees, /if \(!canManageSalary \|\| !pageAccessRef\.current\.ready \|\| !pageAccessRef\.current\.allowed\) return/, 'salary-history reads must require current page and salary access')
assert.match(employees, /requestId !== salaryHistoryRequestRef\.current \|\| !pageAccessRef\.current\.ready \|\| !pageAccessRef\.current\.allowed/, 'stale salary-history responses must not repopulate protected state after access loss')

console.log('Product, Inventory, Shipments, Employees, and Sales Report permission source contract: passed')
