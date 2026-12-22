import assert from 'node:assert/strict';
import { inspectHistory, verifyCompletedHistory } from './verify-production-migration-history-repair.mjs';

const OLD_VERSION = '20261222164409';
const EXPECTED_VERSION = '20261219180000';
const shared = Array.from({ length: 76 }, (_, index) => String(20260901000000 + index));
const otherPending = Array.from({ length: 31 }, (_, index) => String(20261001000000 + index));
const pending = [EXPECTED_VERSION, ...otherPending];
const allVersions = [...shared, ...pending];

function renderHistory({ sharedVersions = shared, localOnly = pending, remoteOnly = [OLD_VERSION] } = {}) {
  const lines = ['Local | Remote | Time (UTC)'];
  for (const version of sharedVersions) lines.push(version + ' | ' + version + ' | 2026-09-01 00:00:00');
  for (const version of localOnly) lines.push(version + ' |  | 2026-10-01 00:00:00');
  for (const version of remoteOnly) lines.push(' | ' + version + ' | 2026-12-22 16:44:09');
  return lines.join('\n');
}

assert.equal(inspectHistory(renderHistory(), allVersions).state, 'initial');
assert.equal(inspectHistory(renderHistory({ remoteOnly: [] }), allVersions).state, 'intermediate');

const completed = renderHistory({
  sharedVersions: [...shared, EXPECTED_VERSION],
  localOnly: otherPending,
  remoteOnly: [],
});
assert.equal(verifyCompletedHistory(completed, allVersions).state, 'complete');

assert.throws(
  () => inspectHistory(renderHistory({ remoteOnly: ['20261222164409', '20261223120000'] })),
  /Refusing history repair/,
);
assert.throws(
  () => inspectHistory(renderHistory({ sharedVersions: ['20260101000000'], localOnly: pending })),
  /Refusing history repair/,
);
assert.throws(
  () => verifyCompletedHistory(renderHistory(), allVersions),
  /not complete/,
);

assert.throws(
  () => inspectHistory(renderHistory({ sharedVersions: [...shared, shared[0]] }), allVersions),
  /duplicate local or remote version entries/,
);
assert.throws(
  () => inspectHistory(renderHistory(), [...allVersions, '20261223120000']),
  /does not exactly match the repository migration inventory/,
);

process.stdout.write('Production migration history repair guard tests passed.\n');
