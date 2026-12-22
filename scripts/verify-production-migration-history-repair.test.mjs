import assert from 'node:assert/strict';
import { inspectHistory, verifyCompletedHistory } from './verify-production-migration-history-repair.mjs';

const FOUNDATION_VERSION = '20261219180000';
const OLD_LIFECYCLE_VERSION = '20261222194205';
const EXPECTED_LIFECYCLE_VERSION = '20261219200000';
const shared = [
  ...Array.from({ length: 75 }, (_, index) => String(20260901000000 + index)),
  FOUNDATION_VERSION,
];
const otherPending = Array.from({ length: 31 }, (_, index) => String(20261001000000 + index));
const pending = [EXPECTED_LIFECYCLE_VERSION, ...otherPending];
const allVersions = [...shared, ...pending];

function renderHistory({ sharedVersions = shared, localOnly = pending, remoteOnly = [OLD_LIFECYCLE_VERSION] } = {}) {
  const lines = ['Local | Remote | Time (UTC)'];
  for (const version of sharedVersions) lines.push(version + ' | ' + version + ' | 2026-09-01 00:00:00');
  for (const version of localOnly) lines.push(version + ' |  | 2026-10-01 00:00:00');
  for (const version of remoteOnly) lines.push(' | ' + version + ' | 2026-12-22 19:42:05');
  return lines.join('\\n');
}

assert.equal(inspectHistory(renderHistory(), allVersions).state, 'lifecycle_initial');
assert.equal(inspectHistory(renderHistory({ remoteOnly: [] }), allVersions).state, 'lifecycle_intermediate');

const completed = renderHistory({
  sharedVersions: [...shared, EXPECTED_LIFECYCLE_VERSION],
  localOnly: otherPending,
  remoteOnly: [],
});
assert.equal(verifyCompletedHistory(completed, allVersions).state, 'complete');

assert.throws(
  () => inspectHistory(renderHistory({ remoteOnly: [OLD_LIFECYCLE_VERSION, '20261223120000'] }), allVersions),
  /does not exactly match/,
);
assert.throws(
  () => inspectHistory(renderHistory({ sharedVersions: ['20260101000000', ...shared.slice(1)] }), allVersions),
  /does not exactly match/,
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
  /does not exactly match/,
);
assert.throws(
  () => inspectHistory(renderHistory({ sharedVersions: shared.filter((v) => v !== FOUNDATION_VERSION) }), allVersions),
  /foundation migration is not reconciled/,
);

process.stdout.write('Migration #2 Production history repair guard tests passed.\\n');
