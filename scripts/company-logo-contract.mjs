import { readFileSync } from 'node:fs'
import assert from 'node:assert/strict'

const source = readFileSync('src/app/settings/page.tsx', 'utf8')
const checks = [
  ['logo preview uses a large contain-fit image instead of a 64px thumbnail', /Company logo preview[\s\S]*?className="block w-full h-48 object-contain"/.test(source)],
  ['logo input accepts only PNG, JPEG, and WEBP', /accept="image\/png,image\/jpeg,image\/webp"/.test(source)],
  ['logo upload enforces a 5 MB client-side limit', /file\.size > 5 \* 1024 \* 1024/.test(source)],
  ['upload uses explicit MIME content type and upsert', /upsert: true,[\s\S]*?contentType: file\.type/.test(source)],
  ['upload has a visible animated busy state', /logoUploading \? <><span[\s\S]*?animate-spin[\s\S]*?Uploading\.\.\./.test(source)],
  ['upload exposes accessible live status', /role="status" aria-live="polite"[\s\S]*?Logo upload လုပ်နေပါသည်/.test(source)],
  ['same file can be selected again after upload attempt', /input\.value = ''/.test(source)],
  ['logo removal persists NULL to the company row before cleanup', /update\(\{ logo_url: null \}\)[\s\S]*?\.select\('id'\)[\s\S]*?\.maybeSingle\(\)/.test(source)],
  ['logo removal calls the Storage API rather than only clearing React state', /storage\.from\('company-logos'\)\.remove\(\[objectPath\]\)/.test(source)],
  ['Storage cleanup is restricted to company-prefixed public bucket URLs', /storage\/v1\/object\/public\/company-logos\/[\s\S]*?objectPath\.startsWith\(\x60\$\{companyId\}\./.test(source)],
  ['old extension objects are cleaned only after company update succeeds', /savedCompany[\s\S]*?staleLogoPaths[\s\S]*?storage\.from\('company-logos'\)\.remove\(staleLogoPaths\)/.test(source)],
  ['upload and remove controls are disabled while a request is active', /disabled=\{logoUploading \|\| logoRemoving\}/.test(source)],
  ['temporary object URLs are revoked on replacement or unmount', /URL\.revokeObjectURL\(logoPreviewUrl\)/.test(source)],
]
for (const [name, passed] of checks) {
  process.stdout.write(`${passed ? 'PASS' : 'FAIL'} ${name}\\n`)
  assert.ok(passed, name)
}
