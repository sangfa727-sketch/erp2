import { readFileSync } from 'node:fs'
import assert from 'node:assert/strict'

const source = readFileSync('src/app/settings/page.tsx', 'utf8')
const migration = readFileSync('supabase/migrations/20261227040000_company_logo_storage_tenant_permissions.sql', 'utf8')
const checks = [
  ['logo preview uses a large contain-fit image instead of a 64px thumbnail', /Company logo preview[\s\S]*?className="block w-full h-48 object-contain"/.test(source)],
  ['logo input accepts only PNG, JPEG, and WEBP', /accept="image\/png,image\/jpeg,image\/webp"/.test(source)],
  ['logo upload enforces a 5 MB client-side limit', /file\.size > 5 \* 1024 \* 1024/.test(source)],
  ['upload uses explicit MIME content type and upsert', /upsert: true,[\s\S]*?contentType: file\.type/.test(source)],
  ['upload has a visible animated busy state', /logoUploading \? <><span[\s\S]*?animate-spin[\s\S]*?Uploading\.\.\./.test(source)],
  ['upload exposes accessible live status', /role="status" aria-live="polite"[\s\S]*?Logo upload လုပ်နေပါသည်/.test(source)],
  ['same file can be selected again after upload attempt', /input\.value = ''/.test(source)],
  ['new logo URL is versioned to invalidate browser and sidebar caches', source.includes('versionedPublicUrl.searchParams.set') && source.includes('logo_url: savedLogoUrl')],
  ['logo removal persists NULL to the company row before cleanup', /update\(\{ logo_url: null \}\)[\s\S]*?\.select\('id'\)[\s\S]*?\.maybeSingle\(\)/.test(source)],
  ['logo removal calls the Storage API for the current and pending company logo objects', /storage\.from\('company-logos'\)\.remove\(objectPaths\)/.test(source)],
  ['Storage cleanup is restricted to company-prefixed public bucket URLs', /storage\/v1\/object\/public\/company-logos\/[\s\S]*?objectPath\.startsWith\(\x60\$\{companyId\}\./.test(source)],
  ['old extension objects are cleaned only after company update succeeds', /savedCompany[\s\S]*?staleLogoPaths[\s\S]*?storage\.from\('company-logos'\)\.remove\(staleLogoPaths\)/.test(source)],
  ['upload and remove controls are disabled while a request is active', /disabled=\{logoUploading \|\| logoRemoving\}/.test(source)],
  ['temporary object URLs are revoked on replacement or unmount', /URL\.revokeObjectURL\(logoPreviewUrl\)/.test(source)],
  ['Storage upload policy is authenticated and scoped to the active company key', migration.includes('for insert') && migration.includes('to authenticated') && migration.includes("public.current_company_id()::text || '.%'")],
  ['Storage update policy has tenant-scoped USING and WITH CHECK predicates', migration.includes('for update') && migration.includes('with check') && migration.includes('current_company_id')],
  ['Storage delete policy is tenant-scoped and authenticated-only', migration.includes('for delete') && migration.includes('to authenticated') && migration.includes('current_company_id')],
  ['All logo write policies require the Settings permission', (migration.match(/fn_has_manual_permission\(ARRAY\['settings'\]::text\[\]\)/g) || []).length === 4],
  ['Storage bucket enforces a 5 MB image MIME allowlist', migration.includes('file_size_limit = 5242880') && migration.includes('image/png') && migration.includes('image/jpeg') && migration.includes('image/webp')],
]
for (const [name, passed] of checks) {
  process.stdout.write((passed ? 'PASS' : 'FAIL') + ' ' + name + '\n')
  assert.ok(passed, name)
}
