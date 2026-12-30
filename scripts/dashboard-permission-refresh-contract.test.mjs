import test from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'

const dashboard = fs.readFileSync('src/app/dashboard/page.tsx', 'utf8')

test('Dashboard refreshes effective grants when permissions-updated fires', () => {
  assert.match(dashboard, /window\.addEventListener\('permissions-updated', handlePermissionsUpdated\)/)
  assert.match(dashboard, /window\.removeEventListener\('permissions-updated', handlePermissionsUpdated\)/)
  assert.match(dashboard, /const handlePermissionsUpdated = \(\) => \{[\s\S]*?permissionRequest \+= 1/)
})

test('Dashboard revokes cached capability while reloading permissions', () => {
  const handlerStart = dashboard.indexOf('const handlePermissionsUpdated')
  const handlerEnd = dashboard.indexOf("window.addEventListener('permissions-updated'", handlerStart)
  assert.ok(handlerStart >= 0 && handlerEnd > handlerStart)
  const handler = dashboard.slice(handlerStart, handlerEnd)
  for (const expected of [
    'setPermissions([])',
    'setIsAdmin(false)',
    'setIsOwner(false)',
    "setCompanyId('')",
    'setPermissionsReady(false)',
    'setPermissionRevision(value => value + 1)',
    'void loadPermissions()',
  ]) assert.ok(handler.includes(expected), 'permission refresh handler must include ' + expected)
})

test('Dashboard cache namespace changes after every permission refresh', () => {
  assert.match(dashboard, /const \[permissionRevision, setPermissionRevision\] = useState\(0\)/)
  assert.match(dashboard, /revision-\$\{permissionRevision\}/)
})
