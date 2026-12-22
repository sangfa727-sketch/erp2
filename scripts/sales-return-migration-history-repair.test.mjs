import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { verifySalesReturnHistory } from './verify-sales-return-migration-history-repair.mjs';

const basePending = [
  '20261219210000', '20261219230000', '20261219240000', '20261219250000',
  '20261220200000', '20261220210000', '20261220220000', '20261220230000',
  '20261220233000', '20261220233001', '20261220235900',
  '20261221000000', '20261221010000', '20261221020000',
  '20261221120000', '20261221150000', '20261221170000', '20261221180000',
  '20261221200000', '20261221210000',
  '20261222090000', '20261222100000', '20261222110000', '20261222120000',
  '20261222130000', '20261222140000', '20261222150000', '20261222160000',
  '20261222170000', '20261222180000',
];

const versions = readdirSync('supabase/migrations')
  .filter((name) => /^\d{14}_.+\.sql$/.test(name))
  .map((name) => name.slice(0, 14))
  .sort();

function history(localOnly, remoteOnly) {
  const lines = ['LOCAL │ REMOTE │ TIME (UTC)'];
  for (const version of versions) {
    if (localOnly.includes(version)) lines.push(version + ' │ │');
    else lines.push(version + ' │ ' + version + ' │');
  }
  for (const version of remoteOnly) lines.push(' │ ' + version + ' │');
  return lines.join('\n');
}

test('accepts the exact initial Production mismatch', () => {
  const result = verifySalesReturnHistory(
    history([...basePending, '20261222190000', '20261222200000'], ['20261222213309', '20261222213344']),
    'preflight',
  );
  assert.equal(result.localOnly, 32);
  assert.equal(result.remoteOnly, 2);
});

test('accepts each one-version-at-a-time intermediate state', () => {
  assert.equal(verifySalesReturnHistory(
    history([...basePending, '20261222190000', '20261222200000'], ['20261222213344']),
    'after_revert_20261222213309',
  ).localOnly, 32);
  assert.equal(verifySalesReturnHistory(
    history([...basePending, '20261222200000'], ['20261222213344']),
    'after_apply_20261222190000',
  ).localOnly, 31);
  assert.equal(verifySalesReturnHistory(
    history([...basePending, '20261222200000'], []),
    'after_revert_20261222213344',
  ).remoteOnly, 0);
});

test('accepts the fully reconciled history', () => {
  assert.equal(verifySalesReturnHistory(history(basePending, []), 'complete').localOnly, 30);
});

test('rejects unknown remote-only versions and wrong transition order', () => {
  assert.throws(() => verifySalesReturnHistory(
    history([...basePending, '20261222190000', '20261222200000'], ['20261222213309', '20261222999999']),
    'preflight',
  ), /Unexpected remote-only/);
  assert.throws(() => verifySalesReturnHistory(
    history([...basePending, '20261222200000'], ['20261222213344']),
    'after_revert_20261222213309',
  ), /Unexpected local-only/);
});


test('repair workflow requires an explicitly marked push commit', () => {
  const workflow = readFileSync(
    '.github/workflows/sales-return-production-migration-history-repair.yml',
    'utf8',
  );
  assert.match(
    workflow,
    /if: github\\.event_name == 'push' && contains\\(github\\.event\\.head_commit\\.message, '\\[repair-sales-return-history\\]'\\)/,
  );
  assert.match(
    workflow,
    /git show -s --format=%B "\\$EXPECTED_MAIN_SHA" \\| grep -Fq '\\[repair-sales-return-history\\]'/,
  );
});
