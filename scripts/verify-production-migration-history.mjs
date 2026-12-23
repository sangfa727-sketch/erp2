import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const VERSION = /^\d{14}$/;

function trim(value) {
  return value.replace(/^\s+|\s+$/g, '');
}

export function parseMigrationHistory(output) {
  const entries = [];
  let headerFound = false;
  const tick = String.fromCharCode(96);

  // Supabase CLI output may use Unicode separators or plain ASCII pipes.
  for (const line of output.replace(/\u001b\[[0-9;]*m/g, '').split(/\r?\n/)) {
    const columns = line.split(/[│|]/);
    if (columns.length < 3) continue;

    const localText = trim(columns[0]).split(tick).join('');
    const remoteText = trim(columns[1]).split(tick).join('');

    if (localText.toUpperCase() === 'LOCAL' && remoteText.toUpperCase() === 'REMOTE') {
      headerFound = true;
      continue;
    }

    const local = VERSION.test(localText) ? localText : null;
    const remote = VERSION.test(remoteText) ? remoteText : null;
    if (local || remote) entries.push({ local, remote });
  }

  if (!headerFound) {
    throw new Error('Could not parse Supabase migration list: LOCAL/REMOTE table header is missing.');
  }

  return entries;
}

export function verifyMigrationHistory(output, expectedPendingInput) {
  const entries = parseMigrationHistory(output);
  const autoDiscover = expectedPendingInput.trim().toLowerCase() === 'auto';
  const expectedPending = autoDiscover
    ? null
    : expectedPendingInput.trim().toLowerCase() === 'none'
      ? []
      : expectedPendingInput.split(',').map(trim).filter(Boolean);

  if (expectedPending && expectedPending.some((version) => !VERSION.test(version))) {
    throw new Error('Expected pending migrations must be comma-separated 14-digit versions, or "none".');
  }
  if (expectedPending && new Set(expectedPending).size !== expectedPending.length) {
    throw new Error('Expected pending migration versions must be unique.');
  }

  const localOnly = entries.filter((entry) => entry.local && !entry.remote).map((entry) => entry.local);
  const remoteOnly = entries.filter((entry) => !entry.local && entry.remote).map((entry) => entry.remote);
  const mismatched = entries.filter((entry) => entry.local && entry.remote && entry.local !== entry.remote);

  const actual = [...localOnly].sort();
  const expected = expectedPending === null ? actual : [...expectedPending].sort();
  const unexpectedLocal = actual.filter((version) => !expected.includes(version));
  const missingExpected = expected.filter((version) => !actual.includes(version));

  if (remoteOnly.length || mismatched.length || unexpectedLocal.length || missingExpected.length) {
    const details = [
      remoteOnly.length ? 'remote-only=[' + remoteOnly.join(',') + ']' : null,
      mismatched.length ? 'mismatched=[' + mismatched.map((entry) => entry.local + '/' + entry.remote).join(',') + ']' : null,
      unexpectedLocal.length ? 'unexpected-local-only=[' + unexpectedLocal.join(',') + ']' : null,
      missingExpected.length ? 'expected-but-not-pending=[' + missingExpected.join(',') + ']' : null,
    ].filter(Boolean).join('; ');
    throw new Error('Production migration history is not reconciled: ' + (details || 'unknown mismatch'));
  }

  return { matched: entries.length - localOnly.length - remoteOnly.length, pending: actual };
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const [filePath, expectedPending = 'none'] = process.argv.slice(2);
  if (!filePath) throw new Error('Usage: node verify-production-migration-history.mjs <migration-list-output-file> <expected-versions|none>');
  const output = readFileSync(filePath, 'utf8');
  const result = verifyMigrationHistory(output, expectedPending);
  process.stdout.write('Migration history reconciled. Matched: ' + result.matched + '; ' + (expectedPending.trim().toLowerCase() === 'auto' ? 'auto-discovered pending: ' : 'expected pending: ') + (result.pending.join(',') || 'none') + '\n');
}
