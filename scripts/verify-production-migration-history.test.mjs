import assert from 'node:assert/strict';
import { verifyMigrationHistory } from './verify-production-migration-history.mjs';

const alignedWithExpectedPending = [
  'Target: project Example · production',
  '       LOCAL      │     REMOTE     │     TIME (UTC)',
  '  ────────────────┼────────────────┼──────────────────────',
  '    20260101000000 │ 20260101000000 │ 2026-01-01 00:00:00',
  '    20260102000000 │                │ 2026-01-02 00:00:00',
].join('\n');

assert.deepEqual(
  verifyMigrationHistory(alignedWithExpectedPending, '20260102000000'),
  { matched: 1, pending: ['20260102000000'] },
);

// Exact formatting observed in the failed Supabase CLI v3.5.0 run.
const actualCliOutputShape = [
  'Target: custom Postgres (pooler:5432)',
  '   Local            | Remote           | Time (UTC)',
  '  ------------------|------------------|-----------------------',
  '   `20260101000000` | `20260101000000` | `2026-01-01 00:00:00`',
  '   `20260102000000` | ` `              | `2026-01-02 00:00:00`',
].join('\n');

assert.deepEqual(
  verifyMigrationHistory(actualCliOutputShape, '20260102000000'),
  { matched: 1, pending: ['20260102000000'] },
);

assert.deepEqual(
  verifyMigrationHistory(alignedWithExpectedPending, 'auto'),
  { matched: 1, pending: ['20260102000000'] },
);

assert.throws(
  () => verifyMigrationHistory(alignedWithExpectedPending, 'none'),
  /unexpected-local-only/,
);

const remoteOnly = [
  'LOCAL      │ REMOTE │ TIME (UTC)',
  '           │ 20260103000000 │ 2026-01-03 00:00:00',
].join('\n');
assert.throws(
  () => verifyMigrationHistory(remoteOnly, 'none'),
  /remote-only/,
);

const mismatched = [
  'LOCAL      │ REMOTE │ TIME (UTC)',
  '20260101000000 │ 20260102000000 │ 2026-01-01 00:00:00',
].join('\n');
assert.throws(
  () => verifyMigrationHistory(mismatched, 'none'),
  /mismatched/,
);

assert.throws(
  () => verifyMigrationHistory(alignedWithExpectedPending, '20260102000000,20260102000000'),
  /unique/,
);

process.stdout.write('Production migration history guard tests passed.\n');
