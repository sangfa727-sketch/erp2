import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { verifyFxMigrationHistory } from './verify-fx-migration-history-repair.mjs';

const source = '20261219210000';
const generated = '20261222223036';
const pending = [
  '20261219230000', '20261219240000', '20261219250000',
  '20261220200000', '20261220210000', '20261220220000', '20261220230000',
  '20261220233000', '20261220233001', '20261220235900',
  '20261221000000', '20261221010000', '20261221020000',
  '20261221120000', '20261221150000', '20261221170000', '20261221180000',
  '20261221200000', '20261221210000',
  '20261222090000', '20261222100000', '20261222110000', '20261222120000',
  '20261222130000', '20261222140000', '20261222150000', '20261222160000',
  '20261222170000', '20261222180000',
];
const versions = readdirSync('supabase/migrations').filter((name) => /^\\d{14}_.+\\.sql$/.test(name)).map((name) => name.slice(0,14)).sort();
function history(localOnly, remoteOnly) {
  const lines = ['LOCAL │ REMOTE │ TIME (UTC)'];
  for (const version of versions) lines.push(localOnly.includes(version) ? version + ' │ │' : version + ' │ ' + version + ' │');
  for (const version of remoteOnly) lines.push(' │ ' + version + ' │');
  return lines.join('\\n');
}
test('accepts exact FX mismatch preflight without masking unrelated pending migrations', () => {
  const result = verifyFxMigrationHistory(history([...pending, source], [generated]), 'preflight');
  assert.equal(result.localOnly, 30);
  assert.equal(result.remoteOnly, 1);
});
test('accepts each one-version repair transition', () => {
  assert.equal(verifyFxMigrationHistory(history([...pending, source], []), 'after_revert_generated').localOnly, 30);
  assert.equal(verifyFxMigrationHistory(history(pending, []), 'complete').localOnly, 29);
});
test('rejects unknown remote-only versions and altered pending inventory', () => {
  assert.throws(() => verifyFxMigrationHistory(history([...pending, source], ['20261222999999']), 'preflight'), /Unexpected remote-only/);
  assert.throws(() => verifyFxMigrationHistory(history([...pending.slice(1), source], [generated]), 'preflight'), /Unexpected local-only/);
});
test('workflow requires an explicitly marked push and checks exact Main commit', () => {
  const workflow = readFileSync('.github/workflows/fx-production-migration-history-repair.yml', 'utf8');
  assert.match(workflow, /contains\\(github\\.event\\.head_commit\\.message, '\\[repair-fx-migration-history\\]'\\)/);
  assert.match(workflow, /git show -s --format=%B "\\$EXPECTED_MAIN_SHA" \\| grep -Fq '\\[repair-fx-migration-history\\]'/);
});
